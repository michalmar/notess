import AppKit
import NotessCore
import Testing
@testable import NotessEditor

@MainActor
@Suite("Local Path Links in the Markdown editor")
struct MarkdownTextViewLocalPathTests {
    @MainActor
    private final class Harness {
        let window: NSWindow
        let textView: MarkdownTextView
        var opened: [LocalPathLink] = []

        init(_ text: String) {
            let scrollView = MarkdownTextViewFactory.makeScrollView()
            textView = scrollView.documentView as! MarkdownTextView
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 400),
                styleMask: [.titled],
                backing: .buffered,
                defer: true
            )
            window.isReleasedWhenClosed = false
            window.contentView = scrollView
            scrollView.frame = window.contentLayoutRect
            textView.string = text
            textView.onOpenLocalPath = { [unowned self] in opened.append($0) }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(textView)
            window.contentView?.layoutSubtreeIfNeeded()
        }

        deinit {
            MainActor.assumeIsolated { window.close() }
        }

        func point(for substring: String) -> NSPoint {
            let range = (textView.string as NSString).range(of: substring)
            let screenRect = textView.firstRect(forCharacterRange: range, actualRange: nil)
            let center = window.convertFromScreen(screenRect).center
            return textView.convert(center, from: nil)
        }

        func event(at point: NSPoint, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: textView.convert(point, to: nil),
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            ))
        }

        /// Runs the full `mouseDown`; only for clicks the editor consumes.
        func click(_ substring: String, modifiers: NSEvent.ModifierFlags) throws {
            textView.mouseDown(with: try event(at: point(for: substring), modifiers: modifiers))
        }

        /// Whether the click would be taken as a Local Path Link activation.
        func activates(_ substring: String, modifiers: NSEvent.ModifierFlags) throws -> Bool {
            let point = point(for: substring)
            return textView.openLocalPath(with: try event(at: point, modifiers: modifiers), at: point)
        }
    }

    @Test("Command-clicking a path asks to open it once and leaves the text and selection unchanged")
    func commandClickOpens() throws {
        let text = "Soubor: ~/Documents/Zpráva 2026.pdf\n"
        let harness = Harness(text)
        let selection = NSRange(location: 0, length: 6)
        harness.textView.setSelectedRange(selection)

        try harness.click("Zpráva", modifiers: .command)

        #expect(harness.opened.map(\.path) == ["~/Documents/Zpráva 2026.pdf"])
        #expect(harness.textView.string == text)
        #expect(harness.textView.selectedRange() == selection)
    }

    @Test("a quoted path opens without its quotation marks")
    func quotedPath() throws {
        let harness = Harness("Viz „/tmp/a b/report.html“ a pak dál.")

        try harness.click("report", modifiers: .command)

        #expect(harness.opened.map(\.path) == ["/tmp/a b/report.html"])
    }

    @Test("an ordinary or other modified click edits instead of opening")
    func plainClickEdits() throws {
        let harness = Harness("Cesta: /tmp/notes/plan.md")

        #expect(try harness.activates("plan", modifiers: []) == false)
        #expect(try harness.activates("plan", modifiers: [.command, .shift]) == false)
        #expect(try harness.activates("plan", modifiers: .option) == false)
        #expect(try harness.activates("Cesta", modifiers: .command) == false)
        #expect(harness.opened.isEmpty)
    }

    @Test("read-only views open a path on an ordinary click")
    func readOnlyPlainClick() throws {
        let harness = Harness("Cesta: /tmp/notes/plan.md")
        harness.textView.opensLinksOnPlainClick = true

        #expect(try harness.activates("plan", modifiers: []))
        #expect(harness.opened.map(\.path) == ["/tmp/notes/plan.md"])
    }

    @Test("without a callback a path is plain text")
    func noCallback() throws {
        let harness = Harness("Cesta: /tmp/notes/plan.md")
        harness.textView.onOpenLocalPath = nil

        #expect(try harness.activates("plan", modifiers: .command) == false)
        #expect(!harness.textView.pointingHandTarget(containing: harness.point(for: "plan")))
    }

    @Test("a path shows the pointing hand; the label before it does not")
    func pointingHand() {
        let harness = Harness("Cesta: /tmp/notes/plan.md")

        #expect(harness.textView.pointingHandTarget(containing: harness.point(for: "plan")))
        #expect(!harness.textView.pointingHandTarget(containing: harness.point(for: "Cesta")))
    }

    @Test("web links and Wiki-links keep their own activation")
    func otherLinksUnchanged() throws {
        let harness = Harness("[[Plan]] a https://example.com\nCesta: /tmp/x.html")
        var wiki: [String] = []
        var web: [URL] = []
        harness.textView.onWikiLinkClick = { wiki.append($0.target) }
        harness.textView.onOpenWebLink = { web.append($0) }

        try harness.click("Plan", modifiers: .command)
        try harness.click("example", modifiers: .command)
        try harness.click("x.html", modifiers: .command)

        #expect(wiki == ["Plan"])
        #expect(web == [URL(string: "https://example.com")!])
        #expect(harness.opened.map(\.path) == ["/tmp/x.html"])
    }
}

private extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}
