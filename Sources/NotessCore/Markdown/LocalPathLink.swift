import Foundation

/// A Local Path Link written in a note; see `GLOSSARY.md`.
///
/// Recognised by the Markdown lexer from the text alone, never from the disk:
/// a path starting with `/` or `~/` at the line start or after a blank runs
/// to the end of the logical line, or a path between `"…"`, `„…“` or `“…”`
/// stops at the closing quote. Paths in code, front matter, links, wiki-links
/// and images are not recognised, and the path's `#` and `_` are literal.
public struct LocalPathLink: Hashable, Sendable {
    /// The path exactly as written, without quotes.
    public let path: String
    /// UTF-16 range of `path` in the note's text.
    public let range: NSRange

    public init(path: String, range: NSRange) {
        self.path = path
        self.range = range
    }

    public static func links(in text: String) -> [LocalPathLink] {
        links(in: text, tokens: MarkdownSyntax.tokens(in: text))
    }

    /// `links(in:)` from tokens already produced for `text`.
    public static func links(in text: String, tokens: [MarkdownToken]) -> [LocalPathLink] {
        let string = text as NSString
        return tokens.compactMap { token in
            guard token.kind == .localPathLink else { return nil }
            return LocalPathLink(path: string.substring(with: token.range), range: token.range)
        }
    }

    /// The file URL `path` names now: `~/` is the given home folder.
    public static func fileURL(
        forPath path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        guard path.hasPrefix("~/") else { return URL(fileURLWithPath: path) }
        return homeDirectory.appendingPathComponent(String(path.dropFirst(2)))
    }
}
