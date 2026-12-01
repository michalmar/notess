import AppKit
import NotessCore
import Testing
@testable import NotessEditor

@MainActor
@Suite("Heading Link presentation", .serialized)
struct HeadingLinkPresentationTests {
    @Test("identity comments occupy no readable heading width but remain literal in code")
    func metadataPresentation() throws {
        let view = MarkdownTextViewFactory.makeReadOnlyTextView()
        let comment = "<!-- notess-id: d270c46d-0067-47a2-8b10-a87ed76b03ad -->"
        let text = "## Target \(comment)\nbody\n\n```\n## Example \(comment)\n```\n"
        view.string = text
        let storage = try #require(view.textStorage)
        let first = (text as NSString).range(of: comment)
        let second = (text as NSString).range(of: comment, options: .backwards)
        let hidden = try #require(storage.attribute(.font, at: first.location, effectiveRange: nil) as? NSFont)
        let code = try #require(storage.attribute(.font, at: second.location, effectiveRange: nil) as? NSFont)
        #expect(hidden.pointSize < 1)
        #expect(code.pointSize > 5)
        #expect(view.string == text)
        #expect(HeadingSection.split(text).last?.title == "Target")
    }

    @Test("metadata is readable while editing its heading and hidden again after leaving")
    func editHeadingMetadata() throws {
        let scroll = MarkdownTextViewFactory.makeScrollView()
        let view = try #require(scroll.documentView as? MarkdownTextView)
        let comment = "<!-- notess-id: d270c46d-0067-47a2-8b10-a87ed76b03ad -->"
        view.string = "## Target \(comment)\nbody"
        let metadata = (view.string as NSString).range(of: comment)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let storage = try #require(view.textStorage)
        let shown = try #require(storage.attribute(.font, at: metadata.location, effectiveRange: nil) as? NSFont)
        #expect(shown.pointSize > 5)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        let hidden = try #require(storage.attribute(.font, at: metadata.location, effectiveRange: nil) as? NSFont)
        #expect(hidden.pointSize < 1)
        #expect(view.string == "## Target \(comment)\nbody")
    }

    @Test("revealing a heading unfolds all enclosing headings without editing Markdown")
    func revealBeneathFolds() throws {
        let view = MarkdownTextViewFactory.makeReadOnlyTextView()
        let text = "# Parent\nintro\n## Child\nbody\n###### Target\nend\n# Next\nvisible"
        view.string = text
        let expanded = view.fittingHeight(forWidth: 600)
        for title in ["## Child", "# Parent"] {
            let item = NSMenuItem()
            item.representedObject = (text as NSString).range(of: title).location
            view.toggleHeadingFold(item)
        }
        #expect(view.fittingHeight(forWidth: 600) < expanded)
        let target = (text as NSString).range(of: "###### Target")

        view.scrollRangeToVisible(target)

        #expect(abs(view.fittingHeight(forWidth: 600) - expanded) < 1)
        #expect(!view.headingFolding.hides(target.location))
        #expect(view.string == text)
    }

    @Test("editable and read-only context menus copy the clicked heading, not the caret's heading", arguments: [
        "# Target", "## Target", "### Target", "#### Target", "##### Target", "###### Target",
        "Target\n====", "Target\n----",
    ], [false, true])
    func contextMenuTarget(_ heading: String, _ readOnly: Bool) throws {
        let scroll = MarkdownTextViewFactory.makeScrollView()
        let view = try #require(scroll.documentView as? MarkdownTextView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 450),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }
        view.isEditable = !readOnly
        view.string = "# Caret\nbody\n\n\(heading)\nbody\n"
        var copied: NSRange?
        view.onCopyHeadingLink = { copied = $0 }
        view.setSelectedRange(NSRange(location: 2, length: 0))
        window.contentView?.layoutSubtreeIfNeeded()
        let target = try #require(HeadingSection.split(view.string).last?.headingRange)
        let screen = view.firstRect(forCharacterRange: NSRange(location: target.location + 2, length: 1), actualRange: nil)
        let rect = window.convertFromScreen(screen)
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let menu = try #require(view.menu(for: event))
        let item = try #require(menu.items.first { $0.title == "Kopírovat odkaz na nadpis" })
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(copied == target)
        #expect(view.isEditable == !readOnly)
        #expect(view.string == "# Caret\nbody\n\n\(heading)\nbody\n")
    }
}
