import CoreVideo
import XCTest
@testable import MetalCast

final class CadenceTests: XCTestCase {
    /// A gradient with a bright bar, unique per `content` value.
    private func signature(_ content: Int) -> FrameSignature {
        var samples = (0..<(FrameSignature.columns * FrameSignature.rows)).map {
            UInt8(40 + $0 % FrameSignature.columns / 2)
        }
        for row in 0..<FrameSignature.rows {
            for column in 0..<6 {
                samples[row * FrameSignature.columns + (content * 3 + column) % FrameSignature.columns] = 230
            }
        }
        return FrameSignature(samples: samples)
    }

    private func run(
        _ contents: [Int], captureRate: Double, setting: GameFrameRate = .auto
    ) -> (decisions: [CadenceDetector.Decision], detector: CadenceDetector) {
        var detector = CadenceDetector()
        let decisions = contents.enumerated().map { index, content in
            detector.classify(signature(content), at: Double(index) / captureRate, setting: setting)
        }
        return (decisions, detector)
    }

    func testThirtyInSixtyDropsRepeatsAndReportsGameRate() throws {
        let (decisions, detector) = run((0..<120).map { $0 / 2 }, captureRate: 60)
        XCTAssertEqual(detector.repeatCount, 2)
        XCTAssertEqual(1 / (try XCTUnwrap(detector.contentInterval(for: .auto))), 30, accuracy: 0.1)
        // Once locked (well under half a second), exactly the second copy of each frame is dropped.
        for index in 24..<120 {
            XCTAssertEqual(decisions[index], index.isMultiple(of: 2) ? .newFrame : .repeatedFrame, "frame \(index)")
        }
    }

    func testFortyInOneTwenty() {
        let (_, detector) = run((0..<180).map { $0 / 3 }, captureRate: 120)
        XCTAssertEqual(detector.repeatCount, 3)
    }

    func testNativeSixtyIsNeverDropped() {
        let (decisions, detector) = run(Array(0..<240), captureRate: 60)
        XCTAssertTrue(decisions.allSatisfy { $0 == .newFrame })
        XCTAssertNil(detector.contentInterval(for: .auto))
    }

    func testStillImageDoesNotLockAPattern() {
        let (decisions, detector) = run([Int](repeating: 7, count: 200), captureRate: 60)
        XCTAssertEqual(detector.repeatCount, 1)
        XCTAssertFalse(decisions.contains(.repeatedFrame))
    }

    func testSwitchingFromThirtyToSixtyUnlocksWithoutLosingFrames() {
        let thirty = (0..<60).map { $0 / 2 }
        let sixty = (0..<60).map { 30 + $0 }
        let (decisions, detector) = run(thirty + sixty, captureRate: 60)
        XCTAssertEqual(detector.repeatCount, 1)
        XCTAssertFalse(decisions[60...].contains(.repeatedFrame))
    }

    func testManualRateOverridesDetection() {
        // 60 fps content limited to 30: every other frame, although none repeat.
        let half = run(Array(0..<120), captureRate: 60, setting: .fps30).decisions
        XCTAssertEqual(half.filter { $0 != .repeatedFrame }.count, 60)

        // 30-in-60 content with the game declared as 60: nothing is dropped.
        let all = run((0..<120).map { $0 / 2 }, captureRate: 60, setting: .fps60).decisions
        XCTAssertFalse(all.contains(.repeatedFrame))
    }

    func testManualRateAlignsToFirstCopyOfEachFrame() {
        // Starts on the second copy, so naive every-other sampling would always be a frame late.
        let (decisions, _) = run((1..<121).map { $0 / 2 }, captureRate: 60, setting: .fps30)
        for index in 20..<120 where decisions[index] != .repeatedFrame {
            XCTAssertFalse(index.isMultiple(of: 2), "frame \(index) is a late copy")
        }
    }

    /// 60 fps input doubled on a 120 Hz display must show one interpolated and one real frame per pair,
    /// for any offset between capture arrival and display ticks and any display-link lead time.
    func testDoublingShowsEveryInterpolatedFrame() {
        for offset in [0.001, 0.004, 0.0075] {
            for lead in [0.004, 0.016, 0.025] {
                var pacing = FramePacing()
                var phases: [Float] = []
                var nextArrival = 0
                var pending = false
                for tick in 0..<240 {
                    let now = Double(tick) / 120
                    while Double(nextArrival) / 60 + offset <= now {
                        pending = pacing.recordArrival(at: Double(nextArrival) / 60 + offset)
                        nextArrival += 1
                    }
                    let time = pacing.presentationTime(target: now + lead, now: now)
                    guard pending else { continue }
                    if let phase = pacing.phase(at: time, outputRate: 120, displayRate: 120, interpolates: true) {
                        if tick >= 60 { phases.append(phase) }
                        if phase >= 1 { pending = false }
                    }
                }
                XCTAssertEqual(phases.count, 180, "offset \(offset), lead \(lead)")
                for (index, phase) in phases.enumerated() {
                    let expected: Float = index.isMultiple(of: 2) == (phases[0] < 1) ? 0.5 : 1
                    XCTAssertEqual(phase, expected, accuracy: 0.001)
                }
            }
        }
    }

    /// The measured link rate caps the target, so a 60 Hz link is never asked for 120 fps.
    func testTickRateFollowsTheDisplayLink() throws {
        for rate in [60.0, 120.0] {
            var pacing = FramePacing()
            XCTAssertNil(pacing.tickRate)
            for tick in 0..<60 {
                _ = pacing.presentationTime(target: Double(tick) / rate + 0.016, now: Double(tick) / rate)
            }
            XCTAssertEqual(try XCTUnwrap(pacing.tickRate), rate, accuracy: 0.5)
        }
    }

    func testSceneCutIsDetectedButPanIsNot() {
        let count = FrameSignature.columns * FrameSignature.rows
        let dark = FrameSignature(samples: [UInt8](repeating: 30, count: count))
        let bright = FrameSignature(samples: [UInt8](repeating: 200, count: count))
        XCTAssertTrue(bright.difference(from: dark).isSceneCut)

        // High-contrast stripes shifted sideways: large pixel change, same brightness distribution.
        func stripes(_ offset: Int) -> FrameSignature {
            FrameSignature(samples: (0..<count).map { ($0 + offset) / 8 % 2 == 0 ? 20 : 220 })
        }
        let pan = stripes(8).difference(from: stripes(0))
        XCTAssertGreaterThan(pan.mean, 0.5)
        XCTAssertFalse(pan.isSceneCut)
    }

    func testSignatureReadsRealPixelBuffers() throws {
        for (pattern, tenBit) in [(TestPattern.thirtyInSixty, false), (.hdr10, true)] {
            let pool = try XCTUnwrap(TestPatternSource.makePool(tenBit: tenBit))
            func frame(_ index: Int) throws -> FrameSignature {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                let unwrapped = try XCTUnwrap(buffer)
                TestPatternSource.draw(pattern, frame: index, into: unwrapped)
                return try XCTUnwrap(FrameSignature(pixelBuffer: unwrapped))
            }
            XCTAssertEqual(try frame(1).difference(from: try frame(0)).isDuplicate, pattern == .thirtyInSixty)
            XCTAssertFalse(try frame(2).difference(from: try frame(0)).isDuplicate)
        }
    }
}
