import CoreMedia
import CoreVideo
import Foundation

enum TestPattern: String, CaseIterable, Identifiable, Sendable {
    case sdr60 = "Moving Bar (60 fps)"
    case thirtyInSixty = "30 fps in a 60 Hz Feed"
    case hdr10 = "HDR10 Brightness Steps"

    var id: String { rawValue }
}

/// Generates 1080p60 frames without a capture card, to check display, frame generation, and HDR setup.
final class TestPatternSource: @unchecked Sendable {
    static let width = 1920
    static let height = 1080
    static let fps = 60
    /// Bar luminances in the HDR10 pattern, in nits.
    static let hdrSteps: [Float] = [0, 50, 100, 203, 400, 600, 1_000, 4_000]

    private static func code(nits: Float) -> UInt16 {
        UInt16((64 + 876 * HDRMath.nitsToPQ(nits)).rounded()) << 6
    }
    /// Not a multiple of the static-scene detector's 120-pixel sample spacing, which would read as no motion.
    private static let wavePeriod = 192
    private static let wave = (0..<wavePeriod).map {
        UInt8((90 + 50 * sin(2 * Double.pi * Double($0) / Double(wavePeriod))).rounded())
    }
    private static let hdrRow = (0..<width).map { code(nits: hdrSteps[$0 * hdrSteps.count / width]) }
    private static let markerCode = code(nits: 203)

    private let queue = DispatchQueue(label: "com.metalcast.testpattern", qos: .userInteractive)
    private let onFrame: @Sendable (CVPixelBuffer, Double) -> Void
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var frameIndex = 0

    init(onFrame: @escaping @Sendable (CVPixelBuffer, Double) -> Void) {
        self.onFrame = onFrame
    }

    func start(_ pattern: TestPattern) {
        queue.async { [self] in
            timer?.cancel()
            frameIndex = 0
            pool = Self.makePool(tenBit: pattern == .hdr10)
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / Double(Self.fps), leeway: .microseconds(100))
            timer.setEventHandler { [weak self] in self?.emit(pattern) }
            self.timer = timer
            timer.resume()
        }
    }

    /// Returns once no further frame can be delivered.
    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            pool = nil
        }
    }

    private func emit(_ pattern: TestPattern) {
        guard let pool else { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
        Self.draw(pattern, frame: frameIndex, into: buffer)
        frameIndex += 1
        onFrame(buffer, CMClockGetTime(CMClockGetHostTimeClock()).seconds)
    }

    static func makePool(tenBit: Bool) -> CVPixelBufferPool? {
        let format = tenBit
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        return pool
    }

    static func draw(_ pattern: TestPattern, frame: Int, into buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)

        let contentFrame = pattern == .thirtyInSixty ? frame / 2 : frame
        let step = pattern == .thirtyInSixty ? 16 : 8
        let barWidth = 96
        let barX = (contentFrame * step) % (width - barWidth)

        if pattern == .hdr10 {
            // One row, copied down the frame. The moving marker occupies only the bottom eighth.
            func fill(_ y: Int, marker: Bool) {
                let row = (luma + y * lumaStride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    row[x] = marker && x >= barX && x < barX + barWidth
                        ? markerCode : hdrRow[x]
                }
            }
            let markerTop = height * 7 / 8
            fill(0, marker: false)
            for y in 1..<markerTop { memcpy(luma + y * lumaStride, luma, width * 2) }
            fill(markerTop, marker: true)
            for y in (markerTop + 1)..<height {
                memcpy(luma + y * lumaStride, luma + markerTop * lumaStride, width * 2)
            }
            let neutral: UInt16 = 512 << 6
            memset_pattern4(chroma, [neutral, neutral], chromaStride * height / 2)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                  kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                  kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                  kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        } else {
            let row = luma.assumingMemoryBound(to: UInt8.self)
            // The background scrolls too, or frame generation would pause for a static scene.
            let shift = contentFrame * step % wavePeriod
            for x in 0..<width {
                row[x] = x >= barX && x < barX + barWidth ? 235 : wave[(x + wavePeriod - shift) % wavePeriod]
            }
            for y in 1..<height { memcpy(luma + y * lumaStride, luma, width) }
            memset(chroma, 128, chromaStride * height / 2)
        }
    }
}
