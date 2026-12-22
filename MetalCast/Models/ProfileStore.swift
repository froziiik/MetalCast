import Foundation
import Observation

@MainActor
@Observable
final class ProfileStore {
    private static let storageKey = "com.metalcast.profiles.v1"
    private static let activeIDKey = "com.metalcast.activeProfileID.v1"

    private let defaults: UserDefaults

    private(set) var profiles: [GameProfile] = []
    var activeProfileID: UUID? {
        didSet {
            if let activeProfileID {
                defaults.set(activeProfileID.uuidString, forKey: Self.activeIDKey)
            } else {
                defaults.removeObject(forKey: Self.activeIDKey)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    var activeProfile: GameProfile? {
        profiles.first { $0.id == activeProfileID }
    }

    func selectProfile(_ id: UUID) -> RenderSettings? {
        guard let profile = profiles.first(where: { $0.id == id }) else { return nil }
        activeProfileID = id
        return profile.settings
    }

    func selectProfile(at index: Int) -> RenderSettings? {
        guard profiles.indices.contains(index) else { return nil }
        let profile = profiles[index]
        activeProfileID = profile.id
        return profile.settings
    }

    func saveProfile(name: String, settings: RenderSettings) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let existingIndex = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            profiles[existingIndex].settings = settings
            activeProfileID = profiles[existingIndex].id
        } else {
            let newProfile = GameProfile(name: trimmed, settings: settings, isBuiltIn: false)
            profiles.append(newProfile)
            activeProfileID = newProfile.id
        }
        persist()
    }

    func updateActiveProfile(settings: RenderSettings) {
        guard let activeProfileID,
              let index = profiles.firstIndex(where: { $0.id == activeProfileID }) else {
            return
        }
        profiles[index].settings = settings
        persist()
    }

    /// Serializes all profiles (including presets) as a versioned JSON envelope.
    func exportProfilesData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(ProfileExportEnvelope(profiles: profiles))
    }

    /// Merges profiles from an exported file. Existing profiles with the same name (case-insensitive)
    /// are updated in place; new profiles are appended. Unknown fields are carried through unchanged.
    @discardableResult
    func importProfiles(from data: Data) throws -> ProfileImportResult {
        let imported: [GameProfile]
        if let envelope = try? JSONDecoder().decode(ProfileExportEnvelope.self, from: data) {
            imported = envelope.profiles
        } else {
            imported = try JSONDecoder().decode([GameProfile].self, from: data)
        }

        var added = 0
        var updated = 0
        for incoming in imported {
            var profile = incoming
            let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            profile.name = trimmed

            if let existingIndex = profiles.firstIndex(where: {
                $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
            }) {
                let existing = profiles[existingIndex]
                profiles[existingIndex] = GameProfile(
                    id: existing.id,
                    name: existing.name,
                    settings: profile.settings,
                    isBuiltIn: existing.isBuiltIn,
                    unknownProfileFields: profile.unknownProfileFields,
                    unknownSettingsFields: profile.unknownSettingsFields
                )
                updated += 1
            } else {
                // Imported profiles are always user profiles, and never reuse an existing identity.
                let id = profiles.contains(where: { $0.id == profile.id }) ? UUID() : profile.id
                profiles.append(
                    GameProfile(
                        id: id,
                        name: profile.name,
                        settings: profile.settings,
                        isBuiltIn: false,
                        unknownProfileFields: profile.unknownProfileFields,
                        unknownSettingsFields: profile.unknownSettingsFields
                    )
                )
                added += 1
            }
        }

        guard added + updated > 0 else { throw ProfileTransferError.emptyImport }
        persist()
        return ProfileImportResult(added: added, updated: updated)
    }

    func deleteProfile(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }),
              !profiles[index].isBuiltIn else {
            return
        }
        profiles.remove(at: index)
        if activeProfileID == id {
            activeProfileID = profiles.first?.id
        }
        persist()
    }

    private func load() {
        let seedProfiles = Self.defaultProfiles()
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([GameProfile].self, from: data),
           !decoded.isEmpty {
            profiles = decoded
            appendMissingBuiltIns(from: seedProfiles)
        } else {
            profiles = seedProfiles
            persist()
        }

        if let savedID = defaults.string(forKey: Self.activeIDKey),
           let uuid = UUID(uuidString: savedID),
           profiles.contains(where: { $0.id == uuid }) {
            activeProfileID = uuid
        } else {
            activeProfileID = profiles.first?.id
        }
    }

    /// Adds built-in profiles introduced in newer releases without touching existing ones.
    private func appendMissingBuiltIns(from seedProfiles: [GameProfile]) {
        let existingIDs = Set(profiles.map(\.id))
        let missing = seedProfiles.filter { $0.isBuiltIn && !existingIDs.contains($0.id) }
        guard !missing.isEmpty else { return }
        profiles.append(contentsOf: missing)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    static func defaultProfiles() -> [GameProfile] {
        var competitive = RenderSettings()
        competitive.rgbRange = .full
        competitive.metalFXUpscalingEnabled = true
        competitive.frameGenEnabled = false
        competitive.crtEnabled = false
        competitive.audioDelayMs = 0

        // Documented "Lowest Latency" set: every optional GPU and audio pass is disabled.
        // Frame generation off, MetalFX spatial upscaling off, CAS sharpening at 0, de-banding off,
        // Retro CRT off, no 3D LUT, EDR/XDR highlight boost off, neutral color, audio delay 0 ms,
        // flat EQ, 16:9 fit with no overscan/zoom/rotation.
        var lowestLatency = RenderSettings()
        lowestLatency.rgbRange = .full
        lowestLatency.contrast = 1.0
        lowestLatency.vibrance = 0.0
        lowestLatency.brightnessBoost = 1.0
        lowestLatency.edrEnabled = false
        lowestLatency.xdrHighlightBoost = 0.0
        lowestLatency.lutPath = nil
        lowestLatency.lutIntensity = 1.0
        lowestLatency.metalFXUpscalingEnabled = false
        lowestLatency.sharpening = 0.0
        lowestLatency.debandingEnabled = false
        lowestLatency.aspectMode = .fit
        lowestLatency.overscanCrop = 0.0
        lowestLatency.customZoom = 1.0
        lowestLatency.rotation = .deg0
        lowestLatency.splitScreenComparison = false
        lowestLatency.crtEnabled = false
        lowestLatency.frameGenEnabled = false
        lowestLatency.targetRefreshRate = .auto
        lowestLatency.audioDelayMs = 0
        lowestLatency.audioEQPreset = .flat

        var story30 = RenderSettings()
        story30.rgbRange = .full
        story30.vibrance = 0.14
        story30.contrast = 1.04
        story30.edrEnabled = true
        story30.xdrHighlightBoost = 0.65
        story30.sharpening = 0.35
        story30.debandingEnabled = true
        story30.metalFXUpscalingEnabled = true
        story30.frameGenEnabled = true
        story30.hudProtectionEnabled = true
        story30.protectBottomLeftHUD = true
        story30.protectTopRightHUD = true
        story30.cutsceneAutoPauseEnabled = true
        story30.targetRefreshRate = .hz60
        story30.audioDelayMs = 16
        story30.audioEQPreset = .cinemaBass

        var retroCRT = RenderSettings()
        retroCRT.rgbRange = .limited
        retroCRT.contrast = 1.08
        retroCRT.vibrance = 0.1
        retroCRT.metalFXUpscalingEnabled = false
        retroCRT.frameGenEnabled = false
        retroCRT.crtEnabled = true
        retroCRT.scanlineIntensity = 0.45
        retroCRT.apertureGrille = 0.25
        retroCRT.screenCurvature = 0.10
        retroCRT.audioDelayMs = 0

        // A 30 fps game in a 60 Hz feed: repeated frames are detected and only real ones interpolated.
        var smooth60 = RenderSettings()
        smooth60.frameGenEnabled = true
        smooth60.frameGenTarget = .double
        smooth60.gameFrameRate = .auto
        smooth60.audioDelayMs = 33

        // Forces PQ on 10-bit input, for cards that deliver HDR without tagging it.
        var hdrCinema = RenderSettings()
        hdrCinema.hdrInputMode = .hdr10
        hdrCinema.hdrToneMapping = .bt2390
        hdrCinema.edrEnabled = true
        hdrCinema.debandingEnabled = false

        return [
            GameProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                name: "Competitive FPS",
                settings: competitive,
                isBuiltIn: true
            ),
            GameProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                name: "30 FPS Story Mode",
                settings: story30,
                isBuiltIn: true
            ),
            GameProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                name: "Retro CRT",
                settings: retroCRT,
                isBuiltIn: true
            ),
            GameProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
                name: "Lowest Latency",
                settings: lowestLatency,
                isBuiltIn: true
            ),
            GameProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
                name: "30→60 Smooth",
                settings: smooth60,
                isBuiltIn: true
            ),
            GameProfile(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000006")!,
                name: "HDR Cinema",
                settings: hdrCinema,
                isBuiltIn: true
            )
        ]
    }
}
