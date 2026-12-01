import Foundation

/// Durable destinations on parser-recognised headings, never on text in code.
public enum HeadingIdentity {
    public struct Destination: Equatable, Sendable {
        public let range: NSRange
        public let level: Int
        public let identity: NoteIdentity.Lookup
    }

    public static func destinations(in text: String) -> [Destination] {
        MarkdownSyntax.tokens(in: text).compactMap { token in
            guard case .heading(let level) = token.kind else { return nil }
            let line = (text as NSString).substring(with: token.range)
            return Destination(range: token.range, level: level, identity: metadata(in: line).identity)
        }
    }

    /// Valid trailing identity comments are presentation metadata, not heading titles.
    public static func metadataRange(in line: String) -> NSRange? {
        let value = metadata(in: line)
        guard case .id = value.identity else { return nil }
        return value.range
    }

    static func removingMetadata(from line: String) -> String {
        guard let range = metadataRange(in: line) else { return line }
        return (line as NSString).substring(to: range.location).trimmingCharacters(in: .whitespaces)
    }

    public enum Failure: LocalizedError {
        case missing, malformed, duplicate

        public var errorDescription: String? {
            switch self {
            case .missing: "Nadpis, na který odkaz vede, chybí nebo nemá metadata notess-id."
            case .malformed: "Metadata notess-id u nadpisu jsou poškozená. Oprav je nebo je odstraň."
            case .duplicate: "Stejnou identitu notess-id má více nadpisů. Ponech ji jen u jednoho z nich."
            }
        }
    }

    public static func resolve(_ id: UUID, in text: String) throws -> NSRange {
        let headings = destinations(in: text)
        guard !headings.contains(where: { $0.identity == .malformed }) else { throw Failure.malformed }
        let matches = headings.filter { $0.identity == .id(id) }
        guard let match = matches.first else { throw Failure.missing }
        guard matches.count == 1 else { throw Failure.duplicate }
        return match.range
    }

    /// Adds identity to one exact heading. Setext headings become equivalent ATX
    /// headings so all destinations share the same trailing-comment encoding.
    public static func adding(_ id: UUID, at range: NSRange, to text: String) throws -> String {
        guard let heading = destinations(in: text).first(where: { $0.range == range }) else { throw Failure.missing }
        guard heading.identity == .none else { throw Failure.malformed }
        let string = text as NSString
        let line = string.substring(with: range)
        let comment = " <!-- notess-id: \(NoteIdentity.format(id)) -->"
        if NoteSection.isATXHeading(line) {
            let replacement = String(repeating: "#", count: heading.level) + " " + NoteSection.title(of: line) + comment
            return string.replacingCharacters(in: range, with: replacement)
        }
        let titleLine = string.lineRange(for: range)
        let underline = string.lineRange(for: NSRange(location: titleLine.upperBound, length: 0))
        let newline = string.substring(with: NSRange(location: range.upperBound, length: titleLine.upperBound - range.upperBound))
        let ending = string.substring(with: underline).hasSuffix("\n") ? newline : ""
        let replacement = String(repeating: "#", count: heading.level) + " " + line + comment + ending
        return string.replacingCharacters(
            in: NSRange(location: titleLine.location, length: underline.upperBound - titleLine.location),
            with: replacement
        )
    }

    private static func metadata(in line: String) -> (identity: NoteIdentity.Lookup, range: NSRange?) {
        guard line.contains("notess-id") else { return (.none, nil) }
        let string = line as NSString
        // Inline code is literal text, even when it resembles an identity comment.
        let code = MarkdownSyntax.tokens(in: line).filter { $0.kind == .inlineCode }.map(\.range)
        let marker = try! NSRegularExpression(pattern: #"<!--\s*notess-id\b"#)
        let starts = marker.matches(in: line, range: NSRange(location: 0, length: string.length))
            .filter { match in !code.contains { NSLocationInRange(match.range.location, $0) } }
        guard !starts.isEmpty else { return (.none, nil) }
        guard starts.count == 1, let start = starts.first?.range.location else { return (.malformed, nil) }
        let range = NSRange(location: start, length: string.length - start)
        let suffix = string.substring(with: range)
        let pattern = #"^<!--\s*notess-id:\s*([0-9a-fA-F-]{36})\s*-->\s*$"#
        let expression = try! NSRegularExpression(pattern: pattern)
        guard let match = expression.firstMatch(in: suffix, range: NSRange(location: 0, length: (suffix as NSString).length)),
              let id = UUID(uuidString: (suffix as NSString).substring(with: match.range(at: 1))) else {
            return (.malformed, nil)
        }
        return (.id(id), range)
    }
}
