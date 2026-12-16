import AppKit
import NotessCore

/// Asks macOS to carry out a Local Path Link's action. Tests inject a
/// capturing opener so they never open real apps.
struct LocalPathOpener {
    let perform: @MainActor (LocalPathAction) async throws -> Void

    static let system = LocalPathOpener { action in
        let workspace = NSWorkspace.shared
        switch action.kind {
        case .openInBrowser:
            // The default browser is the app macOS uses for web pages, not
            // the app registered for local .html files (often an editor).
            guard let browser = workspace.urlForApplication(toOpen: URL(string: "https://example.com")!) else {
                throw SystemRefusal()
            }
            try await workspace.open(
                [action.url],
                withApplicationAt: browser,
                configuration: NSWorkspace.OpenConfiguration()
            )
        case .openFolder:
            guard workspace.selectFile(nil, inFileViewerRootedAtPath: action.url.path) else {
                throw SystemRefusal()
            }
        case .revealInFinder:
            guard workspace.selectFile(action.url.path, inFileViewerRootedAtPath: "") else {
                throw SystemRefusal()
            }
        }
    }

    struct SystemRefusal: LocalizedError {
        var errorDescription: String? { "akci se nepodařilo provést" }
    }
}
