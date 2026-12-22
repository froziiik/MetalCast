import AppKit
import SwiftUI

@main
struct MetalCastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var captureManager = CaptureManager()
    @State private var fullscreenController = BorderlessFullscreenController()
    @State private var hudSettings = HUDSettings.load()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("MetalCast", id: "viewer") {
            ContentView(
                captureManager: captureManager,
                fullscreenController: fullscreenController,
                hudSettings: hudSettings
            )
            .preferredColorScheme(.dark)
            .onChange(of: hudSettings) { _, newValue in
                newValue.save()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandMenu("View") {
                Button(fullscreenController.isFullscreen
                       ? "Exit Borderless Fullscreen"
                       : "Enter Borderless Fullscreen") {
                    fullscreenController.toggle()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(fullscreenController.isPiPMode
                       ? "Exit Picture-in-Picture"
                       : "Picture-in-Picture Mode") {
                    fullscreenController.togglePiP()
                }
                .keyboardShortcut("p", modifiers: .command)

                Divider()

                Toggle("Show Info HUD", isOn: $hudSettings.isVisible)
                    .keyboardShortcut("i", modifiers: .command)

                Menu("HUD Metrics") {
                    Toggle("FPS Counter", isOn: $hudSettings.showFPS)
                    Toggle("Resolution & Format", isOn: $hudSettings.showResolution)
                    Toggle("Pipeline Latency", isOn: $hudSettings.showLatency)
                    Toggle("GPU Frame Time", isOn: $hudSettings.showGPUTime)
                    Toggle("Frame Pacing & Stutters", isOn: $hudSettings.showPacing)
                    Toggle("Frame-Time Graph", isOn: $hudSettings.showFrameTimeGraph)
                }

                Divider()

                Button(captureManager.settings.frameGenEnabled
                       ? "Disable Frame Generation"
                       : "Enable Frame Generation") {
                    captureManager.toggleFrameGeneration()
                }
                .keyboardShortcut("g", modifiers: .command)

                Button(captureManager.settings.splitScreenComparison
                       ? "Disable Split-Screen Comparison"
                       : "Before / After Split-Screen") {
                    captureManager.toggleSplitScreenComparison()
                }
                .keyboardShortcut("\\", modifiers: .command)

                Button(captureManager.isMuted ? "Unmute Audio" : "Mute Audio") {
                    captureManager.isMuted.toggle()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }

            CommandMenu("Capture") {
                Button(captureManager.isRecording
                       ? "Stop Recording (\(formatDuration(captureManager.recordingElapsedSeconds)))"
                       : "Start Recording (MP4)") {
                    captureManager.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("Save Lossless Screenshot (PNG)") {
                    captureManager.captureScreenshot()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Copy Screenshot to Clipboard") {
                    captureManager.copyScreenshotToClipboard()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Divider()

                Button("Save 30s Replay Clip (MP4)") {
                    captureManager.saveReplayClip()
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Export Discord Clip (< 10 MB)") {
                    captureManager.saveReplayClip(discordCompact: true)
                }

                Button("Copy Discord Clip") {
                    captureManager.saveReplayClip(discordCompact: true, copyToClipboard: true)
                }
                .keyboardShortcut("r", modifiers: [.command, .control])

                Toggle("30s Rolling Replay Buffer", isOn: $captureManager.replayBufferEnabled)

                Divider()

                sourceMenu

                Button("Next Source") {
                    captureManager.selectNextSource()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(captureManager.switchableSources.count < 2)

                testPatternMenu

                Divider()

                Button("Restart Capture Card") {
                    captureManager.restartCaptureCard()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])

                Button("Refresh Capture Devices") {
                    captureManager.refreshDevices(autoSelect: captureManager.selectedVideoDeviceID == nil)
                    captureManager.reconfigureSession()
                }
            }

            CommandGroup(replacing: .help) {
                Button("MetalCast Setup Guide") {
                    openWindow(id: OnboardingWindow.id)
                }
            }

            CommandMenu("Profiles") {
                ForEach(Array(captureManager.profileStore.profiles.enumerated()), id: \.element.id) { index, profile in
                    if index < 9 {
                        Button(profile.name) {
                            captureManager.applyProfile(profile.id)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    } else {
                        Button(profile.name) {
                            captureManager.applyProfile(profile.id)
                        }
                    }
                }

                Divider()

                Button("Restore Previous Settings") {
                    captureManager.revertProfile()
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(captureManager.settingsBeforeProfile == nil)
            }
        }

        // Native macOS Settings window (⌘, or opened from Top Bar)
        Settings {
            SettingsView(
                captureManager: captureManager,
                hudSettings: $hudSettings
            )
        }

        Window("Setup Guide", id: OnboardingWindow.id) {
            OnboardingView(captureManager: captureManager)
        }
        .defaultSize(width: 560, height: 640)

        // Top Bar Menu (MenuBarExtra) — compact control hub for borderless viewer
        MenuBarExtra {
            Text(captureManager.isRunning ? captureManager.activeFormatSummary : "MetalCast Idle")
                .font(.caption)

            Button("Show Viewer") {
                if fullscreenController.hasWindow {
                    fullscreenController.bringWindowToFront()
                } else {
                    openWindow(id: "viewer")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }

            SettingsLink {
                Text("Settings…")
            }
            .keyboardShortcut(",", modifiers: .command)

            Divider()

            Toggle("Info HUD", isOn: $hudSettings.isVisible)
            Toggle("Frame Generation", isOn: $captureManager.settings.frameGenEnabled)

            Menu("View") {
                Button(fullscreenController.isFullscreen ? "Exit Borderless Fullscreen" : "Borderless Fullscreen") {
                    fullscreenController.toggle()
                }
                Button(fullscreenController.isPiPMode ? "Exit Picture-in-Picture" : "Picture-in-Picture") {
                    fullscreenController.togglePiP()
                }
                Toggle("Before / After Split-Screen", isOn: $captureManager.settings.splitScreenComparison)
                Divider()
                Toggle("FPS Counter", isOn: $hudSettings.showFPS)
                    .disabled(!hudSettings.isVisible)
            }

            Menu(captureManager.isRecording
                 ? "Capture (● \(formatDuration(captureManager.recordingElapsedSeconds)))"
                 : "Capture") {
                Button(captureManager.isRecording ? "Stop Recording" : "Start Recording (MP4)") {
                    captureManager.toggleRecording()
                }
                Divider()
                Button("Save Screenshot (PNG)") {
                    captureManager.captureScreenshot()
                }
                Button("Copy Screenshot") {
                    captureManager.copyScreenshotToClipboard()
                }
                Divider()
                Button("Save 30s Replay (MP4)") {
                    captureManager.saveReplayClip()
                }
                Button("Export Discord Clip (< 10 MB)") {
                    captureManager.saveReplayClip(discordCompact: true)
                }
                Button("Copy Discord Clip") {
                    captureManager.saveReplayClip(discordCompact: true, copyToClipboard: true)
                }
                Divider()
                sourceMenu
                testPatternMenu
                Button("Restart Capture Card") {
                    captureManager.restartCaptureCard()
                }
            }

            Menu("Profiles") {
                ForEach(captureManager.profileStore.profiles) { profile in
                    Button {
                        captureManager.applyProfile(profile.id)
                    } label: {
                        Text(captureManager.profileStore.activeProfileID == profile.id
                             ? "✓ \(profile.name)"
                             : profile.name)
                    }
                }
                Divider()
                Button("Restore Previous Settings") {
                    captureManager.revertProfile()
                }
                .disabled(captureManager.settingsBeforeProfile == nil)
            }

            Divider()

            Button("Setup Guide…") {
                openWindow(id: OnboardingWindow.id)
            }

            Button("Check for Updates…") {
                Task {
                    await UpdateChecker.checkForUpdates()
                }
            }

            Button("Quit MetalCast") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        } label: {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .accessibilityLabel("MetalCast")
                .onAppear { captureManager.loadDevicesIfNeeded() }
        }
    }

    private var sourceMenu: some View {
        Menu("Source") {
            ForEach(captureManager.videoDevices) { device in
                Button(captureManager.selectedVideoDeviceID == device.id ? "✓ \(device.name)" : device.name) {
                    captureManager.selectVideoDevice(device.id)
                }
            }
            if captureManager.videoDevices.isEmpty {
                Text("No Sources Connected")
            }
        }
    }

    private var testPatternMenu: some View {
        Menu("Test Pattern") {
            Button(captureManager.activeTestPattern == nil ? "✓ Off" : "Off") {
                captureManager.stopTestPattern()
            }
            Divider()
            ForEach(TestPattern.allCases) { pattern in
                Button(captureManager.activeTestPattern == pattern ? "✓ \(pattern.rawValue)" : pattern.rawValue) {
                    captureManager.startTestPattern(pattern)
                }
            }
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
