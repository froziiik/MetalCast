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

    func testReportExport() throws {
        let environment = BenchmarkReport.Environment(
            appVersion: "1.1.4 (7)", macOS: "Version 26", macModel: "Mac14,9", source: "Card",
            captureMode: "1920×1080 · 60 fps", inputColor: "8-bit SDR", displayRefreshHz: 120,
            frameGeneration: "Off", metalFXUpscaling: true
        )
        let samples = [
            PerformanceRecorder.Sample(stage: "gpu", ms: 1.5), .init(stage: "captureToDisplay", ms: 14)
        ]
        let report = BenchmarkReport(
            date: Date(timeIntervalSince1970: 0), duration: 30, environment: environment,
            recording: .init(samples: samples, capturedFrames: 1, droppedByCapture: 0, droppedByDisplay: 0)
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(BenchmarkReport.self, from: try report.jsonData()), report)
        XCTAssertEqual(report.stagesMs["captureToDisplay"]?.p50, 14)

        let lines = String(decoding: try BenchmarkReport.jsonLines(samples), as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines, [#"{"ms":1.5,"stage":"gpu"}"#, #"{"ms":14,"stage":"captureToDisplay"}"#])
    }

    func testCommandLineArguments() throws {
        XCTAssertNil(BenchmarkArguments(["MetalCast"]))
        let arguments = try XCTUnwrap(BenchmarkArguments(
            ["MetalCast", "--benchmark", "10", "--output", "/tmp/r.json", "--test-pattern", "hdr10"]
        ))
        XCTAssertEqual(arguments.seconds, 10)
        XCTAssertEqual(arguments.output, "/tmp/r.json")
        XCTAssertEqual(arguments.pattern, .hdr10)
        XCTAssertEqual(BenchmarkArguments(["MetalCast", "--benchmark"])?.seconds, 30)
    }
}
