import AppKit
import SwiftUI

struct ContentView: View {
    @Bindable var captureManager: CaptureManager
    @Bindable var fullscreenController: BorderlessFullscreenController
    let hudSettings: HUDSettings

    @AppStorage(OnboardingWindow.completedKey) private var onboardingCompleted = false
    @Environment(\.openWindow) private var openWindow
    @State private var hideCursorTask: Task<Void, Never>?
    private static var didRunBenchmark = false
    private static var didReportCrash = false

    var body: some View {
        ZStack {
            // Pure, unobstructed zero-latency Metal video surface
            MetalVideoView(
                renderer: captureManager.renderer,
                displayPaced: captureManager.settings.usesDisplayPacedFrameGen,
                onDoubleClick: {
                    fullscreenController.toggle()
                },
                onPointerActivity: {
                    scheduleCursorHide()
                }
            )
            .ignoresSafeArea()

            // Empty / permission / error overlay when not actively streaming
            if !captureManager.isRunning {
                statusOverlay
            } else if captureManager.isSignalLost {
                signalLostOverlay
            }

            // Optional user-configurable FPS & Info HUD (⌘I)
            if hudSettings.isVisible {
                positionedHUD
                    .transition(.opacity)
            }

            // Draggable Before / After Split-Screen Comparison overlay (⌘\)
            if captureManager.settings.splitScreenComparison && captureManager.isRunning {
                splitScreenOverlay
            }

            // Brief transient toast (screenshots, replays, hotkeys)
            if let toast = captureManager.toastMessage {
                VStack {
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .padding(.top, fullscreenController.isFullscreen ? 20 : 32)
                        .accessibilityAddTraits(.updatesFrequently)
                    Spacer()
                }
                .transition(.opacity)
                .onAppear { announce(toast) }
                .onChange(of: toast) { _, message in announce(message) }
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .background(Color.black)
        .background(
            WindowAccessor { window in
                fullscreenController.attach(window: window)
            }
        )
        .task {
            captureManager.onExternalCaptureConnected = { [weak fullscreenController] in
                fullscreenController?.bringWindowToFront()
            }
            fullscreenController.onOcclusionChange = { [weak captureManager] occluded in
                captureManager?.setWindowOccludedOrMinimized(occluded)
            }
            AppDelegate.prepareForTermination = { [weak captureManager] in
                await captureManager?.shutDown()
            }
            if let arguments = BenchmarkArguments(ProcessInfo.processInfo.arguments), !Self.didRunBenchmark {
                Self.didRunBenchmark = true
                // A test pattern needs neither a card nor camera access.
                if arguments.pattern == nil { await captureManager.start() }
                await captureManager.runBenchmarkFromCommandLine(arguments)
                return
            }
            await captureManager.start()
            if CrashMonitor.shared.previousSessionCrashed, !Self.didReportCrash {
                Self.didReportCrash = true
                captureManager.showToast("MetalCast didn't quit normally last time — see Settings ▸ Diagnostics")
            }
            // First launch: open the setup guide once permissions have been answered.
            if !onboardingCompleted {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, !onboardingCompleted else { return }
                openWindow(id: OnboardingWindow.id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            captureManager.setAppFocused(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            captureManager.setAppFocused(false)
        }
        .onDisappear {
            hideCursorTask?.cancel()
            fullscreenController.teardown()
            captureManager.stop()
        }
    }

    // MARK: - Split-Screen Comparison Overlay

    private var splitScreenOverlay: some View {
        GeometryReader { proxy in
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let fraction = Float(value.location.x / max(1, proxy.size.width))
                                captureManager.settings.splitScreenPosition = min(0.95, max(0.05, fraction))
                            }
                    )

                VStack {
                    HStack {
                        Text("RAW HDMI")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                        Spacer()
                        Text("ENHANCED")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, fullscreenController.isFullscreen ? 20 : 32)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Positioned Info HUD

    private var positionedHUD: some View {
        let topInset: CGFloat = fullscreenController.isFullscreen ? 20 : 32
        return VStack {
            if hudSettings.corner == .bottomLeft || hudSettings.corner == .bottomRight {
                Spacer()
            }
            HStack {
                if hudSettings.corner == .topRight || hudSettings.corner == .bottomRight {
                    Spacer()
                }
                TelemetryHUDView(
                    formatSummary: captureManager.activeFormatSummary,
                    telemetry: captureManager.telemetry,
                    frameGenEnabled: captureManager.settings.frameGenEnabled,
                    frameGenTarget: captureManager.settings.frameGenBackend == .metalWarp
                        ? captureManager.settings.frameGenTarget : .double,
                    hudSettings: hudSettings
                )
                .padding(.top, (hudSettings.corner == .topLeft || hudSettings.corner == .topRight) ? topInset : 0)
                .padding(.bottom, (hudSettings.corner == .bottomLeft || hudSettings.corner == .bottomRight) ? 20 : 0)
                .padding(.horizontal, 20)
                if hudSettings.corner == .topLeft || hudSettings.corner == .bottomLeft {
                    Spacer()
                }
            }
            if hudSettings.corner == .topLeft || hudSettings.corner == .topRight {
                Spacer()
            }
        }
    }

    /// Toasts are visual only, so read them out for VoiceOver.
    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    private var signalLostOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No Video From the Capture Card")
                .font(.system(size: 17, weight: .medium))
            Text("Check that the console is on and HDCP is off. Video returns by itself when the signal does.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button("Restart Capture Card") {
                captureManager.restartCaptureCard()
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Status Overlay

    @ViewBuilder
    private var statusOverlay: some View {
        VStack(spacing: 12) {
            if captureManager.cameraPermission == .denied {
                Image(systemName: "video.slash")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Camera Access Required")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                Text("Allow camera access in System Settings to receive video from UVC capture devices.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            } else if let errorMessage = captureManager.errorMessage {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Capture Error")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                Text(errorMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                Button("Restart Capture Card") {
                    captureManager.restartCaptureCard()
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            } else {
                Image(systemName: "tv")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("No Capture Signal")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                Text("Connect an external HDMI / UVC capture card or choose a source in Settings (⌘,).")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                SettingsLink {
                    Text("Open Settings…")
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Fullscreen Cursor Auto-Hide

    private func scheduleCursorHide() {
        hideCursorTask?.cancel()
        guard fullscreenController.isFullscreen, captureManager.isRunning else { return }
        hideCursorTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled, fullscreenController.isFullscreen, captureManager.isRunning else { return }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}
