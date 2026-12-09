import AppKit
import Testing
@testable import Notess
@testable import NotessEditor

@MainActor
@Suite("Table editing presentation", .serialized, .tags(.hostedUI), .enabled(if: ProcessInfo.processInfo.environment["NOTESS_HOSTED_UI"] == "1"))
struct TableEditingPresentationTests {
    @Test("the app's note editor sorts the clicked column and one Undo restores the note")
    func sortAndUndo() async throws {
        let fixture = try SearchPresentationFixture()
        let source = "# Table\n\n| ID | Key |\n| --- | --- |\n| a | žába |\n| b | čaj |\n"
        try fixture.write(source, to: "Notes/Table.md")
        let harness = try await fixture.makeHarness(opening: "Notes/Table.md")
        let editor = try #require(harness.editor)
        let document = try #require(harness.model.document)
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false
        editor.setSelectedRange(NSRange(location: 0, length: (source as NSString).length))
        let range = (source as NSString).range(of: "žába")
        let rect = harness.window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil))
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY), modifierFlags: [],
            timestamp: 0, windowNumber: harness.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(editor.menu(for: click))
        let item = try #require(menu.items.first { $0.title == "Seřadit vzestupně" })
        #expect(editor.validateMenuItem(item))
        undo.beginUndoGrouping()
        menu.performActionForItem(at: menu.index(of: item))
        undo.endUndoGrouping()
        await harness.settle()

        let sorted = "# Table\n\n| ID | Key |\n| --- | --- |\n| b | čaj |\n| a | žába |\n"
        #expect(editor.string == sorted)
        #expect(document.text == sorted)
        #expect(document.hasUnsavedChanges)
        #expect(try String(contentsOf: fixture.rootURL.appending(path: "Notes/Table.md"), encoding: .utf8) == source)

        undo.undo()
        await harness.settle()
        #expect(editor.string == source)
        #expect(document.text == source)
        #expect(!undo.canUndo)
    }
}
