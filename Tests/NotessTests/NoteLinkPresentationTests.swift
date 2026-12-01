import AppKit
import SwiftUI
import Testing
@testable import Notess
@testable import NotessCore
@testable import NotessEditor

@MainActor
@Suite("Brain Note Link presentation", .serialized, .tags(.hostedUI),
       .enabled(if: ProcessInfo.processInfo.environment["NOTESS_HOSTED_UI"] == "1"))
struct NoteLinkPresentationTests {
    @Test("a read-only Brain Note tab offers whole-note copying for that tab")
    func brainTabContext() async throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Alice\n", to: "_brain/people/Alice.md")
        try fixture.write("# Other\n", to: "Other.md")
        let model = fixture.makeModel()
        for document in model.tabSession.documents { model.closeTab(documentID: document.id) }
        let alice = try #require(model.openExistingNote(relativePath: "_brain/people/Alice.md"))
        let other = try #require(model.openExistingNote(relativePath: "Other.md"))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 50),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: NoteTabBar(
            session: model.tabSession,
            onSelect: { model.selectTab(documentID: $0) },
            onClose: { model.closeTab(documentID: $0) },
            onCopyNoteLink: model.copyNoteLink(documentID:),
            canCopyNoteLink: { model.canCopyNoteLink(.document($0)) }
        ))
        window.contentView = view
        window.orderFront(nil)
        defer { window.close() }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        view.layoutSubtreeIfNeeded()
        let point = NSPoint(x: 35, y: view.bounds.midY)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let captured = CapturedContextMenu()
        NotificationCenter.default.addObserver(
            captured, selector: #selector(CapturedContextMenu.beganTracking(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil
        )
        defer { NotificationCenter.default.removeObserver(captured) }
        window.sendEvent(event)
        let menu = try #require(captured.menu)
        menu.update()
        let item = try #require(menu.items.first { $0.title == "Kopírovat odkaz na poznámku" })
        #expect(item.isEnabled)

        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))

        #expect(model.noteLinkConfirmation?.source == .document(alice.id))
        #expect(model.noteLinkConfirmation?.isBrainNote == true)
        #expect(model.document === other)
        #expect(alice.isReadOnly)
    }

    @MainActor
    private final class CapturedContextMenu: NSObject {
        var menu: NSMenu?

        @objc func beganTracking(_ notification: Notification) {
            menu = notification.object as? NSMenu
            let cancel = Timer(timeInterval: 0.05, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.menu?.cancelTrackingWithoutAnimation() }
            }
            RunLoop.main.add(cancel, forMode: .eventTracking)
        }
    }

    @Test("the app's Brain Note heading menu copies through confirmation without enabling editing")
    func brainHeadingContext() async throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Alice\n\n###### Work\n- A fact. [[Idea#Meeting]]\n", to: "_brain/people/Alice.md")
        let model = fixture.makeModel()
        let alice = try #require(model.openExistingNote(relativePath: "_brain/people/Alice.md"))
        let harness = SearchPresentationHarness(model: model)
        await harness.settle()
        let editor = try #require(harness.editor)
        #expect(!editor.isEditable)
        #expect(editor.isSelectable)
        let range = try #require(HeadingSection.split(alice.text).last?.headingRange)
        let screen = editor.firstRect(forCharacterRange: NSRange(location: range.location + 7, length: 1), actualRange: nil)
        let rect = harness.window.convertFromScreen(screen)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY),
            modifierFlags: [], timestamp: 0, windowNumber: harness.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let menu = try #require(editor.menu(for: event))
        let item = try #require(menu.items.first { $0.title == "Kopírovat odkaz na nadpis" })

        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))

        #expect(model.noteLinkConfirmation?.isBrainNote == true)
        #expect(model.noteLinkConfirmation?.savesHeadingDestination == true)
        #expect(fixture.clipboard.isEmpty)
        model.confirmNoteLinkCopy()
        await harness.settle()
        model.openNoteLink(try fixture.copiedLink())
        await harness.settle()
        let shown = try #require(harness.editor)
        #expect(!shown.isEditable)
        #expect(alice.isReadOnly)
        #expect(model.document === alice)
        #expect(model.errorMessage == nil)
        #expect(model.reveal != nil)
    }
}
