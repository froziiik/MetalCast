import AppKit
import Foundation

/// Finishes recordings and stops capture before the app exits, and notes whether it exited cleanly.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once capture exists. Called on quit, whether or not the viewer window is open.
    static var prepareForTermination: (() async -> Void)?
    private static let shutdownTimeout: Duration = .seconds(10)
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        DockIcon.apply()
        CrashMonitor.shared.sessionStarted()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let prepare = Self.prepareForTermination else { return .terminateNow }
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        var replied = false
        func reply() {
            guard !replied else { return }
            replied = true
            CrashMonitor.shared.sessionEnded()
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await prepare()
            reply()
        }
        // A hung capture card must not make the app impossible to quit.
        Task {
            try? await Task.sleep(for: Self.shutdownTimeout)
            reply()
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        CrashMonitor.shared.sessionEnded()
    }
}

/// Menu-bar-only mode hides the Dock icon and app switcher entry. The viewer window still works.
@MainActor
enum DockIcon {
    private static let key = "com.metalcast.menuBarOnly.v1"

    static var isHidden: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            apply()
            // Changing policy drops focus from the window the user is in.
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    static func apply() {
        NSApp.setActivationPolicy(isHidden ? .accessory : .regular)
    }
}

/// Local-only crash awareness: a marker that survives an unclean exit, and a shortcut to the reports
/// macOS already wrote. Nothing is uploaded.
@MainActor
final class CrashMonitor {
    static let shared = CrashMonitor()
    private static let key = "com.metalcast.sessionActive.v1"
    private let defaults: UserDefaults
    private let isEnabled: Bool

    /// True when the previous session ended without a normal quit.
    private(set) var previousSessionCrashed = false

    init(
        defaults: UserDefaults = .standard,
        isEnabled: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    ) {
        self.defaults = defaults
        self.isEnabled = isEnabled
    }

    func sessionStarted() {
        guard isEnabled else { return }
        previousSessionCrashed = defaults.bool(forKey: Self.key)
        defaults.set(true, forKey: Self.key)
    }

    func sessionEnded() {
        guard isEnabled else { return }
        defaults.set(false, forKey: Self.key)
    }

    /// MetalCast crash reports written by macOS, newest first.
    static func crashReports() -> [URL] {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return files
            .filter { $0.lastPathComponent.hasPrefix("MetalCast") && $0.pathExtension == "ips" }
            .sorted { modified($0) > modified($1) }
    }
}
