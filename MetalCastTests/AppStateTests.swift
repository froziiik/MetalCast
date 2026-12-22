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

    func testNewSettingsRoundTripAndDefaults() throws {
        let legacy = try JSONDecoder().decode(RenderSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy, RenderSettings())

        var settings = RenderSettings()
        settings.hdrInputMode = .hlg
        settings.hdrToneMapping = .clip
        settings.hdrPaperWhiteNits = 250
        settings.hdrSourcePeakNits = 1_500
        settings.gameFrameRate = .fps40
        settings.rgbRange = .auto
        settings.profileAudioOutputUID = "dac"
        settings.profileCaptureMode = CaptureMode(width: 2560, height: 1440, fps: 120, pixelFormat: 0x34323076)
        XCTAssertEqual(try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(settings)), settings)
    }

    @MainActor
    func testRecommendedProfilesExist() {
        let names = Set(ProfileStore.defaultProfiles().map(\.name))
        for (fps, display) in [(30.0, 60), (60.0, 120), (60.0, 60)] {
            XCTAssertTrue(names.contains(CaptureManager.recommendation(cardMaxFPS: fps, displayHz: display).name))
        }
        XCTAssertTrue(names.isSuperset(of: ["30→60 Smooth", "HDR Cinema"]))
    }
}
