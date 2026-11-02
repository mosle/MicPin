import Foundation
import Observation
import ServiceManagement

@MainActor
@Observable
final class LoginItem {
    private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    private(set) var lastError: String?

    private static let initializedKey = "loginItemInitialized"

    var isEnabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    /// Turns launch-at-login on once, the first time the app runs from an Applications folder.
    /// Runs from a build directory are skipped so the login item never points at a temporary copy.
    func applyDefaultOnFirstRun() {
        guard !UserDefaults.standard.bool(forKey: Self.initializedKey), Self.isInstalled else { return }
        set(true)
        if lastError == nil { UserDefaults.standard.set(true, forKey: Self.initializedKey) }
    }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        status = SMAppService.mainApp.status
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static var isInstalled: Bool {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return parent == "/Applications" || parent == home
    }
}
