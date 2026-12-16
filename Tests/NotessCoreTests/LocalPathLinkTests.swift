import Foundation
import Testing
@testable import NotessCore

@Suite("Local Path Link recognition")
struct LocalPathLinkTests {
    private func paths(_ text: String) -> [String] {
        LocalPathLink.links(in: text).map(\.path)
    }

    /// The text each link's range covers, to check ranges against the source.
    private func covered(_ text: String) -> [String] {
        LocalPathLink.links(in: text).map { (text as NSString).substring(with: $0.range) }
    }

    @Test("an unquoted path after a label runs to the end of the logical line")
    func unquotedAfterLabel() {
        let text = "Prezentace: ~/OneDrive - Firma/Plán #Praha/verze 2.html\nDalší řádek"
        #expect(paths(text) == ["~/OneDrive - Firma/Plán #Praha/verze 2.html"])
        #expect(covered(text) == paths(text))
    }

    @Test("an unquoted path keeps spaces, punctuation and a trailing comment, but not trailing blanks")
    func unquotedKeepsEverything() {
        #expect(paths("/Volumes/Data/zpráva_final (2).pdf, viz výše.  ") == ["/Volumes/Data/zpráva_final (2).pdf, viz výše."])
        #expect(paths("- /Users/me/Plán.key") == ["/Users/me/Plán.key"])
        #expect(paths("> ~/Notes/a b.txt") == ["~/Notes/a b.txt"])
    }

    @Test("a path must start at the line start or after a space")
    func startBoundary() {
        #expect(paths("a/b/c") == [])
        #expect(paths("(/tmp/x)") == [])
        #expect(paths("x~/a") == [])
        #expect(paths("Cesta:\t/tmp/x") == ["/tmp/x"])
    }

    @Test("a slash alone, relative paths and file URLs are not Local Path Links")
    func negatives() {
        #expect(paths("/") == [])
        #expect(paths("a / b") == [])
        #expect(paths("~/") == [])
        #expect(paths("~/ x") == [])
        #expect(paths("./docs/a.md ../b.md docs/c.md ~user/x") == [])
        #expect(paths("file:///Users/me/a.html") == [])
        #expect(paths("„file:///Users/me/a.html“") == [])
        #expect(paths("kořen je \"/\" a domov \"~/\"") == [])
        #expect(paths("„/“ a “~/”") == [])
    }

    @Test("all quote pairs delimit a path without the quotes")
    func quotePairs() {
        #expect(paths("Viz „~/Moje práce/plán.pdf“ před schůzkou.") == ["~/Moje práce/plán.pdf"])
        #expect(paths("Viz \"/tmp/a b.txt\" teď.") == ["/tmp/a b.txt"])
        #expect(paths("Viz “/tmp/c d.txt” teď.") == ["/tmp/c d.txt"])
        #expect(covered("Viz „~/Moje práce/plán.pdf“ před schůzkou.") == ["~/Moje práce/plán.pdf"])
    }

    @Test("several quoted paths on one line are separate links")
    func severalQuoted() {
        let text = "Zdroje: \"/tmp/a.txt\", „~/b c.pdf“ a “/Volumes/X/d.html”."
        #expect(paths(text) == ["/tmp/a.txt", "~/b c.pdf", "/Volumes/X/d.html"])
        #expect(covered(text) == paths(text))
    }

    @Test("an unclosed quote does not create a link")
    func unclosedQuote() {
        #expect(paths("Viz „~/Moje práce/plán.pdf před schůzkou.") == [])
        #expect(paths("Viz \"/tmp/a.txt") == [])
    }

    @Test("a path is not recognised in code, front matter, links or images")
    func markdownContext() {
        #expect(paths("`/usr/bin/swift` a `~/x`") == [])
        #expect(paths("```\n/usr/bin/swift\n```") == [])
        #expect(paths("    /usr/bin/indented") == [])
        #expect(paths("---\nzdroj: /tmp/a.txt\n---\nText") == [])
        #expect(paths("[/tmp/label](https://example.com) [x](/tmp/dest)") == [])
        #expect(paths("[[/tmp/wiki]] <https://example.com/a>") == [])
        #expect(paths("![obrázek](/tmp/a.png)") == [])
        #expect(paths("https://example.com/a/b") == [])
    }

    @Test("# and _ inside a path make no Tag or emphasis; outside they still do")
    func literalInsidePath() {
        let text = "#Brno _důležité_ \"~/Plán #Praha/_draft_.md\"\nCesta: ~/a_b_c/#Praha/x"
        #expect(Tag.tags(in: text).map(\.name) == ["Brno"])
        let tokens = MarkdownSyntax.tokens(in: text)
        let emphasis = tokens.filter { $0.kind == .emphasis }.map { (text as NSString).substring(with: $0.range) }
        #expect(emphasis == ["důležité"])
        #expect(paths(text) == ["~/Plán #Praha/_draft_.md", "~/a_b_c/#Praha/x"])
    }

    @Test("a path continues past a visual wrap but stops at the line break")
    func logicalLine() {
        let long = "/Users/me/" + String(repeating: "dlouhá složka ", count: 20) + "konec.txt"
        #expect(paths(long + "\n#tag") == [long])
        #expect(Tag.tags(in: long + "\n#tag").map(\.name) == ["tag"])
    }

    @Test("~/ expands to the given home folder; absolute paths stay as written")
    func fileURL() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        #expect(LocalPathLink.fileURL(forPath: "~/Plán #Praha/a b.html", homeDirectory: home).path
            == "/Users/tester/Plán #Praha/a b.html")
        #expect(LocalPathLink.fileURL(forPath: "/Volumes/X/a.txt", homeDirectory: home).path == "/Volumes/X/a.txt")
    }
}
