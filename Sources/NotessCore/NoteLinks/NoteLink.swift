import Foundation

/// A durable link to a whole note in a Vault (see `GLOSSARY.md`, ADR 0006):
/// `notess://open?vault=<vault-uuid>&note=<note-uuid>`.
///
/// The grammar is strict: scheme `notess`, host `open`, no path, user, port or
/// fragment, and each parameter exactly once. Heading links will add a
/// `heading=<heading-uuid>` parameter; until then it is rejected explicitly.
public struct NoteLink: Equatable, Hashable, Sendable {
    public static let scheme = "notess"
    static let host = "open"

    public let vaultID: UUID
    public let noteID: UUID

    public init(vaultID: UUID, noteID: UUID) {
        self.vaultID = vaultID
        self.noteID = noteID
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.queryItems = [
            URLQueryItem(name: "vault", value: NoteIdentity.format(vaultID)),
            URLQueryItem(name: "note", value: NoteIdentity.format(noteID)),
        ]
        // Only UUIDs and fixed names: always a valid URL.
        return components.url!
    }

    public enum ParseError: LocalizedError, Equatable {
        case notANoteLink
        case malformed
        case headingNotSupported

        public var errorDescription: String? {
            switch self {
            case .notANoteLink:
                "Nejde o odkaz Notess."
            case .malformed:
                "Odkaz Notess je neplatný nebo neúplný."
            case .headingNotSupported:
                "Odkazy na nadpisy tato verze Notess zatím neumí otevřít."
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
        if values["heading"] != nil { throw .headingNotSupported }
        guard Set(values.keys) == ["vault", "note"],
              let vault = values["vault"].flatMap(UUID.init(uuidString:)),
              let note = values["note"].flatMap(UUID.init(uuidString:)) else { throw .malformed }
        self.init(vaultID: vault, noteID: note)
    }
}
