import AppKit
import Foundation
import Observation

struct BenchmarkReport: Codable, Equatable, Sendable {
    struct Environment: Codable, Equatable, Sendable {
        var appVersion: String
        var macOS: String
        var macModel: String
        var source: String
        var captureMode: String
        var inputColor: String
        var displayRefreshHz: Int
        var frameGeneration: String
        var metalFXUpscaling: Bool
    }

    var date: Date
    var durationSeconds: Double
    var environment: Environment
    var stagesMs: [String: Percentiles]
    var capturedFrames: Int
    var droppedByCapture: Int
    var droppedByDisplay: Int
    var lateFrames: Int
    var methodology: String = Self.methodology

    static let methodology = """
    captureToDisplay runs from the host-clock timestamp macOS puts on a captured frame to the time Core \
    Animation reports it on screen, for real (not interpolated) frames. It excludes the console, HDMI \
    link, time inside the capture card before that timestamp, and display panel response, so it is not \
    total input lag. captureDelivery is timestamp to app callback, cpuEncode is time spent preparing GPU \
    work, and gpu is GPU time per command buffer. lateFrames counts presentation intervals over 1.5 times \
    the median. Percentiles are nearest-rank.
    """

    init(date: Date, duration: Double, environment: Environment, recording: PerformanceRecorder.Recording) {
        self.date = date
        self.durationSeconds = duration
        self.environment = environment
        var stages: [String: Percentiles] = [:]
        for stage in PerformanceRecorder.Stage.allCases {
            stages[stage.rawValue] = Percentiles(recording.values(stage))
        }
        stagesMs = stages
        capturedFrames = recording.capturedFrames
        droppedByCapture = recording.droppedByCapture
        droppedByDisplay = recording.droppedByDisplay
        let intervals = recording.values(.presentInterval)
        let median = Percentiles(intervals).p50
        lateFrames = intervals.filter { $0 > median * 1.5 }.count
    }

    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// One JSON object per line: every raw stage sample.
    static func jsonLines(_ samples: [PerformanceRecorder.Sample]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for sample in samples {
            data.append(try encoder.encode(sample))
            data.append(0x0A)
        }
        return data
    }

    static var macModel: String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "Unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Records pipeline timings for a fixed time. Only listens: playback settings are never changed.
@MainActor
@Observable
final class BenchmarkRunner {
    private(set) var isRunning = false
    private(set) var secondsRemaining = 0
    private(set) var report: BenchmarkReport?
    private(set) var samples: [PerformanceRecorder.Sample] = []
    private(set) var message: String?
    private var task: Task<Void, Never>?

    func start(seconds: Int, capture: CaptureManager) {
        guard !isRunning else { return }
        guard capture.isRunning, let metrics = capture.renderer?.metrics else {
            message = "Start a capture signal or a test pattern first."
            return
        }
        message = nil
        report = nil
        samples = []
        isRunning = true
        secondsRemaining = seconds
        task = Task { [weak self] in
            metrics.startRecording()
            let started = ContinuousClock.now
            while !Task.isCancelled, let self, self.secondsRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                self.secondsRemaining = max(0, seconds - Int((ContinuousClock.now - started) / .seconds(1)))
            }
            let recording = metrics.stopRecording()
            guard let self else { return }
            self.isRunning = false
            guard !Task.isCancelled else { return }
            let elapsed = (ContinuousClock.now - started) / .seconds(1)
            guard !recording.values(.captureToDisplay).isEmpty else {
                self.message = "No frames reached the display. Keep the viewer window visible and try again."
                return
            }
            self.samples = recording.samples
            self.report = BenchmarkReport(
                date: Date(), duration: elapsed, environment: capture.benchmarkEnvironment(), recording: recording
            )
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Waits for a run started with `start` to finish.
    func finish() async {
        await task?.value
    }
}

/// `MetalCast --benchmark 30 [--output report.json] [--test-pattern sdr60|thirtyInSixty|hdr10]`
struct BenchmarkArguments: Equatable {
    var seconds: Int
    var output: String?
    var pattern: TestPattern?

    init?(_ arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard arguments.contains("--benchmark") else { return nil }
        seconds = min(600, max(1, value(after: "--benchmark").flatMap(Int.init) ?? 30))
        output = value(after: "--output")
        switch value(after: "--test-pattern") {
        case "sdr60": pattern = .sdr60
        case "thirtyInSixty": pattern = .thirtyInSixty
        case "hdr10": pattern = .hdr10
        default: pattern = nil
        }
    }
}
