import NotessCore

extension AppModel {
    /// Opens a Local Path Link's target through macOS, deciding what to do
    /// from the item at the path now. Failures only show an error: there is no
    /// fallback action, and the note is neither changed nor saved.
    func openLocalPath(_ path: String) async {
        let action: LocalPathAction
        do {
            action = try LocalPathTarget.action(forPath: path)
        } catch {
            errorMessage = error.message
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
