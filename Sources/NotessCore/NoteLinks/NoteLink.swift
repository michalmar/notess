import Foundation

/// A durable link to a note and optionally a heading in a Vault (ADR 0006).
///
/// The grammar is strict: scheme `notess`, host `open`, no path, user, port or
/// fragment, and each parameter exactly once.
public struct NoteLink: Equatable, Hashable, Sendable {
    public static let scheme = "notess"
    static let host = "open"

    public let vaultID: UUID
    public let noteID: UUID
    public let headingID: UUID?

    public init(vaultID: UUID, noteID: UUID, headingID: UUID? = nil) {
        self.vaultID = vaultID
        self.noteID = noteID
        self.headingID = headingID
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.queryItems = [
            URLQueryItem(name: "vault", value: NoteIdentity.format(vaultID)),
            URLQueryItem(name: "note", value: NoteIdentity.format(noteID)),
        ]
        if let headingID {
            components.queryItems?.append(URLQueryItem(name: "heading", value: NoteIdentity.format(headingID)))
        }
        // Only UUIDs and fixed names: always a valid URL.
        return components.url!
    }

    public enum ParseError: LocalizedError, Equatable {
        case notANoteLink
        case malformed

        public var errorDescription: String? {
            switch self {
            case .notANoteLink:
                "Nejde o odkaz Notess."
            case .malformed:
                "Odkaz Notess je neplatný nebo neúplný."
            }
        }
    }

    public init(url: URL) throws(ParseError) {
        guard url.scheme?.lowercased() == Self.scheme else { throw .notANoteLink }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == Self.host,
              components.path.isEmpty,
              components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let items = components.queryItems else { throw .malformed }
        var values: [String: String] = [:]
        for item in items {
            guard values[item.name] == nil, let value = item.value else { throw .malformed }
            values[item.name] = value
        }
        guard Set(values.keys) == ["vault", "note"] || Set(values.keys) == ["vault", "note", "heading"],
              let vault = values["vault"].flatMap(UUID.init(uuidString:)),
              let note = values["note"].flatMap(UUID.init(uuidString:)) else { throw .malformed }
        let heading = values["heading"].flatMap(UUID.init(uuidString:))
        guard values["heading"] == nil || heading != nil else { throw .malformed }
        self.init(vaultID: vault, noteID: note, headingID: heading)
    }
}
