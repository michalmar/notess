import AppKit
import NotessEditor

/// The Tabulka menu, before Window.
///
/// AppKit items sent through the responder chain, so the focused Markdown view
/// enables each one only where its command can run at the caret (e.g. sorting
/// needs two data rows), which a SwiftUI command cannot do. SwiftUI may rebuild
/// the menu bar, so installing is idempotent; `SourceLineMenuController`
/// repeats it whenever menu items change.
@MainActor
enum TableMenu {
    static let title = "Tabulka"

    static func install(in mainMenu: NSMenu?, before windowsMenu: NSMenu? = NSApp?.windowsMenu) {
        guard let mainMenu else { return }
        let anchor = mainMenu.items.firstIndex { $0.submenu != nil && $0.submenu === windowsMenu }
        if let existing = mainMenu.items.firstIndex(where: { $0.submenu?.title == title }) {
            // The Window menu may appear after the first installation.
            guard let anchor, existing != anchor - 1 else { return }
            let item = mainMenu.items[existing]
            mainMenu.removeItem(at: existing)
            mainMenu.insertItem(item, at: existing < anchor ? anchor - 1 : anchor)
            return
        }
        let menu = NSMenu(title: title)
        for group in TableEditCommand.groups {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for command in group { menu.addItem(command.makeMenuItem()) }
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        mainMenu.insertItem(item, at: anchor ?? mainMenu.numberOfItems)
    }
}
