import AppKit
import SwiftUI

enum OnboardingWindow {
    static let id = "setup-guide"
    static let completedKey = "com.metalcast.onboardingCompleted.v1"
}

/// First-run setup guide and re-openable checklist (Settings ▸ General, menu bar, or Help).
struct OnboardingView: View {
    @Bindable var captureManager: CaptureManager
    var onFinish: (() -> Void)?

    @AppStorage(OnboardingWindow.completedKey) private var onboardingCompleted = false
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step = 0
    @FocusState private var keyboardFocused: Bool

    private static let stepCount = 5

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                stepContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable()
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .onAppear {
            captureManager.refreshPermissionStatus()
            keyboardFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            captureManager.refreshPermissionStatus()
        }
        .onKeyPress(.rightArrow) {
            guard step < Self.stepCount - 1 else { return .ignored }
            step += 1
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard step > 0 else { return .ignored }
            step -= 1
            return .handled
        }
    }

    // MARK: - Header & Footer

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(stepTitle)
                    .font(.title2.weight(.semibold))
                Text("Step \(step + 1) of \(Self.stepCount) · \(stepSubtitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(0..<Self.stepCount, id: \.self) { index in
                    Circle()
                        .fill(index == step ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step + 1) of \(Self.stepCount)")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if step > 0 {
                Button("Back") {
                    step -= 1
                    keyboardFocused = true
                }
            }
            Spacer()
            Button("Skip") {
                complete()
            }
            .help("Close the guide and don't show it automatically on launch")
            Button(step == Self.stepCount - 1 ? "Get Started" : "Continue") {
                if step < Self.stepCount - 1 {
                    step += 1
                    keyboardFocused = true
                } else {
                    complete()
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private var stepTitle: String {
        switch step {
        case 0: return "Welcome to MetalCast"
        case 1: return "Allow Access"
        case 2: return "Connect Your Capture Card"
        case 3: return "Audio & Startup"
        default: return "You're Ready"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case 0: return "Your console on your Mac, without OBS"
        case 1: return "Camera and microphone permissions"
        case 2: return "Detect a signal and fix a blank screen"
        case 3: return "Route console audio and set startup behavior"
        default: return "Quick recap"
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 0: welcomeStep
        case 1: permissionsStep
        case 2: captureStep
        case 3: audioStep
        default: finishStep
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("MetalCast turns your Mac into a low-latency monitor for a console or any HDMI source connected through a USB / UVC capture card.")
                .font(.body)

            VStack(alignment: .leading, spacing: 12) {
                welcomeRow(
                    icon: "lock.shield",
                    title: "Allow camera & microphone access",
                    detail: "Camera access receives video from the card. Microphone access receives its audio. Nothing is recorded or uploaded unless you press Record or save a clip."
                )
                welcomeRow(
                    icon: "cable.connector",
                    title: "Connect the capture card",
                    detail: "Plug the card into a USB port on your Mac, then connect your console's HDMI output to the card."
                )
                welcomeRow(
                    icon: "speaker.wave.2",
                    title: "Choose where audio goes",
                    detail: "Send console sound to headphones, a DAC, or your speakers independently of system sound."
                )
            }

            Text("Use the arrow keys or Return to move through the guide. You can reopen it anytime from Settings ▸ General.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func welcomeRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("MetalCast asks for access automatically the first time it starts. If access is off, enable MetalCast in System Settings and come back — the status below refreshes when you return.")
                .font(.body)

            permissionRow(
                title: "Camera (video from the capture card)",
                status: captureManager.cameraPermission,
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
            )
            permissionRow(
                title: "Microphone (audio from the capture card)",
                status: captureManager.microphonePermission,
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            )

            Label("Microphone access is optional: without it video works, but card audio is silent.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func permissionRow(title: String, status: PermissionStatus, settingsURL: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: status == .authorized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(status == .authorized ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                switch status {
                case .authorized:
                    Text("Access granted.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .denied:
                    Text("Access is off. Enable MetalCast in System Settings, then return here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Open System Settings") {
                        openSystemSettings(settingsURL)
                    }
                    .controlSize(.small)
                case .unknown:
                    Text("Not requested yet — MetalCast will ask when it starts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var captureStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: captureManager.isRunning ? "checkmark.circle.fill" : "video.slash")
                    .font(.system(size: 18))
                    .foregroundStyle(captureManager.isRunning ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(captureManager.isRunning ? "Capture card connected" : "No capture signal yet")
                        .font(.headline)
                    Text(captureStatusDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Restart Capture Card") {
                    captureManager.restartCaptureCard()
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 10) {
                Button(captureManager.activeTestPattern == nil ? "Show Test Pattern" : "Stop Test Pattern") {
                    if captureManager.activeTestPattern == nil {
                        captureManager.startTestPattern(.sdr60)
                    } else {
                        captureManager.stopTestPattern()
                    }
                }
                .controlSize(.small)
                Text("Checks the viewer window without a capture card.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("If you don't see a picture:")
                .font(.headline)

            tip(
                "Cable & port",
                "Use the cable that came with your card. High-bandwidth cards such as the Elgato 4K X or 4K S need a USB 10 Gbps (or faster) port — prefer a direct Mac port over a hub."
            )
            tip(
                "HDCP",
                "HDCP-protected HDMI sources (some streaming apps, sticks, and Blu-ray players) show a black frame. Disable HDCP in the console's video settings where available, or use an HDCP-compliant splitter."
            )
            tip(
                "Resolution & refresh rate",
                "Match the console to a mode your card supports — for example 1080p60 or 1440p120. Modes like 4K120 need a card that explicitly supports them."
            )
            tip(
                "Elgato software",
                "If you also run Elgato's capture software, turn off its HDR / tone-mapping option so the picture isn't processed twice."
            )
        }
    }

    private var captureStatusDetail: String {
        if let error = captureManager.errorMessage, !error.isEmpty {
            return error
        }
        if captureManager.isRunning {
            let name = captureManager.selectedVideoDeviceName ?? "Capture card"
            let format = captureManager.activeFormatSummary
            return format.isEmpty ? name : "\(name) · \(format)"
        }
        if captureManager.cameraPermission == .denied {
            return "Camera access is off. Grant it on the previous step, then press Restart Capture Card."
        }
        return "Plug an HDMI / UVC capture card into your Mac — it will appear here automatically."
    }

    private func tip(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lightbulb")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var audioStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("MetalCast routes console audio straight to the output you choose, independent of macOS system sound.")
                .font(.body)

            Picker("Route audio to", selection: Binding(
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

            if captureManager.microphonePermission == .denied {
                Label(
                    "Microphone access is off, so card audio won't be captured. Enable it in System Settings ▸ Privacy & Security ▸ Microphone, then restart MetalCast.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout)
                .foregroundStyle(.orange)
            } else {
                TimelineView(.periodic(from: .now, by: 1.0 / 15.0)) { _ in
                    let levels = captureManager.sampleAudioMeterLevels()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Live Stereo Peak")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        meterBar(label: "L", level: levels.left)
                        meterBar(label: "R", level: levels.right)
                    }
                }
                Text("Play something on your console — these meters should move. If they stay silent, check the Audio Source in Settings ▸ Sources.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Toggle("Launch MetalCast at login", isOn: Binding(
                get: { captureManager.launchAtLogin.isEnabled },
                set: { captureManager.launchAtLogin.setEnabled($0) }
            ))
            if captureManager.launchAtLogin.requiresApproval {
                HStack(spacing: 8) {
                    Label("Approve MetalCast in System Settings ▸ General ▸ Login Items.", systemImage: "exclamationmark.triangle.fill")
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

            Text("You can change all of this later in Settings (⌘,).")
                .font(.caption)
                .foregroundStyle(.secondary)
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

                let fillWidth = max(0, min(size.width, size.width * CGFloat(level)))
                if fillWidth > 0 {
                    let color: Color = level > 0.9 ? .red : (level > 0.7 ? .yellow : .green)
                    let fg = Path(roundedRect: CGRect(x: 0, y: 0, width: fillWidth, height: size.height), cornerRadius: 3)
                    context.fill(fg, with: .color(color))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label == "L" ? "Left peak level" : "Right peak level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }

    private var finishStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            summaryRow(
                icon: captureManager.cameraPermission == .authorized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                tint: captureManager.cameraPermission == .authorized ? .green : .orange,
                title: "Camera access",
                value: cameraSummary
            )
            summaryRow(
                icon: captureManager.isRunning ? "checkmark.circle.fill" : "video.slash",
                tint: captureManager.isRunning ? .green : .secondary,
                title: "Capture",
                value: captureManager.isRunning
                    ? ([captureManager.selectedVideoDeviceName, captureManager.activeFormatSummary]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · "))
                    : "Not connected yet — the guide in Settings ▸ General has troubleshooting tips."
            )
            summaryRow(
                icon: "speaker.wave.2.fill",
                tint: .blue,
                title: "Audio output",
                value: captureManager.selectedAudioOutputDeviceName
            )

            if let recommendation = captureManager.recommendedProfile {
                HStack(alignment: .top) {
                    summaryRow(
                        icon: "sparkles",
                        tint: .purple,
                        title: "Suggested profile: \(recommendation.profile.name)",
                        value: recommendation.reason
                    )
                    Spacer()
                    Button("Apply") {
                        captureManager.applyProfile(recommendation.profile.id)
                    }
                    .controlSize(.small)
                    .disabled(captureManager.profileStore.activeProfileID == recommendation.profile.id)
                }
            }

            Divider()

            Text("Handy shortcuts")
                .font(.headline)
            shortcutRow("⌘F", "Borderless fullscreen")
            shortcutRow("⌘I", "Info / FPS HUD")
            shortcutRow("⌘G", "Frame generation")
            shortcutRow("⌥⌘R", "Restart capture card")

            Text("Reopen this guide anytime from Settings ▸ General or the menu bar item.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var cameraSummary: String {
        switch captureManager.cameraPermission {
        case .authorized: return "Granted"
        case .denied: return "Off — enable it in System Settings"
        case .unknown: return "Will be requested when MetalCast starts"
        }
    }

    private func summaryRow(icon: String, tint: Color, title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(value)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func shortcutRow(_ keys: String, _ action: String) -> some View {
        HStack {
            Text(keys)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            Text(action)
                .font(.callout)
            Spacer()
        }
    }

    // MARK: - Actions

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    private func complete() {
        onboardingCompleted = true
        if let onFinish {
            onFinish()
        } else {
            dismissWindow(id: OnboardingWindow.id)
        }
    }
}
