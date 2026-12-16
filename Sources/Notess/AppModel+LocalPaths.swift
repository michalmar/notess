import NotessCore

extension AppModel {
    /// Opens a Local Path Link's target through macOS, deciding what to do
    /// from the item at the path now. Failures only show an error: there is no
    /// fallback action, and the note is neither changed nor saved.
    func openLocalPath(_ path: String) async {
        // The target check can stall on an unresponsive network or cloud
        // volume, so it runs off the main actor to keep the window responsive.
        let resolution = await Task.detached {
            Result { () throws(LocalPathFailure) in try LocalPathTarget.action(forPath: path) }
        }.value
        let action: LocalPathAction
        switch resolution {
        case .success(let resolved):
            action = resolved
        case .failure(let failure):
            errorMessage = failure.message
            return
        }
        do {
            try await localPathOpener.perform(action)
        } catch {
            let failure = LocalPathFailure(path: path, reason: "macOS akci odmítl (\(error.localizedDescription))")
            errorMessage = failure.message
        }
    }
}
