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
}
