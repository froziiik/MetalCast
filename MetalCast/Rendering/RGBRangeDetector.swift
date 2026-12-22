import CoreVideo
import Foundation

/// Detects consoles sending RGB Limited (16–235) into a card that treats it as Full.
/// Needs evidence at both ends before switching, and any true black or white switches back at once.
struct RGBRangeDetector: Sendable {
    private(set) var isLimited = false
    private var framesUntilSample = 0
    private var limitedEvidence = 0

    /// Samples showing both a 16-level black floor and a 235-level white ceiling (about 4 s at 60 fps).
    private static let requiredEvidence = 24
    private static let sampleEvery = 10

    mutating func observe(_ pixelBuffer: CVPixelBuffer) {
        framesUntilSample -= 1
        guard framesUntilSample <= 0, let signature = FrameSignature(pixelBuffer: pixelBuffer) else { return }
        framesUntilSample = Self.sampleEvery

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isVideoRangeYCbCr = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        observe(levels: signature.samples, isVideoRangeYCbCr: isVideoRangeYCbCr)
    }

    /// `levels` are raw samples. Video-range luma is expanded first: a correct signal then spans
    /// 0–255, and one that was limited before the card converted it still spans only 16–235.
    mutating func observe(levels: [UInt8], isVideoRangeYCbCr: Bool) {
        guard !levels.isEmpty else { return }
        var outside = 0
        var floor = 0
        var ceiling = 0
        for level in levels {
            let value = isVideoRangeYCbCr ? (Int(level) - 16) * 255 / 219 : Int(level)
            if value < 11 || value > 242 {
                outside += 1
            } else if value <= 18 {
                floor += 1
            } else if value >= 230 {
                ceiling += 1
            }
        }
        // Tolerate a few ringing or noise samples.
        let threshold = max(1, levels.count / 500)
        if outside > threshold {
            limitedEvidence = 0
            isLimited = false
        } else if floor > threshold && ceiling > threshold {
            limitedEvidence += 1
            if limitedEvidence >= Self.requiredEvidence { isLimited = true }
        }
    }
}
