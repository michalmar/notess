import Foundation

/// What macOS should do with a Local Path Link's target.
public struct LocalPathAction: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// An `.html` or `.htm` file, opened in the default web browser.
        case openInBrowser
        /// A real folder (not a package), opened in Finder.
        case openFolder
        /// Any other item, including notes, executables and applications:
        /// only selected in Finder, never opened or launched.
        case revealInFinder
    }

    public let kind: Kind
    /// The item the link names now, `~/` expanded.
    public let url: URL

    public init(kind: Kind, url: URL) {
        self.kind = kind
        self.url = url
    }
}

/// Why a Local Path Link could not be opened; shown to the user in Czech.
public struct LocalPathFailure: Error, Hashable, Sendable {
    /// The path as written in the note.
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }

    public var message: String { "Cestu „\(path)“ nelze otevřít: \(reason)." }
}

/// Decides what a Local Path Link opens from the item at its path when it is
/// activated, never earlier: replacing the item changes the action, and a
/// missing item fails without any fallback.
public enum LocalPathTarget {
    public static func action(
        forPath path: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws(LocalPathFailure) -> LocalPathAction {
        let url = LocalPathLink.fileURL(forPath: path, homeDirectory: homeDirectory)
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw LocalPathFailure(path: path, reason: reason(errno: errno, url: url))
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
            return LocalPathAction(kind: isPackage ? .revealInFinder : .openFolder, url: url)
        }
        let isHTML = ["html", "htm"].contains(url.pathExtension.lowercased())
        return LocalPathAction(kind: isHTML ? .openInBrowser : .revealInFinder, url: url)
    }

    private static func reason(errno code: Int32, url: URL) -> String {
        switch code {
        case ENOENT, ENOTDIR:
            let components = url.pathComponents
            if components.count > 2, components[1] == "Volumes",
               !FileManager.default.fileExists(atPath: "/Volumes/\(components[2])") {
                return "disk „\(components[2])“ není připojen"
            }
            return "soubor ani složka neexistuje"
        case EACCES, EPERM:
            return "přístup byl zamítnut"
        default:
            return String(cString: strerror(code))
        }
    }
}
