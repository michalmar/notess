import AppKit
import NotessCore

/// A table command as the app menu and the editor's context menu show it.
/// The action goes to the first responder, the editor's `MarkdownTextView`.
public struct TableEditCommand: Identifiable, Sendable {
    public let command: MarkdownTable.Command
    public let title: String
    public let action: Selector
    public let keyEquivalent: String
    public let modifiers: NSEvent.ModifierFlags

    public var id: Selector { action }

    /// The commands in menu order, in groups separated by a divider.
    @MainActor public static let groups: [[TableEditCommand]] = [
        [
            TableEditCommand(command: .insertRowBelow, title: "Přidat řádek pod", action: #selector(MarkdownTextView.insertTableRowBelow(_:)), keyEquivalent: "\r", modifiers: .command),
            TableEditCommand(command: .insertRowAbove, title: "Přidat řádek nad", action: #selector(MarkdownTextView.insertTableRowAbove(_:)), keyEquivalent: "\r", modifiers: [.command, .shift]),
        ],
        [
            TableEditCommand(command: .insertColumnLeft, title: "Přidat sloupec vlevo", action: #selector(MarkdownTextView.insertTableColumnLeft(_:)), keyEquivalent: "\u{F702}", modifiers: [.command, .option]),
            TableEditCommand(command: .insertColumnRight, title: "Přidat sloupec vpravo", action: #selector(MarkdownTextView.insertTableColumnRight(_:)), keyEquivalent: "\u{F703}", modifiers: [.command, .option]),
        ],
        [
            TableEditCommand(command: .deleteRow, title: "Smazat řádek", action: #selector(MarkdownTextView.deleteTableRow(_:)), keyEquivalent: "\u{8}", modifiers: [.command, .shift]),
            TableEditCommand(command: .deleteColumn, title: "Smazat sloupec", action: #selector(MarkdownTextView.deleteTableColumn(_:)), keyEquivalent: "\u{8}", modifiers: [.command, .option, .shift]),
        ],
        [
            TableEditCommand(command: .sortAscending, title: "Seřadit vzestupně", action: #selector(MarkdownTextView.sortTableAscending(_:)), keyEquivalent: "", modifiers: []),
            TableEditCommand(command: .sortDescending, title: "Seřadit sestupně", action: #selector(MarkdownTextView.sortTableDescending(_:)), keyEquivalent: "", modifiers: []),
        ],
    ]

    /// The undo menu's name for the change `command` makes.
    static func actionName(for command: MarkdownTable.Command) -> String {
        switch command {
        case .insertRowAbove, .insertRowBelow: "Přidat řádek"
        case .insertColumnLeft, .insertColumnRight: "Přidat sloupec"
        case .deleteRow: "Smazat řádek"
        case .deleteColumn: "Smazat sloupec"
        case .sortAscending, .sortDescending: "Seřadit tabulku"
        }
    }

    /// An app menu item sent to the first responder, showing the shortcut.
    @MainActor public func makeMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

// MARK: Editing tables

extension MarkdownTextView {
    @objc public func insertTableRowBelow(_ sender: Any?) { perform(.insertRowBelow, sender: sender) }
    @objc public func insertTableRowAbove(_ sender: Any?) { perform(.insertRowAbove, sender: sender) }
    @objc public func insertTableColumnLeft(_ sender: Any?) { perform(.insertColumnLeft, sender: sender) }
    @objc public func insertTableColumnRight(_ sender: Any?) { perform(.insertColumnRight, sender: sender) }
    @objc public func deleteTableRow(_ sender: Any?) { perform(.deleteRow, sender: sender) }
    @objc public func deleteTableColumn(_ sender: Any?) { perform(.deleteColumn, sender: sender) }
    @objc public func sortTableAscending(_ sender: Any?) { perform(.sortAscending, sender: sender) }
    @objc public func sortTableDescending(_ sender: Any?) { perform(.sortDescending, sender: sender) }

    /// Enter in a table adds a row below, keeping any selected text such as a
    /// cell selected by Tab; at the end of a list item it continues or ends
    /// the list (Option+Enter is a plain line break).
    public override func insertNewline(_ sender: Any?) {
        tagCompleter.dismiss()
        if let (table, index, text) = tableAtSelection(), let edit = table.newline(at: index, in: text) {
            applyTableEdit(edit, actionName: edit.replacement.isEmpty ? "Opustit tabulku" : "Přidat řádek")
            return
        }
        if continueList() { return }
        super.insertNewline(sender)
    }

    /// Tab accepts a shown Tag suggestion, selects the next table cell, or
    /// nests a list item (Option+Tab is a tab character).
    public override func insertTab(_ sender: Any?) {
        if tagCompleter.acceptSelected() { return }
        guard let (table, index, text) = tableAtSelection() else {
            if !changeListIndent(increase: true) { super.insertTab(sender) }
            return
        }
        if let edit = table.moveToCell(from: index, forward: true, in: text) {
            applyTableEdit(edit, actionName: "Přidat řádek")
        }
    }

    /// Shift+Tab selects the previous table cell or outdents a list item.
    public override func insertBacktab(_ sender: Any?) {
        tagCompleter.dismiss()
        guard let (table, index, text) = tableAtSelection() else {
            if !changeListIndent(increase: false) { super.insertBacktab(sender) }
            return
        }
        if let edit = table.moveToCell(from: index, forward: false, in: text) {
            applyTableEdit(edit, actionName: "")
        }
    }

    /// The context menu starts with the table commands when clicked in a table.
    /// They act at the clicked cell, also when it lies in a selection kept for
    /// Copy: each item carries the clicked index (see `tableCommandLocation`).
    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        addCopyAsHTMLItem(to: menu)
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        addHeadingFoldItem(to: menu, at: index)
        addHeadingLinkItem(to: menu, at: index)
        guard isEditable, !hasMarkedText() else { return menu }
        let selection = selectedRange()
        if index < selection.location || index > selection.upperBound {
            setSelectedRange(NSRange(location: index, length: 0))
        }
        guard table(at: index) != nil else { return menu }
        var items: [NSMenuItem] = []
        for group in TableEditCommand.groups {
            if !items.isEmpty { items.append(.separator()) }
            for command in group {
                let item = NSMenuItem(title: command.title, action: command.action, keyEquivalent: "")
                item.target = self
                item.representedObject = index
                items.append(item)
            }
        }
        items.append(.separator())
        for item in items.reversed() { menu.insertItem(item, at: 0) }
        return menu
    }

    /// Whether a table command sent by `sender` can run, or `nil` for any other action.
    func validateTableCommand(_ action: Selector?, sender: Any?) -> Bool? {
        guard let command = TableEditCommand.groups.joined().first(where: { $0.action == action })?.command else { return nil }
        guard let (table, index, text) = table(at: tableCommandLocation(for: sender)) else { return false }
        return table.applies(command, at: index, in: text)
    }

    /// Where a table command sent by `sender` acts: the clicked cell for a
    /// context menu item, else the start of the selection (app menu, shortcuts).
    func tableCommandLocation(for sender: Any?) -> Int {
        (sender as? NSMenuItem)?.representedObject as? Int ?? selectedRange().location
    }

    private func perform(_ command: MarkdownTable.Command, sender: Any?) {
        guard let (table, index, text) = table(at: tableCommandLocation(for: sender)),
              let edit = table.edit(command, at: index, in: text) else {
            NSSound.beep()
            return
        }
        applyTableEdit(edit, actionName: TableEditCommand.actionName(for: command))
    }

    /// A table shortcut reaches the editor when its menu item is disabled:
    /// it runs the command or beeps, never falling back to a text edit.
    func performTableShortcut(_ event: NSEvent) -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers == "\u{7F}" ? "\u{8}" : event.charactersIgnoringModifiers
        guard let command = TableEditCommand.groups.joined().first(where: {
            !$0.keyEquivalent.isEmpty && $0.keyEquivalent == key && $0.modifiers == modifiers
        }) else { return false }
        perform(command.command, sender: nil)
        return true
    }

    /// The table the selection starts in, when the text can be edited.
    private func tableAtSelection() -> (MarkdownTable, Int, NSString)? {
        table(at: selectedRange().location)
    }

    /// The table containing `index`, when the text can be edited.
    func table(at index: Int) -> (MarkdownTable, Int, NSString)? {
        guard isEditable, !hasMarkedText(), let textStorage else { return nil }
        let text = textStorage.mutableString
        guard let table = highlighter.lexer.table(containing: index, in: text) else { return nil }
        return (table, index, text)
    }

    private func applyTableEdit(_ edit: MarkdownTable.Edit, actionName: String) {
        if edit.changesText {
            replace(edit.range, with: edit.replacement, selection: edit.selection, actionName: actionName)
        } else {
            setSelectedRange(edit.selection)
            scrollRangeToVisible(edit.selection)
        }
    }
}
