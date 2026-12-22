import XCTest
@testable import MetalCast

final class RGBRangeTests: XCTestCase {
    private func levels(from low: Int, to high: Int) -> [UInt8] {
        (0..<2_000).map { UInt8(low + ($0 * (high - low)) / 1_999) }
    }

    private func detect(_ frames: [[UInt8]], ycbcr: Bool = false) -> Bool {
        var detector = RGBRangeDetector()
        for frame in frames { detector.observe(levels: frame, isVideoRangeYCbCr: ycbcr) }
        return detector.isLimited
    }

    func testLimitedAndFullSignals() {
        XCTAssertTrue(detect(Array(repeating: levels(from: 16, to: 235), count: 30)))
        XCTAssertFalse(detect(Array(repeating: levels(from: 0, to: 255), count: 30)))
        // Correct video-range luma is full range; only a doubly limited one needs expanding.
        XCTAssertFalse(detect(Array(repeating: levels(from: 16, to: 235), count: 30), ycbcr: true))
        XCTAssertTrue(detect(Array(repeating: levels(from: 30, to: 217), count: 30), ycbcr: true))
    }

    func testAmbiguousScenesStayFullAndTrueBlackSwitchesBack() {
        XCTAssertFalse(detect(Array(repeating: levels(from: 60, to: 180), count: 200)), "Low contrast proves nothing")
        XCTAssertFalse(detect(Array(repeating: levels(from: 16, to: 235), count: 5)), "Too little evidence")
        XCTAssertFalse(detect(
            Array(repeating: levels(from: 16, to: 235), count: 30) + [levels(from: 0, to: 235)]
        ))
    }
}
