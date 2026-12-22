import XCTest
@testable import MetalCast

final class BenchmarkTests: XCTestCase {
    func testPercentilesUseNearestRank() {
        let stats = Percentiles((1...100).map(Double.init).shuffled())
        XCTAssertEqual(stats.p50, 50)
        XCTAssertEqual(stats.p95, 95)
        XCTAssertEqual(stats.p99, 99)
        XCTAssertEqual(stats.max, 100)
        XCTAssertEqual(Percentiles([]).count, 0)
    }

    func testRecorderMeasuresOnlyWhileRecordingAndCountsStutters() {
        let recorder = PerformanceRecorder()
        recorder.recordGPU(milliseconds: 5)
        recorder.startRecording()
        for index in 0..<60 {
            // One 50 ms hitch in otherwise steady 60 Hz output.
            let time = 100 + Double(index) / 60 + (index >= 30 ? 2.0 / 60 : 0)
            recorder.recordPresentation(at: time, timing: FrameTiming(captured: time - 0.012, arrived: time - 0.010))
        }
        recorder.recordPresentation(at: 0, timing: nil)
        recorder.recordCaptureDrop()
        let recording = recorder.stopRecording()

        XCTAssertTrue(recording.values(.gpu).isEmpty, "Samples before recording are ignored")
        XCTAssertEqual(Percentiles(recording.values(.captureToDisplay)).p50, 12, accuracy: 0.01)
        XCTAssertEqual(Percentiles(recording.values(.captureDelivery)).p50, 2, accuracy: 0.01)
        XCTAssertEqual(recording.droppedByDisplay, 1)
        XCTAssertEqual(recording.droppedByCapture, 1)
        XCTAssertEqual(recorder.pacingSummary().stutters, 1)

        recorder.recordGPU(milliseconds: 5)
        recorder.startRecording()
        XCTAssertTrue(recorder.stopRecording().samples.isEmpty)
    }
}
