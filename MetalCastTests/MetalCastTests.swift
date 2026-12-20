import Foundation
import Metal
import XCTest
@testable import MetalCast

final class MetalCastTests: XCTestCase {

    func testAudioRingBufferZeroDelayAndGain() {
        let buffer = AudioDelayRingBuffer(sampleRate: 48_000)
        buffer.delayMs = 0
        buffer.gain = 0.5

        let frameCount = 1024
        let inputLeft = (0..<frameCount).map { Float($0) / Float(frameCount) }
        let inputRight = (0..<frameCount).map { -Float($0) / Float(frameCount) }

        inputLeft.withUnsafeBufferPointer { lPtr in
            inputRight.withUnsafeBufferPointer { rPtr in
                buffer.writeStereo(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frameCount)
            }
        }

        var outLeft = [Float](repeating: 0, count: 512)
        var outRight = [Float](repeating: 0, count: 512)
        outLeft.withUnsafeMutableBufferPointer { lOut in
            outRight.withUnsafeMutableBufferPointer { rOut in
                buffer.readStereo(intoLeft: lOut.baseAddress!, right: rOut.baseAddress!, frameCount: 512)
            }
        }

        // Verify non-zero audio output scaled by gain (0.5)
        XCTAssertTrue(outLeft.contains { $0 > 0.01 })
        XCTAssertTrue(outRight.contains { $0 < -0.01 })
        XCTAssertLessThanOrEqual(outLeft.max() ?? 1, 0.51)
    }

    func testAudioRingBufferDelayPrimesBeforeOutput() {
        let buffer = AudioDelayRingBuffer(sampleRate: 48_000)
        buffer.delayMs = 100 // 4800 frames required before playback primes

        let smallChunk = [Float](repeating: 1.0, count: 512)
        smallChunk.withUnsafeBufferPointer { ptr in
            buffer.writeStereo(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 512)
        }

        var outLeft = [Float](repeating: -1, count: 512)
        var outRight = [Float](repeating: -1, count: 512)
        outLeft.withUnsafeMutableBufferPointer { lOut in
            outRight.withUnsafeMutableBufferPointer { rOut in
                buffer.readStereo(intoLeft: lOut.baseAddress!, right: rOut.baseAddress!, frameCount: 512)
            }
        }

        // Should output silence while priming the 100ms delay buffer
        XCTAssertTrue(outLeft.allSatisfy { $0 == 0 })
        XCTAssertTrue(outRight.allSatisfy { $0 == 0 })

        // Feed 5000 more frames to exceed 4800 + 512 threshold
        let largeChunk = [Float](repeating: 0.75, count: 5000)
        largeChunk.withUnsafeBufferPointer { ptr in
            buffer.writeStereo(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 5000)
        }

        outLeft.withUnsafeMutableBufferPointer { lOut in
            outRight.withUnsafeMutableBufferPointer { rOut in
                buffer.readStereo(intoLeft: lOut.baseAddress!, right: rOut.baseAddress!, frameCount: 512)
            }
        }
        // writeIndex = 5512, target delay = 4800 + 512 => readIndex starts at 200 (still in the 1.0 chunk)
        // and crosses into the 0.75 chunk at offset 312 (512 - 200).
        // Full-scale samples pass through the soft limiter (-1 dBFS threshold).
        XCTAssertEqual(outLeft[0], AudioDelayRingBuffer.limit(1.0), accuracy: 0.001)
        XCTAssertEqual(outLeft[511], 0.75, accuracy: 0.001)
    }

    @MainActor
    func testProfileStorePersistenceAndDefaults() {
        let suiteName = "com.metalcast.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ProfileStore(defaults: defaults)
        XCTAssertEqual(store.profiles.count, 4)
        XCTAssertEqual(store.profiles[0].name, "Competitive FPS")
        XCTAssertEqual(store.profiles[1].name, "30 FPS Story Mode")
        XCTAssertEqual(store.profiles[2].name, "Retro CRT")
        XCTAssertEqual(store.profiles[3].name, "Lowest Latency")

        var custom = RenderSettings()
        custom.audioDelayMs = 42
        custom.frameGenEnabled = true
        store.saveProfile(name: "Halo Custom", settings: custom)
        XCTAssertEqual(store.profiles.count, 5)

        // Reload from same UserDefaults suite
        let reloaded = ProfileStore(defaults: defaults)
        XCTAssertEqual(reloaded.profiles.count, 5)
        XCTAssertEqual(reloaded.activeProfile?.name, "Halo Custom")
        XCTAssertEqual(reloaded.activeProfile?.settings.audioDelayMs, 42)

        // Built-in profiles cannot be deleted
        let builtInID = reloaded.profiles[0].id
        reloaded.deleteProfile(builtInID)
        XCTAssertEqual(reloaded.profiles.count, 5)

        // Custom profile can be deleted
        let customID = reloaded.profiles.last!.id
        reloaded.deleteProfile(customID)
        XCTAssertEqual(reloaded.profiles.count, 4)
    }

    func testAudioRingBufferBoostIsLimitedToFullScale() {
        let buffer = AudioDelayRingBuffer(sampleRate: 48_000)
        buffer.delayMs = 0
        buffer.gain = 5.0 // clamps to the 200% ceiling
        XCTAssertEqual(buffer.gain, AudioDelayRingBuffer.maxGain, accuracy: 0.0001)

        // Below the limiter threshold, gain is linear and untouched.
        XCTAssertEqual(AudioDelayRingBuffer.limit(0.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(AudioDelayRingBuffer.limit(-0.5), -0.5, accuracy: 1e-6)

        // Peaks above the threshold are compressed smoothly and never exceed full scale.
        XCTAssertLessThanOrEqual(abs(AudioDelayRingBuffer.limit(4.0)), 1.0)
        XCTAssertGreaterThan(AudioDelayRingBuffer.limit(4.0), 0.99)
        XCTAssertEqual(AudioDelayRingBuffer.limit(4.0), -AudioDelayRingBuffer.limit(-4.0), accuracy: 1e-6)

        let frameCount = 1024
        let input = [Float](repeating: 0.8, count: frameCount)
        input.withUnsafeBufferPointer { ptr in
            buffer.writeStereo(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: frameCount)
        }

        var outLeft = [Float](repeating: 0, count: 512)
        var outRight = [Float](repeating: 0, count: 512)
        outLeft.withUnsafeMutableBufferPointer { lOut in
            outRight.withUnsafeMutableBufferPointer { rOut in
                buffer.readStereo(intoLeft: lOut.baseAddress!, right: rOut.baseAddress!, frameCount: 512)
            }
        }

        // 0.8 input × 2.0 boost = 1.6 linear, limited just under 1.0 with no hard clipping.
        XCTAssertTrue(outLeft.allSatisfy { $0 > 0.95 && $0 <= 1.0 })
        XCTAssertTrue(outRight.allSatisfy { $0 > 0.95 && $0 <= 1.0 })
    }

    func testCustomEQNormalizationAndPersistence() throws {
        var settings = RenderSettings()
        XCTAssertEqual(settings.customEQGains, CustomEQ.defaultGains)
        XCTAssertEqual(settings.customEQGains.count, CustomEQ.bandCount)

        settings.audioEQPreset = .custom
        settings.customEQGains = [99, -99, 3.5, 1]
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(RenderSettings.self, from: data)

        XCTAssertEqual(decoded.audioEQPreset, .custom)
        XCTAssertEqual(decoded.customEQGains.count, CustomEQ.bandCount)
        XCTAssertEqual(decoded.customEQGains[0], CustomEQ.maxGainDb)
        XCTAssertEqual(decoded.customEQGains[1], CustomEQ.minGainDb)
        XCTAssertEqual(decoded.customEQGains[2], 3.5)
        XCTAssertEqual(decoded.customEQGains[3], 1)
        XCTAssertEqual(decoded.customEQGains[4], 0)

        // Legacy settings JSON without customEQGains decodes with neutral bands.
        let legacy = Data(#"{"audioEQPreset":"Night Mode"}"#.utf8)
        let legacySettings = try JSONDecoder().decode(RenderSettings.self, from: legacy)
        XCTAssertEqual(legacySettings.audioEQPreset, .nightMode)
        XCTAssertEqual(legacySettings.customEQGains, CustomEQ.defaultGains)
    }

    @MainActor
    func testLowestLatencyBuiltInProfileAndMigration() throws {
        let builtIns = ProfileStore.defaultProfiles()
        XCTAssertEqual(builtIns.count, 4)
        let lowest = builtIns[3]
        XCTAssertEqual(lowest.id.uuidString, "00000000-0000-0000-0000-000000000004")
        XCTAssertEqual(lowest.name, "Lowest Latency")
        XCTAssertTrue(lowest.isBuiltIn)

        let settings = lowest.settings
        XCTAssertFalse(settings.frameGenEnabled)
        XCTAssertFalse(settings.metalFXUpscalingEnabled)
        XCTAssertFalse(settings.debandingEnabled)
        XCTAssertFalse(settings.crtEnabled)
        XCTAssertFalse(settings.edrEnabled)
        XCTAssertFalse(settings.splitScreenComparison)
        XCTAssertEqual(settings.sharpening, 0)
        XCTAssertNil(settings.lutPath)
        XCTAssertEqual(settings.audioDelayMs, 0)
        XCTAssertEqual(settings.audioEQPreset, .flat)

        // Simulate a v1.1.2 store containing only the original three built-ins.
        let suiteName = "com.metalcast.tests.migration.\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: suiteName)!
        defer { testDefaults.removePersistentDomain(forName: suiteName) }
        let legacyProfiles = Array(builtIns.prefix(3))
        testDefaults.set(try JSONEncoder().encode(legacyProfiles), forKey: "com.metalcast.profiles.v1")

        let store = ProfileStore(defaults: testDefaults)
        XCTAssertEqual(store.profiles.count, 4)
        XCTAssertEqual(store.profiles.last?.name, "Lowest Latency")
        XCTAssertEqual(store.profiles.last?.settings.metalFXUpscalingEnabled, false)

        // Migration is idempotent across reloads.
        let reloaded = ProfileStore(defaults: testDefaults)
        XCTAssertEqual(reloaded.profiles.count, 4)
    }

    func testProfileTransferPreservesUnknownFields() throws {
        let json = """
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "name": "Future Profile",
            "isBuiltIn": false,
            "controllerLayout": "dualsense",
            "settings": {
              "audioDelayMs": 33,
              "frameGenEnabled": true,
              "futureHDRMode": "pq",
              "futureNested": { "brightness": 900, "enabled": true }
            }
          }
        ]
        """
        let decoded = try JSONDecoder().decode([GameProfile].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.count, 1)
        let profile = decoded[0]
        XCTAssertEqual(profile.settings.audioDelayMs, 33)
        XCTAssertTrue(profile.settings.frameGenEnabled)
        XCTAssertEqual(profile.unknownProfileFields["controllerLayout"], .string("dualsense"))
        XCTAssertEqual(profile.unknownSettingsFields["futureHDRMode"], .string("pq"))
        XCTAssertEqual(
            profile.unknownSettingsFields["futureNested"],
            .object(["brightness": .number(900), "enabled": .bool(true)])
        )

        let reencoded = try JSONEncoder().encode(profile)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        XCTAssertEqual(object["controllerLayout"] as? String, "dualsense")
        let settingsObject = try XCTUnwrap(object["settings"] as? [String: Any])
        XCTAssertEqual(settingsObject["futureHDRMode"] as? String, "pq")
        let nested = try XCTUnwrap(settingsObject["futureNested"] as? [String: Any])
        XCTAssertEqual(nested["brightness"] as? Int, 900)
        XCTAssertEqual(nested["enabled"] as? Bool, true)
        XCTAssertEqual(settingsObject["audioDelayMs"] as? Double, 33)

        // Re-decoding the exported profile yields an identical value, unknown fields included.
        let roundTripped = try JSONDecoder().decode(GameProfile.self, from: reencoded)
        XCTAssertEqual(roundTripped, profile)
    }

    @MainActor
    func testProfileExportImportMergesByName() throws {
        let sourceSuite = "com.metalcast.tests.export.\(UUID().uuidString)"
        let destSuite = "com.metalcast.tests.import.\(UUID().uuidString)"
        let sourceDefaults = UserDefaults(suiteName: sourceSuite)!
        let destDefaults = UserDefaults(suiteName: destSuite)!
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            destDefaults.removePersistentDomain(forName: destSuite)
        }

        let source = ProfileStore(defaults: sourceDefaults)
        var custom = RenderSettings()
        custom.audioDelayMs = 42
        custom.audioEQPreset = .custom
        custom.customEQGains[2] = 5
        source.saveProfile(name: "Halo Custom", settings: custom)
        let exported = try source.exportProfilesData()

        let destination = ProfileStore(defaults: destDefaults)
        // A fresh store already has the four built-ins: importing updates them and adds Halo Custom.
        let result = try destination.importProfiles(from: exported)
        XCTAssertEqual(result.updated, 4)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(destination.profiles.count, 5)
        let halo = try XCTUnwrap(destination.profiles.first(where: { $0.name == "Halo Custom" }))
        XCTAssertEqual(halo.settings.audioDelayMs, 42)
        XCTAssertEqual(halo.settings.audioEQPreset, .custom)
        XCTAssertEqual(halo.settings.customEQGains[2], 5)
        XCTAssertFalse(halo.isBuiltIn)

        // Re-importing updates in place instead of duplicating profiles.
        let again = try destination.importProfiles(from: exported)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.updated, 5)
        XCTAssertEqual(destination.profiles.count, 5)

        // Bare [GameProfile] arrays are accepted as well as the versioned envelope.
        let bare = try JSONEncoder().encode([GameProfile(name: "Bare Import", settings: RenderSettings())])
        let bareResult = try destination.importProfiles(from: bare)
        XCTAssertEqual(bareResult.added, 1)
        XCTAssertEqual(destination.profiles.count, 6)

        // Empty files are rejected with a readable error.
        XCTAssertThrowsError(try destination.importProfiles(from: Data("[]".utf8))) { error in
            XCTAssertEqual(error as? ProfileTransferError, .emptyImport)
        }
    }

    func testStaticSceneThresholdDetection() {
        XCTAssertTrue(FrameGenerator.isStaticScene(meanMotion: 0.0001, threshold: 0.0003))
        XCTAssertFalse(FrameGenerator.isStaticScene(meanMotion: 0.001, threshold: 0.0003))
        // Threshold 0 disables auto-pause
        XCTAssertFalse(FrameGenerator.isStaticScene(meanMotion: 0.0, threshold: 0.0))

        // 15% of screen moving (e.g. person on webcam or car in static scene) should NOT pause
        var cells = [Float](repeating: 0.0, count: 256)
        for i in 0..<38 { cells[i] = 0.002 }
        let active = cells.withUnsafeBufferPointer {
            FrameGenerator.activeRegionMotion(from: $0.baseAddress!, count: 256)
        }
        XCTAssertFalse(FrameGenerator.isStaticScene(meanMotion: active, threshold: 0.0003))
    }

    func testFrameGenerationTargetRespectsDisplayAndRefreshLock() throws {
        XCTAssertEqual(FrameGenTarget.triple.outputRate(inputRate: 30, displayRate: 360, refreshLock: .auto), 90)
        XCTAssertEqual(FrameGenTarget.quadruple.outputRate(inputRate: 60, displayRate: 360, refreshLock: .auto), 240)
        XCTAssertEqual(FrameGenTarget.quadruple.outputRate(inputRate: 60, displayRate: 144, refreshLock: .auto), 144)
        XCTAssertEqual(FrameGenTarget.adaptive.outputRate(inputRate: 60, displayRate: 360, refreshLock: .hz160), 160)
        XCTAssertEqual(FrameGenTarget.adaptive.outputRate(inputRate: 60, displayRate: 480, refreshLock: .auto), 360)

        let oldProfile = Data(#"{"targetRefreshRate":120,"frameGenEnabled":true}"#.utf8)
        var settings = try JSONDecoder().decode(RenderSettings.self, from: oldProfile)
        XCTAssertEqual(settings.frameGenTarget, .double)
        XCTAssertEqual(settings.targetRefreshRate, .hz120)
        settings.frameGenTarget = .adaptive
        settings.targetRefreshRate = .hz360
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(RenderSettings.self, from: encoded), settings)
    }

    func testFramePacingUsesOnePhasePerScheduledDisplaySlot() throws {
        var pacing = FramePacing()
        let start = 1.0 / 30
        XCTAssertFalse(pacing.recordArrival(at: 0))
        XCTAssertTrue(pacing.recordArrival(at: start))

        for tick in 0..<12 {
            let phase = pacing.phase(at: start + Double(tick) / 360, outputRate: 120, displayRate: 360, interpolates: true)
            if tick.isMultiple(of: 3) {
                XCTAssertEqual(try XCTUnwrap(phase), Float(tick / 3 + 1) / 4, accuracy: 0.0001)
            } else {
                XCTAssertNil(phase)
            }
        }

        XCTAssertFalse(pacing.recordArrival(at: 1))
        XCTAssertEqual(pacing.phase(at: 1, outputRate: 120, displayRate: 360, interpolates: false), 1)
    }

    func testFractionalDisplayCadenceHitsAverageTarget() {
        var pacing = FramePacing()
        var presented = 0
        for tick in 0..<144 {
            if pacing.phase(at: Double(tick) / 144, outputRate: 90, displayRate: 144, interpolates: false) != nil {
                presented += 1
            }
        }
        XCTAssertEqual(presented, 90)
    }

    func testMetalWarpUsesRequestedPhaseAndFallsBackOnCuts() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let generator = FrameGenerator(device: device) else {
            throw XCTSkip("No Metal GPU available")
        }

        let region = MTLRegionMake2D(0, 0, 1, 1)
        let color = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        color.storageMode = .shared
        color.usage = [.shaderRead, .shaderWrite]
        let flow = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 1, height: 1, mipmapped: false)
        flow.storageMode = .shared
        flow.usage = .shaderRead
        let pair = try FrameGenerator.PreparedPair(
            previous: XCTUnwrap(device.makeTexture(descriptor: color)),
            current: XCTUnwrap(device.makeTexture(descriptor: color)),
            flow: XCTUnwrap(device.makeTexture(descriptor: flow)),
            output: XCTUnwrap(device.makeTexture(descriptor: color))
        )
        pair.flow.replace(region: region, mipmapLevel: 0, withBytes: [UInt32(0)], bytesPerRow: 4)
        pair.previous.replace(region: region, mipmapLevel: 0, withBytes: [UInt8(0), 0, 0, 255], bytesPerRow: 4)

        func warp(current: UInt8, phase: Float) throws -> UInt8 {
            pair.current.replace(region: region, mipmapLevel: 0, withBytes: [current, current, current, 255], bytesPerRow: 4)
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertNotNil(generator.encodeWarp(
                commandBuffer: commandBuffer, pair: pair, settings: RenderSettings(), phase: phase, highRate: true
            ))
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(commandBuffer.status, .completed)
            var pixel = [UInt8](repeating: 0, count: 4)
            pair.output.getBytes(&pixel, bytesPerRow: 4, from: region, mipmapLevel: 0)
            return pixel[0]
        }

        XCTAssertEqual(try warp(current: 16, phase: 0.25), 4)
        XCTAssertEqual(try warp(current: 16, phase: 0.75), 12)
        XCTAssertEqual(try warp(current: 255, phase: 0.25), 0)
        XCTAssertEqual(try warp(current: 255, phase: 0.75), 255)
    }

    func testLetterboxCutsceneDetection() {
        XCTAssertTrue(FrameGenerator.isLetterboxedCutscene(topBarLuma: 0.01, bottomBarLuma: 0.01, centerLuma: 0.35))
        XCTAssertFalse(FrameGenerator.isLetterboxedCutscene(topBarLuma: 0.25, bottomBarLuma: 0.30, centerLuma: 0.35))
        // Pure black loading screen should not be misclassified as a cutscene
        XCTAssertFalse(FrameGenerator.isLetterboxedCutscene(topBarLuma: 0.0, bottomBarLuma: 0.0, centerLuma: 0.01))
    }

    func testCubeLUTParsing() {
        let sampleCube = """
        TITLE "Identity 2x2x2"
        LUT_3D_SIZE 2
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let parsed = LUTLoader.parseCube(contents: sampleCube)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.dimension, 2)
        XCTAssertEqual(parsed?.rgbaData.count, 32)
    }

    @MainActor
    func testUpdateCheckerVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer(remote: "v1.1.0", current: "1.0.1"))
        XCTAssertTrue(UpdateChecker.isNewer(remote: "2.0.0", current: "1.9.9"))
        XCTAssertFalse(UpdateChecker.isNewer(remote: "v1.1.0", current: "1.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer(remote: "1.0.1", current: "1.1.0"))
    }

    @MainActor
    func testDeviceBlacklistStorePersistenceAndRestore() {
        let suiteName = "com.metalcast.tests.blacklist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DeviceBlacklistStore(defaults: defaults)
        store.blacklistVideo(id: "facetime-hd", name: "FaceTime HD Camera")
        store.blacklistAudio(id: "macbook-mic", name: "MacBook Pro Microphone")

        XCTAssertTrue(store.isVideoBlacklisted("facetime-hd"))
        XCTAssertTrue(store.isAudioBlacklisted("macbook-mic"))

        let reloaded = DeviceBlacklistStore(defaults: defaults)
        XCTAssertTrue(reloaded.isVideoBlacklisted("facetime-hd"))
        XCTAssertTrue(reloaded.isAudioBlacklisted("macbook-mic"))

        reloaded.restoreVideo(id: "facetime-hd")
        reloaded.restoreAudio(id: "macbook-mic")
        XCTAssertFalse(reloaded.isVideoBlacklisted("facetime-hd"))
        XCTAssertFalse(reloaded.isAudioBlacklisted("macbook-mic"))
    }

    func testMetalShadersCompileOnSystemGPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available")
        }

        let rendererLib = try device.makeLibrary(source: MetalVideoRenderer.shaderSource, options: nil)
        XCTAssertNotNil(rendererLib.makeFunction(name: "vertexFullQuad"))
        XCTAssertNotNil(rendererLib.makeFunction(name: "vertexAspectFit"))
        XCTAssertNotNil(rendererLib.makeFunction(name: "fragmentIngestBGRA"))
        XCTAssertNotNil(rendererLib.makeFunction(name: "fragmentIngestYCbCr"))
        XCTAssertNotNil(rendererLib.makeFunction(name: "fragmentPresent"))

        let fgLib = try device.makeLibrary(source: FrameGenerator.shaderSource, options: nil)
        XCTAssertNotNil(fgLib.makeFunction(name: "computeOpticalFlow"))
        XCTAssertNotNil(fgLib.makeFunction(name: "reduceMotionAndLetterbox"))
        XCTAssertNotNil(fgLib.makeFunction(name: "synthesizeIntermediateFrame"))
    }

    func testMetalFXFrameGeneratorExecutesWithoutHanging() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let fg = FrameGenerator(device: device) else {
            throw XCTSkip("No Metal GPU available")
        }

        var settings = RenderSettings()
        settings.frameGenEnabled = true
        settings.frameGenBackend = .metalFX
        settings.staticSceneThreshold = 0.0 // Force synthesis even on uniform frames

        // Frame 1 (populates history)
        _ = fg.prepareCurrentFrameTarget(width: 640, height: 360, pixelFormat: .bgra8Unorm)
        guard let cmd1 = queue.makeCommandBuffer() else { XCTFail(); return }
        _ = fg.encodeSynthesis(commandBuffer: cmd1, settings: settings)
        cmd1.commit()
        cmd1.waitUntilCompleted()
        XCTAssertEqual(cmd1.status, .completed)

        // Frame 2 (triggers MTLFXFrameInterpolator synthesis)
        _ = fg.prepareCurrentFrameTarget(width: 640, height: 360, pixelFormat: .bgra8Unorm)
        guard let cmd2 = queue.makeCommandBuffer() else { XCTFail(); return }
        let result = fg.encodeSynthesis(commandBuffer: cmd2, settings: settings)
        cmd2.commit()
        cmd2.waitUntilCompleted()
        XCTAssertEqual(cmd2.status, .completed, "MetalFX command buffer failed: \(String(describing: cmd2.error))")
        XCTAssertNotNil(result.texture)
    }

    /// Regression: toggling Frame Generation used to raise `CAMetalLayerInvalidOperation`
    /// ("-setMaximumDrawableCount should not be called when using CAMetalDisplayLink.") and abort the app.
    @MainActor
    func testLayerDrawableCountUpdatesAreSafeWithDisplayPacedFrameGeneration() throws {
        guard let renderer = MetalVideoRenderer() else {
            throw XCTSkip("No Metal GPU available")
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = MetalLayerHostView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        let layer = try XCTUnwrap(host.metalLayer)
        layer.device = renderer.device
        renderer.attach(layer: layer)
        spinMainLoop()

        var settings = RenderSettings()
        renderer.updateSettings(settings)
        spinMainLoop()
        XCTAssertEqual(layer.maximumDrawableCount, 2)

        // Enable display-paced frame generation: the display link now owns drawable configuration.
        host.configureDisplayLink(renderer: renderer, enabled: true)
        spinMainLoop()

        // SwiftUI re-attaches the layer and pushes settings on every change while the link is active.
        settings.frameGenEnabled = true
        renderer.updateSettings(settings)
        renderer.attach(layer: layer)
        spinMainLoop()

        // Turning frame generation off tears the link down first, then restores a drawable count of 2.
        settings.frameGenEnabled = false
        renderer.updateSettings(settings)
        host.configureDisplayLink(renderer: renderer, enabled: false)
        spinMainLoop()
        XCTAssertEqual(layer.maximumDrawableCount, 2)

        // Non-paced settings still request 3 drawables when no display link is attached.
        settings.frameGenEnabled = true
        renderer.updateSettings(settings)
        spinMainLoop()
        XCTAssertEqual(layer.maximumDrawableCount, 3)

        // A settings change can land before SwiftUI detaches the link; that must not touch the layer either.
        host.configureDisplayLink(renderer: renderer, enabled: true)
        spinMainLoop()
        settings.frameGenEnabled = false
        renderer.updateSettings(settings)
        spinMainLoop()
        host.configureDisplayLink(renderer: renderer, enabled: false)
        spinMainLoop()
        XCTAssertEqual(layer.maximumDrawableCount, 2)
    }

    @MainActor
    private func spinMainLoop(_ seconds: TimeInterval = 0.08) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
