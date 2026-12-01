import Foundation

/// A Vault's durable identity (ADR 0006): a UUID in the hidden
/// `.notess-vault.json` at the Vault root, so a Note Link can tell which Vault
/// it belongs to wherever that Vault lives. Hidden items are not notes, are not
/// indexed and are not part of a Brain Run's change boundary.
extension Vault {
    public static let identityFileName = ".notess-vault.json"
    static let identityFileVersion = 1

    public var identityFileURL: URL {
        rootURL.appending(path: Self.identityFileName, directoryHint: .notDirectory)
    }

    public enum IdentityError: LocalizedError, Equatable {
        /// The file exists but is not a Vault identity Notess can read; it is never overwritten.
        case malformed
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .malformed:
                "Soubor \(Vault.identityFileName) ve Vaultu je poškozený nebo pochází z novější verze Notess."
            case .unreadable(let reason):
                "Soubor \(Vault.identityFileName) se nepodařilo přečíst: \(reason)"
            }
        }
    }

    /// The Vault's identity, or nil when it has none yet.
    public func identity() throws(IdentityError) -> UUID? {
        let data: Data
        do {
            data = try Data(contentsOf: identityFileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw .unreadable(error.localizedDescription)
        }
        guard let file = try? JSONDecoder().decode(IdentityFile.self, from: data),
              file.version == Self.identityFileVersion,
              let id = UUID(uuidString: file.id) else { throw .malformed }
        return id
    }

    /// The Vault's identity, creating the file first when it is missing. An
    /// existing file is never replaced.
    public func ensureIdentity() throws -> UUID {
        if let id = try identity() { return id }
        let file = IdentityFile(id: NoteIdentity.format(UUID()), version: Self.identityFileVersion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(file)
        data.append(contentsOf: Array("\n".utf8))
        do {
            try data.write(to: identityFileURL, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            // Created meanwhile (another Notess window or a sync): use that one.
        }
        guard let id = try identity() else { throw IdentityError.malformed }
        return id
    }

    private struct IdentityFile: Codable {
        let id: String
        let version: Int
    }
}
