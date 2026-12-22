import CoreVideo
import Foundation
import simd

enum VideoTransfer: String, Codable, Sendable {
    case sdr = "SDR"
    case pq = "HDR10 PQ"
    case hlg = "HLG"

    var isHDR: Bool { self != .sdr }
}

/// What the renderer actually decoded for the current input frame.
struct InputColorInfo: Equatable, Sendable {
    var bitDepth = 8
    var transfer = VideoTransfer.sdr

    var label: String {
        transfer.isHDR ? transfer.rawValue : "\(bitDepth)-bit SDR"
    }

    static func isTenBit(_ pixelFormat: OSType) -> Bool {
        pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
        pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    /// Signal tags win in Auto. A forced mode only applies to 10-bit input, so a card that falls back
    /// to 8-bit SDR keeps rendering normally.
    static func resolve(pixelBuffer: CVPixelBuffer, mode: HDRInputMode) -> InputColorInfo {
        let tenBit = isTenBit(CVPixelBufferGetPixelFormatType(pixelBuffer))
        let tag = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String
        return InputColorInfo(bitDepth: tenBit ? 10 : 8, transfer: resolve(tag: tag, tenBit: tenBit, mode: mode))
    }

    static func resolve(tag: String?, tenBit: Bool, mode: HDRInputMode) -> VideoTransfer {
        guard tenBit else { return .sdr }
        switch mode {
        case .sdr: return .sdr
        case .hdr10: return .pq
        case .hlg: return .hlg
        case .auto:
            if tag == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { return .pq }
            if tag == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String { return .hlg }
            return .sdr
        }
    }
}

/// CPU reference for the HDR shader maths. The Metal code in `MetalVideoRenderer` mirrors these
/// functions; tests compare GPU output against them.
enum HDRMath {
    private static let m1: Float = 0.1593017578125
    private static let m2: Float = 78.84375
    private static let c1: Float = 0.8359375
    private static let c2: Float = 18.8515625
    private static let c3: Float = 18.6875

    /// SMPTE ST 2084 signal (0...1) to absolute luminance in nits.
    static func pqToNits(_ signal: Float) -> Float {
        let p = powf(max(signal, 0), 1 / m2)
        return 10_000 * powf(max(p - c1, 0) / (c2 - c3 * p), 1 / m1)
    }

    static func nitsToPQ(_ nits: Float) -> Float {
        let y = powf(max(nits, 0) / 10_000, m1)
        return powf((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    /// ITU-R BT.2390 EETF: maps `nits` mastered at `sourcePeak` onto a display peaking at `targetPeak`.
    static func toneMap(nits: Float, sourcePeak: Float, targetPeak: Float) -> Float {
        guard targetPeak < sourcePeak else { return min(nits, targetPeak) }
        let sourcePQ = nitsToPQ(sourcePeak)
        let maxLum = nitsToPQ(targetPeak) / sourcePQ
        let knee = max(0, 1.5 * maxLum - 0.5)
        var e = min(nitsToPQ(nits) / sourcePQ, 1)
        if e > knee {
            let t = (e - knee) / (1 - knee)
            let t2 = t * t
            let t3 = t2 * t
            e = (2 * t3 - 3 * t2 + 1) * knee + (t3 - 2 * t2 + t) * (1 - knee) + (3 * t2 - 2 * t3) * maxLum
        }
        return pqToNits(e * sourcePQ)
    }

    /// Y'CbCr to R'G'B' for 10-bit samples stored in the top bits of 16-bit unorm textures.
    static func tenBitConversion(bt2020: Bool, fullRange: Bool) -> (matrix: simd_float3x3, offset: SIMD3<Float>) {
        let kr: Float = bt2020 ? 0.2627 : 0.2126
        let kb: Float = bt2020 ? 0.0593 : 0.0722
        let kg = 1 - kr - kb
        // 16-bit unorm value of 10-bit code 1.
        let code: Float = 64.0 / 65_535.0
        let yScale = 1 / ((fullRange ? 1_023 : 876) * code)
        let cScale = 1 / ((fullRange ? 1_023 : 896) * code)
        let matrix = simd_float3x3(
            SIMD3(yScale, yScale, yScale),
            SIMD3(0, -2 * kb * (1 - kb) / kg * cScale, 2 * (1 - kb) * cScale),
            SIMD3(2 * (1 - kr) * cScale, -2 * kr * (1 - kr) / kg * cScale, 0)
        )
        let offset = SIMD3<Float>(fullRange ? 0 : -64 * code, -512 * code, -512 * code)
        return (matrix, offset)
    }
}
