import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Latency benchmark, metrics export, and local crash reports.
struct DiagnosticsView: View {
    @Bindable var captureManager: CaptureManager
    @State private var seconds = 30
    @State private var exportError: String?

    private var benchmark: BenchmarkRunner { captureManager.benchmark }

    var body: some View {
        Form {
            Section("Latency Benchmark") {
                Picker("Duration", selection: $seconds) {
                    Text("30 seconds").tag(30)
                    Text("60 seconds").tag(60)
                }
                .disabled(benchmark.isRunning)

                HStack {
                    if benchmark.isRunning {
                        Button("Cancel") { benchmark.cancel() }
                        ProgressView().controlSize(.small)
                        Text("\(benchmark.secondsRemaining) s left — keep the viewer visible")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Run Benchmark") {
                            exportError = nil
                            benchmark.start(seconds: seconds, capture: captureManager)
                        }
                        .disabled(!captureManager.isRunning)
                        if !captureManager.isRunning {
                            Text("Start a source or a test pattern first.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let message = benchmark.message {
                    Text(message).foregroundStyle(.orange)
                }
            }

            if let report = benchmark.report {
                results(report)
            }

            Section("Troubleshooting") {
                LabeledContent("Last Capture Issue", value: captureManager.lastCaptureIssue ?? "None this session")
                if CrashMonitor.shared.previousSessionCrashed {
                    Label("MetalCast didn't quit normally last time.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                HStack {
                    Button("Show Crash Reports in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(CrashMonitor.crashReports())
                    }
                    .disabled(CrashMonitor.crashReports().isEmpty)
                    Text("Reports stay on this Mac unless you send them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    private func results(_ report: BenchmarkReport) -> some View {
        Section("Results") {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Milliseconds").gridColumnAlignment(.leading)
                    Text("p50")
                    Text("p95")
                    Text("p99")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                row("Capture to display", report.stagesMs["captureToDisplay"])
                row("Capture delivery", report.stagesMs["captureDelivery"])
                row("CPU encode", report.stagesMs["cpuEncode"])
                row("GPU", report.stagesMs["gpu"])
                row("Between frames", report.stagesMs["presentInterval"])
            }
            LabeledContent("Captured frames", value: "\(report.capturedFrames)")
            LabeledContent(
                "Dropped (capture / display)", value: "\(report.droppedByCapture) / \(report.droppedByDisplay)"
            )
            LabeledContent("Late frames", value: "\(report.lateFrames)")
            Text(report.methodology)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Export Report (JSON)…") {
                    export("MetalCast-Benchmark.json") { try report.jsonData() }
                }
                Button("Export Samples (JSONL)…") {
                    export("MetalCast-Samples.jsonl") { try BenchmarkReport.jsonLines(benchmark.samples) }
                }
            }
            if let exportError {
                Text(exportError).foregroundStyle(.red)
            }
        }
    }

    private func row(_ title: String, _ stats: Percentiles?) -> some View {
        GridRow {
            Text(title)
            ForEach(Array([stats?.p50, stats?.p95, stats?.p99].enumerated()), id: \.offset) { _, value in
                Text(value.map { String(format: "%.2f", $0) } ?? "—")
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func export(_ name: String, data: () throws -> Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let type = UTType(filenameExtension: (name as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data().write(to: url, options: .atomic)
            exportError = nil
        } catch {
            exportError = error.localizedDescription
        }
    }
}
