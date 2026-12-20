import AppKit
import Foundation
import Observation
import ServiceManagement

/// Wraps `SMAppService.mainApp` so MetalCast can launch at login.
@MainActor
@Observable
final class LaunchAtLoginManager {
    /// True when the login item is registered (including when it still needs approval).
    private(set) var isEnabled = false
    /// True when macOS registered the login item but the user must approve it in System Settings.
    private(set) var requiresApproval = false
    private(set) var errorMessage: String?

    init() {
        refresh()
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        requiresApproval = status == .requiresApproval
        isEnabled = status == .enabled || status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }

    func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
