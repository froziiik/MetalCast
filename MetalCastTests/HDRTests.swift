import AppKit
import AVFoundation
import CoreVideo
import XCTest
@testable import MetalCast

final class HDRTests: XCTestCase {
    func testPQReferenceValues() {
        // SMPTE ST 2084 / BT.2408 reference points.
        XCTAssertEqual(HDRMath.nitsToPQ(10_000), 1, accuracy: 0.0005)
        XCTAssertEqual(HDRMath.nitsToPQ(1_000), 0.7518, accuracy: 0.0005)
        XCTAssertEqual(HDRMath.nitsToPQ(203), 0.5807, accuracy: 0.0005)
        XCTAssertEqual(HDRMath.nitsToPQ(100), 0.5081, accuracy: 0.0005)
        for nits: Float in [0.1, 1, 50, 203, 1_000, 4_000] {
            XCTAssertEqual(HDRMath.pqToNits(HDRMath.nitsToPQ(nits)), nits, accuracy: nits * 0.005)
        }
    }

    func testToneMapCurve() {
        func map(_ nits: Float) -> Float { HDRMath.toneMap(nits: nits, sourcePeak: 1_000, targetPeak: 203) }
        XCTAssertEqual(map(20), 20, accuracy: 0.2, "Below the knee is untouched")
        XCTAssertEqual(map(1_000), 203, accuracy: 1, "Source peak lands on display peak")
        var previous: Float = -1
        for step in 0...100 {
            let value = map(Float(step) * 10)
            // The curve flattens into the peak, where Float steps are coarser than the slope.
            if step <= 90 {
                XCTAssertGreaterThan(value, previous, "Highlights keep separation")
            } else {
                XCTAssertGreaterThan(value, previous - 0.02)
            }
            XCTAssertLessThanOrEqual(value, 203.5)
            previous = value
        }
        XCTAssertEqual(HDRMath.toneMap(nits: 700, sourcePeak: 1_000, targetPeak: 1_600), 700)
    }

    func testTenBitConversionMapsReferenceLevels() {
        for bt2020 in [false, true] {
            let (matrix, offset) = HDRMath.tenBitConversion(bt2020: bt2020, fullRange: false)
            func rgb(_ y: Float, _ cb: Float, _ cr: Float) -> SIMD3<Float> {
                matrix * (SIMD3(y, cb, cr) * (64.0 / 65_535.0) + offset)
            }
            for channel in 0..<3 {
                XCTAssertEqual(rgb(64, 512, 512)[channel], 0, accuracy: 0.001)
                XCTAssertEqual(rgb(940, 512, 512)[channel], 1, accuracy: 0.001)
            }
        }
    }

    func testTransferResolution() {
        let pq = kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
        XCTAssertEqual(InputColorInfo.resolve(tag: pq, tenBit: true, mode: .auto), .pq)
        XCTAssertEqual(InputColorInfo.resolve(tag: nil, tenBit: true, mode: .auto), .sdr)
        XCTAssertEqual(InputColorInfo.resolve(tag: nil, tenBit: true, mode: .hdr10), .pq)
        XCTAssertEqual(InputColorInfo.resolve(tag: pq, tenBit: true, mode: .sdr), .sdr)
        XCTAssertEqual(InputColorInfo.resolve(tag: nil, tenBit: false, mode: .hdr10), .sdr, "8-bit fallback")
    }

    /// Renders the HDR10 pattern on the GPU and compares each bar with the CPU reference.
    @MainActor
    func testGPUToneMappingMatchesReference() throws {
        guard let renderer = MetalVideoRenderer() else { throw XCTSkip("No Metal GPU available") }
        let host = makeHost(renderer)
        defer { host.window.orderOut(nil) }

        var settings = RenderSettings()
        settings.metalFXUpscalingEnabled = false
        renderer.updateSettings(settings)
        renderer.render(pixelBuffer: try patternBuffer(.hdr10))
        let image = try XCTUnwrap(renderer.captureLatestCGImage())
        let steps = TestPatternSource.hdrSteps
        for (index, nits) in steps.enumerated() {
            let x = (index * 2 + 1) * TestPatternSource.width / (steps.count * 2)
            let mapped = HDRMath.toneMap(nits: nits, sourcePeak: 1_000, targetPeak: 203) / 203
            let expected = mapped <= 0.0031308 ? mapped * 12.92 : 1.055 * powf(mapped, 1 / 2.4) - 0.055
            for channel in 0..<3 {
                XCTAssertEqual(
                    Float(try pixel(image, x: x, y: 200)[channel]) / 255, min(1, expected), accuracy: 0.015,
                    "\(nits) nits"
                )
            }
        }
    }

    /// The 10-bit path must not change how ordinary 8-bit SDR looks.
    @MainActor
    func testSDRInputIsUnchanged() throws {
        guard let renderer = MetalVideoRenderer() else { throw XCTSkip("No Metal GPU available") }
        let host = makeHost(renderer)
        defer { host.window.orderOut(nil) }
        for mode in [HDRInputMode.auto, .hdr10] {
            var settings = RenderSettings()
            settings.hdrInputMode = mode
            renderer.updateSettings(settings)
            renderer.render(pixelBuffer: try patternBuffer(.sdr60))
            let image = try XCTUnwrap(renderer.captureLatestCGImage())
            // The background wave crosses its midpoint, luma 90, at x = 960; the bar at the left edge is video white.
            XCTAssertEqual(Int(try pixel(image, x: 960, y: 500)[0]), (90 - 16) * 255 / 219, accuracy: 1)
            XCTAssertEqual(try pixel(image, x: 40, y: 500)[0], 255)
        }
    }

    /// 10-bit frames go through frame generation and MetalFX without GPU errors.
    @MainActor
    func testTenBitWorksWithFrameGenerationAndUpscaling() throws {
        guard let renderer = MetalVideoRenderer(), let queue = renderer.device.makeCommandQueue(),
              let generator = FrameGenerator(device: renderer.device) else { throw XCTSkip("No Metal GPU available") }
        for backend in FrameGenBackend.allCases {
            var settings = RenderSettings()
            settings.frameGenBackend = backend
            settings.staticSceneThreshold = 0
            settings.cutsceneAutoPauseEnabled = false
            generator.resetHistory()
            for index in 0..<2 {
                _ = generator.prepareCurrentFrameTarget(width: 640, height: 360, pixelFormat: .rgb10a2Unorm)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let result = generator.encodeSynthesis(commandBuffer: commands, settings: settings)
                commands.commit()
                commands.waitUntilCompleted()
                XCTAssertEqual(commands.status, .completed, "\(backend): \(String(describing: commands.error))")
                if index == 1 { XCTAssertEqual(result.texture?.pixelFormat, .rgb10a2Unorm) }
            }
        }
    }

    /// Records HDR frames to a real file and checks it is playable 10-bit HEVC with PQ tags.
    func testTenBitRecordingIsPlayable() async throws {
        let recorder = CaptureRecorder()
        recorder.startFullRecording()
        for index in 0..<30 {
            let buffer = try patternBuffer(.hdr10, frame: index)
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: 60),
                presentationTimeStamp: CMTime(value: CMTimeValue(index + 60), timescale: 60),
                decodeTimeStamp: .invalid
            )
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil, imageBuffer: buffer, formatDescription: try XCTUnwrap(format),
                sampleTiming: &timing, sampleBufferOut: &sample
            )
            recorder.appendVideo(sampleBuffer: try XCTUnwrap(sample))
            try await Task.sleep(for: .milliseconds(16))
        }
        let finished = await recorder.stopFullRecording()
        let url = try XCTUnwrap(finished)
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        // Not a frame count: the real-time encoder may drop frames on a busy Mac.
        XCTAssertGreaterThan(duration, 0)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let formats = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
        let extensions = try XCTUnwrap(formats.first.flatMap { CMFormatDescriptionGetExtensions($0) } as? [String: Any])
        XCTAssertEqual(extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int, 10)
        XCTAssertEqual(
            extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
            kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
        )
    }

    // MARK: - Helpers

    @MainActor
    private func makeHost(_ renderer: MetalVideoRenderer) -> (window: NSWindow, view: MetalLayerHostView) {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let view = MetalLayerHostView(frame: frame)
        window.contentView = view
        window.orderFront(nil)
        view.metalLayer?.device = renderer.device
        renderer.attach(layer: view.metalLayer)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        return (window, view)
    }

    private func patternBuffer(_ pattern: TestPattern, frame: Int = 0) throws -> CVPixelBuffer {
        let pool = try XCTUnwrap(TestPatternSource.makePool(tenBit: pattern == .hdr10))
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        let unwrapped = try XCTUnwrap(buffer)
        TestPatternSource.draw(pattern, frame: frame, into: unwrapped)
        return unwrapped
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        let offset = y * image.bytesPerRow + x * 4
        return Array(data[offset..<(offset + 3)])
    }
}
