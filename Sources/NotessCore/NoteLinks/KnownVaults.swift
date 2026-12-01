import Foundation

/// Where a Vault was last seen on this Mac, with the Vault Identity last read
/// there (ADR 0006). Kept in local preferences, never in a Vault, so the
/// identity stays with the Vault while its folder may move.
public struct KnownVaultLocation: Codable, Equatable, Sendable {
    public let path: String
    /// Nil until a Vault Identity was seen in this folder.
    public var vaultID: UUID?

    public init(path: String, vaultID: UUID?) {
        self.path = path
        self.vaultID = vaultID
    }

    public var vault: Vault {
        Vault(rootURL: URL(filePath: path, directoryHint: .isDirectory))
    }
}

extension VaultLocationStore {
    static let knownLocationsKey = "knownVaultLocations"

    /// Every Vault folder opened or located on this Mac, most recent last.
    public func knownLocations() -> [KnownVaultLocation] {
        guard let data = defaults.data(forKey: Self.knownLocationsKey),
              let locations = try? JSONDecoder().decode([KnownVaultLocation].self, from: data) else { return [] }
        return locations
    }

    /// Records that `vault` was opened or located here. A nil `vaultID` keeps
    /// the identity last seen in that folder, so a later lookup can tell the
    /// user what happened to it.
    public func rememberLocation(of vault: Vault, vaultID: UUID?) {
        var locations = knownLocations()
        let previous = locations.firstIndex { VaultLookup.isSameFolder($0.vault, vault) }.map { locations.remove(at: $0) }
        locations.append(KnownVaultLocation(path: vault.rootURL.path(percentEncoded: false), vaultID: vaultID ?? previous?.vaultID))
        save(locations)
    }

    /// Records a folder whose identity was just verified as `vaultID`, and
    /// forgets earlier locations of that Vault that no longer hold it (the
    /// folder it was moved or renamed from). Folders still claiming the same
    /// identity are kept: they are copies, and links to it stay ambiguous.
    public func rememberVerifiedLocation(of vault: Vault, vaultID: UUID) {
        let locations = knownLocations().filter { location in
            !VaultLookup.isSameFolder(location.vault, vault)
                && (location.vaultID != vaultID || VaultLookup.problem(at: location.vault, claiming: vaultID) == nil)
        }
        save(locations + [KnownVaultLocation(path: vault.rootURL.path(percentEncoded: false), vaultID: vaultID)])
    }

    private func save(_ locations: [KnownVaultLocation]) {
        guard let data = try? JSONEncoder().encode(locations) else { return }
        defaults.set(data, forKey: Self.knownLocationsKey)
    }
}

/// Finds the folder of a Note Link's Vault by its Vault Identity. Only a
/// bounded set of candidates is inspected (the open Vault, every location in
/// `VaultLocationStore.knownLocations()` and a folder the user explicitly
/// locates); the disk is never searched, and no identity is created or
/// rewritten.
public enum VaultLookup {
    public enum Outcome: Equatable, Sendable {
        case found(Vault)
        /// Several accessible folders claim the identity: none is preferred.
        case ambiguous([Vault])
        /// Folders last seen with the identity no longer hold it.
        case unavailable([Problem])
        /// No folder known on this Mac ever held the identity.
        case unknown
    }

    /// Why a folder is not (or no longer) the requested Vault.
    public enum Reason: Equatable, Sendable {
        case folderMissing
        case identityMissing
        case identityMalformed
        case identityUnreadable(String)
        case otherVault
    }

    public struct Problem: Equatable, Sendable {
        public let vault: Vault
        public let reason: Reason
    }

    public static func find(
        _ vaultID: UUID,
        among candidates: [Vault],
        known: [KnownVaultLocation]
    ) -> Outcome {
        var seen = Set<String>()
        var matches: [Vault] = []
        for vault in candidates + known.map(\.vault) {
            guard seen.insert(canonicalPath(of: vault)).inserted else { continue }
            if problem(at: vault, claiming: vaultID) == nil { matches.append(vault) }
        }
        if matches.count == 1 { return .found(matches[0]) }
        if matches.count > 1 { return .ambiguous(matches) }
        var reported = Set<String>()
        let problems = known.filter { $0.vaultID == vaultID }.compactMap { location -> Problem? in
            guard reported.insert(canonicalPath(of: location.vault)).inserted else { return nil }
            return problem(at: location.vault, claiming: vaultID).map { Problem(vault: location.vault, reason: $0) }
        }
        return problems.isEmpty ? .unknown : .unavailable(problems)
    }

    /// Nil when the folder holds the Vault Identity `vaultID`.
    public static func problem(at vault: Vault, claiming vaultID: UUID) -> Reason? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: vault.rootURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return .folderMissing }
        do {
            guard let id = try vault.identity() else { return .identityMissing }
            return id == vaultID ? nil : .otherVault
        } catch {
            switch error {
            case .malformed: return .identityMalformed
            case .unreadable(let reason): return .identityUnreadable(reason)
            }
        }
    }

    /// Whether two Vaults are the same folder, whichever path reaches it.
    public static func isSameFolder(_ first: Vault, _ second: Vault) -> Bool {
        canonicalPath(of: first) == canonicalPath(of: second)
    }

    private static func canonicalPath(of vault: Vault) -> String {
        vault.rootURL.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }
}

extension Vault {
    /// Saved notes whose Note Identity is `noteID`, read from disk only.
    public func savedNotePaths(withIdentity noteID: UUID) -> [String] {
        scanNotePaths().filter { relativePath in
            let url = rootURL.appending(path: relativePath, directoryHint: .notDirectory)
            guard case .content(let text) = NoteDocument.readDiskState(at: url) else { return false }
            return NoteIdentity.lookup(in: text) == .id(noteID)
        }
    }
}
