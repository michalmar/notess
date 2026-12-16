import Foundation
import Testing
@testable import NotessCore

@Suite("Local Path Link targets on this Mac")
struct LocalPathTargetTests {
    private final class TemporaryFolder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalPathTargetTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        @discardableResult
        func file(_ name: String) throws -> URL {
            let file = url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
            return file
        }

        @discardableResult
        func folder(_ name: String) throws -> URL {
            let folder = url.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
    }

    /// The action's kind and the path of the item it acts on.
    private func action(_ path: String, home: URL? = nil) throws -> Outcome {
        let action = try LocalPathTarget.action(forPath: path, homeDirectory: home ?? URL(fileURLWithPath: NSHomeDirectory()))
        return Outcome(kind: action.kind, path: action.url.path)
    }

    private struct Outcome: Equatable {
        var kind: LocalPathAction.Kind
        var path: String
    }

    @Test("HTML files open in the browser whatever the extension's case")
    func htmlFiles() throws {
        let folder = try TemporaryFolder()
        let lower = try folder.file("Plán #Praha/verze 2.html")
        let upper = try folder.file("STARÉ.HTM")
        #expect(try action(lower.path) == Outcome(kind: .openInBrowser, path: lower.path))
        #expect(try action(upper.path) == Outcome(kind: .openInBrowser, path: upper.path))
    }

    @Test("a real folder opens in Finder even when it is named like HTML")
    func folders() throws {
        let folder = try TemporaryFolder()
        let plain = try folder.folder("Moje práce")
        let html = try folder.folder("export.html")
        #expect(try action(plain.path) == Outcome(kind: .openFolder, path: plain.path))
        #expect(try action(html.path) == Outcome(kind: .openFolder, path: html.path))
    }

    @Test("other files, Markdown notes and applications are only revealed in Finder")
    func otherFiles() throws {
        let folder = try TemporaryFolder()
        let pdf = try folder.file("plán.pdf")
        let note = try folder.file("Vault/Notes/poznámka.md")
        let script = try folder.file("run.command")
        let app = try folder.folder("Nástroj.app")
        try folder.file("Nástroj.app/Contents/Info.plist")
        #expect(try action(pdf.path) == Outcome(kind: .revealInFinder, path: pdf.path))
        #expect(try action(note.path) == Outcome(kind: .revealInFinder, path: note.path))
        #expect(try action(script.path) == Outcome(kind: .revealInFinder, path: script.path))
        #expect(try action(app.path) == Outcome(kind: .revealInFinder, path: app.path))
    }

    @Test("~/ resolves in the current user's home folder")
    func homeRelative() throws {
        let home = try TemporaryFolder()
        let file = try home.file("OneDrive - Firma/a b.html")
        #expect(try action("~/OneDrive - Firma/a b.html", home: home.url) == Outcome(kind: .openInBrowser, path: file.path))
    }

    @Test("the target is evaluated when activated, not when the link was shown")
    func evaluatedOnActivation() throws {
        let folder = try TemporaryFolder()
        let target = try folder.file("cíl.html")
        #expect(try action(target.path) == Outcome(kind: .openInBrowser, path: target.path))

        try FileManager.default.removeItem(at: target)
        try folder.folder("cíl.html")
        #expect(try action(target.path) == Outcome(kind: .openFolder, path: target.path))

        try FileManager.default.removeItem(at: target)
        #expect(throws: LocalPathFailure.self) { try action(target.path) }
    }

    @Test("a missing target fails with its path and reason")
    func missingTarget() throws {
        let folder = try TemporaryFolder()
        let path = folder.url.appendingPathComponent("chybí.pdf").path
        let failure = try #require(throws: LocalPathFailure.self) { try action(path) }
        #expect(failure.path == path)
        #expect(failure.message == "Cestu „\(path)“ nelze otevřít: soubor ani složka neexistuje.")
    }

    @Test("a path on a disk that is not mounted names the disk")
    func unmountedDisk() throws {
        let disk = "NotessChybějícíDisk-\(UUID().uuidString)"
        let path = "/Volumes/\(disk)/Projekty/plán.html"
        let failure = try #require(throws: LocalPathFailure.self) { try action(path) }
        #expect(failure.message == "Cestu „\(path)“ nelze otevřít: disk „\(disk)“ není připojen.")
    }

    @Test("a target behind a denied folder fails as access denied")
    func accessDenied() throws {
        let folder = try TemporaryFolder()
        let locked = try folder.folder("zamčeno")
        let file = try folder.file("zamčeno/tajné.pdf")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let failure = try #require(throws: LocalPathFailure.self) { try action(file.path) }
        #expect(failure.message == "Cestu „\(file.path)“ nelze otevřít: přístup byl zamítnut.")
    }
}
