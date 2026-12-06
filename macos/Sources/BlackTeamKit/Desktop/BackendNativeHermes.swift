#if os(macOS)
import Foundation

extension Backend {
    /// Enables the shared runner for a signed app bundle that includes its Hermes resources.
    public func configureNativeHermes(resources: URL?) {
        guard let resources else { return }
        let scripts = resources.appendingPathComponent("scripts", isDirectory: true)
        let companion = resources.appendingPathComponent("plugins/companion-tools", isDirectory: true)
        let required = [scripts.appendingPathComponent(HermesRunner.runnerName),
                        companion.appendingPathComponent("plugin.yaml"), companion.appendingPathComponent("__init__.py")]
        guard required.allSatisfy({ (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else { return }
        configureDesktop(DesktopOptions(scripts: scripts.path))
    }

    /// Checks the bundled runner and the user's installed Hermes without creating an integration or starting a process.
    public var nativeHermesAvailable: Bool {
        guard desktopScripts != nil, let settings = try? integrations.read().hermes else { return false }
        return installedNativeHermes(settings: settings) != nil
    }

    func installedNativeHermes(settings: HermesSettings) -> HermesInstall? {
        inspectHermes(source: settings.source, python: settings.python)
            ?? inspectHermes(source: home + "/.hermes/hermes-agent")
    }

    /// Called when the person selects Hermes in the native Code UI. Keep the existing engine default and tool choices.
    public func enableInstalledHermesForNative() async throws {
        try await exclusive {
            guard desktopScripts != nil else { throw BlackTeamError("This build does not include the Hermes runner.") }
            let settings = try integrations.read().hermes
            guard let install = installedNativeHermes(settings: settings) else {
                throw BlackTeamError("Black Team could not find the installed Hermes Agent and its Python environment.")
            }
            if settings.enabled && settings.source == install.source && settings.python == install.python { return }
            try connectHermes(store: integrations, install: install)
            changed()
        }
    }
}
#endif
