import AppKit
import Testing
@testable import Notess
@testable import NotessCore
@testable import NotessEditor

@MainActor
@Suite("Local Path Links in the Tag Timeline", .serialized, .tags(.hostedUI),
       .enabled(if: ProcessInfo.processInfo.environment["NOTESS_HOSTED_UI"] == "1"))
struct TagTimelineLocalPathTests {
    @Test("plain and Command clicks use the shared macOS actions without editing", arguments: [
        ("verze 2.html", false, LocalPathAction.Kind.openInBrowser),
        ("verze 2.HTM", false, .openInBrowser),
        ("verze 2.html", true, .openFolder),
        ("verze 2.pdf", false, .revealInFinder)
    ])
    func clickOpens(name: String, directory: Bool, action: LocalPathAction.Kind) async throws {
        let fixture = try LocalPathModelFixture()
        let target = try fixture.target("Plán #Praha \(name)", directory: directory)
        let saved = "## Porada #projekt\nPrezentace: „\(target.path)“ a komentář.\n- [ ] Úkol\n"
        let relativePath = "Journal/2026/12/2026-12-16.md"
        try fixture.writeNote(saved, to: relativePath)
        let model = fixture.makeModel()
        let harness = SearchPresentationHarness(model: model)
        try await harness.waitUntil { !model.isIndexing }
        model.openTagTimeline("projekt")
        try await harness.waitUntil {
            guard case .loaded(let days) = model.tagTimeline.timeline else { return false }
            return days.count == 1 && harness.editor?.isEditable == false
        }
        await harness.settle()
        let textView = try #require(harness.editor)
        let displayed = textView.string
        #expect(displayed == saved.trimmingCharacters(in: .newlines))
        let selection = NSRange(location: 0, length: 2)
        textView.setSelectedRange(selection)
        let range = (textView.string as NSString).range(of: "verze")
        let rect = textView.firstRect(forCharacterRange: range, actualRange: nil)
        let windowRect = harness.window.convertFromScreen(rect)
        let point = NSPoint(x: windowRect.midX, y: windowRect.midY)
        try #require(textView.pointingHandTarget(containing: textView.convert(point, from: nil)))
        for modifiers: NSEvent.ModifierFlags in [[], .command] {
            let count = fixture.opener.requests.count
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: modifiers, timestamp: 0,
                windowNumber: harness.window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            ))
            textView.mouseDown(with: event)
            try await harness.waitUntil { fixture.opener.requests.count > count }
            await harness.settle()
            #expect(fixture.opener.requests.count == count + 1)
        }
        #expect(fixture.opener.requests == Array(
            repeating: LocalPathAction(kind: action, url: URL(fileURLWithPath: target.path)), count: 2
        ))
        let labelRange = (textView.string as NSString).range(of: "Prezentace")
        let labelScreenRect = textView.firstRect(forCharacterRange: labelRange, actualRange: nil)
        let labelRect = harness.window.convertFromScreen(labelScreenRect)
        let labelPoint = textView.convert(NSPoint(x: labelRect.midX, y: labelRect.midY), from: nil)
        #expect(!textView.pointingHandTarget(containing: labelPoint))
        let outsideClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: textView.convert(labelPoint, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: harness.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        #expect(!textView.openLocalPath(with: outsideClick, at: labelPoint))
        #expect(textView.string == displayed)
        #expect(textView.selectedRange() == selection)
        #expect(!textView.isEditable && textView.isSelectable)
        #expect(!textView.shouldChangeText(in: selection, replacementString: "x"))
        let checkbox = (textView.string as NSString).range(of: "[ ]").location + 1
        #expect(!textView.toggleTask(at: checkbox))
        #expect(!model.hasUnsavedChanges)
        #expect(model.sidebarMode == .tags && model.tagTimeline.selectedTag == "projekt")
        #expect(model.tagTimeline.tags == .loaded(["projekt"]))
        #expect(model.errorMessage == nil)
        #expect(try String(
            contentsOf: fixture.rootURL.appending(path: "vault/\(relativePath)"), encoding: .utf8
        ) == saved)

        try FileManager.default.removeItem(at: target)
        let missingClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: harness.window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1
        ))
        textView.mouseDown(with: missingClick)
        try await harness.waitUntil { model.errorMessage != nil }
        #expect(model.errorMessage == "Cestu „\(target.path)“ nelze otevřít: soubor ani složka neexistuje.")
        #expect(fixture.opener.requests.count == 2)
        #expect(textView.string == displayed)
        #expect(!model.hasUnsavedChanges)
    }
}
