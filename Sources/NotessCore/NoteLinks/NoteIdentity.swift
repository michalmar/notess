import Foundation

/// A note's durable identity (see `GLOSSARY.md`, ADR 0006): a UUID kept in the
/// note's YAML front matter as `notess-id: <uuid>`, so it travels with the file
/// through renames, moves and outside edits.
public enum NoteIdentity {
    /// The front matter key. Heading identities reuse the same key in a trailing
    /// `<!-- notess-id: <uuid> -->` comment on the heading line (ADR 0006).
    public static let key = "notess-id"

    public enum Lookup: Equatable, Sendable {
        /// The note has no identity yet (no front matter, or no `notess-id` key in it).
        case none
        case id(UUID)
        /// The key is present but its value is not a UUID, or it appears more than once.
        case malformed
    }

    /// Reads the identity from the note's leading front matter. A `notess-id`
    /// anywhere else (body, code, an unclosed front matter) does not count.
    public static func lookup(in text: String) -> Lookup {
        guard let frontMatter = FrontMatter(text) else { return .none }
        let values = frontMatter.lines.compactMap(value(ofKeyIn:))
        guard !values.isEmpty else { return .none }
        guard values.count == 1, let id = UUID(uuidString: unquoted(values[0])) else { return .malformed }
        return .id(id)
    }

    /// `text` with `id` added as the last front matter key, or with a new
    /// front matter holding only the identity when the note has none. The rest
    /// of the text is kept byte for byte. Only call when `lookup(in:)` is `.none`.
    public static func adding(_ id: UUID, to text: String) -> String {
        let entry = "\(key): \(format(id))"
        guard let frontMatter = FrontMatter(text) else {
            let newline = text.contains("\r\n") ? "\r\n" : "\n"
            return "---\(newline)\(entry)\(newline)---\(newline)" + text
        }
        let insertion = frontMatter.closingLineStart
        return String(text[..<insertion]) + entry + frontMatter.newline + String(text[insertion...])
    }

    /// The lowercase canonical form used in front matter and URLs.
    public static func format(_ id: UUID) -> String {
        id.uuidString.lowercased()
    }

    /// The note's front matter lines without its identity, one per line;
    /// empty when the note has no front matter.
    static func frontMatterWithoutIdentity(in text: String) -> String {
        guard let frontMatter = FrontMatter(text) else { return "" }
        return frontMatter.lines.filter { value(ofKeyIn: $0) == nil }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func value(ofKeyIn line: Substring) -> String? {
        // Only top-level keys: nested mappings are indented.
        guard line.hasPrefix(key) else { return nil }
        let rest = line.dropFirst(key.count).drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == ":" else { return nil }
        return rest.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// A closed YAML front matter at the very start of a note, as the editor's
/// lexer sees it: a first line `---`, closed by a later `---` or `...` line.
struct FrontMatter {
    /// The lines between the delimiters, without line breaks.
    let lines: [Substring]
    /// Where the closing delimiter line starts.
    let closingLineStart: String.Index
    /// Where the text after the closing delimiter line starts.
    let end: String.Index
    /// The line break after the opening delimiter.
    let newline: String

    init?(_ text: String) {
        var lineStart = text.startIndex
        var lines: [Substring] = []
        var newline: String?
        while lineStart < text.endIndex {
            // Only LF (CRLF is one Character) breaks lines, as in `MarkdownLexer`.
            let lineEnd = text[lineStart...].firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) ?? text.endIndex
            let line = text[lineStart..<lineEnd]
            let next = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
            let delimiter = String(line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
            if newline == nil {
                guard delimiter == "---", lineEnd < text.endIndex else { return nil }
                newline = String(text[lineEnd])
            } else if delimiter == "---" || delimiter == "..." {
                self.lines = lines
                self.closingLineStart = lineStart
                self.end = next
                self.newline = newline ?? "\n"
                return
            } else {
                lines.append(line)
            }
            lineStart = next
        }
        return nil
    }

    /// The UTF-16 offset where the note's content after the front matter
    /// starts, or 0 when the note has no closed front matter.
    static func contentOffset(in text: String) -> Int {
        guard let frontMatter = FrontMatter(text) else { return 0 }
        return text.utf16.distance(from: text.startIndex, to: frontMatter.end)
    }
}
