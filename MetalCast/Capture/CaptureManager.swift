import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation
import os

struct CaptureDeviceInfo: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let manufacturer: String
    let isExternal: Bool
}

enum PermissionStatus: Equatable, Sendable {
    case unknown
    case authorized
    case denied
}

/// Coordinates AVFoundation UVC capture, delayed audio routing, Metal rendering,
/// display-sleep prevention (`IOPMAssertion`), telemetry, profiles, and replay recording.
@MainActor
@Observable
final class CaptureManager {
    private(set) var allVideoDevices: [CaptureDeviceInfo] = []
    private(set) var allAudioDevices: [CaptureDeviceInfo] = []
    private(set) var audioOutputDevices: [AudioOutputDevice] = []

    var videoDevices: [CaptureDeviceInfo] {
        allVideoDevices.filter { !blacklistStore.isVideoBlacklisted($0.id) }
    }

    var audioDevices: [CaptureDeviceInfo] {
        allAudioDevices.filter { !blacklistStore.isAudioBlacklisted($0.id) }
    }

    var selectedVideoDeviceID: String? {
        didSet {
            guard selectedVideoDeviceID != oldValue else { return }
            refreshCaptureModes()
        }
    }
    var selectedAudioDeviceID: String?
    var selectedAudioOutputDeviceUID: String? {
        didSet {
            if let uid = selectedAudioOutputDeviceUID {
                UserDefaults.standard.set(uid, forKey: Self.audioOutputUIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.audioOutputUIDKey)
            }
            audioEngine.setOutputDevice(uid: selectedAudioOutputDeviceUID)
        }
    }

    private static let audioOutputUIDKey = "com.metalcast.audioOutputUID.v1"

    var selectedVideoDeviceName: String? {
        guard let selectedVideoDeviceID else { return nil }
        return allVideoDevices.first(where: { $0.id == selectedVideoDeviceID })?.name
    }

    var selectedAudioOutputDeviceName: String {
        guard let uid = selectedAudioOutputDeviceUID,
              let device = audioOutputDevices.first(where: { $0.uid == uid }) else {
            return "System Default"
        }
        return device.name
    }

    private(set) var isRunning = false
    private(set) var isRecording = false
    private(set) var recordingElapsedSeconds = 0
    private(set) var activeFormatSummary = ""
    private(set) var telemetry = TelemetrySnapshot()
    private(set) var errorMessage: String?
    /// Modes offered by the selected card, and the manual choice (nil = automatic).
    private(set) var captureModes: [CaptureMode] = []
    private(set) var selectedCaptureMode: CaptureMode?
    /// The card is connected but automatic restarts did not bring video back.
    private(set) var isSignalLost = false
    /// Most recent capture problem, kept after recovery for troubleshooting.
    private(set) var lastCaptureIssue: String?
    private(set) var activeTestPattern: TestPattern?
    /// Settings in use before the last profile was applied.
    private(set) var settingsBeforeProfile: RenderSettings?
    let benchmark = BenchmarkRunner()
    private(set) var toastMessage: String?
    private(set) var cameraPermission: PermissionStatus = .unknown
    private(set) var microphonePermission: PermissionStatus = .unknown

    var autoLaunchOnUSBConnect = true
    var autoSwitchToNewSource = UserDefaults.standard.bool(forKey: CaptureManager.autoSwitchKey) {
        didSet { UserDefaults.standard.set(autoSwitchToNewSource, forKey: Self.autoSwitchKey) }
    }
    private static let autoSwitchKey = "com.metalcast.autoSwitchToNewSource.v1"
    private static let preferredVideoKey = "com.metalcast.preferredVideoDevice.v1"
    private let modeStore = CaptureModeStore()
    private var watchdog = CaptureWatchdog()
    private var watchdogTask: Task<Void, Never>?
    private var testPatternSource: TestPatternSource?
    private var isAppFocused = true
    private var isWindowOccluded = false
    private var recordingTimerTask: Task<Void, Never>?

    var replayBufferEnabled = false {
        didSet {
            recorder.setReplayBufferEnabled(replayBufferEnabled)
        }
    }

    var isMuted = false {
        didSet {
            updateEffectiveAudioGain()
        }
    }

    var volume: Float = 1.0 {
        didSet {
            updateEffectiveAudioGain()
        }
    }

    var settings: RenderSettings {
        didSet {
            renderer?.updateSettings(settings)
            audioEngine.delayMs = settings.audioDelayMs
            audioEngine.setEQPreset(settings.audioEQPreset, customGains: settings.customEQGains)
            updateEffectiveAudioGain()
            updateEffectiveRenderPause()
            // Forced HDR changes which formats automatic mode picks.
            if oldValue.hdrInputMode.prefersTenBit != settings.hdrInputMode.prefersTenBit,
               isRunning, activeTestPattern == nil, selectedCaptureMode == nil {
                reconfigureSession()
            }
        }
    }

    let profileStore: ProfileStore
    let blacklistStore: DeviceBlacklistStore
    let launchAtLogin: LaunchAtLoginManager
    let renderer: MetalVideoRenderer?
    private let audioEngine: DelayedAudioEngine
    private let recorder: CaptureRecorder
    private let powerAssertion = PowerAssertionManager()
    private let pipeline: CapturePipeline
    private var notificationTasks: [Task<Void, Never>] = []
    private var toastClearTask: Task<Void, Never>?

    var onExternalCaptureConnected: (() -> Void)?

    init(
        profileStore: ProfileStore = ProfileStore(),
        blacklistStore: DeviceBlacklistStore = DeviceBlacklistStore()
    ) {
        self.profileStore = profileStore
        self.blacklistStore = blacklistStore
        self.launchAtLogin = LaunchAtLoginManager()
        let initialSettings = profileStore.activeProfile?.settings ?? RenderSettings()
        self.settings = initialSettings

        let renderer = MetalVideoRenderer()
        self.renderer = renderer
        self.audioEngine = DelayedAudioEngine()
        self.recorder = CaptureRecorder()
        self.pipeline = CapturePipeline(
            renderer: renderer,
            audioEngine: audioEngine,
            recorder: recorder
        )

        renderer?.updateSettings(initialSettings)
        audioEngine.delayMs = initialSettings.audioDelayMs
        audioEngine.setEQPreset(initialSettings.audioEQPreset, customGains: initialSettings.customEQGains)
        audioEngine.gain = 1.0

        let savedOutputUID = UserDefaults.standard.string(forKey: Self.audioOutputUIDKey)
        self.selectedAudioOutputDeviceUID = savedOutputUID
        audioEngine.setOutputDevice(uid: savedOutputUID)
        self.audioOutputDevices = AudioOutputDeviceDiscovery.listOutputDevices()

        renderer?.onTelemetryUpdate = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.telemetry = snapshot
            }
        }

        pipeline.onSessionStateChange = { [weak self] running, summary, error in
            Task { @MainActor [weak self] in
                // Late callbacks from a session that a test pattern replaced must not hide it.
                guard let self, self.activeTestPattern == nil else { return }
                self.isRunning = running
                self.activeFormatSummary = summary
                self.errorMessage = error
                if let error { self.lastCaptureIssue = error }
                self.powerAssertion.setPreventDisplaySleep(running)
                if !running {
                    self.telemetry = TelemetrySnapshot()
                }
            }
        }
    }

    func start() async {
        // Listing devices needs no permission, so do not leave the list empty while macOS asks for access.
        observeDeviceNotifications()
        refreshDevices(autoSelect: true)
        await requestPermissions()
        refreshDevices(autoSelect: selectedVideoDeviceID == nil)
        startWatchdog()

        if cameraPermission == .authorized, selectedVideoDeviceID != nil {
            reconfigureSession()
        }
    }

    func stop() {
        for task in notificationTasks {
            task.cancel()
        }
        notificationTasks.removeAll()
        watchdogTask?.cancel()
        watchdogTask = nil
        endTestPattern()
        if isRecording { toggleRecording() }
        powerAssertion.setPreventDisplaySleep(false)
        recorder.setReplayBufferEnabled(false)
        pipeline.stop()
    }

    /// Ends everything that must be finalized before the process exits.
    func shutDown() async {
        benchmark.cancel()
        recordingTimerTask?.cancel()
        isRecording = false
        _ = await recorder.stopFullRecording()
        stop()
        await pipeline.waitUntilIdle()
        await recorder.waitUntilIdle()
    }

    func selectVideoDevice(_ id: String?) {
        UserDefaults.standard.set(id, forKey: Self.preferredVideoKey)
        guard selectedVideoDeviceID != id else { return }
        selectedVideoDeviceID = id
        // Audio follows the picture; keeping the previous card's sound would be confusing.
        selectedAudioDeviceID = id.flatMap { matchAudioDevice(forVideoID: $0) }
        reconfigureSession()
    }

    /// Capture cards when there are any to switch between, otherwise every camera.
    var switchableSources: [CaptureDeviceInfo] {
        let external = videoDevices.filter(\.isExternal)
        return external.count > 1 ? external : videoDevices
    }

    func selectNextSource() {
        let sources = switchableSources
        guard sources.count > 1 else {
            showToast("No other source connected")
            return
        }
        let current = sources.firstIndex { $0.id == selectedVideoDeviceID } ?? -1
        let next = sources[(current + 1) % sources.count]
        selectVideoDevice(next.id)
        showToast("Source: \(next.name)")
    }

    // MARK: - Capture Modes

    func selectCaptureMode(_ mode: CaptureMode?) {
        guard let id = selectedVideoDeviceID, mode != selectedCaptureMode else { return }
        modeStore.setMode(mode, forDevice: id)
        selectedCaptureMode = mode
        reconfigureSession()
    }

    private func refreshCaptureModes() {
        guard let id = selectedVideoDeviceID, let device = AVCaptureDevice(uniqueID: id) else {
            captureModes = []
            selectedCaptureMode = nil
            return
        }
        captureModes = CaptureMode.resolvedModes(for: device).map(\.mode).sorted { lhs, rhs in
            if lhs.pixels != rhs.pixels { return lhs.pixels > rhs.pixels }
            if lhs.fps != rhs.fps { return lhs.fps > rhs.fps }
            return lhs.pixelFormat < rhs.pixelFormat
        }
        selectedCaptureMode = modeStore.mode(forDevice: id).flatMap { CaptureMode.match($0, in: captureModes) }
    }

    // MARK: - Automatic Recovery

    private func startWatchdog() {
        guard watchdogTask == nil else { return }
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.checkWatchdog()
            }
        }
    }

    private func checkWatchdog() {
        guard isRunning, activeTestPattern == nil, selectedVideoDeviceID != nil else { return }
        switch watchdog.evaluate(now: CACurrentMediaTime(), lastFrame: pipeline.lastFrameTime) {
        case .none:
            break
        case .restart(let attempt):
            lastCaptureIssue = pipeline.lastRuntimeError ?? "The capture card stopped sending video."
            showToast("No video — restarting card (\(attempt) of \(CaptureWatchdog.maxAttempts))…")
            reconfigureSession(isRecovery: true)
        case .revertMode:
            let failed = selectedCaptureMode?.label ?? "The selected mode"
            if let id = selectedVideoDeviceID { modeStore.setMode(nil, forDevice: id) }
            selectedCaptureMode = nil
            lastCaptureIssue = "\(failed) produced no video."
            showToast("No video in that mode — back to Automatic")
            reconfigureSession()
        case .signalLost:
            isSignalLost = true
        case .recovered:
            isSignalLost = false
            showToast("Video restored")
        }
    }

    // MARK: - Test Pattern

    func startTestPattern(_ pattern: TestPattern) {
        testPatternSource?.stop()
        activeTestPattern = pattern
        pipeline.stop()
        let source = testPatternSource ?? TestPatternSource { [weak renderer] buffer, time in
            renderer?.render(pixelBuffer: buffer, captureTime: time)
        }
        testPatternSource = source
        renderer?.setSourceIsBuiltInCamera(false)
        Task {
            // The pipeline clears the view as it stops; start only after that.
            await pipeline.waitUntilIdle()
            guard activeTestPattern == pattern else { return }
            renderer?.resetSourceState()
            source.start(pattern)
            isRunning = true
            isSignalLost = false
            errorMessage = nil
            activeFormatSummary = "Test Pattern · \(TestPatternSource.width)×\(TestPatternSource.height) · \(TestPatternSource.fps) fps"
        }
    }

    func stopTestPattern() {
        guard activeTestPattern != nil else { return }
        endTestPattern()
        reconfigureSession()
    }

    private func endTestPattern() {
        guard activeTestPattern != nil else { return }
        activeTestPattern = nil
        testPatternSource?.stop()
        renderer?.resetSourceState()
        renderer?.clear()
        isRunning = false
        activeFormatSummary = ""
        telemetry = TelemetrySnapshot()
    }

    /// Plays a system sound through the selected output to confirm the route.
    func playTestSound() {
        guard let sound = NSSound(named: "Glass")?.copy() as? NSSound else { return }
        sound.playbackDeviceIdentifier = selectedAudioOutputDeviceUID
        if !sound.play() { showToast("Could not play through \(selectedAudioOutputDeviceName)") }
    }

    // MARK: - Benchmark

    func benchmarkEnvironment() -> BenchmarkReport.Environment {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return BenchmarkReport.Environment(
            appVersion: "\(version) (\(build))",
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            macModel: BenchmarkReport.macModel,
            source: activeTestPattern.map { "Test pattern: \($0.rawValue)" } ?? selectedVideoDeviceName ?? "Unknown",
            captureMode: activeFormatSummary,
            inputColor: telemetry.inputColor.label,
            displayRefreshHz: NSScreen.main?.maximumFramesPerSecond ?? 0,
            frameGeneration: settings.frameGenEnabled
                ? "\(settings.frameGenBackend.rawValue) \(settings.usesDisplayPacedFrameGen ? settings.frameGenTarget.rawValue : FrameGenTarget.double.rawValue)"
                : "Off",
            metalFXUpscaling: settings.metalFXUpscalingEnabled
        )
    }

    /// Runs the `--benchmark` command-line mode, then quits.
    func runBenchmarkFromCommandLine(_ arguments: BenchmarkArguments) async {
        if let pattern = arguments.pattern { startTestPattern(pattern) }
        for _ in 0..<100 where !isRunning || telemetry.inputFPS == 0 {
            try? await Task.sleep(for: .milliseconds(100))
        }
        benchmark.start(seconds: arguments.seconds, capture: self)
        await benchmark.finish()
        if let report = benchmark.report, let data = try? report.jsonData() {
            if let output = arguments.output {
                do {
                    try data.write(to: URL(fileURLWithPath: output), options: .atomic)
                } catch {
                    FileHandle.standardError.write(Data("Could not write \(output): \(error.localizedDescription)\n".utf8))
                }
            } else {
                FileHandle.standardOutput.write(data + Data("\n".utf8))
            }
        } else {
            FileHandle.standardError.write(Data("\(benchmark.message ?? "Benchmark failed.")\n".utf8))
        }
        // Not a direct call: terminating inside a main-queue job would block the queue that the
        // shutdown work in AppDelegate needs.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    func selectAudioDevice(_ id: String?) {
        guard selectedAudioDeviceID != id else { return }
        selectedAudioDeviceID = id
        reconfigureSession()
    }

    func blacklistVideoDevice(_ device: CaptureDeviceInfo) {
        blacklistStore.blacklistVideo(id: device.id, name: device.name)
        if selectedVideoDeviceID == device.id {
            selectedVideoDeviceID = nil
            refreshDevices(autoSelect: true)
            reconfigureSession()
        }
        showToast("Blacklisted \(device.name)")
    }

    func restoreVideoDevice(_ id: String) {
        blacklistStore.restoreVideo(id: id)
        let hadSelection = (selectedVideoDeviceID != nil)
        refreshDevices(autoSelect: !hadSelection)
        if !hadSelection, selectedVideoDeviceID != nil {
            reconfigureSession()
        }
    }

    func blacklistAudioDevice(_ device: CaptureDeviceInfo) {
        blacklistStore.blacklistAudio(id: device.id, name: device.name)
        if selectedAudioDeviceID == device.id {
            selectedAudioDeviceID = selectedVideoDeviceID.flatMap { matchAudioDevice(forVideoID: $0) }
            reconfigureSession()
        }
        showToast("Blacklisted \(device.name)")
    }

    func restoreAudioDevice(_ id: String) {
        blacklistStore.restoreAudio(id: id)
        refreshDevices(autoSelect: false)
    }

    func toggleFrameGeneration() {
        settings.frameGenEnabled.toggle()
        showToast(settings.frameGenEnabled ? "Frame Generation On" : "Frame Generation Off")
    }

    func toggleSplitScreenComparison() {
        settings.splitScreenComparison.toggle()
        showToast(settings.splitScreenComparison ? "Before / After Split-Screen On" : "Split-Screen Off")
    }

    func toggleRecording() {
        if isRecording {
            isRecording = false
            recordingTimerTask?.cancel()
            recordingTimerTask = nil
            showToast("Stopping recording…")
            Task {
                if let url = await recorder.stopFullRecording() {
                    showToast("Saved \(url.lastPathComponent)")
                } else {
                    showToast("Recording stopped")
                }
                recordingElapsedSeconds = 0
            }
        } else {
            guard isRunning else {
                showToast("Start a capture signal before recording")
                return
            }
            guard activeTestPattern == nil else {
                showToast("Test patterns can't be recorded")
                return
            }
            recorder.startFullRecording()
            isRecording = true
            recordingElapsedSeconds = 0
            showToast("Recording started")
            recordingTimerTask?.cancel()
            recordingTimerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self, self.isRecording else { break }
                    self.recordingElapsedSeconds += 1
                }
            }
        }
    }

    func sampleAudioMeterLevels() -> (left: Float, right: Float) {
        audioEngine.sampleMeterLevels()
    }

    func setAppFocused(_ focused: Bool) {
        isAppFocused = focused
        updateEffectiveAudioGain()
        guard focused else { return }
        let wasCameraAuthorized = cameraPermission == .authorized
        refreshPermissionStatus()
        // If the user just granted camera access in System Settings, start capture without a relaunch.
        if !wasCameraAuthorized,
           cameraPermission == .authorized,
           selectedVideoDeviceID != nil,
           !isRunning {
            reconfigureSession()
        }
    }

    func setWindowOccludedOrMinimized(_ occluded: Bool) {
        isWindowOccluded = occluded
        updateEffectiveRenderPause()
    }

    private func updateEffectiveAudioGain() {
        let shouldMute = isMuted || (settings.muteWhenUnfocused && !isAppFocused)
        audioEngine.gain = shouldMute ? 0 : volume
    }

    private func updateEffectiveRenderPause() {
        renderer?.setRenderingPaused(settings.pauseWhenMinimized && isWindowOccluded)
    }

    /// Applies a profile's settings in one step, plus the capture mode and audio output saved with it
    /// when those are available right now.
    private func adopt(_ profileSettings: RenderSettings) {
        settingsBeforeProfile = settings
        var next = profileSettings
        next.profileCaptureMode = nil
        next.profileAudioOutputUID = nil
        settings = next
        if let uid = profileSettings.profileAudioOutputUID, uid != selectedAudioOutputDeviceUID,
           audioOutputDevices.contains(where: { $0.uid == uid }) {
            selectedAudioOutputDeviceUID = uid
        }
        if let saved = profileSettings.profileCaptureMode,
           let mode = CaptureMode.match(saved, in: captureModes) {
            selectCaptureMode(mode)
        }
    }

    /// First-run suggestion based on what the card and display can do.
    var recommendedProfile: (profile: GameProfile, reason: String)? {
        guard isRunning, activeTestPattern == nil, let fastest = captureModes.map(\.fps).max() else { return nil }
        let displayRate = NSScreen.main?.maximumFramesPerSecond ?? 60
        let suggestion = Self.recommendation(cardMaxFPS: fastest, displayHz: displayRate)
        return profileStore.profiles.first { $0.isBuiltIn && $0.name == suggestion.name }
            .map { ($0, suggestion.reason) }
    }

    nonisolated static func recommendation(cardMaxFPS: Double, displayHz: Int) -> (name: String, reason: String) {
        if cardMaxFPS < 50 {
            return ("30→60 Smooth", "Your card tops out near \(Int(cardMaxFPS.rounded())) fps, so frame generation makes motion smoother.")
        }
        if displayHz > 60 {
            return ("Competitive FPS", "Your card and \(displayHz) Hz display can show every frame without frame generation.")
        }
        return ("Lowest Latency", "Turns off optional processing for the quickest response on a 60 Hz display.")
    }

    func revertProfile() {
        guard let previous = settingsBeforeProfile else { return }
        settingsBeforeProfile = nil
        settings = previous
        showToast("Previous settings restored")
    }

    func applyProfile(_ id: UUID) {
        if let profileSettings = profileStore.selectProfile(id) {
            adopt(profileSettings)
            if let name = profileStore.activeProfile?.name {
                showToast("Profile: \(name)")
            }
        }
    }

    func applyProfile(at index: Int) {
        if let profileSettings = profileStore.selectProfile(at: index) {
            adopt(profileSettings)
            if let name = profileStore.activeProfile?.name {
                showToast("Profile: \(name)")
            }
        }
    }

    func saveCurrentAsProfile(name: String) {
        var saved = settings
        saved.profileCaptureMode = selectedCaptureMode
        saved.profileAudioOutputUID = selectedAudioOutputDeviceUID
        profileStore.saveProfile(name: name, settings: saved)
        showToast("Saved Profile: \(name)")
    }

    func captureScreenshot() {
        guard let cgImage = renderer?.captureLatestCGImage() else {
            showToast("No active frame to capture")
            return
        }
        do {
            let url = try CaptureRecorder.savePNGScreenshot(from: cgImage)
            showToast("Saved \(url.lastPathComponent)")
        } catch {
            showToast("Screenshot failed: \(error.localizedDescription)")
        }
    }

    func copyScreenshotToClipboard() {
        guard let cgImage = renderer?.captureLatestCGImage() else {
            showToast("No active frame to copy")
            return
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        showToast("Screenshot copied to clipboard")
    }

    /// `copyToClipboard` also puts the finished file on the clipboard, ready to paste into Discord.
    func saveReplayClip(discordCompact: Bool? = nil, copyToClipboard: Bool = false) {
        if !replayBufferEnabled {
            replayBufferEnabled = true
            showToast("Replay Buffer enabled — press ⌘R again once buffered")
            return
        }
        let compact = discordCompact ?? settings.discordCompactReplay
        showToast(compact ? "Exporting Discord (<10 MB) replay…" : "Saving 30s replay…")
        Task {
            do {
                let url = try await recorder.saveReplayClip(discordCompact: compact)
                if copyToClipboard {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([url as NSURL])
                    showToast("Clip copied — paste it into Discord")
                } else {
                    showToast("Saved \(url.lastPathComponent)")
                }
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastClearTask?.cancel()
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func refreshAudioOutputDevices() {
        audioOutputDevices = AudioOutputDeviceDiscovery.listOutputDevices()
    }

    /// Updates the source list when nothing else keeps it current. `start()` only runs with the viewer
    /// window, but Settings and the menu bar can be opened without it.
    func loadDevicesIfNeeded() {
        guard allVideoDevices.isEmpty || notificationTasks.isEmpty else { return }
        refreshDevices(autoSelect: selectedVideoDeviceID == nil)
        // Capture itself still waits for the viewer.
        if watchdogTask != nil, selectedVideoDeviceID != nil, !isRunning, activeTestPattern == nil {
            reconfigureSession()
        }
    }

    func refreshDevices(autoSelect: Bool = false) {
        refreshAudioOutputDevices()
        let videoDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera],
            mediaType: .video,
            position: .unspecified
        )
        let discoveredVideos = videoDiscovery.devices
            .map { device in
                CaptureDeviceInfo(
                    id: device.uniqueID,
                    name: device.localizedName,
                    manufacturer: device.manufacturer,
                    isExternal: device.deviceType == .external
                )
            }
            .sorted { lhs, rhs in
                if lhs.isExternal != rhs.isExternal { return lhs.isExternal }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }

        let audioDiscovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .microphone],
            mediaType: .audio,
            position: .unspecified
        )
        let discoveredAudios = audioDiscovery.devices
            .map { device in
                CaptureDeviceInfo(
                    id: device.uniqueID,
                    name: device.localizedName,
                    manufacturer: device.manufacturer,
                    isExternal: device.deviceType == .external
                )
            }
            .sorted { lhs, rhs in
                if lhs.isExternal != rhs.isExternal { return lhs.isExternal }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }

        allVideoDevices = discoveredVideos
        allAudioDevices = discoveredAudios

        let availableVideos = videoDevices
        let availableAudios = audioDevices

        if let currentVideo = selectedVideoDeviceID,
           !availableVideos.contains(where: { $0.id == currentVideo }) {
            selectedVideoDeviceID = nil
        }
        if let currentAudio = selectedAudioDeviceID,
           !availableAudios.contains(where: { $0.id == currentAudio }) {
            selectedAudioDeviceID = nil
        }

        if autoSelect || selectedVideoDeviceID == nil {
            let preferred = UserDefaults.standard.string(forKey: Self.preferredVideoKey)
            if let remembered = availableVideos.first(where: { $0.id == preferred && $0.isExternal }) {
                selectedVideoDeviceID = remembered.id
            } else if let externalVideo = availableVideos.first(where: { $0.isExternal }) {
                selectedVideoDeviceID = externalVideo.id
            } else if autoSelect, let firstVideo = availableVideos.first {
                selectedVideoDeviceID = firstVideo.id
            }
        }

        if selectedAudioDeviceID == nil, let videoID = selectedVideoDeviceID {
            selectedAudioDeviceID = matchAudioDevice(forVideoID: videoID)
        }
    }

    func reconfigureSession(isRecovery: Bool = false) {
        endTestPattern()
        guard cameraPermission == .authorized else { return }
        watchdog.sessionConfigured(
            at: CACurrentMediaTime(), manualMode: selectedCaptureMode != nil, isRecovery: isRecovery
        )
        if !isRecovery { isSignalLost = false }
        let videoID = selectedVideoDeviceID
        let isBuiltInCamera = videoID.flatMap { id in
            allVideoDevices.first(where: { $0.id == id }).map { !$0.isExternal }
        } ?? false
        renderer?.setSourceIsBuiltInCamera(isBuiltInCamera)
        let audioID = (microphonePermission == .authorized) ? selectedAudioDeviceID : nil
        pipeline.configureAndStart(
            videoDeviceID: videoID,
            audioDeviceID: audioID,
            mode: selectedCaptureMode,
            preferTenBit: settings.hdrInputMode.prefersTenBit
        )
    }

    /// Re-enumerates capture devices and tears down / rebuilds the active session (⌥⌘R).
    /// Recovers from hung or unplugged cards without relaunching the app.
    func restartCaptureCard() {
        guard cameraPermission == .authorized else {
            showToast("Allow camera access in System Settings first")
            return
        }
        refreshDevices(autoSelect: selectedVideoDeviceID == nil)
        guard selectedVideoDeviceID != nil else {
            showToast("No capture card connected")
            return
        }
        showToast("Restarting capture card…")
        reconfigureSession()
    }

    func exportProfiles(to url: URL) throws {
        let data = try profileStore.exportProfilesData()
        try data.write(to: url, options: .atomic)
        showToast("Exported \(profileStore.profiles.count) profiles")
    }

    @discardableResult
    func importProfiles(from url: URL) throws -> ProfileImportResult {
        let data = try Data(contentsOf: url)
        let result = try profileStore.importProfiles(from: data)
        if let active = profileStore.activeProfile {
            adopt(active.settings)
        }
        showToast("Imported \(result.added) new, updated \(result.updated)")
        return result
    }

    private func requestPermissions() async {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        refreshPermissionStatus()
    }

    /// Re-reads camera and microphone authorization (on app activation and inside the setup guide).
    func refreshPermissionStatus() {
        cameraPermission = Self.permissionStatus(for: .video)
        microphonePermission = Self.permissionStatus(for: .audio)
    }

    private static func permissionStatus(for mediaType: AVMediaType) -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized: return .authorized
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    private func observeDeviceNotifications() {
        guard notificationTasks.isEmpty else { return }

        let connectedTask = Task { [weak self] in
            for await notification in NotificationCenter.default.notifications(named: AVCaptureDevice.wasConnectedNotification) {
                guard let self else { break }
                let connectedID = (notification.object as? AVCaptureDevice)?.uniqueID
                let previousVideo = self.selectedVideoDeviceID
                let previousAudio = self.selectedAudioDeviceID
                self.refreshDevices(autoSelect: previousVideo == nil)

                // Return to the card the user picked, or follow the newest one when asked to.
                let preferred = UserDefaults.standard.string(forKey: Self.preferredVideoKey)
                if let connectedID, connectedID != self.selectedVideoDeviceID,
                   connectedID == preferred || self.autoSwitchToNewSource,
                   self.videoDevices.contains(where: { $0.id == connectedID && $0.isExternal }) {
                    self.selectedVideoDeviceID = connectedID
                    self.selectedAudioDeviceID = self.matchAudioDevice(forVideoID: connectedID)
                }

                if let external = self.videoDevices.first(where: { $0.isExternal }) {
                    if self.videoDevices.first(where: { $0.id == self.selectedVideoDeviceID })?.isExternal != true {
                        self.selectedVideoDeviceID = external.id
                        self.selectedAudioDeviceID = self.matchAudioDevice(forVideoID: external.id)
                    }
                    if self.autoLaunchOnUSBConnect {
                        self.onExternalCaptureConnected?()
                    }
                }
                if self.selectedVideoDeviceID != previousVideo || self.selectedAudioDeviceID != previousAudio {
                    self.reconfigureSession()
                }
            }
        }

        let disconnectedTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: AVCaptureDevice.wasDisconnectedNotification) {
                guard let self else { break }
                let previousVideo = self.selectedVideoDeviceID
                let previousAudio = self.selectedAudioDeviceID
                self.refreshDevices(autoSelect: false)
                if let current = self.selectedVideoDeviceID, current != previousVideo {
                    self.selectedAudioDeviceID = self.matchAudioDevice(forVideoID: current)
                    self.showToast("Switched to \(self.selectedVideoDeviceName ?? "another source")")
                }
                if self.selectedVideoDeviceID != previousVideo || self.selectedAudioDeviceID != previousAudio {
                    self.reconfigureSession()
                }
            }
        }

        let wakeTask = Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification) {
                // USB devices take a moment to re-enumerate after sleep.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { break }
                guard self.activeTestPattern == nil else { continue }
                self.refreshDevices(autoSelect: self.selectedVideoDeviceID == nil)
                self.reconfigureSession()
            }
        }

        notificationTasks = [connectedTask, disconnectedTask, wakeTask]
    }

    private func matchAudioDevice(forVideoID videoID: String) -> String? {
        guard let video = videoDevices.first(where: { $0.id == videoID }) else { return nil }
        guard video.isExternal else { return nil }

        let externalAudios = audioDevices.filter(\.isExternal)
        if let exactMatch = externalAudios.first(where: {
            $0.name.localizedCaseInsensitiveContains(video.name) ||
            video.name.localizedCaseInsensitiveContains($0.name)
        }) {
            return exactMatch.id
        }
        if !video.manufacturer.isEmpty,
           let manufacturerMatch = externalAudios.first(where: {
               $0.manufacturer.caseInsensitiveCompare(video.manufacturer) == .orderedSame
           }) {
            return manufacturerMatch.id
        }
        return externalAudios.first?.id
    }
}

// MARK: - Low-Latency Capture Pipeline

private final class CapturePipeline: NSObject,
    AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate,
    @unchecked Sendable {

    private let renderer: MetalVideoRenderer?
    private let audioEngine: DelayedAudioEngine
    private let recorder: CaptureRecorder

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.metalcast.capture.session", qos: .userInitiated)
    private let videoOutputQueue = DispatchQueue(label: "com.metalcast.capture.video", qos: .userInteractive)
    private let audioOutputQueue = DispatchQueue(label: "com.metalcast.capture.audio", qos: .userInteractive)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    var onSessionStateChange: (@Sendable (Bool, String, String?) -> Void)?

    private struct FrameState {
        var lastFrame: Double?
        var clock: CMClock?
        var runtimeError: String?
    }
    private let frameState = OSAllocatedUnfairLock<FrameState>(uncheckedState: FrameState())
    private var runtimeErrorObserver: NSObjectProtocol?

    private static let logger = Logger(subsystem: "com.metalcast", category: "capture")

    /// Host time of the last video frame from the card, including frames dropped as late.
    var lastFrameTime: Double? { frameState.withLockUnchecked { $0.lastFrame } }
    var lastRuntimeError: String? { frameState.withLockUnchecked { $0.runtimeError } }

    init(
        renderer: MetalVideoRenderer?,
        audioEngine: DelayedAudioEngine,
        recorder: CaptureRecorder
    ) {
        self.renderer = renderer
        self.audioEngine = audioEngine
        self.recorder = recorder
        super.init()

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)

        audioOutput.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true
        ]
        audioOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)

        // The session stops itself after a runtime error; the watchdog then sees the stall and rebuilds it.
        runtimeErrorObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
            let description = error?.localizedDescription
            self?.frameState.withLockUnchecked { $0.runtimeError = description }
        }
    }

    deinit {
        if let runtimeErrorObserver {
            NotificationCenter.default.removeObserver(runtimeErrorObserver)
        }
    }

    /// Resumes once all queued session work has run.
    func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async { continuation.resume() }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.audioEngine.stop()
            self.renderer?.clear()
            self.onSessionStateChange?(false, "", nil)
        }
    }

    func configureAndStart(videoDeviceID: String?, audioDeviceID: String?, mode: CaptureMode?, preferTenBit: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            guard let videoDeviceID,
                  let videoDevice = AVCaptureDevice(uniqueID: videoDeviceID) else {
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                self.audioEngine.stop()
                self.renderer?.clear()
                self.onSessionStateChange?(false, "", nil)
                return
            }

            // A hung card only recovers when the session is fully stopped before being rebuilt.
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.audioEngine.stop()
            self.renderer?.resetSourceState()
            self.frameState.withLockUnchecked { state in
                state.lastFrame = nil
                state.runtimeError = nil
            }

            self.session.beginConfiguration()

            for input in self.session.inputs {
                self.session.removeInput(input)
            }
            for output in self.session.outputs {
                self.session.removeOutput(output)
            }

            let videoInput: AVCaptureDeviceInput
            do {
                videoInput = try AVCaptureDeviceInput(device: videoDevice)
            } catch {
                self.session.commitConfiguration()
                self.onSessionStateChange?(false, "", "Unable to open video device: \(error.localizedDescription)")
                return
            }

            guard self.session.canAddInput(videoInput) else {
                self.session.commitConfiguration()
                self.onSessionStateChange?(false, "", "Cannot add video input to capture session.")
                return
            }
            self.session.addInput(videoInput)

            let modes = CaptureMode.resolvedModes(for: videoDevice)
            let picked = mode.flatMap { CaptureMode.match($0, in: modes.map(\.mode)) }
                ?? CaptureMode.automatic(from: modes.map(\.mode), preferTenBit: preferTenBit)
            let chosen = modes.first { $0.mode == picked }
            var formatSummary = ""
            var preferredPixelFormat: OSType = kCVPixelFormatType_32BGRA

            // Held until the session is running: startRunning() can otherwise put the card back on its
            // default frame rate (issue #2, 25 fps on MS2130S cards).
            var isDeviceLocked = false
            defer {
                if isDeviceLocked { videoDevice.unlockForConfiguration() }
            }

            if let chosen {
                do {
                    try videoDevice.lockForConfiguration()
                    isDeviceLocked = true
                    Self.apply(chosen, to: videoDevice)

                    let subType = CMFormatDescriptionGetMediaSubType(chosen.format.formatDescription)
                    if subType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                       subType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
                        preferredPixelFormat = subType
                    } else if chosen.mode.isTenBit {
                        // Replaced by a 10-bit format below if the output supports one.
                        preferredPixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    }
                } catch {
                    // Fall back to device default format
                    Self.logger.error("Could not lock the video device: \(error.localizedDescription, privacy: .public)")
                }
            }

            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: preferredPixelFormat,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]

            guard self.session.canAddOutput(self.videoOutput) else {
                self.session.commitConfiguration()
                self.onSessionStateChange?(false, "", "Cannot add video output to capture session.")
                return
            }
            self.session.addOutput(self.videoOutput)
            if chosen?.mode.isTenBit == true {
                let available = self.videoOutput.availableVideoPixelFormatTypes
                let tenBit = [
                    kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                    kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                ].first { available.contains($0) }
                if let tenBit {
                    self.videoOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: tenBit,
                        kCVPixelBufferMetalCompatibilityKey as String: true
                    ]
                }
            }

            var hasAudio = false
            if let audioDeviceID,
               let audioDevice = AVCaptureDevice(uniqueID: audioDeviceID),
               let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
               self.session.canAddInput(audioInput) {
                self.session.addInput(audioInput)
                if self.session.canAddOutput(self.audioOutput) {
                    self.session.addOutput(self.audioOutput)
                    hasAudio = true
                }
            }

            self.session.commitConfiguration()

            if let chosen, isDeviceLocked {
                Self.apply(chosen, to: videoDevice)
            }

            if hasAudio {
                self.audioEngine.start()
            } else {
                self.audioEngine.stop()
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
            if let chosen {
                if isDeviceLocked, Self.apply(chosen, to: videoDevice) {
                    Self.logger.notice("The mode changed while the session started; set it again")
                }
                // Report what the card is really using, not what was requested.
                let dims = CMVideoFormatDescriptionGetDimensions(videoDevice.activeFormat.formatDescription)
                formatSummary = CaptureMode.summary(
                    width: Int(dims.width), height: Int(dims.height),
                    frameDuration: videoDevice.activeVideoMinFrameDuration
                )
            }
            let clock = self.session.synchronizationClock
            self.frameState.withLockUnchecked { $0.clock = clock }

            self.onSessionStateChange?(self.session.isRunning, formatSummary, nil)
        }
    }

    /// Sets the format and frame rate where they differ from `target`. The device must be locked.
    /// Returns whether anything had to be set.
    @discardableResult
    private static func apply(_ target: CaptureMode.Resolved, to device: AVCaptureDevice) -> Bool {
        var changed = false
        // The format goes first: setting a duration the active format does not support raises an exception.
        if device.activeFormat != target.format {
            device.activeFormat = target.format
            changed = true
        }
        if !CaptureMode.isSameRate(device.activeVideoMinFrameDuration, target.frameDuration)
            || !CaptureMode.isSameRate(device.activeVideoMaxFrameDuration, target.frameDuration) {
            device.activeVideoMinFrameDuration = target.frameDuration
            device.activeVideoMaxFrameDuration = target.frameDuration
            changed = true
        }
        return changed
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let now = CACurrentMediaTime()
            let clock = frameState.withLockUnchecked { state -> CMClock? in
                state.lastFrame = now
                return state.clock
            }
            renderer?.render(
                pixelBuffer: pixelBuffer,
                captureTime: Self.hostTime(of: sampleBuffer, clock: clock, now: now)
            )
            recorder.appendVideo(sampleBuffer: sampleBuffer)
        } else if output === audioOutput {
            audioEngine.enqueue(sampleBuffer: sampleBuffer)
            recorder.appendAudio(sampleBuffer: sampleBuffer)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didDrop sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard output === videoOutput else { return }
        frameState.withLockUnchecked { $0.lastFrame = CACurrentMediaTime() }
        renderer?.metrics.recordCaptureDrop()
    }

    /// Frame timestamp on the host clock, or nil if the card's clock gives an implausible value.
    private static func hostTime(of sampleBuffer: CMSampleBuffer, clock: CMClock?, now: Double) -> Double? {
        guard let clock else { return nil }
        let host = CMSyncConvertTime(
            CMSampleBufferGetPresentationTimeStamp(sampleBuffer), from: clock, to: CMClockGetHostTimeClock()
        ).seconds
        return host.isFinite && host <= now && now - host < 1 ? host : nil
    }
}
