import AppKit
import NotessCore
import NotessEditor
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    let onCloseTab: (NoteDocument.ID) -> Void

    var body: some View {
        ZStack {
            if model.vault != nil {
                NavigationSplitView {
                    SidebarView(model: model)
                        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 400)
                } detail: {
                    HStack(spacing: 0) {
                        ZStack {
                            // Keep the native list mounted so returning preserves its
                            // viewport, independently of which Task was selected.
                            if model.sidebarMode == .tasks || model.taskOverview.tasks != .loading {
                                TaskOverviewView(
                                    browser: model.taskOverview,
                                    isIndexing: model.isIndexing,
                                    indexFailure: model.searchIndexFailure,
                                    open: model.openTask
                                )
                                .opacity(model.sidebarMode == .tasks ? 1 : 0)
                                .allowsHitTesting(model.sidebarMode == .tasks)
                                .disabled(model.sidebarMode != .tasks)
                                .accessibilityHidden(model.sidebarMode != .tasks)
                            }
                            switch model.sidebarMode {
                            case .journal:
                                journalDetail
                            case .tags:
                                TagTimelineView(
                                    browser: model.tagTimeline,
                                    settings: model.settings,
                                    isIndexing: model.isIndexing,
                                    indexFailure: model.searchIndexFailure,
                                    noteURL: model.noteURL(for:),
                                    openImagePreview: model.presentImagePreview,
                                    open: model.openTimelineSection,
                                    openTag: model.openTagTimeline,
                                    openWikiLink: { link, section in
                                        model.openWikiLink(link, sourceRelativePath: section.relativePath)
                                    },
                                    openWebLink: { url in
                                        if !SystemWebLinkOpener.open(url) {
                                            model.errorMessage = "Odkaz se nepodařilo otevřít v prohlížeči."
                                        }
                                    },
                                    openLocalPath: { link in
                                        Task { await model.openLocalPath(link.path) }
                                    }
                                )
                            case .tasks:
                                Color.clear
                                    .allowsHitTesting(false)
                                    .navigationTitle(model.taskOverview.filter.title)
                                    .navigationSubtitle("")
                            }
                        }
                        if model.isBrainConversationPresented {
                            Divider()
                            BrainConversationPanel(
                                state: model.brainConversation,
                                isBrainRunActive: model.isBrainRunActive,
                                hasUnsavedChanges: model.hasUnsavedChanges,
                                onAsk: { model.askBrainConversation($0) },
                                onStop: model.stopBrainConversationTurn,
                                onClose: { model.isBrainConversationPresented = false },
                                onOpenSource: { model.openBrainConversationSource($0) },
                                sourceCategory: model.brainConversationSourceCategory,
                                onStartNew: model.startNewBrainConversationAfterUnreadableHistory,
                                onContinueWithoutContext: model.continueBrainConversationWithoutContext,
                                onCreate: { model.createBrainConversation() },
                                onSelect: { model.selectBrainConversation($0) }
                            )
                            .frame(width: 340)
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.reconcileWithDisk()
                    model.synchronizeSearchIndex()
                    model.refreshTaskOverview()
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                    model.refreshTaskOverview()
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                    model.refreshTaskOverview()
                }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        BrainRunToolbarItems(model: model)
                    }
                }
            } else {
                VaultSetupView { url in model.chooseVault(at: url) }
            }

            if model.isQuickOpenPresented, let vault = model.vault {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                QuickOpenView(
                    vault: vault,
                    open: model.openNote(relativePath:),
                    dismiss: { model.isQuickOpenPresented = false }
                )
            }

            if let search = model.globalSearch {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .onTapGesture { model.isSearchPresented = false }
                SearchView(
                    search: search,
                    isIndexing: model.isIndexing,
                    revision: model.searchIndexRevision,
                    open: model.openSearchResult,
                    dismiss: { model.isSearchPresented = false }
                )
            }

            if let content = model.imagePreview.content {
                ImagePreviewOverlay(
                    content: content,
                    onDismiss: model.imagePreview.dismiss
                )
                .zIndex(10)
            }
        }
        .modifier(ApplicationTheme(theme: model.settings.theme))
        .background(KeyWindowObserver { model.isNoteWindowKey = $0 })
        .confirmationDialog(
            model.noteDeletionConfirmation.map { "Smazat \($0.displayName)?" } ?? "Smazat poznámku?",
            isPresented: Binding(
                get: { model.noteDeletionConfirmation != nil },
                set: { if !$0 { model.cancelNoteDeletion() } }
            ),
            titleVisibility: .visible,
            presenting: model.noteDeletionConfirmation,
            actions: deletionActions,
            message: { Text(deletionMessage(for: $0)) }
        )
        .confirmationDialog(
            model.noteLinkConfirmation.map { "Kopírovat odkaz na \($0.noteName)?" } ?? "Kopírovat odkaz na poznámku?",
            isPresented: Binding(
                get: { model.noteLinkConfirmation != nil },
                set: { if !$0 { model.cancelNoteLinkCopy() } }
            ),
            titleVisibility: .visible,
            presenting: model.noteLinkConfirmation,
            actions: { confirmation in
                Button(confirmation.savesUnsavedChanges ? "Uložit a kopírovat odkaz" : "Kopírovat odkaz") {
                    model.confirmNoteLinkCopy()
                }
                Button("Zrušit", role: .cancel) { model.cancelNoteLinkCopy() }
            },
            message: { Text(noteLinkMessage(for: $0)) }
        )
        .confirmationDialog(
            model.noteLinkVaultSwitch.map { "Přepnout do Vaultu „\($0.vaultName)“?" } ?? "Přepnout Vault?",
            isPresented: Binding(
                get: { model.noteLinkVaultSwitch != nil },
                set: { [shown = model.noteLinkVaultSwitch?.id] in if !$0 { model.cancelNoteLinkVaultSwitch(shown) } }
            ),
            titleVisibility: .visible,
            presenting: model.noteLinkVaultSwitch,
            actions: { request in
                if request.hasUnsavedChanges {
                    Button("Uložit a přepnout") { model.confirmNoteLinkVaultSwitch(request, .saveAndSwitch) }
                    Button("Zahodit změny a přepnout", role: .destructive) {
                        model.confirmNoteLinkVaultSwitch(request, .discardAndSwitch)
                    }
                } else {
                    Button("Přepnout") { model.confirmNoteLinkVaultSwitch(request, .switchVault) }
                }
                Button("Zrušit", role: .cancel) { model.cancelNoteLinkVaultSwitch(request.id) }
            },
            message: { Text(noteLinkVaultSwitchMessage(for: $0)) }
        )
        .alert(
            "Vault odkazu nebyl nalezen",
            isPresented: Binding(
                get: { model.noteLinkVaultLocation != nil },
                set: { [shown = model.noteLinkVaultLocation?.id] in if !$0 { model.cancelNoteLinkVaultLocation(shown) } }
            ),
            presenting: model.noteLinkVaultLocation,
            actions: { request in
                Button("Najít Vault…") {
                    // Let the alert close before the open panel runs modally.
                    DispatchQueue.main.async {
                        guard let folder = VaultPicker.locateFolder(for: request) else {
                            model.cancelNoteLinkVaultLocation(request.id)
                            return
                        }
                        model.locateNoteLinkVault(request, at: folder)
                    }
                }
                Button("Zrušit", role: .cancel) { model.cancelNoteLinkVaultLocation(request.id) }
            },
            message: { Text(noteLinkVaultLocationMessage(for: $0)) }
        )
        .alert(
            "Chyba",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            ),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(model.errorMessage ?? "") }
        )
    }

    private func noteLinkVaultSwitchMessage(for request: NoteLinkVaultSwitch) -> String {
        var message = "Odkaz vede do jiného Vaultu (\(request.vault.displayPath)). "
            + "Přepnutím se zavřou poznámky otevřené v tomto Vaultu."
        if request.hasUnsavedChanges {
            message += " Některé mají neuložené změny: ulož je, nebo je zahoď."
        }
        if request.stopsAgentOperation {
            message += " Běžící Brain Run nebo odpověď Brainu se zastaví."
        }
        return message
    }

    private func noteLinkVaultLocationMessage(for request: NoteLinkVaultLocation) -> String {
        guard !request.problems.isEmpty else {
            return "Odkaz vede do Vaultu, který Notess na tomto Macu zatím neotevřel. "
                + "Pokud ho tu máš, najdi jeho složku; Notess ji použije, jen když obsahuje jeho identitu."
        }
        let places = request.problems.map { "Složka \($0.vault.displayPath) \($0.reason.explanation)." }
        return (places + ["Pokud Vault leží jinde, najdi jeho složku; Notess ji použije, jen když obsahuje jeho identitu."])
            .joined(separator: "\n")
    }

    private func noteLinkMessage(for confirmation: NoteLinkConfirmation) -> String {
        var parts = ["Aby odkaz vydržel přejmenování i přesun, Notess uloží skrytou identitu:"]
        if confirmation.addsNoteIdentity {
            parts.append("do poznámky řádek notess-id v metadatech na začátku souboru")
        }
        if confirmation.savesHeadingDestination {
            parts.append("k nadpisu komentář notess-id (podtržený nadpis převede na zápis s #)")
        }
        if confirmation.createsVaultIdentity {
            parts.append("do kořene Vaultu soubor \(Vault.identityFileName)")
        }
        var message = parts[0] + " " + parts.dropFirst().joined(separator: " a ") + "."
        if confirmation.savesUnsavedChanges {
            message += " Uloží se přitom i současné neuložené změny poznámky."
        }
        if confirmation.isBrainNote {
            message += " Brain Note zůstane jen pro čtení. Notess uloží pouze metadata odkazu; její obsah dál spravuje Agent."
        }
        return message
    }

    @ViewBuilder
    private func deletionActions(for confirmation: NoteDeletionConfirmation) -> some View {
        switch confirmation.kind {
        case .savedFile:
            Button("Přesunout do Koše", role: .destructive) {
                model.confirmNoteDeletion(.moveToTrash)
            }
        case .dirtyFile:
            Button("Uložit a přesunout do Koše", role: .destructive) {
                model.confirmNoteDeletion(.saveAndMoveToTrash)
            }
            Button("Zahodit změny a přesunout do Koše", role: .destructive) {
                model.confirmNoteDeletion(.discardChangesAndMoveToTrash)
            }
        case .draftDailyEntry:
            Button("Zahodit rozepsaný záznam", role: .destructive) {
                model.confirmNoteDeletion(.discardDraft)
            }
        }
        Button("Zrušit", role: .cancel) {
            model.cancelNoteDeletion()
        }
    }

    private func deletionMessage(for confirmation: NoteDeletionConfirmation) -> String {
        let referenceWarning = "Příchozí wiki-odkazy a citace mohou přestat fungovat."
        switch confirmation.kind {
        case .savedFile:
            return "Soubor bude přesunut do systémového Koše, odkud jej lze obnovit. \(referenceWarning)"
        case .dirtyFile:
            return "Poznámka obsahuje neuložené změny. Zvolte, zda je před přesunutím do systémového Koše uložit, nebo zahodit. \(referenceWarning)"
        case .draftDailyEntry:
            return "Tento Daily Entry ještě nebyl uložen. Jeho rozepsaný obsah bude zahoden bez vytvoření souboru nebo položky v Koši. \(referenceWarning)"
        }
    }

    private var journalDetail: some View {
        VStack(spacing: 0) {
            if !model.tabSession.documents.isEmpty {
                NoteTabBar(
                    session: model.tabSession,
                    onSelect: model.selectTab,
                    onClose: onCloseTab,
                    onCopyNoteLink: model.copyNoteLink(documentID:),
                    canCopyNoteLink: { model.canCopyNoteLink(.document($0)) }
                )
                Divider()
            }
            if let document = model.document {
                ExternalChangeBar(
                    document: document,
                    onReload: { model.reloadFromDisk(documentID: document.id) },
                    onSave: { model.save(documentID: document.id) },
                    onClose: { onCloseTab(document.id) }
                )
                NoteEditorScreen(
                    document: document,
                    settings: model.settings,
                    reveal: model.reveal,
                    backlinks: model.backlinks,
                    onOpenWikiLink: { model.openWikiLink($0) },
                    onOpenLocalPath: { link in Task { await model.openLocalPath(link.path) } },
                    onOpenTag: { model.openTagTimeline($0) },
                    onCopyHeadingLink: { model.copyHeadingLink(documentID: document.id, headingRange: $0) },
                    onOpenBacklink: { model.openBacklink($0) },
                    onPasteImageFailure: { error in
                        model.errorMessage = "Obrázek se nepodařilo vložit: \(error.localizedDescription)"
                    },
                    onCopyAsHTMLFailure: { error in
                        model.errorMessage = "Výběr se nepodařilo zkopírovat jako HTML: \(error.localizedDescription)"
                    },
                    onOpenImagePreview: model.presentImagePreview,
                    onImageLoadFailure: {
                        model.errorMessage = $0
                    },
                    tagSuggestionSource: model.tagSuggestionSource,
                    onTagSuggestionFailure: { error in
                        model.errorMessage = "Návrhy štítků se nepodařilo načíst: \(error.localizedDescription)"
                    },
                    // Overlays own the keyboard; closing one hands focus back to the editor.
                    isImagePreviewPresented: model.imagePreview.content != nil || model.isSearchPresented
                )
            } else {
                ContentUnavailableView(
                    "Žádná otevřená poznámka",
                    systemImage: "doc.text"
                )
            }
        }
        .themedBackground(\.background, native: Color.clear)
    }
}

struct VaultSetupView: View {
    let onChoose: (URL) -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("Vyberte Vault")
                .font(.title2.weight(.semibold))
            Text("Notess ukládá všechny poznámky jako Markdown soubory do jedné složky – Vaultu.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 360)
            Button("Vybrat složku…") {
                if let url = VaultPicker.chooseFolder() { onChoose(url) }
            }
            .keyboardShortcut(.defaultAction)
            .controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Reports whether the window hosting this view is the key window; a Settings
/// window, sheet or alert in front makes it false.
private struct KeyWindowObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                report(false)
                return
            }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self, weak window] _ in
                    self?.report(window?.isKeyWindow ?? false)
                })
            }
            report(window.isKeyWindow)
        }

        private func report(_ isKey: Bool) {
            DispatchQueue.main.async { [onChange] in onChange(isKey) }
        }
    }
}
