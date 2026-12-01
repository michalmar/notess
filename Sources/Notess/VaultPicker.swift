import AppKit
import NotessCore

@MainActor
enum VaultPicker {
    /// Asks the user for the Vault folder; nil if cancelled.
    static func chooseFolder() -> URL? {
        runPanel(
            title: "Vyberte složku Vaultu",
            message: "Vault je složka, ve které Notess ukládá všechny poznámky jako Markdown soubory.",
            prompt: "Použít jako Vault",
            canCreateDirectories: true
        )
    }

    /// Asks the user where a Note Link's Vault is now; nil if cancelled.
    static func locateFolder(for request: NoteLinkVaultLocation) -> URL? {
        runPanel(
            title: "Najděte Vault odkazu",
            message: "Vyberte složku Vaultu, do kterého odkaz vede. Notess ji použije, jen pokud obsahuje "
                + "identitu tohoto Vaultu (\(Vault.identityFileName)).",
            prompt: "Použít tento Vault",
            canCreateDirectories: false,
            directory: request.problems.first?.vault.rootURL.deletingLastPathComponent()
        )
    }

    private static func runPanel(
        title: String,
        message: String,
        prompt: String,
        canCreateDirectories: Bool,
        directory: URL? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = canCreateDirectories
        panel.allowsMultipleSelection = false
        if let directory { panel.directoryURL = directory }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
