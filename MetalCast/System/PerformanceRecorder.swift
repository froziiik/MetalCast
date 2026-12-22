import Foundation
import Metal
import QuartzCore
import os

/// Host-clock times for one captured frame.
struct FrameTiming: Sendable {
    /// When macOS timestamped the frame.
    var captured: Double
    /// When MetalCast received it.
    var arrived: Double
}

struct PacingSummary: Equatable, Sendable {
    var p95IntervalMs: Double = 0
    /// Presentations in the last ~120 that took over 1.5x the typical interval.
    var stutters: Int = 0
}

struct Percentiles: Codable, Equatable, Sendable {
    var count: Int
    var mean: Double
    var p50: Double
    var p95: Double
    var p99: Double
    var max: Double

    /// Nearest-rank percentiles.
    init(_ values: [Double]) {
        let sorted = values.sorted()
        func rank(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[min(sorted.count - 1, Swift.max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))]
        }
        count = sorted.count
        mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        p50 = rank(0.50)
        p95 = rank(0.95)
        p99 = rank(0.99)
        max = sorted.last ?? 0
    }
}

/// Collects presentation timing for the HUD, plus full samples while a benchmark is recording.
final class PerformanceRecorder: @unchecked Sendable {
    struct Sample: Codable, Equatable, Sendable {
        var stage: String
        var ms: Double
    }

    private struct State {
        var lastPresented: Double?
        var recentIntervals: [Double] = []
        var isRecording = false
        var samples: [Sample] = []
        var capturedFrames = 0
        var droppedByCapture = 0
        var droppedByDisplay = 0
    }

    struct Recording: Sendable {
        var samples: [Sample]
        var capturedFrames: Int
        var droppedByCapture: Int
        var droppedByDisplay: Int

        func values(_ stage: Stage) -> [Double] {
            samples.filter { $0.stage == stage.rawValue }.map(\.ms)
        }
    }

    enum Stage: String, CaseIterable, Sendable {
        case captureDelivery
        case cpuEncode
        case gpu
        case captureToDisplay
        case presentInterval
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func track(_ drawable: CAMetalDrawable, timing: FrameTiming?) {
        drawable.addPresentedHandler { [weak self] drawable in
            self?.recordPresentation(at: drawable.presentedTime, timing: timing)
        }
    }

    /// `presentedTime` is 0 when the display never showed the drawable.
    func recordPresentation(at presentedTime: Double, timing: FrameTiming?) {
        state.withLock { state in
            guard presentedTime > 0 else {
                if state.isRecording { state.droppedByDisplay += 1 }
                return
            }
            if let last = state.lastPresented {
                let interval = (presentedTime - last) * 1000
                if interval > 0, interval < 250 {
                    state.recentIntervals.append(interval)
                    if state.recentIntervals.count > 120 {
                        state.recentIntervals.removeFirst(state.recentIntervals.count - 120)
                    }
                    if state.isRecording {
                        state.samples.append(Sample(stage: Stage.presentInterval.rawValue, ms: interval))
                    }
                }
            }
            state.lastPresented = presentedTime
            if state.isRecording, let timing {
                state.samples.append(Sample(
                    stage: Stage.captureToDisplay.rawValue, ms: (presentedTime - timing.captured) * 1000
                ))
                state.samples.append(Sample(
                    stage: Stage.captureDelivery.rawValue, ms: max(0, timing.arrived - timing.captured) * 1000
                ))
            }
        }
    }

    func recordGPU(milliseconds: Double) {
        append(.gpu, milliseconds)
    }

    /// Called once per capture frame.
    func recordEncode(milliseconds: Double) {
        state.withLock { state in
            guard state.isRecording else { return }
            state.capturedFrames += 1
            state.samples.append(Sample(stage: Stage.cpuEncode.rawValue, ms: milliseconds))
        }
    }

    func recordCaptureDrop() {
        state.withLock { state in
            if state.isRecording { state.droppedByCapture += 1 }
        }
    }

    private func append(_ stage: Stage, _ milliseconds: Double) {
        state.withLock { state in
            guard state.isRecording else { return }
            state.samples.append(Sample(stage: stage.rawValue, ms: milliseconds))
        }
    }

    func pacingSummary() -> PacingSummary {
        let intervals = state.withLock { $0.recentIntervals }
        guard intervals.count >= 10 else { return PacingSummary() }
        let stats = Percentiles(intervals)
        return PacingSummary(p95IntervalMs: stats.p95, stutters: intervals.filter { $0 > stats.p50 * 1.5 }.count)
    }

    func startRecording() {
        state.withLock { state in
            state = State(lastPresented: state.lastPresented, recentIntervals: state.recentIntervals, isRecording: true)
        }
    }

    func stopRecording() -> Recording {
        state.withLock { state in
            let recording = Recording(
                samples: state.samples, capturedFrames: state.capturedFrames,
                droppedByCapture: state.droppedByCapture, droppedByDisplay: state.droppedByDisplay
            )
            state.isRecording = false
            state.samples = []
            return recording
        }
    }
}
