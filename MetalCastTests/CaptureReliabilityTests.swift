import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
@testable import MetalCast

final class CaptureReliabilityTests: XCTestCase {
    private let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    private let x420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    private func mode(_ width: Int, _ height: Int, _ fps: Double, _ format: UInt32) -> CaptureMode {
        CaptureMode(width: width, height: height, fps: fps, pixelFormat: format)
    }

    func testAutomaticModePrefersSmoothMotionThenResolution() {
        // MS2130-style card: 4K only at 30 fps.
        let budget = [mode(3840, 2160, 30, nv12), mode(1920, 1080, 60, nv12), mode(1920, 1080, 30, nv12)]
        XCTAssertEqual(CaptureMode.automatic(from: budget), budget[1])

        // Elgato 4K X-style card.
        let premium = [mode(1920, 1080, 240, nv12), mode(3840, 2160, 60, nv12), mode(3840, 2160, 60, x420)]
        XCTAssertEqual(CaptureMode.automatic(from: premium), premium[1], "SDR stays on the 8-bit format")
        XCTAssertEqual(CaptureMode.automatic(from: premium, preferTenBit: true), premium[2])

        // Preferring 10-bit on an 8-bit card falls back rather than failing.
        XCTAssertEqual(CaptureMode.automatic(from: budget, preferTenBit: true), budget[1])
        XCTAssertNil(CaptureMode.automatic(from: []))
    }

    func testOfferedRatesStayInsideTheSupportedRange() {
        XCTAssertEqual(CaptureMode.offeredRates(min: 60, max: 60), [60])
        XCTAssertEqual(CaptureMode.offeredRates(min: 1, max: 120), [30, 50, 60, 120])
        XCTAssertEqual(CaptureMode.offeredRates(min: 59.94, max: 59.94), [59.94])
    }

    func testFrameRateResetIsDetected() {
        let sixty = CMTime(value: 1, timescale: 60)
        XCTAssertFalse(CaptureMode.isSameRate(CMTime(value: 1, timescale: 25), sixty), "The reset from issue #2")
        XCTAssertFalse(CaptureMode.isSameRate(CMTime(value: 1_001, timescale: 60_000), sixty), "59.94 is not 60")
        XCTAssertTrue(CaptureMode.isSameRate(CMTime(value: 166_667, timescale: 10_000_000), sixty), "UVC rounding")
        XCTAssertFalse(CaptureMode.isSameRate(.invalid, sixty))
        XCTAssertFalse(CaptureMode.isSameRate(.zero, sixty))
    }

    func testFormatSummaryShowsTheActualRate() {
        XCTAssertEqual(
            CaptureMode.summary(width: 1920, height: 1080, frameDuration: CMTime(value: 1, timescale: 25)),
            "1920×1080 · 25 fps"
        )
        XCTAssertEqual(
            CaptureMode.summary(width: 1920, height: 1080, frameDuration: CMTime(value: 166_667, timescale: 10_000_000)),
            "1920×1080 · 60 fps"
        )
        XCTAssertEqual(CaptureMode.summary(width: 1920, height: 1080, frameDuration: .invalid), "1920×1080")
    }

    @MainActor
    func testSourcesLoadWithoutTheViewerWindow() throws {
        let connected = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).devices.map(\.uniqueID)
        try XCTSkipIf(connected.isEmpty, "No camera or capture card connected")

        let manager = CaptureManager()
        XCTAssertTrue(manager.allVideoDevices.isEmpty)
        manager.loadDevicesIfNeeded()
        XCTAssertEqual(Set(manager.allVideoDevices.map(\.id)), Set(connected))
        XCTAssertFalse(manager.isRunning, "Listing sources must not start capture")
    }

    func testCaptureModeIsRememberedPerCard() throws {
        let suite = "com.metalcast.tests.modes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CaptureModeStore(defaults: defaults)
        let saved = mode(1920, 1080, 59.94, nv12)
        store.setMode(saved, forDevice: "card-a")
        XCTAssertEqual(CaptureModeStore(defaults: defaults).mode(forDevice: "card-a"), saved)
        XCTAssertNil(store.mode(forDevice: "card-b"))

        XCTAssertNotNil(CaptureMode.match(saved, in: [mode(1920, 1080, 59.9401, nv12)]))
        XCTAssertNil(CaptureMode.match(saved, in: [mode(1920, 1080, 30, nv12)]))

        store.setMode(nil, forDevice: "card-a")
        XCTAssertNil(store.mode(forDevice: "card-a"))
    }

    func testWatchdogRestartsAHungCardThenReportsSignalLost() {
        var dog = CaptureWatchdog()
        dog.sessionConfigured(at: 0, manualMode: false)
        XCTAssertEqual(dog.evaluate(now: 5, lastFrame: 4.99), .none)
        XCTAssertEqual(dog.evaluate(now: 7, lastFrame: 5), .none)

        var now = 8.1
        XCTAssertEqual(dog.evaluate(now: now, lastFrame: 5), .restart(attempt: 1))
        for attempt in 2...CaptureWatchdog.maxAttempts {
            dog.sessionConfigured(at: now, manualMode: false, isRecovery: true)
            XCTAssertEqual(dog.evaluate(now: now + 5, lastFrame: 5), .none, "Startup gets longer than a stall")
            now += 6
            XCTAssertEqual(dog.evaluate(now: now, lastFrame: 5), .restart(attempt: attempt))
        }
        dog.sessionConfigured(at: now, manualMode: false, isRecovery: true)
        now += 6
        XCTAssertEqual(dog.evaluate(now: now, lastFrame: nil), .signalLost)
        XCTAssertEqual(dog.evaluate(now: now + 60, lastFrame: nil), .none, "No endless restarts")
        XCTAssertEqual(dog.evaluate(now: now + 61, lastFrame: now + 61), .recovered)
        XCTAssertEqual(dog.evaluate(now: now + 62, lastFrame: now + 62), .none)
    }

    func testWatchdogRevertsAManualModeThatNeverShowsVideo() {
        var dog = CaptureWatchdog()
        dog.sessionConfigured(at: 10, manualMode: true)
        // A frame from before the change does not count.
        XCTAssertEqual(dog.evaluate(now: 16, lastFrame: 9.9), .revertMode)

        // A manual mode that worked and later hangs is restarted, not discarded.
        dog.sessionConfigured(at: 20, manualMode: true)
        XCTAssertEqual(dog.evaluate(now: 24, lastFrame: 20.5), .restart(attempt: 1))
    }
}
