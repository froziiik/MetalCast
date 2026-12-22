import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Native macOS Settings window opened from the top bar (`MenuBarExtra` or `MetalCast ▸ Settings…` / `⌘,`).
struct SettingsView: View {
    @Bindable var captureManager: CaptureManager
    @Binding var hudSettings: HUDSettings

    @State private var newProfileName = ""
    @State private var showSetupGuide = false
    @State private var menuBarOnly = DockIcon.isHidden

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            sourcesTab
                .tabItem {
                    Label("Sources", systemImage: "video")
                }

            hudTab
                .tabItem {
                    Label("HUD", systemImage: "gauge.with.dots.needle.33percent")
                }

            imageTab
                .tabItem {
                    Label("Image", systemImage: "slider.horizontal.3")
                }

            motionTab
                .tabItem {
                    Label("Motion", systemImage: "bolt.horizontal")
                }

            audioTab
                .tabItem {
                    Label("Audio", systemImage: "speaker.wave.2")
                }

            profilesTab
                .tabItem {
                    Label("Profiles", systemImage: "square.stack")
                }

            DiagnosticsView(captureManager: captureManager)
                .tabItem {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
        }
        .frame(width: 540)
        .onAppear { captureManager.loadDevicesIfNeeded() }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section("Startup") {
                Toggle("Launch MetalCast at login", isOn: Binding(
                    get: { captureManager.launchAtLogin.isEnabled },
                    set: { captureManager.launchAtLogin.setEnabled($0) }
                ))

                if captureManager.launchAtLogin.requiresApproval {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(
                            "Approve MetalCast in System Settings ▸ General ▸ Login Items.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Login Items") {
                            captureManager.launchAtLogin.openLoginItemsSettings()
                        }
                        .controlSize(.small)
                    }
                }

                if let error = captureManager.launchAtLogin.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Menu Bar") {
                Toggle("Hide Dock icon (menu bar only)", isOn: $menuBarOnly)
                    .onChange(of: menuBarOnly) { _, hidden in DockIcon.isHidden = hidden }
                Text("Open the viewer and Settings from the MetalCast menu bar item.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Setup Guide") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Camera access, capture-card tips, and audio routing")
                            .font(.callout)
                        Text("Reopen the first-run checklist at any time.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Setup Guide…") {
                        showSetupGuide = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
        .sheet(isPresented: $showSetupGuide) {
            OnboardingView(captureManager: captureManager) {
                showSetupGuide = false
            }
        }
    }

    // MARK: - Sources & Blacklist

    private var sourcesTab: some View {
        Form {
            Section("Active Input") {
                Picker("Video Source", selection: Binding(
                    get: { captureManager.selectedVideoDeviceID ?? "" },
                    set: { newValue in
                        captureManager.selectVideoDevice(newValue.isEmpty ? nil : newValue)
                    }
                )) {
                    Text("None").tag("")
                    ForEach(captureManager.videoDevices) { device in
                        Text(device.isExternal ? "\(device.name) (UVC)" : device.name)
                            .tag(device.id)
                    }
                }

                Picker("Audio Source", selection: Binding(
                    get: { captureManager.selectedAudioDeviceID ?? "" },
                    set: { newValue in
                        captureManager.selectAudioDevice(newValue.isEmpty ? nil : newValue)
                    }
                )) {
                    Text("Off").tag("")
                    ForEach(captureManager.audioDevices) { device in
                        Text(device.isExternal ? "\(device.name) (USB)" : device.name)
                            .tag(device.id)
                    }
                }

                if !captureManager.captureModes.isEmpty {
                    Picker("Capture Mode", selection: Binding(
                        get: { captureManager.selectedCaptureMode },
                        set: { captureManager.selectCaptureMode($0) }
                    )) {
                        Text("Automatic").tag(CaptureMode?.none)
                        ForEach(captureManager.captureModes) { mode in
                            Text(mode.label).tag(Optional(mode))
                        }
                    }
                    .help("Remembered for each card. A mode that produces no video switches back to Automatic.")
                }

                Toggle("Switch to newly connected cards", isOn: $captureManager.autoSwitchToNewSource)

                HStack {
                    Button("Refresh Devices") {
                        captureManager.refreshDevices(autoSelect: captureManager.selectedVideoDeviceID == nil)
                        captureManager.reconfigureSession()
                    }
                    Button("Restart Capture Card") {
                        captureManager.restartCaptureCard()
                    }
                    .help("Rebuilds the capture session without relaunching MetalCast (⌥⌘R)")
                    Spacer()
                    if captureManager.isRunning, !captureManager.activeFormatSummary.isEmpty {
                        Text(captureManager.activeFormatSummary)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Test Pattern") {
                Picker("Pattern", selection: Binding(
                    get: { captureManager.activeTestPattern },
                    set: { pattern in
                        if let pattern {
                            captureManager.startTestPattern(pattern)
                        } else {
                            captureManager.stopTestPattern()
                        }
                    }
                )) {
                    Text("Off").tag(TestPattern?.none)
                    ForEach(TestPattern.allCases) { pattern in
                        Text(pattern.rawValue).tag(Optional(pattern))
                    }
                }
                Text("Replaces the capture card with a generated 1080p60 signal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Blacklist Sources") {
                if captureManager.videoDevices.isEmpty && captureManager.audioDevices.isEmpty {
                    Text("No active sources to blacklist.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(captureManager.videoDevices) { device in
                        HStack {
                            Label(device.name, systemImage: "video")
                                .lineLimit(1)
                            Spacer()
                            Button("Blacklist") {
                                captureManager.blacklistVideoDevice(device)
                            }
                            .controlSize(.small)
                        }
                    }
                    ForEach(captureManager.audioDevices) { device in
                        HStack {
                            Label(device.name, systemImage: "waveform")
                                .lineLimit(1)
                            Spacer()
                            Button("Blacklist") {
                                captureManager.blacklistAudioDevice(device)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            if !captureManager.blacklistStore.blacklistedVideo.isEmpty ||
               !captureManager.blacklistStore.blacklistedAudio.isEmpty {
                Section("Blacklisted") {
                    ForEach(captureManager.blacklistStore.blacklistedVideo) { item in
                        HStack {
                            Label(item.name, systemImage: "video.slash")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("Restore") {
                                captureManager.restoreVideoDevice(item.id)
                            }
                            .controlSize(.small)
                        }
                    }
                    ForEach(captureManager.blacklistStore.blacklistedAudio) { item in
                        HStack {
                            Label(item.name, systemImage: "mic.slash")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("Restore") {
                                captureManager.restoreAudioDevice(item.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    // MARK: - HUD Customization

    private var hudTab: some View {
        Form {
            Section("Overlay") {
                Toggle("Show Info HUD (⌘I)", isOn: $hudSettings.isVisible)
                Picker("Corner Position", selection: $hudSettings.corner) {
                    ForEach(HUDCorner.allCases) { corner in
                        Text(corner.rawValue).tag(corner)
                    }
                }
            }

            Section("Displayed Metrics") {
                Toggle("FPS Counter (Input / Output)", isOn: $hudSettings.showFPS)
                Toggle("Resolution & Format", isOn: $hudSettings.showResolution)
                Toggle("Pipeline Latency (ms)", isOn: $hudSettings.showLatency)
                Toggle("GPU Frame Time (ms)", isOn: $hudSettings.showGPUTime)
                Toggle("Frame Pacing & Stutters", isOn: $hudSettings.showPacing)
                Toggle("Frame-Time Graph", isOn: $hudSettings.showFrameTimeGraph)
            }
            .disabled(!hudSettings.isVisible)
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    // MARK: - Image & Upscaling

    private var imageTab: some View {
        Form {
            Section("Display & Upscaling") {
                Picker("Aspect Mode", selection: $captureManager.settings.aspectMode) {
                    ForEach(AspectMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }

                Picker("Rotation", selection: $captureManager.settings.rotation) {
                    ForEach(RotationAngle.allCases) { angle in
                        Text(angle.label).tag(angle)
                    }
                }

                Picker("Mirror Video", selection: $captureManager.settings.mirrorMode) {
                    ForEach(MirrorMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }

                sliderRow(
                    title: "Overscan Crop",
                    valueText: "\(Int((captureManager.settings.overscanCrop * 100).rounded()))%",
                    value: $captureManager.settings.overscanCrop,
                    range: 0.0...0.15
                )

                sliderRow(
                    title: "Zoom",
                    valueText: String(format: "%.2fx", captureManager.settings.customZoom),
                    value: $captureManager.settings.customZoom,
                    range: 1.0...2.0
                )

                Toggle("MetalFX Spatial Upscaling", isOn: $captureManager.settings.metalFXUpscalingEnabled)

                sliderRow(
                    title: "Sharpness (CAS)",
                    valueText: "\(Int(captureManager.settings.sharpening * 100))%",
                    value: $captureManager.settings.sharpening,
                    range: 0.0...1.0
                )

                Toggle("8-Bit Gradient De-Banding", isOn: $captureManager.settings.debandingEnabled)
                Toggle("Before / After Split-Screen (⌘\\)", isOn: $captureManager.settings.splitScreenComparison)
            }

            Section("Custom 3D LUT (.cube)") {
                HStack {
                    Text(captureManager.settings.lutPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "None")
                        .foregroundStyle(captureManager.settings.lutPath == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    if captureManager.settings.lutPath != nil {
                        Button("Clear") {
                            captureManager.settings.lutPath = nil
                        }
                        .controlSize(.small)
                    }
                    Button("Load .cube…") {
                        chooseCubeLUT()
                    }
                    .controlSize(.small)
                }

                if captureManager.settings.lutPath != nil {
                    sliderRow(
                        title: "LUT Intensity",
                        valueText: "\(Int((captureManager.settings.lutIntensity * 100).rounded()))%",
                        value: $captureManager.settings.lutIntensity,
                        range: 0.0...1.0
                    )
                }
            }

            Section("Color & XDR Tone Mapping") {
                Picker("HDMI RGB Range", selection: $captureManager.settings.rgbRange) {
                    ForEach(RGBRange.allCases) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
                if captureManager.settings.rgbRange == .auto {
                    LabeledContent("Detected", value: captureManager.telemetry.detectedLimitedRange
                        ? RGBRange.limited.rawValue : RGBRange.full.rawValue)
                }

                sliderRow(
                    title: "Contrast",
                    valueText: String(format: "%.2f", captureManager.settings.contrast),
                    value: $captureManager.settings.contrast,
                    range: 0.5...1.5
                )
                sliderRow(
                    title: "Vibrance",
                    valueText: String(format: "%+.2f", captureManager.settings.vibrance),
                    value: $captureManager.settings.vibrance,
                    range: -0.5...0.8
                )
                sliderRow(
                    title: "Overall Brightness",
                    valueText: String(format: "%.2fx", captureManager.settings.brightnessBoost),
                    value: $captureManager.settings.brightnessBoost,
                    range: 0.8...1.6
                )
                Toggle("Extended Dynamic Range (XDR / EDR)", isOn: $captureManager.settings.edrEnabled)

                if captureManager.settings.edrEnabled {
                    sliderRow(
                        title: "XDR Highlight Boost",
                        valueText: String(format: "+%.0f%%", captureManager.settings.xdrHighlightBoost * 100),
                        value: $captureManager.settings.xdrHighlightBoost,
                        range: 0.0...1.5
                    )
                }
            }

            Section("HDR Input") {
                Picker("10-Bit Signal", selection: $captureManager.settings.hdrInputMode) {
                    ForEach(HDRInputMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .help("Choose HDR10 if your card sends HDR but the picture looks washed out in Auto.")

                Picker("Tone Mapping", selection: $captureManager.settings.hdrToneMapping) {
                    ForEach(HDRToneMapping.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                sliderRow(
                    title: "SDR White Level",
                    valueText: "\(Int(captureManager.settings.hdrPaperWhiteNits.rounded())) nits",
                    value: $captureManager.settings.hdrPaperWhiteNits,
                    range: 100...400
                )
                sliderRow(
                    title: "Source Peak Brightness",
                    valueText: "\(Int(captureManager.settings.hdrSourcePeakNits.rounded())) nits",
                    value: $captureManager.settings.hdrSourcePeakNits,
                    range: 400...4_000
                )
                LabeledContent("Current Input", value: captureManager.isRunning
                    ? captureManager.telemetry.inputColor.label : "—")
                Text("Needs a 10-bit capture mode. Turn on Extended Dynamic Range for highlights above SDR white; otherwise HDR is tone mapped to SDR. If your card already tone maps, turn that off or use its SDR output.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Retro CRT Shader") {
                Toggle("Enable CRT Post-Processing", isOn: $captureManager.settings.crtEnabled)

                if captureManager.settings.crtEnabled {
                    sliderRow(
                        title: "Scanlines",
                        valueText: "\(Int(captureManager.settings.scanlineIntensity * 100))%",
                        value: $captureManager.settings.scanlineIntensity,
                        range: 0...1
                    )
                    sliderRow(
                        title: "Aperture Grille",
                        valueText: "\(Int(captureManager.settings.apertureGrille * 100))%",
                        value: $captureManager.settings.apertureGrille,
                        range: 0...1
                    )
                    sliderRow(
                        title: "Curvature",
                        valueText: "\(Int(captureManager.settings.screenCurvature * 400))%",
                        value: $captureManager.settings.screenCurvature,
                        range: 0...0.25
                    )
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    // MARK: - Motion & Capture

    private var motionTab: some View {
        Form {
            Section("Frame Generation") {
                Toggle("Frame Generation (⌘G)", isOn: $captureManager.settings.frameGenEnabled)

                Picker("Game Runs At", selection: $captureManager.settings.gameFrameRate) {
                    ForEach(GameFrameRate.allCases) { rate in
                        Text(rate.rawValue).tag(rate)
                    }
                }
                .help("Auto finds 30 fps games inside a 60 Hz signal and interpolates only real frames.")
                if captureManager.settings.frameGenEnabled, captureManager.settings.gameFrameRate == .auto,
                   let detected = captureManager.telemetry.gameFPS {
                    LabeledContent("Detected Game Rate", value: String(format: "%.0f fps", detected))
                }

                Picker("Refresh Lock", selection: $captureManager.settings.targetRefreshRate) {
                    ForEach(RefreshRateLock.allCases) { rate in
                        Text(rate.label).tag(rate)
                    }
                }

                Picker("Engine", selection: $captureManager.settings.frameGenBackend) {
                    ForEach(FrameGenBackend.allCases) { backend in
                        Text(backend.rawValue).tag(backend)
                    }
                }

                if captureManager.settings.frameGenBackend == .metalWarp {
                    Picker("Target", selection: $captureManager.settings.frameGenTarget) {
                        ForEach(FrameGenTarget.allCases) { target in
                            Text(target.rawValue).tag(target)
                        }
                    }
                    .help("Adaptive targets the current display’s refresh rate, up to the Refresh Lock.")
                } else {
                    LabeledContent("Target", value: FrameGenTarget.double.rawValue)
                }

                sliderRow(
                    title: "Static Scene Auto-Pause",
                    valueText: captureManager.settings.staticSceneThreshold <= 0.00001
                        ? "Off"
                        : String(format: "%.4f", captureManager.settings.staticSceneThreshold),
                    value: $captureManager.settings.staticSceneThreshold,
                    range: 0.0...0.003
                )
            }

            Section("HUD & Cutscene Protection") {
                Toggle("HUD / UI Anti-Ghosting", isOn: $captureManager.settings.hudProtectionEnabled)
                Toggle("Protect Bottom-Left Minimap", isOn: $captureManager.settings.protectBottomLeftHUD)
                Toggle("Protect Top-Right HUD", isOn: $captureManager.settings.protectTopRightHUD)
                Toggle("Auto-Pause During Letterbox Cutscenes", isOn: $captureManager.settings.cutsceneAutoPauseEnabled)
            }

            Section("Capture & System") {
                Toggle("30s Rolling Replay Buffer (⌘R)", isOn: $captureManager.replayBufferEnabled)
                Toggle("Discord-Ready Export (< 10 MB)", isOn: $captureManager.settings.discordCompactReplay)
                Toggle("Auto-Pause GPU When Minimized", isOn: $captureManager.settings.pauseWhenMinimized)
                Toggle("Auto-Show on USB Capture Plug-in", isOn: $captureManager.autoLaunchOnUSBConnect)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    // MARK: - Audio

    private var audioTab: some View {
        Form {
            Section("Output Device") {
                Picker("Route Audio To", selection: Binding(
                    get: { captureManager.selectedAudioOutputDeviceUID ?? "" },
                    set: { newValue in
                        captureManager.selectedAudioOutputDeviceUID = newValue.isEmpty ? nil : newValue
                    }
                )) {
                    Text("System Default").tag("")
                    ForEach(captureManager.audioOutputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                HStack {
                    Button("Play Test Sound") {
                        captureManager.playTestSound()
                    }
                    Button("Refresh Output Devices") {
                        captureManager.refreshAudioOutputDevices()
                    }
                }
                .controlSize(.small)
            }

            Section("Output Level & EQ") {
                Picker("Headphone EQ Preset", selection: $captureManager.settings.audioEQPreset) {
                    ForEach(AudioEQPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }

                Toggle("Mute Audio (⇧⌘M)", isOn: $captureManager.isMuted)
                Toggle("Mute When Unfocused", isOn: $captureManager.settings.muteWhenUnfocused)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Volume")
                        Spacer()
                        Text("\(Int((captureManager.volume * 100).rounded()))%")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $captureManager.volume, in: 0...2)
                        .accessibilityLabel("Volume")
                        .accessibilityValue("\(Int((captureManager.volume * 100).rounded())) percent")
                        .disabled(captureManager.isMuted)
                    HStack(spacing: 6) {
                        Text("Above 100% uses the soft limiter to prevent clipping.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach([Float(1.0), 1.5, 2.0], id: \.self) { level in
                            Button("\(Int((level * 100).rounded()))%") {
                                captureManager.volume = level
                            }
                            .controlSize(.mini)
                            .disabled(captureManager.isMuted)
                        }
                    }
                }

                if captureManager.settings.audioEQPreset == .custom {
                    customEQEditor
                }

                TimelineView(.periodic(from: .now, by: 1.0 / 15.0)) { _ in
                    let levels = captureManager.sampleAudioMeterLevels()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Live Stereo Peak")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        meterBar(label: "L", level: levels.left)
                        meterBar(label: "R", level: levels.right)
                    }
                }
            }

            Section("Lip-Sync Delay") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Audio Delay Offset")
                        Spacer()
                        Text("\(Int(captureManager.settings.audioDelayMs.rounded())) ms")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                    Slider(value: $captureManager.settings.audioDelayMs, in: 0...250, step: 1)
                        .accessibilityLabel("Audio delay")
                        .accessibilityValue("\(Int(captureManager.settings.audioDelayMs.rounded())) milliseconds")

                    HStack(spacing: 8) {
                        Button("0 ms") { captureManager.settings.audioDelayMs = 0 }
                        Button("16 ms") { captureManager.settings.audioDelayMs = 16 }
                        Button("33 ms") { captureManager.settings.audioDelayMs = 33 }
                        Button("50 ms") { captureManager.settings.audioDelayMs = 50 }
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    // MARK: - Custom EQ

    private var customEQEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Custom 10-Band EQ")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Button("Reset Bands") {
                    captureManager.settings.customEQGains = CustomEQ.defaultGains
                }
                .controlSize(.mini)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<CustomEQ.bandCount, id: \.self) { index in
                    VStack(spacing: 4) {
                        Text(String(format: "%+.0f", captureManager.settings.customEQGains[index]))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { captureManager.settings.customEQGains[index] },
                                set: { captureManager.settings.customEQGains[index] = $0 }
                            ),
                            in: CustomEQ.minGainDb...CustomEQ.maxGainDb,
                            step: 0.5
                        )
                        .accessibilityLabel("\(CustomEQ.label(for: index)) hertz")
                        .accessibilityValue(String(format: "%+.1f decibels", captureManager.settings.customEQGains[index]))
                        .frame(width: 92)
                        .rotationEffect(.degrees(-90))
                        .frame(width: 24, height: 92)
                        Text(CustomEQ.label(for: index))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Text("Bands: 31 Hz to 16 kHz · ±12 dB. Custom bands are saved with the active profile.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Profiles

    private var profilesTab: some View {
        Form {
            Section("Saved Profiles") {
                ForEach(Array(captureManager.profileStore.profiles.enumerated()), id: \.element.id) { index, profile in
                    HStack(spacing: 8) {
                        Button {
                            captureManager.applyProfile(profile.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: captureManager.profileStore.activeProfileID == profile.id
                                      ? "checkmark.circle.fill"
                                      : "circle")
                                    .foregroundStyle(captureManager.profileStore.activeProfileID == profile.id ? .primary : .secondary)
                                Text(profile.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if index < 9 {
                                    Text("⌘\(index + 1)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(
                            captureManager.profileStore.activeProfileID == profile.id ? .isSelected : []
                        )

                        if !profile.isBuiltIn {
                            Button {
                                captureManager.profileStore.deleteProfile(profile.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Delete \(profile.name)")
                        }
                    }
                }

                Button("Restore Previous Settings") {
                    captureManager.revertProfile()
                }
                .disabled(captureManager.settingsBeforeProfile == nil)
                .help("Undoes the last profile switch (⌘0)")
            }

            Section("Save Current Settings") {
                HStack(spacing: 8) {
                    TextField("Profile name", text: $newProfileName)
                    Button("Save") {
                        let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        captureManager.saveCurrentAsProfile(name: name)
                        newProfileName = ""
                    }
                    .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Includes the current capture mode and audio output, used when they are available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Import & Export") {
                HStack(spacing: 8) {
                    Button("Export Profiles…") {
                        exportProfiles()
                    }
                    Button("Import Profiles…") {
                        importProfiles()
                    }
                    Spacer()
                }
                Text("JSON file with every profile, including presets. Importing merges by profile name; fields from newer versions are preserved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 8)
    }

    private func exportProfiles() {
        let panel = NSSavePanel()
        panel.title = "Export MetalCast Profiles"
        panel.nameFieldStringValue = "MetalCast-Profiles.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try captureManager.exportProfiles(to: url)
        } catch {
            presentTransferError("Export Failed", error)
        }
    }

    private func importProfiles() {
        let panel = NSOpenPanel()
        panel.title = "Import MetalCast Profiles"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try captureManager.importProfiles(from: url)
        } catch {
            presentTransferError("Import Failed", error)
        }
    }

    private func presentTransferError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Float>,
        range: ClosedRange<Float>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
    }

    private func meterBar(label: String, level: Float) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 12)
            Canvas { context, size in
                let bg = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3)
                context.fill(bg, with: .color(.secondary.opacity(0.2)))

                let fillW = max(0, min(size.width, size.width * CGFloat(level)))
                if fillW > 0 {
                    let color: Color = level > 0.9 ? .red : (level > 0.7 ? .yellow : .green)
                    let fg = Path(roundedRect: CGRect(x: 0, y: 0, width: fillW, height: size.height), cornerRadius: 3)
                    context.fill(fg, with: .color(color))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label == "L" ? "Left peak level" : "Right peak level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }

    private func chooseCubeLUT() {
        let panel = NSOpenPanel()
        panel.title = "Select 3D LUT (.cube)"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        if panel.runModal() == .OK, let url = panel.url {
            captureManager.settings.lutPath = url.path
        }
    }
}
