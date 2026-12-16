import AppKit
import Foundation
import Testing
@testable import NotessEditor
@testable import Notess
@testable import NotessCore

/// Records what macOS would be asked to do instead of opening anything.
@MainActor
final class CapturingLocalPathOpener {
    var requests: [LocalPathAction] = []
    var failure: Error?

    var opener: LocalPathOpener {
        LocalPathOpener { [self] action in
            requests.append(action)
            if let failure { throw failure }
        }
    }
}

final class LocalPathModelFixture {
    let rootURL: URL
    let targets: URL
    @MainActor let opener = CapturingLocalPathOpener()
    private let defaultsSuiteName = "NotessLocalPathTests-\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appending(path: "NotessLocalPathTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        targets = rootURL.appending(path: "targets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targets, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: rootURL.appending(path: "vault", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        defaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
    }

    deinit {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }

    func target(_ name: String, directory: Bool = false) throws -> URL {
        let url = targets.appending(path: name, directoryHint: directory ? .isDirectory : .notDirectory)
        if directory {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try Data("x".utf8).write(to: url)
        }
        return url
    }

    func writeNote(_ text: String, to relativePath: String) throws {
        let url = rootURL.appending(path: "vault/\(relativePath)", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @MainActor
    func makeModel() -> AppModel {
        let vault = Vault(rootURL: rootURL.appending(path: "vault", directoryHint: .isDirectory))
        VaultLocationStore(defaults: defaults).remember(vault)
        return AppModel(
            vaultLocationStore: VaultLocationStore(defaults: defaults),
            tabRestorationStore: TabRestorationStore(defaults: defaults),
            settings: AppSettings(defaults: defaults),
            brainRunStateStore: BrainRunStateStore(
                directoryURL: rootURL.appending(path: ".brain-runs", directoryHint: .isDirectory)
            ),
            tagGroupStore: TagGroupStore(
                directoryURL: rootURL.appending(path: ".tag-groups", directoryHint: .isDirectory)
            ),
            localPathOpener: opener.opener
        )
    }
}

@MainActor
@Suite("Opening Local Path Links through the app")
struct AppModelLocalPathTests {
    @Test("an HTML file opens in the browser, a folder in Finder, anything else is revealed")
    func actionPerKind() async throws {
        let fixture = try LocalPathModelFixture()
        let html = try fixture.target("report.html")
        let folder = try fixture.target("Projects", directory: true)
        let script = try fixture.target("run.command")
        let model = fixture.makeModel()

        await model.openLocalPath(html.path)
        await model.openLocalPath(folder.path)
        await model.openLocalPath(script.path)

        #expect(fixture.opener.requests.map(\.kind) == [.openInBrowser, .openFolder, .revealInFinder])
        #expect(fixture.opener.requests.map(\.url.path) == [html.path, folder.path, script.path])
        #expect(model.errorMessage == nil)
    }

    @Test("a missing target shows a Czech error and asks macOS for nothing")
    func missingTarget() async throws {
        let fixture = try LocalPathModelFixture()
        let model = fixture.makeModel()
        let path = fixture.targets.appending(path: "gone.pdf").path

        await model.openLocalPath(path)

        #expect(fixture.opener.requests.isEmpty)
        #expect(model.errorMessage == "Cestu „\(path)“ nelze otevřít: soubor ani složka neexistuje.")
    }

    @Test("when macOS refuses the action, the error is shown and nothing else is tried")
    func systemRefusal() async throws {
        let fixture = try LocalPathModelFixture()
        let html = try fixture.target("page.htm")
        fixture.opener.failure = CocoaError(.fileReadUnknown)
        let model = fixture.makeModel()

        await model.openLocalPath(html.path)

        #expect(fixture.opener.requests.map(\.kind) == [.openInBrowser])
        let message = try #require(model.errorMessage)
        #expect(message.hasPrefix("Cestu „\(html.path)“ nelze otevřít: macOS akci odmítl"))
    }

    @Test("Command-clicking a path typed into an unsaved note asks macOS once without saving")
    func editorClickEndToEnd() async throws {
        let fixture = try LocalPathModelFixture()
        let report = try fixture.target("Zpráva 2026.html")
        let saved = "# Plán\n"
        try fixture.writeNote(saved, to: "Notes/Plan.md")
        let model = fixture.makeModel()
        let document = try #require(model.openExistingNote(relativePath: "Notes/Plan.md"))
        let text = saved + "\nVýstup: „\(report.path)“\n"
        document.text = text
        try #require(document.hasUnsavedChanges)

        let scrollView = MarkdownTextViewFactory.makeScrollView()
        let textView = scrollView.documentView as! MarkdownTextView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = scrollView
        scrollView.frame = window.contentLayoutRect
        textView.string = document.text
        textView.onOpenLocalPath = { link in Task { await model.openLocalPath(link.path) } }
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let selection = NSRange(location: 2, length: 4)
        textView.setSelectedRange(selection)

        let range = (textView.string as NSString).range(of: "Zpráva")
        let screenRect = textView.firstRect(forCharacterRange: range, actualRange: nil)
        let point = window.convertFromScreen(screenRect)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: point.midX, y: point.midY),
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        textView.mouseDown(with: click)

        let deadline = ContinuousClock.now + .seconds(5)
        while fixture.opener.requests.isEmpty {
            try #require(ContinuousClock.now < deadline, "timed out")
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.opener.requests == [LocalPathAction(kind: .openInBrowser, url: URL(fileURLWithPath: report.path))])
        #expect(textView.string == text)
        #expect(textView.selectedRange() == selection)
        #expect(document.text == text)
        #expect(document.hasUnsavedChanges)
        let onDisk = try String(
            contentsOf: fixture.rootURL.appending(path: "vault/Notes/Plan.md"),
            encoding: .utf8
        )
        #expect(onDisk == saved)
        #expect(model.errorMessage == nil)
    }
}
