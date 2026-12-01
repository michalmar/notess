import Foundation
import Testing
@testable import NotessCore

@Suite("Durable heading destinations")
struct HeadingIdentityTests {
    @Test("a hash-prefixed setext title remains literal and retains its Tag after linking",
          arguments: ["#topic\n====\n", "#######\n----\n"])
    func hashPrefixedSetext(_ text: String) throws {
        let range = try #require(HeadingIdentity.destinations(in: text).first?.range)
        let id = UUID(uuidString: "d270c46d-0067-47a2-8b10-a87ed76b03ad")!
        let updated = try HeadingIdentity.adding(id, at: range, to: text)
        let title = String(text.prefix(while: { $0 != "\n" }))
        let level = text.contains("====") ? "#" : "##"
        #expect(updated == "\(level) \(title) <!-- notess-id: d270c46d-0067-47a2-8b10-a87ed76b03ad -->\n")
        #expect(HeadingSection.split(updated).first?.title == title)
        #expect(Tag.tags(in: updated).map(\.name) == Tag.tags(in: text).map(\.name))
    }

    @Test("code examples do not become identity destinations or lose their literal title")
    func literalCodeMarkers() throws {
        let id = UUID(uuidString: "d270c46d-0067-47a2-8b10-a87ed76b03ad")!
        let comment = "<!-- notess-id: d270c46d-0067-47a2-8b10-a87ed76b03ad -->"
        let text = "```\n# Fenced \(comment)\n```\n\n    ## Indented \(comment)\n\n## `\(comment)`\n"
        let headings = HeadingIdentity.destinations(in: text)
        #expect(headings.count == 1)
        #expect(headings.first?.identity == NoteIdentity.Lookup.none)
        #expect(HeadingSection.split(text).last?.title == "`\(comment)`")
        #expect(throws: HeadingIdentity.Failure.self) { try HeadingIdentity.resolve(id, in: text) }
    }

    @Test("adding identity keeps closing ATX markers out of the heading's Markdown content")
    func closingMarkers() throws {
        let text = "  ## **Topic** ###  \r\nbody\r\n"
        let range = try #require(HeadingIdentity.destinations(in: text).first?.range)
        let id = UUID(uuidString: "d270c46d-0067-47a2-8b10-a87ed76b03ad")!
        let updated = try HeadingIdentity.adding(id, at: range, to: text)
        #expect(updated == "  ## **Topic** <!-- notess-id: d270c46d-0067-47a2-8b10-a87ed76b03ad -->\r\nbody\r\n")
        #expect(try HeadingIdentity.resolve(id, in: updated).location == 2)
        #expect(HeadingSection.split(updated).first?.title == "**Topic**")
    }
}
