import Foundation
import Testing
@testable import Notess
@testable import NotessCore

@MainActor
@Suite("Note Links through the app")
struct AppModelNoteLinkTests {
    @Test("a first copied link asks to save identity, then follows back to the note")
    func copyConfirmAndFollow() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n\nText\n", to: "Notes/Idea.md")
        try fixture.write("# Other\n", to: "Notes/Other.md")
        let model = fixture.makeModel()
        let idea = try #require(model.openExistingNote(relativePath: "Notes/Idea.md"))

        model.copyNoteLink(documentID: idea.id)

        #expect(fixture.clipboard.isEmpty)
        #expect(model.noteLinkConfirmation != nil)
        model.confirmNoteLinkCopy()

        let link = try #require(fixture.clipboard.last)
        #expect(link.hasPrefix("notess://open?vault="))
        #expect(model.errorMessage == nil)
        #expect(model.noteLinkConfirmation == nil)
        #expect(try fixture.read("Notes/Idea.md").hasSuffix("---\n# Idea\n\nText\n"))
        #expect(idea.hasUnsavedChanges == false)

        let other = try #require(model.openExistingNote(relativePath: "Notes/Other.md"))
        #expect(model.document === other)
        model.openNoteLink(try #require(URL(string: link)))

        #expect(model.document === idea)
        #expect(model.errorMessage == nil)
    }

    @Test("a copied link survives a restart and a rename with a move, and copies the same again")
    func linkSurvivesRestartRenameAndMove() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let first = fixture.makeModel()
        first.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        first.confirmNoteLinkCopy()
        let link = try #require(fixture.clipboard.last)
        try FileManager.default.createDirectory(at: fixture.url("Archive"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.url("Notes/Idea.md"), to: fixture.url("Archive/Renamed.md"))

        let restarted = fixture.makeModel()
        restarted.openNoteLink(try #require(URL(string: link)))

        #expect(restarted.errorMessage == nil)
        #expect(restarted.document?.fileURL.lastPathComponent == "Renamed.md")
        let bytes = try fixture.read("Archive/Renamed.md")
        restarted.copyNoteLink(.file(relativePath: "Archive/Renamed.md"))
        #expect(restarted.noteLinkConfirmation == nil)
        #expect(fixture.clipboard.last == link)
        #expect(try fixture.read("Archive/Renamed.md") == bytes)
    }

    @Test("copying a dirty note with a saved identity copies at once without saving")
    func dirtyNoteWithIdentityCopiesWithoutSaving() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        let idea = try #require(model.openExistingNote(relativePath: "Notes/Idea.md"))
        model.copyNoteLink(documentID: idea.id)
        model.confirmNoteLinkCopy()
        let link = try #require(fixture.clipboard.last)
        let saved = try fixture.read("Notes/Idea.md")
        idea.text += "\nUnsaved line\n"

        model.copyNoteLink(documentID: idea.id)

        #expect(model.noteLinkConfirmation == nil)
        #expect(fixture.clipboard == [link, link])
        #expect(try fixture.read("Notes/Idea.md") == saved)
        #expect(idea.hasUnsavedChanges)
    }

    @Test("an unsaved Daily Entry is saved with its identity once confirmed, edits included")
    func unsavedDailyEntrySavedOnConfirm() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Other\n", to: "Notes/Other.md")
        let model = fixture.makeModel()
        let today = try #require(model.document)
        let path = model.todayDailyEntry.relativePath
        #expect(!fixture.fileExists(path))
        today.text += "Plán dne\n"

        model.copyNoteLink(documentID: today.id)
        let confirmation = try #require(model.noteLinkConfirmation)
        #expect(confirmation.savesUnsavedChanges)
        model.confirmNoteLinkCopy()

        let link = try #require(fixture.clipboard.last)
        let saved = try fixture.read(path)
        #expect(saved.hasPrefix("---\nnotess-id: "))
        #expect(saved.hasSuffix("---\n# \(model.todayDailyEntry.title)\n\nPlán dne\n"))
        #expect(today.text == saved)
        #expect(!today.hasUnsavedChanges)
        model.openNote(relativePath: "Notes/Other.md")
        model.openNoteLink(try #require(URL(string: link)))
        #expect(model.document === today)
    }

    @Test("a new Free Note is saved under its title before its link is copied")
    func newFreeNoteSavedOnConfirm() throws {
        let fixture = try NoteLinkFixture()
        let model = fixture.makeModel()
        model.newFreeNote()
        let note = try #require(model.document)
        note.text += "Nápad"

        model.copyNoteLink(documentID: note.id)
        model.confirmNoteLinkCopy()

        #expect(fixture.clipboard.count == 1)
        let saved = try fixture.read("Nápad.md")
        #expect(saved.hasPrefix("---\ncreated: 2025-10-18\nnotess-id: "))
        #expect(saved.hasSuffix("\n---\n\n# Nápad"))
    }

    @Test("cancelling leaves the clipboard, the note and the Vault untouched")
    func cancelChangesNothing() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        let idea = try #require(model.openExistingNote(relativePath: "Notes/Idea.md"))
        idea.text = "# Idea\n\nUnsaved\n"

        model.copyNoteLink(documentID: idea.id)
        model.cancelNoteLinkCopy()

        #expect(model.noteLinkConfirmation == nil)
        #expect(fixture.clipboard.isEmpty)
        #expect(try fixture.read("Notes/Idea.md") == "# Idea\n")
        #expect(idea.text == "# Idea\n\nUnsaved\n")
        #expect(!fixture.fileExists(Vault.identityFileName))
    }

    @Test("a note changed outside Notess is not overwritten: no copy, an error, the user's text kept")
    func saveConflictKeepsClipboardAndText() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        let idea = try #require(model.openExistingNote(relativePath: "Notes/Idea.md"))
        idea.text = "# Idea\n\nMine\n"
        model.copyNoteLink(documentID: idea.id)
        try fixture.write("# Idea\n\nTheirs\n", to: "Notes/Idea.md")

        model.confirmNoteLinkCopy()

        #expect(fixture.clipboard.isEmpty)
        #expect(model.errorMessage != nil)
        #expect(idea.text == "# Idea\n\nMine\n")
        #expect(try fixture.read("Notes/Idea.md") == "# Idea\n\nTheirs\n")
    }

    @Test("a closed note that cannot be written is not copied")
    func writeFailureKeepsClipboard() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        let notes = fixture.url("Notes").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: notes)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes) }

        model.confirmNoteLinkCopy()

        #expect(fixture.clipboard.isEmpty)
        #expect(model.errorMessage?.hasPrefix("Odkaz na poznámku nebyl zkopírován") == true)
        #expect(try fixture.read("Notes/Idea.md") == "# Idea\n")
    }

    @Test("two notes with the same identity are ambiguous to copy and to follow")
    func duplicateIdentityIsAmbiguous() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        model.confirmNoteLinkCopy()
        let link = try fixture.copiedLink()
        try FileManager.default.copyItem(at: fixture.url("Notes/Idea.md"), to: fixture.url("Notes/Idea copy.md"))
        let active = model.document

        model.openNoteLink(link)
        #expect(model.errorMessage?.contains("Idea copy") == true)
        #expect(model.document === active)

        model.errorMessage = nil
        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        #expect(model.errorMessage != nil)
        #expect(fixture.clipboard.count == 1)
    }

    @Test("a link whose note was deleted or lost its metadata reports it, never guessing by name")
    func strippedOrDeletedTargetIsMissing() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        model.confirmNoteLinkCopy()
        let link = try fixture.copiedLink()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let active = model.document

        model.openNoteLink(link)
        #expect(model.errorMessage?.contains("ve Vaultu není") == true)
        #expect(model.document === active)

        model.errorMessage = nil
        try FileManager.default.removeItem(at: fixture.url("Notes/Idea.md"))
        model.openNoteLink(link)
        #expect(model.errorMessage?.contains("ve Vaultu není") == true)
    }

    @Test("malformed identity metadata is reported and never rewritten")
    func malformedIdentityIsReported() throws {
        let fixture = try NoteLinkFixture()
        let text = "---\nnotess-id: not-a-uuid\n---\n# Idea\n"
        try fixture.write(text, to: "Notes/Idea.md")
        let model = fixture.makeModel()

        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))

        #expect(model.noteLinkConfirmation == nil)
        #expect(model.errorMessage?.contains("poškozená") == true)
        #expect(fixture.clipboard.isEmpty)
        #expect(try fixture.read("Notes/Idea.md") == text)
    }

    @Test("malformed, foreign and heading URLs are rejected with an error", arguments: [
        "notess://open?vault=x&note=y",
        "notess://open?note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c",
        "notess://other?vault=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c",
        "notess://open?vault=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c",
        "notess://open?vault=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&extra=1",
        "notess://open?vault=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c#Idea",
        "https://open?vault=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c&note=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c",
    ])
    func malformedURLsAreRejected(_ string: String) throws {
        let fixture = try NoteLinkFixture()
        let model = fixture.makeModel()
        let active = model.document

        model.openNoteLink(try #require(URL(string: string)))

        #expect(model.errorMessage?.hasPrefix("Odkaz Notess nelze otevřít") == true)
        #expect(model.document === active)
        #expect(model.tabSession.documents.count == 1)
    }

    @Test("a heading link is reported as not yet supported")
    func headingLinkNotSupported() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        model.confirmNoteLinkCopy()
        let link = try #require(fixture.clipboard.last)
        let active = model.document

        model.openNoteLink(try #require(URL(string: link + "&heading=7d3f4bb1-1b0e-4c5e-9a43-6d1f0a1e2b3c")))

        #expect(model.errorMessage?.contains("nadpis") == true)
        #expect(model.document === active)
    }

    @Test("a link into a Vault unknown on this Mac asks to locate it, without searching or switching Vaults")
    func otherVaultLinkIsReported() throws {
        let first = try NoteLinkFixture()
        try first.write("# Idea\n", to: "Idea.md")
        let firstModel = first.makeModel()
        firstModel.copyNoteLink(.file(relativePath: "Idea.md"))
        firstModel.confirmNoteLinkCopy()
        let link = try first.copiedLink()
        let second = try NoteLinkFixture()
        // A copy of the note, identity included, must not be opened from the other Vault.
        try second.write(try first.read("Idea.md"), to: "Idea.md")
        _ = try Vault(rootURL: second.rootURL).ensureIdentity()
        let model = second.makeModel()
        let active = model.document

        model.openNoteLink(link)

        let request = try #require(model.noteLinkVaultLocation)
        #expect(request.problems.isEmpty)
        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.errorMessage == nil)
        #expect(model.document === active)
        #expect(model.vault?.rootURL == second.rootURL)
    }

    @Test("a removed Vault identity file is reported where the Vault was, and copying again asks before creating a new one")
    func removedVaultIdentityIsReported() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Idea.md")
        let model = fixture.makeModel()
        model.copyNoteLink(.file(relativePath: "Idea.md"))
        model.confirmNoteLinkCopy()
        let link = try fixture.copiedLink()
        let note = try fixture.read("Idea.md")
        try FileManager.default.removeItem(at: fixture.url(Vault.identityFileName))

        model.openNoteLink(link)

        let request = try #require(model.noteLinkVaultLocation)
        #expect(request.problems.map(\.reason) == [.identityMissing])
        #expect(request.problems.first.map { VaultLookup.isSameFolder($0.vault, Vault(rootURL: fixture.rootURL)) } == true)
        #expect(request.problems.first?.reason.explanation.contains(Vault.identityFileName) == true)
        model.cancelNoteLinkVaultLocation()
        model.copyNoteLink(.file(relativePath: "Idea.md"))
        let confirmation = try #require(model.noteLinkConfirmation)
        #expect(confirmation.createsVaultIdentity)
        #expect(!confirmation.addsNoteIdentity)
        #expect(fixture.clipboard == [link.absoluteString])
        #expect(!fixture.fileExists(Vault.identityFileName))
        #expect(try fixture.read("Idea.md") == note)
    }

    @Test("a note moved while open in a tab is followed and copied at its new place, not reported ambiguous")
    func noteMovedWhileOpenInTab() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        let model = fixture.makeModel()
        let idea = try #require(model.openExistingNote(relativePath: "Notes/Idea.md"))
        model.copyNoteLink(documentID: idea.id)
        model.confirmNoteLinkCopy()
        let link = try fixture.copiedLink()
        try FileManager.default.createDirectory(at: fixture.url("Archive"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.url("Notes/Idea.md"), to: fixture.url("Archive/Renamed.md"))
        let moved = try fixture.read("Archive/Renamed.md")

        model.openNoteLink(link)

        #expect(model.errorMessage == nil)
        #expect(model.document?.fileURL.lastPathComponent == "Renamed.md")
        model.copyNoteLink(.file(relativePath: "Archive/Renamed.md"))
        #expect(model.errorMessage == nil)
        #expect(model.noteLinkConfirmation == nil)
        #expect(fixture.clipboard == [link.absoluteString, link.absoluteString])
        #expect(try fixture.read("Archive/Renamed.md") == moved)
        #expect(!fixture.fileExists("Notes/Idea.md"))
    }

    @Test("a malformed Vault identity file is reported and kept")
    func malformedVaultIdentityIsKept() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Idea.md")
        try fixture.write("{oops", to: Vault.identityFileName)
        let model = fixture.makeModel()

        model.copyNoteLink(.file(relativePath: "Idea.md"))
        model.confirmNoteLinkCopy()

        #expect(model.errorMessage?.contains(Vault.identityFileName) == true)
        #expect(fixture.clipboard.isEmpty)
        #expect(try fixture.read(Vault.identityFileName) == "{oops")
        #expect(try fixture.read("Idea.md") == "# Idea\n")
    }

    @Test("Brain Notes offer no Copy Note Link")
    func brainNotesCannotBeCopied() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Alice\n", to: "_brain/People/Alice.md")
        try fixture.write("# Idea\n", to: "Idea.md")
        let model = fixture.makeModel()
        let alice = try #require(model.openExistingNote(relativePath: "_brain/People/Alice.md"))

        #expect(!model.canCopyNoteLink(.document(alice.id)))
        #expect(!model.canCopyNoteLink(.file(relativePath: "_brain/People/Alice.md")))
        #expect(model.canCopyNoteLink(.file(relativePath: "Idea.md")))
        model.copyNoteLink(documentID: alice.id)
        #expect(fixture.clipboard.isEmpty)
        #expect(try fixture.read("_brain/People/Alice.md") == "# Alice\n")
    }

    @Test("following a link selects the dirty tab as it is, without reloading, saving or writing")
    func followReusesDirtyTabWithStagedAttachment() throws {
        let fixture = try NoteLinkFixture()
        try fixture.write("# Idea\n", to: "Notes/Idea.md")
        try fixture.write("# Other\n", to: "Notes/Other.md")
        let model = fixture.makeModel()
        let idea = try #require(model.openExistingNote(relativePath: "Notes/Idea.md"))
        model.copyNoteLink(documentID: idea.id)
        model.confirmNoteLinkCopy()
        let link = try fixture.copiedLink()
        let saved = try fixture.read("Notes/Idea.md")
        let data = Data("image".utf8)
        let attachment = idea.stageAttachment(data: data, fileExtension: "png")
        let unsaved = idea.text + "\n\(attachment.markdown)\n"
        idea.text = unsaved
        let revision = idea.revision
        _ = model.openExistingNote(relativePath: "Notes/Other.md")
        let tabCount = model.tabSession.documents.count

        model.openNoteLink(link)

        #expect(model.errorMessage == nil)
        #expect(model.document === idea)
        #expect(model.tabSession.documents.count == tabCount)
        #expect(idea.text == unsaved)
        #expect(idea.revision == revision)
        #expect(idea.stagedAttachmentData(relativePath: attachment.relativePath) == data)
        #expect(try fixture.read("Notes/Idea.md") == saved)
        #expect(!fixture.fileExists("Notes/" + attachment.relativePath))
    }
}

final class NoteLinkFixture {
    let rootURL: URL
    var clipboard: [String] = []
    var clipboardAccepts = true
    private let defaultsSuiteName: String
    private let defaults: UserDefaults

    init(rootURL: URL? = nil) throws {
        self.rootURL = rootURL ?? FileManager.default.temporaryDirectory
            .appending(path: "NotessNoteLinkTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        defaultsSuiteName = "NotessNoteLinkTests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }

    var vault: Vault { Vault(rootURL: rootURL) }

    func url(_ relativePath: String) -> URL {
        rootURL.appending(path: relativePath, directoryHint: .notDirectory)
    }

    func write(_ text: String, to relativePath: String) throws {
        let url = url(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ relativePath: String) throws -> String {
        try String(contentsOf: url(relativePath), encoding: .utf8)
    }

    func copiedLink() throws -> URL {
        let string = try #require(clipboard.last)
        return try #require(URL(string: string))
    }

    func fileExists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: url(relativePath).path)
    }

    @MainActor
    func makeModel() -> AppModel {
        VaultLocationStore(defaults: defaults).remember(vault)
        return AppModel(
            vaultLocationStore: VaultLocationStore(defaults: defaults),
            tabRestorationStore: TabRestorationStore(defaults: defaults),
            settings: AppSettings(defaults: defaults),
            brainRunStateStore: BrainRunStateStore(
                directoryURL: rootURL.appending(path: ".test-brain-runs", directoryHint: .isDirectory)
            ),
            tagGroupStore: TagGroupStore(
                directoryURL: rootURL.appending(path: ".test-tag-groups", directoryHint: .isDirectory)
            ),
            writeToClipboard: { [weak self] string in
                guard let self, self.clipboardAccepts else { return false }
                self.clipboard.append(string)
                return true
            },
            now: { Date(timeIntervalSince1970: 1_760_765_000) }
        )
    }
}
