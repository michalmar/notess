import AppKit
import NotessCore
import SwiftUI

@main
struct NotessApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Notess", id: "main") {
            RootView(
                model: appDelegate.model,
                onCloseTab: appDelegate.closeTab
            )
                .frame(minWidth: 480, minHeight: 320)
        }
        .defaultSize(width: 820, height: 640)
        Settings {
            SettingsView(model: appDelegate.model)
        }
        .commands {
            NoteCommands(
                model: appDelegate.model,
                onCloseActiveTab: appDelegate.closeActiveTab
            )
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var closeTabEventMonitor: Any?
    private let sourceLineMenu = SourceLineMenuController()
    private var isWaitingForAgentOperationTermination = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Installed before launch completes, so a Note Link that launched the app is not lost.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    /// A `notess://` Note Link opened from another app (see ADR 0006).
    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        NSApp.activate()
        model.openNoteLink(text: text)
        // A link that launched the app replaces the launch event that opens the
        // main window, so open it as a click on the Dock icon would.
        DispatchQueue.main.async {
            guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`), harmless in the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        sourceLineMenu.start()
        closeTabEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // The View menu's Zvětšit text is ⌘+; ⌘= (no Shift) is its familiar alias.
            if modifiers == .command, event.charactersIgnoringModifiers == "=" {
                guard let model = self?.model, model.canZoomInText else { return event }
                model.zoomInText()
                return nil
            }
            guard modifiers == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "w",
                  NSApp.modalWindow == nil,
                  self?.model.imagePreview.content == nil,
                  self?.model.document != nil else { return event }
            self?.closeActiveTab()
            return nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.hasUnsavedChanges else { return terminateAfterAgentOperations(sender) }
        switch saveDecision(
            message: "Uložit všechny změny?",
            informativeText: "Některé otevřené poznámky obsahují neuložené změny.",
            saveTitle: "Uložit vše",
            discardTitle: "Zahodit"
        ) {
        case .save:
            if model.saveAll() { return terminateAfterAgentOperations(sender) }
            showSaveError()
            return .terminateCancel
        case .discard:
            return terminateAfterAgentOperations(sender)
        case .cancel:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        sourceLineMenu.stop()
        if let closeTabEventMonitor {
            NSEvent.removeMonitor(closeTabEventMonitor)
        }
    }

    private func terminateAfterAgentOperations(_ application: NSApplication) -> NSApplication.TerminateReply {
        guard model.ownsAgentProcesses else { return .terminateNow }
        guard !isWaitingForAgentOperationTermination else { return .terminateLater }
        isWaitingForAgentOperationTermination = true
        Task { [weak self, weak application] in
            guard let self else { return }
            await self.model.terminateAgentOperations()
            application?.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func closeActiveTab() {
        guard let document = model.document else { return }
        closeTab(documentID: document.id)
    }

    func closeTab(documentID: NoteDocument.ID) {
        guard let document = model.tabSession.documents.first(where: {
            $0.id == documentID
        }) else { return }
        guard document.hasUnsavedChanges else {
            model.closeTab(documentID: documentID)
            return
        }

        switch saveDecision(
            message: "Uložit změny?",
            informativeText: "\(document.displayName) obsahuje neuložené změny.",
            saveTitle: "Uložit",
            discardTitle: "Neukládat"
        ) {
        case .save:
            guard model.save(documentID: documentID) else {
                showSaveError()
                return
            }
            model.closeTab(documentID: documentID)
        case .discard:
            model.closeTab(documentID: documentID)
        case .cancel:
            break
        }
    }

    private func saveDecision(
        message: String,
        informativeText: String,
        saveTitle: String,
        discardTitle: String
    ) -> SaveDecision {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informativeText
        alert.addButton(withTitle: saveTitle)
        alert.addButton(withTitle: discardTitle)
        alert.addButton(withTitle: "Zrušit")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .save
        case .alertSecondButtonReturn:
            return .discard
        default:
            return .cancel
        }
    }

    private func showSaveError() {
        let alert = NSAlert()
        if let message = model.errorMessage {
            alert.messageText = message
        } else {
            // Saving refused because the file changed or vanished outside Notess.
            alert.messageText = "Uložení se nezdařilo."
            alert.informativeText = "Soubor byl mezitím změněn nebo smazán mimo Notess. Rozhodněte v liště nad editorem, co s ním."
        }
        model.errorMessage = nil
        alert.runModal()
    }
}

private enum SaveDecision {
    case save
    case discard
    case cancel
}
