import Foundation
import Testing
@testable import NotessCore

@Suite("Finding a Vault by its identity")
struct KnownVaultsTests {
    private func isolatedStore() throws -> VaultLocationStore {
        let suite = "NotessTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return VaultLocationStore(defaults: defaults)
    }

    /// The same folder reached through a trailing slash or a symlink.
    private func otherSpelling(of temp: TemporaryVault) throws -> Vault {
        let link = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotessTests-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temp.vault.rootURL)
        return Vault(rootURL: link)
    }

    @Test("a known folder is found by the identity it holds")
    func foundByIdentity() throws {
        let store = try isolatedStore()
        let home = try TemporaryVault()
        let id = try home.vault.ensureIdentity()
        store.rememberLocation(of: home.vault, vaultID: id)

        #expect(VaultLookup.find(id, among: [], known: store.knownLocations()) == .found(home.vault))
    }

    @Test("one folder remembered under two spellings is one known location")
    func sameFolderIsRememberedOnce() throws {
        let store = try isolatedStore()
        let home = try TemporaryVault()
        let id = try home.vault.ensureIdentity()
        let alias = try otherSpelling(of: home)
        defer { try? FileManager.default.removeItem(at: alias.rootURL) }

        store.rememberLocation(of: home.vault, vaultID: id)
        store.rememberLocation(of: alias, vaultID: id)
        store.rememberVerifiedLocation(of: home.vault, vaultID: id)

        #expect(store.knownLocations().count == 1)
    }

    @Test("a moved Vault is reported once per folder it was last seen in")
    func movedVaultIsUnavailable() throws {
        let store = try isolatedStore()
        let home = try TemporaryVault()
        let id = try home.vault.ensureIdentity()
        let alias = try otherSpelling(of: home)
        defer { try? FileManager.default.removeItem(at: alias.rootURL) }
        store.rememberLocation(of: home.vault, vaultID: id)
        store.rememberLocation(of: alias, vaultID: id)
        try FileManager.default.removeItem(at: home.vault.rootURL.appending(path: Vault.identityFileName))

        let outcome = VaultLookup.find(id, among: [], known: store.knownLocations())

        guard case .unavailable(let problems) = outcome else {
            Issue.record("expected unavailable, got \(outcome)")
            return
        }
        #expect(problems.map(\.reason) == [.identityMissing])
    }

    @Test("copies claiming the same identity are ambiguous, and locating one keeps the other")
    func copiesStayAmbiguous() throws {
        let store = try isolatedStore()
        let home = try TemporaryVault()
        let copy = try TemporaryVault()
        let id = try home.vault.ensureIdentity()
        try copy.write(try home.read(Vault.identityFileName), to: Vault.identityFileName)
        store.rememberLocation(of: home.vault, vaultID: id)

        store.rememberVerifiedLocation(of: copy.vault, vaultID: id)

        let outcome = VaultLookup.find(id, among: [], known: store.knownLocations())
        #expect(outcome == .ambiguous([home.vault, copy.vault]))
    }

    @Test("locating a moved Vault forgets the folder it was moved from")
    func locatingForgetsOldFolder() throws {
        let store = try isolatedStore()
        let home = try TemporaryVault()
        let moved = try TemporaryVault()
        let id = try home.vault.ensureIdentity()
        store.rememberLocation(of: home.vault, vaultID: id)
        try FileManager.default.removeItem(at: moved.vault.rootURL)
        try FileManager.default.moveItem(at: home.vault.rootURL, to: moved.vault.rootURL)

        store.rememberVerifiedLocation(of: moved.vault, vaultID: id)

        #expect(store.knownLocations() == [KnownVaultLocation(path: moved.vault.rootURL.path(percentEncoded: false), vaultID: id)])
        #expect(VaultLookup.find(id, among: [], known: store.knownLocations()) == .found(moved.vault))
    }
}
