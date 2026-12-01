import AppKit
import Foundation
import NotessCore
import NotessEditor

/// Which note a Copy Note Link action was invoked on: an open tab or a
/// saved note in the sidebar that may not be open.
enum NoteLinkSource: Equatable {
    case document(NoteDocument.ID)
    case file(relativePath: String)
}

/// A Note Link copy that first has to save identity metadata, waiting for
/// the user to allow it.
struct NoteLinkConfirmation: Identifiable, Equatable {
    let id = UUID()
    let source: NoteLinkSource
    let noteName: String
    /// The note is saved with a new `notess-id` in its front matter.
    let addsNoteIdentity: Bool
    /// The Vault has no identity file yet; one is created.
    let createsVaultIdentity: Bool
    /// The note's current unsaved edits will be saved along with the metadata.
    let savesUnsavedChanges: Bool
    var isBrainNote = false
    var heading: HeadingLinkSelection? = nil
    var savesHeadingDestination = false
}

struct HeadingLinkSelection: Equatable {
    let range: NSRange
    let text: String
}

enum NoteLinkClipboard {
    static func write(_ string: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(string, forType: .string)
    }
}

extension AppModel {
    /// Brain Notes allow identity metadata management, not ordinary editing.
    func canCopyNoteLink(_ source: NoteLinkSource) -> Bool {
        (try? noteLinkTarget(for: source)) != nil
    }

    /// Copies a durable link to the note. When the note or the Vault has no
    /// identity yet, or the note's identity is not saved, asks first
    /// (`noteLinkConfirmation`); the clipboard changes only once it is saved.
    func copyNoteLink(_ source: NoteLinkSource) {
        copyNoteLink(source, heading: nil)
    }

    func copyHeadingLink(documentID: NoteDocument.ID, headingRange: NSRange) {
        guard let document = tabSession.documents.first(where: { $0.id == documentID }) else {
            reportNoteLinkCopyFailure(NoteLinkFailure.missingNote)
            return
        }
        copyNoteLink(.document(documentID), heading: HeadingLinkSelection(range: headingRange, text: document.text))
    }

    private func copyNoteLink(_ source: NoteLinkSource, heading: HeadingLinkSelection?) {
        do {
            let plan = try noteLinkCopyPlan(for: source, heading: heading)
            if let vaultID = plan.vaultID, !plan.needsNoteSave {
                putOnClipboard(NoteLink(vaultID: vaultID, noteID: plan.noteID, headingID: plan.headingID))
            } else {
                noteLinkConfirmation = NoteLinkConfirmation(
                    source: source,
                    noteName: plan.target.displayName,
                    addsNoteIdentity: plan.addsNoteIdentity,
                    createsVaultIdentity: plan.vaultID == nil,
                    savesUnsavedChanges: plan.needsNoteSave && plan.target.document?.hasUnsavedChanges == true,
                    isBrainNote: plan.target.isReadOnly,
                    heading: heading,
                    savesHeadingDestination: plan.needsHeadingSave
                )
            }
        } catch {
            reportNoteLinkCopyFailure(error)
        }
    }

    func copyNoteLink(documentID: NoteDocument.ID) {
        copyNoteLink(.document(documentID))
    }

    func cancelNoteLinkCopy() {
        noteLinkConfirmation = nil
    }

    /// Saves the missing identity metadata, then copies the link.
    func confirmNoteLinkCopy() {
        guard let confirmation = noteLinkConfirmation else { return }
        noteLinkConfirmation = nil
        do {
            // The note may have changed while the dialog was open: plan again.
            let plan = try noteLinkCopyPlan(for: confirmation.source, heading: confirmation.heading)
            guard let vault else { return }
            let vaultID = try plan.vaultID ?? vault.ensureIdentity()
            vaultLocationStore.rememberLocation(of: vault, vaultID: vaultID)
            if plan.needsNoteSave {
                try saveIdentity(plan.noteID, headingID: plan.headingID, heading: confirmation.heading, of: plan.target)
            }
            putOnClipboard(NoteLink(vaultID: vaultID, noteID: plan.noteID, headingID: plan.headingID))
        } catch {
            reportNoteLinkCopyFailure(error)
        }
    }

    /// Opens the note a Note Link points to, in its own Vault: the link is
    /// routed by `followNoteLink`, which asks before switching Vaults. Never
    /// writes, saves or creates anything; every failure is reported instead of
    /// guessing a note.
    func openNoteLink(_ url: URL) {
        do {
            try followNoteLink(try NoteLink(url: url))
        } catch {
            reportNoteLinkOpenFailure(error)
        }
    }

    /// A Note Link as text another app sent, which may not even parse as a URL.
    func openNoteLink(text: String) {
        guard let url = URL(string: text) else {
            reportNoteLinkOpenFailure(NoteLink.ParseError.malformed)
            return
        }
        openNoteLink(url)
    }

    func reportNoteLinkOpenFailure(_ error: Error) {
        errorMessage = "Odkaz Notess nelze otevřít: \(error.localizedDescription)"
    }

    /// Opens the linked note in `vault`, the open Vault already verified as the
    /// link's, reusing its tab as it is (unsaved text included).
    func navigateToNoteLink(_ link: NoteLink, in vault: Vault) throws {
        let matches = noteCandidates(in: vault).filter { $0.identity == .id(link.noteID) }
        guard let match = matches.first else { throw NoteLinkFailure.missingNote }
        guard matches.count == 1 else { throw NoteLinkFailure.ambiguous(matches.map(\.displayName)) }
        let headingRange: NSRange?
        if let headingID = link.headingID {
            let text = try match.document?.text ?? String(contentsOf: match.fileURL, encoding: .utf8)
            headingRange = try HeadingIdentity.resolve(headingID, in: text)
        } else {
            headingRange = nil
        }
        reveal = nil
        let opened: NoteDocument?
        if let document = match.document {
            selectTab(documentID: document.id)
            sidebarMode = .journal
            opened = document
        } else if let relativePath = match.relativePath {
            opened = openExistingNote(relativePath: relativePath)
        } else {
            opened = nil
        }
        // Revealed in the linked note only: a failed open must not scroll another tab.
        if let headingRange, let opened {
            reveal = EditorReveal(documentID: opened.id, range: headingRange)
        }
    }

    // MARK: - Copying

    private struct CopyPlan {
        let target: NoteLinkTarget
        /// Nil while the Vault has no identity file yet.
        let vaultID: UUID?
        let noteID: UUID
        /// The identity is missing from the saved file or the note's current text.
        let needsNoteSave: Bool
        let addsNoteIdentity: Bool
        let headingID: UUID?
        let needsHeadingSave: Bool
    }

    private func noteLinkCopyPlan(for source: NoteLinkSource, heading: HeadingLinkSelection? = nil) throws -> CopyPlan {
        guard let vault else { throw NoteLinkFailure.noVault }
        let target = try noteLinkTarget(for: source)
        let vaultID = try vault.identity()
        // A link must name one Vault: refuse while a copy of this folder claims it too.
        if let vaultID,
           case .ambiguous(let vaults) = VaultLookup.find(
               vaultID, among: [vault], known: vaultLocationStore.knownLocations()
           ) {
            throw NoteLinkFailure.ambiguousVault(vaults.map(\.displayPath))
        }

        let saved: NoteIdentity.Lookup
        let savedText: String
        switch NoteDocument.readDiskState(at: target.fileURL) {
        case .content(let text):
            savedText = text
            saved = NoteIdentity.lookup(in: text)
        case .missing:
            savedText = ""
            saved = .none
        case .unreadable: throw NoteLinkFailure.unreadable
        }
        let current = target.document.map { NoteIdentity.lookup(in: $0.text) } ?? saved
        guard saved != .malformed, current != .malformed else { throw NoteLinkFailure.malformedIdentity }
        let noteID: UUID
        switch (current, saved) {
        case (.id(let currentID), .id(let savedID)):
            guard currentID == savedID else { throw NoteLinkFailure.unsavedIdentityChange }
            noteID = savedID
        case (.id(let id), _), (_, .id(let id)):
            noteID = id
        default:
            noteID = UUID()
        }

        let others = noteCandidates(in: vault).filter {
            $0.identity == .id(noteID) && !$0.refersTo(target)
        }
        guard others.isEmpty else {
            let name = relativePath(for: target.fileURL, in: vault) ?? target.displayName
            throw NoteLinkFailure.ambiguous([name] + others.map(\.displayName))
        }
        let isSaved = current == .id(noteID) && saved == .id(noteID)
            && target.document?.existsOnDisk != false
        var headingID: UUID?
        var headingSaved = true
        if let heading {
            let text = target.document?.text ?? savedText
            guard text == heading.text else { throw NoteLinkFailure.headingChanged }
            let headings = HeadingIdentity.destinations(in: text)
            let savedHeadings = HeadingIdentity.destinations(in: savedText)
            guard !(headings + savedHeadings).contains(where: { $0.identity == .malformed }) else {
                throw HeadingIdentity.Failure.malformed
            }
            guard let destination = headings.first(where: { $0.range == heading.range }) else {
                throw HeadingIdentity.Failure.missing
            }
            switch destination.identity {
            case .malformed: throw HeadingIdentity.Failure.malformed
            case .none:
                headingID = UUID()
                headingSaved = false
            case .id(let id):
                _ = try HeadingIdentity.resolve(id, in: text)
                if savedHeadings.contains(where: { $0.identity == .id(id) }) {
                    _ = try HeadingIdentity.resolve(id, in: savedText)
                } else {
                    headingSaved = false
                }
                headingID = id
            }
        }
        if target.isReadOnly, (!isSaved || !headingSaved), target.document?.hasUnsavedChanges == true {
            throw NoteDocument.LinkIdentityError.contentChanged
        }
        return CopyPlan(
            target: target, vaultID: vaultID, noteID: noteID,
            needsNoteSave: !isSaved || !headingSaved, addsNoteIdentity: !isSaved,
            headingID: headingID, needsHeadingSave: !headingSaved
        )
    }

    /// Adds the identity to the note's text where missing and saves it,
    /// through its tab when it is open.
    private func saveIdentity(
        _ noteID: UUID, headingID: UUID?, heading: HeadingLinkSelection?, of target: NoteLinkTarget
    ) throws {
        let document = try target.document ?? NoteDocument.open(
            fileURL: target.fileURL, newFileContent: "", isReadOnly: target.isReadOnly
        )
        if document.isReadOnly {
            defer { acceptUserWriteDuringBrainRun(of: document) }
            try document.saveLinkIdentity(
                noteID: noteID, heading: heading.flatMap { selection in headingID.map { ($0, selection.range) } }
            )
            refreshAfterSave(document)
            return
        }
        let original = document.text
        var updated = original
        if let heading, let headingID,
           HeadingIdentity.destinations(in: original).first(where: { $0.range == heading.range })?.identity == NoteIdentity.Lookup.none {
            updated = try HeadingIdentity.adding(headingID, at: heading.range, to: updated)
        }
        if NoteIdentity.lookup(in: updated) == .none {
            updated = NoteIdentity.adding(noteID, to: updated)
        }
        if updated != original {
            document.replaceTextInMemory(updated)
        }
        let withIdentity = document.text
        do {
            try saveAndRefresh(document)
        } catch {
            // Leave the tab as the user had it, unless they typed meanwhile.
            if document.text == withIdentity && target.document != nil {
                document.replaceTextInMemory(original)
            }
            if error is NoteDocument.SaveError, target.document != nil {
                selectTab(documentID: document.id)
            }
            throw error
        }
    }

    private func putOnClipboard(_ link: NoteLink) {
        guard writeToClipboard(link.url.absoluteString) else {
            errorMessage = "Odkaz na poznámku se nepodařilo zkopírovat do schránky."
            return
        }
    }

    private func reportNoteLinkCopyFailure(_ error: Error) {
        errorMessage = "Odkaz na poznámku nebyl zkopírován: \(error.localizedDescription)"
    }

    // MARK: - Notes and their identities

    /// The note a Copy Note Link action targets.
    private struct NoteLinkTarget {
        let fileURL: URL
        let document: NoteDocument?
        let isReadOnly: Bool
        let displayName: String
    }

    private func noteLinkTarget(for source: NoteLinkSource) throws -> NoteLinkTarget {
        guard let vault else { throw NoteLinkFailure.noVault }
        switch source {
        case .document(let id):
            guard let document = tabSession.documents.first(where: { $0.id == id }) else {
                throw NoteLinkFailure.missingNote
            }
            return NoteLinkTarget(
                fileURL: document.fileURL,
                document: document,
                isReadOnly: document.isReadOnly,
                displayName: document.displayName
            )
        case .file(let relativePath):
            let fileURL = vault.rootURL.appending(path: relativePath, directoryHint: .notDirectory)
                .standardizedFileURL
            guard vault.contains(fileURL), let kind = NoteKind.classify(relativePath: relativePath) else {
                throw NoteLinkFailure.missingNote
            }
            if let document = tabSession.document(at: fileURL) {
                return try noteLinkTarget(for: .document(document.id))
            }
            guard FileManager.default.fileExists(atPath: fileURL.path) else { throw NoteLinkFailure.missingNote }
            return NoteLinkTarget(
                fileURL: fileURL,
                document: nil,
                isReadOnly: kind == .brainNote,
                displayName: fileURL.deletingPathExtension().lastPathComponent
            )
        }
    }

    @MainActor
    private struct NoteCandidate {
        let document: NoteDocument?
        let relativePath: String?
        let fileURL: URL
        let identity: NoteIdentity.Lookup

        var displayName: String {
            relativePath ?? document?.displayName ?? fileURL.lastPathComponent
        }

        func refersTo(_ target: NoteLinkTarget) -> Bool {
            if let document, let targetDocument = target.document { return document === targetDocument }
            return TabSession.refersToSameFile(fileURL, target.fileURL)
        }
    }

    /// Every note of the Vault with its identity: open notes as they are in
    /// their tabs (unsaved text, not yet saved notes), the rest as saved. A tab
    /// whose file was moved or deleted is no note any more: its identity now
    /// belongs to the file at its new place, if any.
    private func noteCandidates(in vault: Vault) -> [NoteCandidate] {
        let tabs = tabSession.documents.filter { document in
            document.externalChange != .deleted
                && (!document.existsOnDisk || FileManager.default.fileExists(atPath: document.fileURL.path))
        }
        var candidates = tabs.map { document in
            NoteCandidate(
                document: document,
                relativePath: relativePath(for: document.fileURL, in: vault),
                fileURL: document.fileURL,
                identity: NoteIdentity.lookup(in: document.text)
            )
        }
        for relativePath in vault.scanNotePaths() {
            let fileURL = vault.rootURL.appending(path: relativePath, directoryHint: .notDirectory)
            guard tabSession.document(at: fileURL) == nil,
                  case .content(let text) = NoteDocument.readDiskState(at: fileURL) else { continue }
            candidates.append(NoteCandidate(
                document: nil,
                relativePath: relativePath,
                fileURL: fileURL,
                identity: NoteIdentity.lookup(in: text)
            ))
        }
        return candidates
    }
}

enum NoteLinkFailure: LocalizedError, Equatable {
    case noVault
    case missingNote
    case ambiguousVault([String])
    case notTheLinkedVault(String, VaultLookup.Reason)
    case ambiguous([String])
    case unreadable
    case malformedIdentity
    case unsavedIdentityChange
    case headingChanged

    var errorDescription: String? {
        switch self {
        case .noVault:
            "Není otevřený žádný Vault."
        case .missingNote:
            "Poznámka, na kterou odkaz vede, ve Vaultu není. Mohla být smazána nebo z ní zmizela metadata notess-id."
        case .ambiguousVault(let paths):
            "Stejnou identitu Vaultu má víc složek (\(paths.sorted().joined(separator: ", "))). "
                + "Notess neví, která z nich je ten Vault; nech identitu jen v jedné z nich."
        case .notTheLinkedVault(let path, let reason):
            "Složka \(path) \(reason.explanation), není to Vault tohoto odkazu. Notess ji nepoužil."
        case .ambiguous(let names):
            "Stejnou identitu notess-id má víc poznámek (\(names.sorted().joined(separator: ", "))). Ponech ji jen v jedné z nich."
        case .unreadable:
            "Soubor poznámky se nepodařilo přečíst."
        case .malformedIdentity:
            "Metadata notess-id v poznámce jsou poškozená. Oprav je nebo je odstraň."
        case .unsavedIdentityChange:
            "Metadata notess-id v poznámce se liší od uloženého souboru. Nejdřív poznámku ulož."
        case .headingChanged:
            "Poznámka se od výběru nadpisu změnila. Vyber nadpis znovu a zopakuj kopírování odkazu."
        }
    }
}
