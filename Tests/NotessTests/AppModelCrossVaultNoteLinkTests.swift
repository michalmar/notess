import Foundation
import Testing
@testable import Notess
@testable import NotessCore

@MainActor
@Suite("Note Links across Vaults")
struct AppModelCrossVaultNoteLinkTests {
    @Test("a link into another known Vault asks first, and switching opens its note after a restart")
    func switchToKnownVaultAfterRestart() throws {
        let fixture = try CrossVaultFixture()
        let home = try fixture.makeVault("Home")
        let work = try fixture.makeVault("Work")
        try fixture.write("# Idea\n", to: "Notes/Idea.md", in: home)
        let link = try fixture.copyLink(to: "Notes/Idea.md", in: home)
        let idea = try fixture.read("Notes/Idea.md", in: home)
        try fixture.write("# Plan\n", to: "Plan.md", in: work)
        fixture.makeModel(opening: home).chooseVault(at: work)

        let model = fixture.makeModel(opening: work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        model.openNoteLink(link)

        let request = try #require(model.noteLinkVaultSwitch)
        #expect(request.vault.rootURL == home)
        #expect(!request.hasUnsavedChanges)
        #expect(model.vault?.rootURL == work)
        #expect(model.document === plan)
        #expect(model.errorMessage == nil)

        model.confirmNoteLinkVaultSwitch(try #require(model.noteLinkVaultSwitch), .switchVault)

        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.errorMessage == nil)
        #expect(model.vault?.rootURL == home)
        #expect(model.document?.fileURL.lastPathComponent == "Idea.md")
        #expect(try fixture.read("Notes/Idea.md", in: home) == idea)
        #expect(!fixture.fileExists(Vault.identityFileName, in: work))
    }

    @Test("cancelling the switch keeps the open Vault, its tabs and unsaved edits, and writes nothing")
    func cancelKeepsWorkingContext() throws {
        let setup = try TwoVaults()
        let model = setup.fixture.makeModel(opening: setup.work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        plan.text = "# Plan\n\nUnsaved\n"

        model.openNoteLink(setup.link)
        let request = try #require(model.noteLinkVaultSwitch)
        #expect(request.hasUnsavedChanges)
        #expect(!request.stopsAgentOperation)
        model.cancelNoteLinkVaultSwitch()

        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.vault?.rootURL == setup.work)
        #expect(model.document === plan)
        #expect(plan.text == "# Plan\n\nUnsaved\n")
        try setup.expectFilesUntouched()
    }

    @Test("edits made while the switch is being confirmed are never dropped unasked")
    func editsWhileAskingAreAskedAbout() throws {
        let setup = try TwoVaults()
        let model = setup.fixture.makeModel(opening: setup.work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        model.openNoteLink(setup.link)
        #expect(model.noteLinkVaultSwitch?.hasUnsavedChanges == false)
        plan.text = "# Plan\n\nTyped meanwhile\n"
        let asked = try #require(model.noteLinkVaultSwitch)

        model.confirmNoteLinkVaultSwitch(asked, .switchVault)
        // The dismissed dialog must not dismiss the question asked again.
        model.cancelNoteLinkVaultSwitch(asked.id)

        #expect(model.noteLinkVaultSwitch?.hasUnsavedChanges == true)
        #expect(model.vault?.rootURL == setup.work)
        #expect(plan.text == "# Plan\n\nTyped meanwhile\n")
        try setup.expectFilesUntouched()
    }

    @Test("save and switch saves the unsaved edits, then opens the linked note")
    func saveAndSwitch() throws {
        let setup = try TwoVaults()
        let model = setup.fixture.makeModel(opening: setup.work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        plan.text = "# Plan\n\nKeep me\n"
        model.openNoteLink(setup.link)

        model.confirmNoteLinkVaultSwitch(try #require(model.noteLinkVaultSwitch), .saveAndSwitch)

        #expect(try setup.fixture.read("Plan.md", in: setup.work) == "# Plan\n\nKeep me\n")
        #expect(model.vault?.rootURL == setup.home)
        #expect(model.document?.fileURL.lastPathComponent == "Idea.md")
        #expect(model.errorMessage == nil)
    }

    @Test("discard and switch leaves the saved file as it was, then opens the linked note")
    func discardAndSwitch() throws {
        let setup = try TwoVaults()
        let model = setup.fixture.makeModel(opening: setup.work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        plan.text = "# Plan\n\nThrow away\n"
        model.openNoteLink(setup.link)

        model.confirmNoteLinkVaultSwitch(try #require(model.noteLinkVaultSwitch), .discardAndSwitch)

        #expect(try setup.fixture.read("Plan.md", in: setup.work) == "# Plan\n")
        #expect(model.vault?.rootURL == setup.home)
        #expect(model.document?.fileURL.lastPathComponent == "Idea.md")
    }

    @Test("a save that fails keeps the open Vault and the user's text instead of switching")
    func failedSaveKeepsContext() throws {
        let setup = try TwoVaults()
        let model = setup.fixture.makeModel(opening: setup.work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        plan.text = "# Plan\n\nMine\n"
        model.openNoteLink(setup.link)
        try setup.fixture.write("# Plan\n\nTheirs\n", to: "Plan.md", in: setup.work)

        model.confirmNoteLinkVaultSwitch(try #require(model.noteLinkVaultSwitch), .saveAndSwitch)

        #expect(model.vault?.rootURL == setup.work)
        #expect(model.document === plan)
        #expect(plan.text == "# Plan\n\nMine\n")
        #expect(try setup.fixture.read("Plan.md", in: setup.work) == "# Plan\n\nTheirs\n")
    }

    @Test("a running Brain Run is named before switching, kept on cancel and stopped by the switch")
    func runningBrainRunIsStoppedOnlyBySwitching() async throws {
        let setup = try TwoVaults()
        let runner = HoldingRunner()
        setup.fixture.runner = runner
        let model = setup.fixture.makeModel(opening: setup.work)
        model.startBrainRun()
        try await waitUntil { runner.started }

        model.openNoteLink(setup.link)
        #expect(model.noteLinkVaultSwitch?.stopsAgentOperation == true)
        model.cancelNoteLinkVaultSwitch()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.isAgentOperationActive)
        #expect(!runner.cancelled)

        model.openNoteLink(setup.link)
        model.confirmNoteLinkVaultSwitch(try #require(model.noteLinkVaultSwitch), .switchVault)

        #expect(model.vault?.rootURL == setup.home)
        #expect(model.document?.fileURL.lastPathComponent == "Idea.md")
        try await waitUntil { runner.cancelled }
    }

    @Test("a Brain Run started while asking is warned about before switching stops it")
    func brainRunStartedWhileAskingIsAskedAbout() async throws {
        let setup = try TwoVaults()
        let runner = HoldingRunner()
        setup.fixture.runner = runner
        let model = setup.fixture.makeModel(opening: setup.work)
        model.openNoteLink(setup.link)
        let request = try #require(model.noteLinkVaultSwitch)
        #expect(!request.stopsAgentOperation)

        model.startBrainRun()
        try await waitUntil { runner.started }
        model.confirmNoteLinkVaultSwitch(request, .switchVault)

        #expect(model.vault?.rootURL == setup.work)
        #expect(model.noteLinkVaultSwitch?.stopsAgentOperation == true)
        #expect(model.isAgentOperationActive)
        model.cancelBrainRun()
        try await waitUntil { runner.cancelled }
    }

    @Test("with no Vault open, a link to a known Vault opens it without asking")
    func noOpenVaultSwitchesDirectly() throws {
        let setup = try TwoVaults()
        try FileManager.default.removeItem(at: setup.work)
        let model = setup.fixture.makeModel()
        #expect(model.vault == nil)

        model.openNoteLink(setup.link)

        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.vault?.rootURL == setup.home)
        #expect(model.document?.fileURL.lastPathComponent == "Idea.md")
    }

    @Test("a moved Vault is located explicitly, verified by its identity, and found directly after a restart")
    func movedVaultIsRelocated() throws {
        let setup = try TwoVaults()
        let fixture = setup.fixture
        let moved = fixture.folder("Moved Home")
        try FileManager.default.moveItem(at: setup.home, to: moved)
        let model = fixture.makeModel(opening: setup.work)

        model.openNoteLink(setup.link)

        let request = try #require(model.noteLinkVaultLocation)
        #expect(request.problems.map(\.reason) == [.folderMissing])
        #expect(request.problems.map(\.vault.rootURL) == [setup.home])
        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.vault?.rootURL == setup.work)

        model.locateNoteLinkVault(request, at: moved)

        let switchRequest = try #require(model.noteLinkVaultSwitch)
        #expect(switchRequest.vault.rootURL == moved)
        model.confirmNoteLinkVaultSwitch(switchRequest, .switchVault)
        #expect(model.vault?.rootURL == moved)
        #expect(model.document?.fileURL.lastPathComponent == "Idea.md")
        #expect(try fixture.read("Notes/Idea.md", in: moved) == setup.idea)

        let relaunched = fixture.makeModel(opening: setup.work)
        relaunched.openNoteLink(setup.link)
        #expect(relaunched.noteLinkVaultLocation == nil)
        let relaunchedSwitch = try #require(relaunched.noteLinkVaultSwitch)
        #expect(relaunchedSwitch.vault.rootURL == moved)
        relaunched.confirmNoteLinkVaultSwitch(relaunchedSwitch, .switchVault)
        #expect(relaunched.vault?.rootURL == moved)
        #expect(relaunched.document?.fileURL.lastPathComponent == "Idea.md")
    }

    @Test(
        "a located folder without the link's Vault Identity is refused and left unchanged",
        arguments: [
            ("Empty", nil, "nemá soubor"),
            ("Broken", "{", "poškozený"),
            ("Stranger", #"{"id":"0B1C6F7E-2D11-4E70-9A57-3B5B2B6C9E10","version":1}"#, "jiný Vault"),
        ] as [(String, String?, String)]
    )
    func wrongFolderIsRefused(name: String, identity: String?, reason: String) throws {
        let setup = try TwoVaults()
        let fixture = setup.fixture
        try FileManager.default.moveItem(at: setup.home, to: fixture.folder("Moved Home"))
        let wrong = try fixture.makeVault(name)
        if let identity { try fixture.write(identity, to: Vault.identityFileName, in: wrong) }
        let model = fixture.makeModel(opening: setup.work)
        model.openNoteLink(setup.link)

        model.locateNoteLinkVault(try #require(model.noteLinkVaultLocation), at: wrong)

        #expect(model.errorMessage?.contains(reason) == true)
        #expect(model.errorMessage?.contains("Notess ji nepoužil") == true)
        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.vault?.rootURL == setup.work)
        #expect(fixture.fileExists(Vault.identityFileName, in: wrong) == (identity != nil))
        if let identity { #expect(try fixture.read(Vault.identityFileName, in: wrong) == identity) }
        let relaunched = fixture.makeModel(opening: setup.work)
        relaunched.openNoteLink(setup.link)
        #expect(relaunched.noteLinkVaultLocation?.problems.map(\.reason) == [.folderMissing])
    }

    @Test("accessible copies of the linked Vault are reported as ambiguous instead of guessing one")
    func vaultCopiesAreAmbiguous() throws {
        let setup = try TwoVaults()
        let fixture = setup.fixture
        let copy = fixture.folder("Home copy")
        try FileManager.default.copyItem(at: setup.home, to: copy)
        fixture.makeModel(opening: copy).chooseVault(at: setup.work)
        let model = fixture.makeModel(opening: setup.work)

        model.openNoteLink(setup.link)

        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.noteLinkVaultLocation == nil)
        #expect(model.vault?.rootURL == setup.work)
        let message = try #require(model.errorMessage)
        #expect(message.contains(setup.home.lastPathComponent))
        #expect(message.contains(copy.lastPathComponent))
        #expect(try fixture.read(Vault.identityFileName, in: copy) == fixture.read(Vault.identityFileName, in: setup.home))
    }

    @Test("copying a link is refused while an accessible copy of the Vault claims the same identity")
    func copyFromAmbiguousVault() throws {
        let setup = try TwoVaults()
        let fixture = setup.fixture
        let copy = fixture.folder("Home copy")
        try FileManager.default.copyItem(at: setup.home, to: copy)
        fixture.makeModel(opening: copy).chooseVault(at: setup.home)
        let model = fixture.makeModel(opening: setup.home)
        let clipboard = fixture.clipboard

        model.copyNoteLink(.file(relativePath: "Notes/Idea.md"))
        model.confirmNoteLinkCopy()

        #expect(fixture.clipboard == clipboard)
        let message = try #require(model.errorMessage)
        #expect(message.contains(copy.lastPathComponent))
        #expect(try fixture.read("Notes/Idea.md", in: setup.home) == setup.idea)
    }

    @Test("a link to a note missing from the other Vault is reported without switching")
    func missingNoteInOtherVault() throws {
        let setup = try TwoVaults()
        try FileManager.default.removeItem(at: setup.home.appending(path: "Notes/Idea.md"))
        let model = setup.fixture.makeModel(opening: setup.work)

        model.openNoteLink(setup.link)

        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.vault?.rootURL == setup.work)
        #expect(model.errorMessage?.contains("ve Vaultu není") == true)
    }

    @Test("a heading missing from the other Vault's note is reported before asking to switch")
    func missingHeadingInOtherVault() throws {
        let fixture = try CrossVaultFixture()
        let home = try fixture.makeVault("Home")
        let work = try fixture.makeVault("Work")
        try fixture.write("# Idea\n\n## Target\nbody\n", to: "Idea.md", in: home)
        try fixture.write("# Plan\n", to: "Plan.md", in: work)
        let first = fixture.makeModel(opening: home)
        let note = try #require(first.openExistingNote(relativePath: "Idea.md"))
        let range = try #require(HeadingSection.split(note.text).last?.headingRange)
        first.copyHeadingLink(documentID: note.id, headingRange: range)
        first.confirmNoteLinkCopy()
        let copied = try #require(fixture.clipboard.last)
        let link = try #require(URL(string: copied))
        first.chooseVault(at: work)
        let withoutHeading = try fixture.read("Idea.md", in: home)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("## Target") }
            .joined(separator: "\n")
        try fixture.write(withoutHeading, to: "Idea.md", in: home)
        let model = fixture.makeModel(opening: work)
        let plan = try #require(model.openExistingNote(relativePath: "Plan.md"))
        plan.text += "unsaved\n"

        model.openNoteLink(link)

        #expect(model.noteLinkVaultSwitch == nil)
        #expect(model.vault?.rootURL == work)
        #expect(model.document === plan)
        #expect(plan.text == "# Plan\nunsaved\n")
        #expect(model.errorMessage?.contains(HeadingIdentity.Failure.missing.localizedDescription) == true)
        #expect(try fixture.read("Idea.md", in: home) == withoutHeading)
    }
}

/// Home holds a linked note; Work, chosen last, holds Plan.md.
@MainActor
private struct TwoVaults {
    let fixture: CrossVaultFixture
    let home: URL
    let work: URL
    let link: URL
    let idea: String

    init() throws {
        fixture = try CrossVaultFixture()
        home = try fixture.makeVault("Home")
        work = try fixture.makeVault("Work")
        try fixture.write("# Idea\n", to: "Notes/Idea.md", in: home)
        link = try fixture.copyLink(to: "Notes/Idea.md", in: home)
        idea = try fixture.read("Notes/Idea.md", in: home)
        try fixture.write("# Plan\n", to: "Plan.md", in: work)
        fixture.makeModel(opening: home).chooseVault(at: work)
    }

    func expectFilesUntouched() throws {
        #expect(try fixture.read("Notes/Idea.md", in: home) == idea)
        #expect(try fixture.read("Plan.md", in: work) == "# Plan\n")
        #expect(!fixture.fileExists(Vault.identityFileName, in: work))
    }
}

/// Stands in for Copilot CLI: runs until cancelled.
private final class HoldingRunner: BrainRunProcessRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var didStart = false
    private var didCancel = false

    var started: Bool { lock.withLock { didStart } }
    var cancelled: Bool { lock.withLock { didCancel } }

    func run(_ command: BrainRunCommand, output: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        lock.withLock { didStart = true }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        lock.withLock { didCancel = true }
        throw CancellationError()
    }
}


/// Several real Vaults in one temporary folder, sharing one isolated set of
/// preferences as the app's Vaults share the user's.
final class CrossVaultFixture {
    let baseURL: URL
    var clipboard: [String] = []
    var runner: any BrainRunProcessRunner = SystemProcessRunner()
    private let defaultsSuiteName = "NotessCrossVaultTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        baseURL = FileManager.default.temporaryDirectory
            .appending(path: "NotessCrossVaultTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        defaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: baseURL)
    }

    func makeVault(_ name: String) throws -> URL {
        let url = folder(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func folder(_ name: String) -> URL {
        Vault(rootURL: baseURL.appending(path: name, directoryHint: .isDirectory)).rootURL
    }

    func write(_ text: String, to relativePath: String, in vault: URL) throws {
        let url = vault.appending(path: relativePath, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ relativePath: String, in vault: URL) throws -> String {
        try String(contentsOf: vault.appending(path: relativePath, directoryHint: .notDirectory), encoding: .utf8)
    }

    func fileExists(_ relativePath: String, in vault: URL) -> Bool {
        FileManager.default.fileExists(atPath: vault.appending(path: relativePath, directoryHint: .notDirectory).path)
    }

    /// Copies a link to a saved note with Notess itself, confirming the identity save.
    @MainActor
    func copyLink(to relativePath: String, in vault: URL) throws -> URL {
        let model = makeModel(opening: vault)
        model.copyNoteLink(.file(relativePath: relativePath))
        model.confirmNoteLinkCopy()
        try #require(model.errorMessage == nil)
        let copied = try #require(clipboard.last)
        return try #require(URL(string: copied))
    }

    /// A launch of Notess that reopens `vault`, or the last chosen Vault when nil.
    @MainActor
    func makeModel(opening vault: URL? = nil) -> AppModel {
        if let vault {
            VaultLocationStore(defaults: defaults).remember(Vault(rootURL: vault))
        }
        let settings = AppSettings(defaults: defaults)
        settings.copilotCLIPath = "/bin/sh"
        let stateURL = baseURL.appending(path: ".state", directoryHint: .isDirectory)
        return AppModel(
            vaultLocationStore: VaultLocationStore(defaults: defaults),
            tabRestorationStore: TabRestorationStore(defaults: defaults),
            settings: settings,
            brainRunStateStore: BrainRunStateStore(directoryURL: stateURL.appending(path: "runs")),
            brainRunProcessRunner: runner,
            tagGroupStore: TagGroupStore(directoryURL: stateURL.appending(path: "tags")),
            brainConversationStore: BrainConversationStore(directoryURL: stateURL.appending(path: "conversations")),
            writeToClipboard: { [weak self] string in
                self?.clipboard.append(string)
                return true
            },
            now: { Date(timeIntervalSince1970: 1_760_765_000) }
        )
    }
}
