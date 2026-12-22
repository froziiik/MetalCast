import XCTest
@testable import MetalCast

final class AppStateTests: XCTestCase {
    @MainActor
    func testCrashMonitorFlagsOnlyUncleanExits() throws {
        let suite = "com.metalcast.tests.crash.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = CrashMonitor(defaults: defaults, isEnabled: true)
        first.sessionStarted()
        XCTAssertFalse(first.previousSessionCrashed)
        first.sessionEnded()

        let second = CrashMonitor(defaults: defaults, isEnabled: true)
        second.sessionStarted()
        XCTAssertFalse(second.previousSessionCrashed)

        let afterCrash = CrashMonitor(defaults: defaults, isEnabled: true)
        afterCrash.sessionStarted()
        XCTAssertTrue(afterCrash.previousSessionCrashed)
    }

    func testHUDSettingsFromOlderVersionsKeepUserChoices() throws {
        let old = Data(#"{"isVisible":true,"showFPS":false,"showResolution":true,"showLatency":true,"showGPUTime":true,"showFrameTimeGraph":false,"corner":"Bottom Right"}"#.utf8)
        let hud = try JSONDecoder().decode(HUDSettings.self, from: old)
        XCTAssertTrue(hud.isVisible)
        XCTAssertFalse(hud.showFPS)
        XCTAssertEqual(hud.corner, .bottomRight)
        XCTAssertFalse(hud.showPacing)
    }
}
