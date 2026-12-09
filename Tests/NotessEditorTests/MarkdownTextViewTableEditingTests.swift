import AppKit
import NotessCore
import Testing
@testable import NotessEditor

@MainActor
@Suite("Editing tables in the editor")
struct MarkdownTextViewTableEditingTests {
    private let window: NSWindow
    private let textView: MarkdownTextView
    private let undoManager: UndoManager

    init() throws {
        let scrollView = MarkdownTextViewFactory.makeScrollView(style: .standard)
        textView = scrollView.documentView as! MarkdownTextView
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        scrollView.frame = window.contentLayoutRect
        undoManager = try #require(textView.undoManager)
        undoManager.groupsByEvent = false
    }

    /// Sets the text with the caret at `‸`.
    private func load(_ text: String) {
        textView.string = text.replacingOccurrences(of: "‸", with: "")
        textView.setSelectedRange(NSRange(location: (text as NSString).range(of: "‸").location, length: 0))
    }

    /// The text with `‸` at the caret, or `[`…`]` around the selection.
    private var marked: String {
        let result = NSMutableString(string: textView.string)
        let selection = textView.selectedRange()
        if selection.length == 0 {
            result.insert("‸", at: selection.location)
        } else {
            result.insert("]", at: selection.upperBound)
            result.insert("[", at: selection.location)
        }
        return result as String
    }

    /// Runs `action` as one user event: its own undo group.
    private func event(_ action: () -> Void) {
        undoManager.beginUndoGrouping()
        action()
        undoManager.endUndoGrouping()
    }

    @Test("Enter adds a row with the caret in its first cell, notifies, and is one undo step")
    func enterAddsRow() {
        load("| a | b |\n| - | - |\n| c | d‸ |")
        var changes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: textView, queue: nil
        ) { _ in MainActor.assumeIsolated { changes += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        event { textView.insertNewline(nil) }
        #expect(marked == "| a | b |\n| - | - |\n| c | d |\n| ‸ |  |")
        #expect(changes == 1)
        #expect(undoManager.undoActionName == "Přidat řádek")

        // Typing goes into the new cell; Enter on an empty last row leaves the table.
        event { textView.insertText("e", replacementRange: textView.selectedRange()) }
        #expect(marked == "| a | b |\n| - | - |\n| c | d |\n| e‸ |  |")
        undoManager.undo()
        event { textView.insertNewline(nil) }
        #expect(marked == "| a | b |\n| - | - |\n| c | d |\n‸")

        undoManager.undo()
        undoManager.undo()
        #expect(textView.string == "| a | b |\n| - | - |\n| c | d |")
    }

    @Test("Enter outside a table and Option+Enter break the line as usual")
    func enterOutsideTable() {
        load("text‸\n| a |\n| - |")
        event { textView.insertNewline(nil) }
        #expect(marked == "text\n‸\n| a |\n| - |")

        load("| a | b |\n| - | - |\n| c‸ | d |")
        event { textView.insertNewlineIgnoringFieldEditor(nil) }
        #expect(marked == "| a | b |\n| - | - |\n| c\n‸ | d |")
    }

    @Test("Tab and Shift+Tab move between cells; Tab in the last cell adds a row")
    func tab() {
        load("| a‸ | bb |\n| - | - |\n| c | d |")
        event { textView.insertTab(nil) }
        #expect(marked == "| a | [bb] |\n| - | - |\n| c | d |")
        event { textView.insertTab(nil) }
        #expect(marked == "| a | bb |\n| - | - |\n| [c] | d |")
        event { textView.insertBacktab(nil) }
        #expect(marked == "| a | [bb] |\n| - | - |\n| c | d |")

        load("| a | bb |\n| - | - |\n| c | d‸ |")
        event { textView.insertTab(nil) }
        #expect(marked == "| a | bb |\n| - | - |\n| c | d |\n| ‸ |  |")

        // Enter after Tab keeps the selected cell's text and adds a row.
        load("| a‸ | bb |\n| - | - |")
        event { textView.insertTab(nil) }
        event { textView.insertNewline(nil) }
        #expect(marked == "| a | bb |\n| - | - |\n| ‸ |  |")

        load("text‸")
        event { textView.insertTab(nil) }
        #expect(marked == "text\t‸")
    }

    @Test("each table command changes the table in one undo step")
    func commands() {
        let table = "| a | b |\n| :- | -: |\n| c‸ | d |"
        let expected: [(MarkdownTable.Command, String)] = [
            (.insertRowBelow, "| a | b |\n| :- | -: |\n| c | d |\n| ‸ |  |"),
            (.insertRowAbove, "| a | b |\n| :- | -: |\n| ‸ |  |\n| c | d |"),
            (.insertColumnLeft, "|  | a | b |\n| --- | :- | -: |\n| ‸ | c | d |"),
            (.insertColumnRight, "| a |  | b |\n| :- | --- | -: |\n| c | ‸ | d |"),
            (.deleteRow, "| ‸a | b |\n| :- | -: |"),
            (.deleteColumn, "| b |\n| -: |\n| ‸d |"),
        ]
        for (command, result) in expected {
            load(table)
            let item = NSMenuItem(title: "", action: action(for: command), keyEquivalent: "")
            #expect(textView.validateMenuItem(item))
            event { #expect(NSApplication.shared.sendAction(action(for: command), to: textView, from: nil)) }
            #expect(marked == result, "\(command)")
            #expect(undoManager.undoActionName == TableEditCommand.actionName(for: command))
            undoManager.undo()
            #expect(textView.string == table.replacingOccurrences(of: "‸", with: ""), "\(command)")
        }
    }

    @Test("validating table commands builds no edit and changes nothing")
    func validationBuildsNoEdit() {
        load("| a | b |\n| - | - |\n| c‸ | d |\n| e | f |")
        let text = textView.string
        let selection = textView.selectedRange()
        let before = MarkdownTable.editsBuiltCount
        for command in MarkdownTable.Command.allCases {
            let item = NSMenuItem(title: "", action: action(for: command), keyEquivalent: "")
            for _ in 0..<5 { #expect(textView.validateMenuItem(item)) }
        }
        #expect(MarkdownTable.editsBuiltCount == before)
        #expect(textView.string == text)
        #expect(textView.selectedRange() == selection)
        #expect(undoManager.canUndo == false)
    }

    @Test("table commands are disabled outside a table and in a read-only view")
    func disabledCommands() {
        let item = NSMenuItem(title: "", action: #selector(MarkdownTextView.insertTableRowBelow(_:)), keyEquivalent: "")
        load("text‸\n\n| a |\n| - |")
        #expect(!textView.validateMenuItem(item))

        load("| a |\n| -‸ |")
        textView.isEditable = false
        #expect(!textView.validateMenuItem(item))
        event { textView.insertTableRowBelow(nil) }
        #expect(textView.string == "| a |\n| - |")
    }

    @Test("a table shortcut whose menu item is disabled reaches the editor without changing the text")
    func disabledShortcutsLeaveText() throws {
        let cases: [(String, UInt16, String, NSEvent.ModifierFlags)] = [
            ("text‸\n\n| a |\n| - |", 36, "\r", .command),
            ("| a‸ |\n| - |\n| b |", 36, "\r", [.command, .shift]),
            ("| a |\n| - |\n| b‸ |", 51, "\u{7F}", [.command, .option, .shift]),
            ("| a‸ |\n| - |\n| b |", 51, "\u{7F}", [.command, .shift]),
        ]
        for (text, keyCode, characters, modifiers) in cases {
            load(text)
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
            ))
            event { textView.keyDown(with: key) }
            #expect(textView.string == text.replacingOccurrences(of: "‸", with: ""), "\(text)")
        }
    }

    /// The context menu for a right click on the first occurrence of `substring`.
    private func menu(at substring: String) throws -> NSMenu {
        let range = (textView.string as NSString).range(of: substring)
        let rect = window.convertFromScreen(textView.firstRect(forCharacterRange: range, actualRange: nil))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        return try #require(textView.menu(for: event))
    }

    /// Selects from the start of `first` to the end of `last`.
    private func select(from first: String, through last: String) {
        let text = textView.string as NSString
        let start = text.range(of: first).location
        let end = NSMaxRange(text.range(of: last, options: .backwards))
        textView.setSelectedRange(NSRange(location: start, length: end - start))
    }

    /// Validates and runs the context menu item titled `title` as one user event.
    @discardableResult
    private func choose(_ title: String, in menu: NSMenu) -> Bool {
        guard let item = menu.items.first(where: { $0.title == title }) else { return false }
        guard textView.validateMenuItem(item) else { return false }
        event { _ = NSApplication.shared.sendAction(item.action!, to: item.target, from: item) }
        return true
    }

    @Test("context menu commands act at the clicked cell, not at the start of an earlier selection")
    func contextMenuTargetsClickedCell() throws {
        let table = "Před\n| a | b | c |\n| :- | :-: | -: |\n| d | e | f |\n| g | h | i |\nPo"
        let expected: [(String, String)] = [
            ("Přidat řádek pod", "Před\n| a | b | c |\n| :- | :-: | -: |\n| d | e | f |\n| g | h | i |\n| ‸ |  |  |\nPo"),
            ("Přidat řádek nad", "Před\n| a | b | c |\n| :- | :-: | -: |\n| d | e | f |\n| ‸ |  |  |\n| g | h | i |\nPo"),
            ("Přidat sloupec vlevo", "Před\n| a |  | b | c |\n| :- | --- | :-: | -: |\n| d |  | e | f |\n| g | ‸ | h | i |\nPo"),
            ("Přidat sloupec vpravo", "Před\n| a | b |  | c |\n| :- | :-: | --- | -: |\n| d | e |  | f |\n| g | h | ‸ | i |\nPo"),
            ("Smazat řádek", "Před\n| a | b | c |\n| :- | :-: | -: |\n| d | ‸e | f |\nPo"),
            ("Smazat sloupec", "Před\n| a | c |\n| :- | -: |\n| d | f |\n| g | ‸i |\nPo"),
        ]
        // An earlier selection in another column, one over several cells and
        // rows that the clicked cell `h` lies in, and one starting above the table.
        let selections = [("b", "b"), ("| d", "h"), ("Před", "h")]
        for (first, last) in selections {
            for (title, result) in expected {
                textView.string = table
                select(from: first, through: last)
                let menu = try menu(at: "h")
                #expect(choose(title, in: menu), "\(title) after selecting \(first)…\(last)")
                #expect(marked == result, "\(title) after selecting \(first)…\(last)")
                #expect(undoManager.canUndo)
                undoManager.undo()
                #expect(textView.string == table, "\(title) after selecting \(first)…\(last)")
            }
        }
    }

    @Test("context menu validation follows the clicked cell: header and only column are protected")
    func contextMenuValidatesClickedCell() throws {
        // Clicked in the header with a selection starting above the table: no
        // row above the header and no deleting it; the row below is the first data row.
        textView.string = "Text\n| a | b |\n| - | - |\n| c | d |"
        select(from: "Text", through: "a")
        var opened = try menu(at: "a")
        #expect(!choose("Přidat řádek nad", in: opened))
        #expect(!choose("Smazat řádek", in: opened))
        #expect(choose("Přidat řádek pod", in: opened))
        #expect(marked == "Text\n| a | b |\n| - | - |\n| ‸ |  |\n| c | d |")

        // Clicked in the last data row with a selection starting in the header:
        // the row is deleted, leaving the header and the delimiter row.
        textView.string = "Text\n| a | b |\n| - | - |\n| c | d |"
        select(from: "| a", through: "d")
        opened = try menu(at: "d")
        #expect(choose("Smazat řádek", in: opened))
        #expect(marked == "Text\n| a | ‸b |\n| - | - |")
        undoManager.undo()
        #expect(textView.string == "Text\n| a | b |\n| - | - |\n| c | d |")

        // The only column cannot be deleted, even when the command is sent anyway.
        textView.string = "| a |\n| - |\n| c |"
        undoManager.removeAllActions()
        opened = try menu(at: "c")
        let deleteColumn = try #require(opened.items.first { $0.title == "Smazat sloupec" })
        #expect(!textView.validateMenuItem(deleteColumn))
        textView.deleteTableColumn(deleteColumn)
        #expect(textView.string == "| a |\n| - |\n| c |")
        #expect(!undoManager.canUndo)
    }

    @Test("the context menu starts with the table commands in a table only")
    func contextMenu() throws {
        textView.string = "| a | b |\n| - | - |\n| c | d |\n\ntext"
        let inTable = try menu(at: "d")
        #expect(inTable.items.first?.title == "Přidat řádek pod")
        #expect(inTable.items.contains { $0.title == "Smazat sloupec" })
        let d = (textView.string as NSString).range(of: "d").location
        #expect((d...d + 1).contains(textView.selectedRange().location))

        #expect(try !menu(at: "text").items.contains { $0.title == "Přidat řádek pod" })
    }

    @Test("context-menu sorting targets the clicked column, follows its row and undoes once",
          arguments: [false, true], [false, true])
    func sortFromContextMenu(descending: Bool, selectsWholeTable: Bool) throws {
        let header = "Before\n\n| ID | Key |\n| - | - |\n"
        let body = descending ? "| b | a |\n| a | z |" : "| a | z |\n| b | a |"
        let source = header + body + "\n\nAfter"
        textView.string = source
        textView.setSelectedRange(selectsWholeTable
            ? NSRange(location: 0, length: (source as NSString).length)
            : (source as NSString).range(of: "| ID |"))
        let menu = try menu(at: "z")
        let title = descending ? "Seřadit sestupně" : "Seřadit vzestupně"
        let item = try #require(menu.items.first { $0.title == title })
        #expect(item.keyEquivalent.isEmpty)
        #expect(textView.validateMenuItem(item))
        event { menu.performActionForItem(at: menu.index(of: item)) }
        #expect(textView.string == header + (descending ? "| a | z |\n| b | a |" : "| b | a |\n| a | z |") + "\n\nAfter")
        let z = (textView.string as NSString).range(of: "z").location
        #expect((z...z + 1).contains(textView.selectedRange().location))
        #expect(textView.selectedRange().length == 0)
        #expect(undoManager.undoActionName == "Seřadit tabulku")
        undoManager.undo()
        #expect(textView.string == source)
        #expect(!undoManager.canUndo)
    }

    @Test("context-menu sorting uses fixed Czech collation, case-insensitive stable ties and text numbers",
          arguments: [false, true])
    func czechSortFromMenu(descending: Bool) throws {
        let header = "| Key |\n| --- |\n"
        let source = ["2", "10", "á", "A", "a", "Čaj", "caj", "chata", "hrad", "ibis"]
        let expected = descending
            ? ["ibis", "chata", "hrad", "Čaj", "caj", "á", "A", "a", "2", "10"]
            : ["10", "2", "A", "a", "á", "caj", "Čaj", "hrad", "chata", "ibis"]
        textView.string = header + source.map { "| \($0) |" }.joined(separator: "\n")
        let original = textView.string
        let menu = try menu(at: "Key")
        let clicked = try #require(menu.items.first { $0.title == (descending ? "Seřadit sestupně" : "Seřadit vzestupně") })
        event { menu.performActionForItem(at: menu.index(of: clicked)) }
        #expect(textView.string == header + expected.map { "| \($0) |" }.joined(separator: "\n"))
        #expect((2...5).contains(textView.selectedRange().location))
        #expect(textView.selectedRange().length == 0)
        undoManager.undo()
        #expect(textView.string == original)
    }

    @Test("context-menu sort preserves raw CRLF rows, literal Markdown, stable blanks and ragged cells",
          arguments: [false, true])
    func literalSortFromMenu(descending: Bool) throws {
        let header = "Before\r\n\r\n | id | Key |\r\n | :--- | ---: |\r\n"
        let source = [
            " | blank | |",
            "| first | a | ",
            " | missing |",
            "| bold | **Zebra** |",
            "| second | A\t |",
            "| spaces | \t |",
            " | link | [Zebra](z) | extra |",
            "| last | Z |",
        ]
        let expected = descending
            ? [source[7], source[1], source[4], source[3], source[6], source[0], source[2], source[5]]
            : [source[6], source[3], source[1], source[4], source[7], source[0], source[2], source[5]]
        let original = header + source.joined(separator: "\r\n")
        textView.string = original
        let menu = try menu(at: "Key")
        let item = try #require(menu.items.first { $0.title == (descending ? "Seřadit sestupně" : "Seřadit vzestupně") })
        event { menu.performActionForItem(at: menu.index(of: item)) }
        #expect(Array(textView.string.utf8) == Array((header + expected.joined(separator: "\r\n")).utf8))
        undoManager.undo()
        #expect(Array(textView.string.utf8) == Array(original.utf8))
    }

    @Test("sorting is disabled with fewer than two data rows and in read-only text")
    func disabledSorting() throws {
        for body in ["", "\n| a |"] {
            textView.string = "| Key |\n| --- |" + body
            let original = textView.string
            let menu = try menu(at: "Key")
            for title in ["Seřadit vzestupně", "Seřadit sestupně"] {
                let item = try #require(menu.items.first { $0.title == title })
                #expect(!textView.validateMenuItem(item))
                menu.performActionForItem(at: menu.index(of: item))
                #expect(textView.string == original)
                #expect(!undoManager.canUndo)
            }
        }
        textView.string = "| Key |\n| --- |\n| z |\n| a |"
        let original = textView.string
        let menu = try menu(at: "Key")
        textView.isEditable = false
        for title in ["Seřadit vzestupně", "Seřadit sestupně"] {
            let item = try #require(menu.items.first { $0.title == title })
            #expect(!textView.validateMenuItem(item))
            menu.performActionForItem(at: menu.index(of: item))
            #expect(textView.string == original)
            #expect(!undoManager.canUndo)
        }
        #expect(try !self.menu(at: "Key").items.contains { $0.title == "Seřadit vzestupně" })
    }

    @Test("already sorted commands clear selection but do not add an undo step",
          arguments: [false, true])
    func sortNoOp(descending: Bool) throws {
        let source = "| Key |\n| --- |\n" + (descending ? "| z |\n| a |" : "| a |\n| z |") + "\n\nAfter"
        textView.string = source
        textView.setSelectedRange(NSRange(location: (source as NSString).length, length: 0))
        event { textView.insertText("!", replacementRange: textView.selectedRange()) }
        let undoName = undoManager.undoActionName
        textView.setSelectedRange(NSRange(location: 0, length: (source as NSString).length))
        let menu = try menu(at: "Key")
        let item = try #require(menu.items.first { $0.title == (descending ? "Seřadit sestupně" : "Seřadit vzestupně") })
        // An explicit empty undo group would itself add a synthetic undo step.
        menu.performActionForItem(at: menu.index(of: item))
        #expect(textView.string == source + "!")
        #expect(textView.selectedRange().length == 0)
        #expect(undoManager.undoActionName == undoName)
        undoManager.undo()
        #expect(textView.string == source)
        #expect(!undoManager.canUndo)
    }

    private func action(for command: MarkdownTable.Command) -> Selector {
        TableEditCommand.groups.joined().first { $0.command == command }!.action
    }
}
