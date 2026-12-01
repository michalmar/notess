import Foundation
import Observation

/// An open note: the in-memory text being edited and the file it belongs to.
/// The file changes only when `save()` is called (ADR 0003).
///
/// The Vault is shared with git, other editors and the Agent, so the file can
/// also change on disk. `reconcileWithDisk()` compares the file with the content
/// last loaded or saved: a tab without unsaved changes reloads silently, a tab
/// with unsaved changes records an `externalChange` for the user to resolve.
/// Comparing content (not timestamps) means the app's own saves never look
/// like external changes.
@MainActor
@Observable
public final class NoteDocument: Identifiable {
    public nonisolated let id = UUID()
    /// For an unsaved Free Note this is a placeholder until the first save.
    public private(set) var fileURL: URL
    public let isReadOnly: Bool

    /// The current, possibly unsaved, text.
    public var text: String {
        didSet {
            editGeneration &+= 1
            refreshUnsavedChanges()
        }
    }

    /// True when `text` differs from what was last loaded, saved or accepted from disk,
    /// or when the file was deleted outside Notess and the text survives only here.
    public private(set) var hasUnsavedChanges = false

    /// False until the note's file exists (a new Daily Entry before its first save),
    /// and after the file was deleted outside Notess.
    public private(set) var existsOnDisk: Bool

    /// A change on disk the user has not resolved yet.
    public private(set) var externalChange: ExternalChange? {
        didSet { refreshUnsavedChanges() }
    }

    /// Increases whenever `text` is replaced from disk, so an editor showing
    /// the note knows to load the new text.
    public private(set) var revision = 0

    /// Increases whenever the app replaces `text` in memory on the user's
    /// behalf (`replaceTextInMemory`), so an editor showing the note takes the
    /// new text in place, without reloading.
    public private(set) var textReplacement = 0

    /// The folder a new Free Note will be saved into; its file name is
    /// derived from the `# Title` heading at the first save.
    @ObservationIgnored private var pendingFreeNoteFolder: URL?
    /// The file's content as last loaded, saved or accepted; for a file not on
    /// disk, the content the note started from.
    @ObservationIgnored private var baseline: String
    @ObservationIgnored private var stagedAttachments: [NoteAttachment] = []
    /// Bumped by every change to `text`.
    @ObservationIgnored private var editGeneration = 0
    /// Bumped whenever what the note knows about its file changes (load, save,
    /// accept, reload, a recorded outside change), so a disk read made earlier
    /// is never applied on top of it.
    @ObservationIgnored private var diskGeneration = 0

    /// The files the most recent `save()` wrote, including those written before
    /// it failed; empty when it wrote nothing.
    @ObservationIgnored public private(set) var lastSaveWrittenFileURLs: [URL] = []

    /// Name shown in tabs: the file name, or the heading of an unsaved Free Note.
    public var displayName: String {
        pendingFreeNoteFolder == nil
            ? fileURL.deletingPathExtension().lastPathComponent
            : FreeNote.fileStem(forTitle: FreeNote.title(in: text))
    }

    private init(fileURL: URL, text: String, existsOnDisk: Bool, isReadOnly: Bool) {
        self.fileURL = fileURL
        self.text = text
        self.baseline = text
        self.existsOnDisk = existsOnDisk
        self.isReadOnly = isReadOnly
    }

    /// A Free Note that exists only in memory until its first save.
    public static func newFreeNote(inFolder folderURL: URL, content: String) -> NoteDocument {
        let placeholder = folderURL.appending(
            path: "\(FreeNote.defaultFileStem)-\(UUID().uuidString).md",
            directoryHint: .notDirectory
        )
        let document = NoteDocument(
            fileURL: placeholder,
            text: content,
            existsOnDisk: false,
            isReadOnly: false
        )
        document.pendingFreeNoteFolder = folderURL
        return document
    }

    /// Loads the note at `fileURL`, or starts from `newFileContent` without
    /// touching the disk if the file does not exist.
    public static func open(
        fileURL: URL,
        newFileContent: String,
        isReadOnly: Bool = false
    ) throws -> NoteDocument {
        if let text = try readDisk(fileURL) {
            return NoteDocument(fileURL: fileURL, text: text, existsOnDisk: true, isReadOnly: isReadOnly)
        }
        return NoteDocument(
            fileURL: fileURL,
            text: newFileContent,
            existsOnDisk: false,
            isReadOnly: isReadOnly
        )
    }

    /// Writes `text` to the file, creating intermediate folders as needed.
    ///
    /// Never silently overwrites a file changed or deleted outside Notess:
    /// such a save records `externalChange` and throws `SaveError` instead.
    /// After `keepMine()` (or once a deletion is signalled) saving writes.
    public func save() throws {
        lastSaveWrittenFileURLs = []
        guard !isReadOnly else { throw CocoaError(.fileWriteNoPermission) }
        guard hasUnsavedChanges || !existsOnDisk else { return }
        let snapshot = text
        let pendingURL = pendingFreeNoteFolder.map {
            FreeNote.availableURL(inFolder: $0, stem: FreeNote.fileStem(forTitle: FreeNote.title(in: snapshot)))
        }
        // A new Free Note gets a fresh, unused file name, so there is nothing to overwrite.
        if pendingURL == nil {
            let disk = try Self.readDisk(fileURL)
            if disk != knownDiskContent {
                if let disk, disk == snapshot {
                    accept(disk)
                    return
                }
                recordExternalChange(disk)
                throw disk == nil ? SaveError.deletedOnDisk : SaveError.changedOnDisk
            }
        }
        let fileURL = pendingURL ?? self.fileURL
        let referencedPaths = Set<String>(MarkdownSyntax.tokens(in: snapshot).compactMap { token in
            guard case .image(let source) = token.kind else { return nil }
            return source
        })
        let attachmentsToWrite = stagedAttachments.filter {
            referencedPaths.contains($0.relativePath)
        }
        for attachment in attachmentsToWrite {
            try FileManager.default.createDirectory(
                at: attachment.fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try attachment.data.write(to: attachment.fileURL, options: .atomic)
            lastSaveWrittenFileURLs.append(attachment.fileURL)
        }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(snapshot.utf8).write(to: fileURL, options: .atomic)
        lastSaveWrittenFileURLs.append(fileURL)
        let writtenPaths = Set(attachmentsToWrite.map(\.relativePath))
        stagedAttachments.removeAll { writtenPaths.contains($0.relativePath) }
        self.fileURL = fileURL
        pendingFreeNoteFolder = nil
        accept(snapshot)
    }

    /// The read-only exception for Brain Notes: derive only identity metadata
    /// from unchanged content, never persist arbitrary in-memory edits.
    public func saveLinkIdentity(noteID: UUID, heading: (id: UUID, range: NSRange)? = nil) throws {
        lastSaveWrittenFileURLs = []
        guard isReadOnly, !hasUnsavedChanges, existsOnDisk else {
            throw LinkIdentityError.contentChanged
        }
        let disk = try Self.readDisk(fileURL)
        guard disk == knownDiskContent else {
            recordExternalChange(disk)
            throw disk == nil ? SaveError.deletedOnDisk : SaveError.changedOnDisk
        }
        var updated = text
        if let heading {
            guard let destination = HeadingIdentity.destinations(in: text).first(where: { $0.range == heading.range }) else {
                throw HeadingIdentity.Failure.missing
            }
            switch destination.identity {
            case .none:
                updated = try HeadingIdentity.adding(heading.id, at: heading.range, to: updated)
            case .id(let existing) where existing == heading.id:
                _ = try HeadingIdentity.resolve(existing, in: text)
            default:
                throw LinkIdentityError.identityChanged
            }
        }
        switch NoteIdentity.lookup(in: text) {
        case .none:
            updated = NoteIdentity.adding(noteID, to: updated)
        case .id(let existing) where existing == noteID:
            break
        default:
            throw LinkIdentityError.identityChanged
        }
        guard updated != text else { return }
        try Data(updated.utf8).write(to: fileURL, options: .atomic)
        lastSaveWrittenFileURLs = [fileURL]
        replaceTextInMemory(updated)
        accept(updated)
    }

    public enum LinkIdentityError: LocalizedError {
        case contentChanged, identityChanged

        public var errorDescription: String? {
            switch self {
            case .contentChanged:
                "Brain Note má neuložené změny nebo chybí na disku. Notess smí uložit jen metadata odkazu, ne její obsah."
            case .identityChanged:
                "Metadata notess-id se změnila nebo jsou poškozená. Notess je nepřepsal."
            }
        }
    }

    /// Compares the file with the last known content and reacts to an outside change.
    /// Unreadable files are ignored until they can be read again.
    @discardableResult
    public func reconcileWithDisk() -> ReconcileOutcome {
        // A read made just now cannot be stale.
        applyDiskRead(Self.readDiskState(at: fileURL), ticket: diskReadTicket()) ?? .unchanged
    }

    /// Identifies this note's state before its file is read elsewhere (off the
    /// main actor) with `readDiskState(at:)`; pass both to `applyDiskRead`.
    public func diskReadTicket() -> DiskReadTicket {
        DiskReadTicket(
            documentID: id,
            fileURL: fileURL,
            diskGeneration: diskGeneration,
            editGeneration: editGeneration
        )
    }

    /// Reads a note's file without touching any note; safe off the main actor.
    public nonisolated static func readDiskState(at fileURL: URL) -> DiskRead {
        do {
            guard let content = try readDisk(fileURL) else { return .missing }
            return .content(content)
        } catch {
            return .unreadable
        }
    }

    /// Reacts to a read made for `ticket`, as `reconcileWithDisk()` does.
    ///
    /// Returns `nil` without changing anything when the read is stale: it was
    /// made for another note or file, the note was saved, reloaded or accepted
    /// a disk change since (a read made before a save never becomes the clean
    /// baseline), or it would replace text typed since. Read the file again then.
    /// Typing that left unsaved changes is kept: the change shows as a conflict.
    public func applyDiskRead(_ read: DiskRead, ticket: DiskReadTicket) -> ReconcileOutcome? {
        guard ticket.documentID == id,
              ticket.fileURL == fileURL,
              ticket.diskGeneration == diskGeneration else { return nil }
        let disk: String
        switch read {
        case .unreadable:
            return .unchanged
        case .missing:
            return existsOnDisk ? recordExternalChange(nil) : .unchanged
        case .content(let content):
            disk = content
        }
        guard disk != knownDiskContent else {
            externalChange = nil
            return .unchanged
        }
        if disk == text || (externalChange == .deleted && disk == baseline) {
            accept(disk)
            return .unchanged
        }
        if !hasUnsavedChanges {
            guard ticket.editGeneration == editGeneration else { return nil }
            replaceText(with: disk)
            return .reloaded
        }
        return recordExternalChange(disk)
    }

    /// "Načíst": discards local changes and loads the file as it is on disk now.
    public func reloadFromDisk() throws {
        guard let disk = try Self.readDisk(fileURL) else {
            recordExternalChange(nil)
            return
        }
        replaceText(with: disk)
    }

    /// "Ponechat moje": keeps the local text and hides the bar; the next save
    /// overwrites the file with it.
    public func keepMine() {
        guard case .modified(let disk) = externalChange else { return }
        accept(disk)
    }

    /// Replaces the text in memory on the app's behalf (e.g. adding identity
    /// metadata), so an editor showing the note takes it in place. Unlike a
    /// reload from disk, the text stays unsaved and staged attachments are kept.
    public func replaceTextInMemory(_ newText: String) {
        guard newText != text else { return }
        text = newText
        textReplacement += 1
    }

    private var knownDiskContent: String? {
        existsOnDisk ? baseline : nil
    }

    private func accept(_ diskContent: String) {
        diskGeneration &+= 1
        baseline = diskContent
        existsOnDisk = true
        externalChange = nil
        refreshUnsavedChanges()
    }

    private func replaceText(with diskContent: String) {
        // The editor reloads without undo history, so staged images can no longer come back.
        stagedAttachments.removeAll()
        accept(diskContent)
        text = diskContent
        revision += 1
    }

    @discardableResult
    private func recordExternalChange(_ diskContent: String?) -> ReconcileOutcome {
        diskGeneration &+= 1
        guard let diskContent else {
            existsOnDisk = false
            externalChange = .deleted
            return .deleted
        }
        externalChange = .modified(diskContent)
        return .conflict
    }

    /// Stages image bytes for the next explicit save and returns their Markdown link.
    public func stageAttachment(
        data: Data,
        fileExtension: String,
        id: UUID = UUID()
    ) -> NoteAttachment {
        let attachment = NoteAttachment.plan(
            data: data,
            fileExtension: fileExtension,
            for: fileURL,
            id: id
        )
        stagedAttachments.append(attachment)
        return attachment
    }

    /// Returns bytes for an attachment waiting for the next explicit save.
    public func stagedAttachmentData(relativePath: String) -> Data? {
        stagedAttachments.last(where: { $0.relativePath == relativePath })?.data
    }

    private func refreshUnsavedChanges() {
        let changed = text != baseline || (externalChange == .deleted && !isReadOnly)
        if changed != hasUnsavedChanges { hasUnsavedChanges = changed }
    }

    /// The file's text, or `nil` if there is no file.
    private nonisolated static func readDisk(_ url: URL) throws -> String? {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}

extension NoteDocument {
    public enum ExternalChange: Equatable, Sendable {
        /// The file now has this content, which conflicts with unsaved local edits.
        case modified(String)
        /// The file was deleted (or moved away) outside Notess.
        case deleted
    }

    /// A note's file as read from disk.
    public enum DiskRead: Equatable, Sendable {
        case content(String)
        /// There is no file.
        case missing
        /// The file exists but could not be read; it is ignored until it can be.
        case unreadable
    }

    /// The note state a disk read was made for; see `applyDiskRead(_:ticket:)`.
    public struct DiskReadTicket: Equatable, Sendable {
        public let documentID: NoteDocument.ID
        public let fileURL: URL
        fileprivate let diskGeneration: Int
        fileprivate let editGeneration: Int
    }

    public enum ReconcileOutcome: Equatable, Sendable {
        case unchanged
        case reloaded
        case conflict
        case deleted
    }

    public enum SaveError: LocalizedError, Equatable {
        case changedOnDisk
        case deletedOnDisk

        public var errorDescription: String? {
            switch self {
            case .changedOnDisk: "Soubor byl mezitím změněn mimo Notess."
            case .deletedOnDisk: "Soubor byl mezitím smazán mimo Notess."
            }
        }
    }
}
