import XCTest
@testable import MetalCast

final class CadenceTests: XCTestCase {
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
}
