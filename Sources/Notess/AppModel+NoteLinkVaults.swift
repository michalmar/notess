import Foundation
import NotessCore

/// A Note Link into another Vault than the open one, waiting for the user to
/// allow switching (ADR 0006).
struct NoteLinkVaultSwitch: Identifiable, Equatable {
    let id = UUID()
    let link: NoteLink
    /// The link's Vault, its identity verified in this folder.
    let vault: Vault
    /// Switching closes the open notes: their unsaved edits are saved or
    /// discarded first, as the user decides.
    let hasUnsavedChanges: Bool
    /// Switching stops a running Brain Run or Brain Conversation turn, as any Vault change does.
    let stopsAgentOperation: Bool

    var vaultName: String { vault.rootURL.lastPathComponent }
}

enum NoteLinkVaultSwitchDecision {
    /// No unsaved edits to decide about.
    case switchVault
    case saveAndSwitch
    case discardAndSwitch
}

/// A Note Link whose Vault is not where this Mac last saw it (or was never
/// seen), waiting for the user to locate its folder explicitly.
struct NoteLinkVaultLocation: Identifiable, Equatable {
    let id = UUID()
    let link: NoteLink
    /// Where the Vault was last seen and why it is not there; empty when this
    /// Mac never knew the Vault.
    let problems: [VaultLookup.Problem]
}

extension AppModel {
    /// The common Note Link router: resolves the link's Vault by its identity,
    /// then navigates in the open Vault, asks before switching to another one
    /// (`noteLinkVaultSwitch`) or asks the user to locate a Vault that is not
    /// where it was (`noteLinkVaultLocation`). Receiving a link never saves,
    /// discards or writes anything; only remembered Vault locations, local
    /// preferences, may change.
    func followNoteLink(_ link: NoteLink) throws {
        // A new link replaces any question still open about an earlier one.
        noteLinkVaultSwitch = nil
        noteLinkVaultLocation = nil
        switch lookUpVault(of: link) {
        case .found(let target):
            if let vault, VaultLookup.isSameFolder(vault, target) {
                try navigateToNoteLink(link, in: vault)
            } else {
                try requestVaultSwitch(for: link, to: target)
            }
        case .ambiguous(let vaults):
            throw NoteLinkFailure.ambiguousVault(vaults.map(\.displayPath))
        case .unavailable(let problems):
            noteLinkVaultLocation = NoteLinkVaultLocation(link: link, problems: problems)
        case .unknown:
            noteLinkVaultLocation = NoteLinkVaultLocation(link: link, problems: [])
        }
    }

    /// Switches to the link's Vault as the user decided in `request`, saving or
    /// discarding unsaved edits first, then opens the linked note there.
    func confirmNoteLinkVaultSwitch(_ request: NoteLinkVaultSwitch, _ decision: NoteLinkVaultSwitchDecision) {
        noteLinkVaultSwitch = nil
        do {
            // The folders may have changed while the dialog was open: resolve again.
            guard case .found(let target) = lookUpVault(of: request.link),
                  VaultLookup.isSameFolder(target, request.vault) else {
                try followNoteLink(request.link)
                return
            }
            if let vault, VaultLookup.isSameFolder(vault, target) {
                try navigateToNoteLink(request.link, in: vault)
                return
            }
            try ensureLinkedNoteExists(request.link, in: target)
            if isAgentOperationActive && !request.stopsAgentOperation {
                // An agent operation started while asking is never stopped unwarned.
                noteLinkVaultSwitch = makeVaultSwitch(for: request.link, to: target)
                return
            }
            if hasUnsavedChanges {
                switch decision {
                case .switchVault:
                    // Edits made while asking are never discarded unasked.
                    noteLinkVaultSwitch = makeVaultSwitch(for: request.link, to: target)
                    return
                case .saveAndSwitch:
                    guard saveAll() else { return }
                case .discardAndSwitch:
                    break
                }
            }
            try switchVault(to: target, following: request.link)
        } catch {
            reportNoteLinkOpenFailure(error)
        }
    }

    /// Dismisses the question, unless another one (`id` differs) replaced it.
    func cancelNoteLinkVaultSwitch(_ id: UUID? = nil) {
        if id == nil || noteLinkVaultSwitch?.id == id { noteLinkVaultSwitch = nil }
    }

    /// Uses `folder`, chosen by the user for `request`, as the link's Vault only
    /// when it holds the link's Vault Identity; then routes the same link again.
    func locateNoteLinkVault(_ request: NoteLinkVaultLocation, at folder: URL) {
        cancelNoteLinkVaultLocation(request.id)
        let located = Vault(rootURL: folder)
        if let reason = VaultLookup.problem(at: located, claiming: request.link.vaultID) {
            reportNoteLinkOpenFailure(NoteLinkFailure.notTheLinkedVault(located.displayPath, reason))
            return
        }
        vaultLocationStore.rememberVerifiedLocation(of: located, vaultID: request.link.vaultID)
        do {
            try followNoteLink(request.link)
        } catch {
            reportNoteLinkOpenFailure(error)
        }
    }

    /// Dismisses the question, unless another one (`id` differs) replaced it.
    func cancelNoteLinkVaultLocation(_ id: UUID? = nil) {
        if id == nil || noteLinkVaultLocation?.id == id { noteLinkVaultLocation = nil }
    }

    /// Inspects only the open Vault and the locations remembered on this Mac.
    private func lookUpVault(of link: NoteLink) -> VaultLookup.Outcome {
        VaultLookup.find(
            link.vaultID,
            among: vault.map { [$0] } ?? [],
            known: vaultLocationStore.knownLocations()
        )
    }

    private func requestVaultSwitch(for link: NoteLink, to target: Vault) throws {
        try ensureLinkedNoteExists(link, in: target)
        guard vault != nil else {
            // No Vault is open, so there is no working context to confirm leaving.
            try switchVault(to: target, following: link)
            return
        }
        noteLinkVaultSwitch = makeVaultSwitch(for: link, to: target)
    }

    private func makeVaultSwitch(for link: NoteLink, to target: Vault) -> NoteLinkVaultSwitch {
        NoteLinkVaultSwitch(
            link: link,
            vault: target,
            hasUnsavedChanges: hasUnsavedChanges,
            stopsAgentOperation: isAgentOperationActive
        )
    }

    /// The other Vault is not open, so its saved notes are all there is: check
    /// them, and the linked heading, before asking, so a switch never ends at
    /// a missing destination.
    private func ensureLinkedNoteExists(_ link: NoteLink, in target: Vault) throws {
        let paths = target.savedNotePaths(withIdentity: link.noteID)
        guard !paths.isEmpty else { throw NoteLinkFailure.missingNote }
        guard paths.count == 1 else { throw NoteLinkFailure.ambiguous(paths) }
        guard let headingID = link.headingID else { return }
        let fileURL = target.rootURL.appending(path: paths[0], directoryHint: .notDirectory)
        guard case .content(let text) = NoteDocument.readDiskState(at: fileURL) else {
            throw NoteLinkFailure.unreadable
        }
        _ = try HeadingIdentity.resolve(headingID, in: text)
    }

    private func switchVault(to target: Vault, following link: NoteLink) throws {
        chooseVault(at: target.rootURL)
        guard let vault else { throw NoteLinkFailure.noVault }
        try navigateToNoteLink(link, in: vault)
    }
}

extension Vault {
    var displayPath: String {
        rootURL.path(percentEncoded: false)
    }
}

extension VaultLookup.Reason {
    /// Why a folder is not the link's Vault, completing "Složka … ".
    var explanation: String {
        switch self {
        case .folderMissing:
            "neexistuje (Vault mohl být přesunut nebo přejmenován)"
        case .identityMissing:
            "nemá soubor \(Vault.identityFileName) s identitou Vaultu"
        case .identityMalformed:
            "má poškozený soubor \(Vault.identityFileName)"
        case .identityUnreadable(let reason):
            "má soubor \(Vault.identityFileName), který nejde přečíst (\(reason))"
        case .otherVault:
            "je jiný Vault"
        }
    }
}
