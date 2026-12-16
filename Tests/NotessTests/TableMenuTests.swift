import AppKit
import NotessEditor
import Testing
@testable import Notess

@MainActor
@Suite("Tabulka menu")
struct TableMenuTests {
    private func mainMenu() -> (main: NSMenu, window: NSMenu) {
        let main = NSMenu()
        let window = NSMenu(title: "Window")
        for (title, submenu) in [("Edit", NSMenu(title: "Edit")), ("View", NSMenu(title: "View")), ("Window", window), ("Help", NSMenu(title: "Help"))] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        return (main, window)
    }

    @Test("Tabulka moves before Window once it exists, with responder items and the existing shortcuts, installed once")
    func install() throws {
        let (main, window) = mainMenu()
        TableMenu.install(in: main, before: nil)
        #expect(main.items.map(\.title) == ["Edit", "View", "Window", "Help", "Tabulka"])
        TableMenu.install(in: main, before: window)
        TableMenu.install(in: main, before: window)
        #expect(main.items.map(\.title) == ["Edit", "View", "Tabulka", "Window", "Help"])
        let menu = try #require(main.items[2].submenu)
        #expect(menu.items.map(\.title) == [
            "Přidat řádek pod", "Přidat řádek nad", "",
            "Přidat sloupec vlevo", "Přidat sloupec vpravo", "",
            "Smazat řádek", "Smazat sloupec", "",
            "Seřadit vzestupně", "Seřadit sestupně",
        ])
        let commands = menu.items.filter { !$0.isSeparatorItem }
        #expect(commands.allSatisfy { $0.target == nil })
        #expect(commands.map(\.action) == TableEditCommand.groups.joined().map { Optional($0.action) })
        #expect(commands.map(\.keyEquivalent) == ["\r", "\r", "\u{F702}", "\u{F703}", "\u{8}", "\u{8}", "", ""])
        #expect(commands.map(\.keyEquivalentModifierMask) == [
            .command, [.command, .shift], [.command, .option], [.command, .option],
            [.command, .shift], [.command, .option, .shift], [], [],
        ])
    }

    @Test("the focused editor enables each Tabulka item only where its command can run at the caret")
    func availabilityFollowsCaret() throws {
        let (main, window) = mainMenu()
        TableMenu.install(in: main, before: window)
        let items = try #require(main.items.first { $0.title == "Tabulka" }?.submenu).items.filter { !$0.isSeparatorItem }
        let editor = try #require(MarkdownTextViewFactory.makeScrollView().documentView as? MarkdownTextView)
        func enabled(_ text: String) -> [String] {
            editor.string = text.replacingOccurrences(of: "‸", with: "")
            editor.setSelectedRange(NSRange(location: (text as NSString).range(of: "‸").location, length: 0))
            return items.filter { editor.validateMenuItem($0) }.map(\.title)
        }

        #expect(enabled("| a‸ |\n| - |\n| b |") == ["Přidat řádek pod", "Přidat sloupec vlevo", "Přidat sloupec vpravo"])
        #expect(enabled("| a | b |\n| - | - |\n| c‸ | d |\n| e | f |") == [
            "Přidat řádek pod", "Přidat řádek nad", "Přidat sloupec vlevo", "Přidat sloupec vpravo",
            "Smazat řádek", "Smazat sloupec", "Seřadit vzestupně", "Seřadit sestupně",
        ])
        #expect(enabled("text‸\n\n| a |\n| - |\n| b |\n| c |") == [])
        editor.isEditable = false
        #expect(enabled("| a | b |\n| - | - |\n| c‸ | d |\n| e | f |") == [])
    }
}
