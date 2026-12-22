@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// One selectable resolution / frame-rate / pixel-format combination exposed by a capture device.
struct CaptureMode: Codable, Hashable, Identifiable, Sendable {
    let width: Int
    let height: Int
    let fps: Double
    /// CoreMedia media subtype (FourCC).
    let pixelFormat: UInt32

    var id: String { "\(width)x\(height)@\(String(format: "%.2f", fps))-\(pixelFormat)" }

    var pixels: Int { width * height }

    var isTenBit: Bool { Self.tenBitFormats.contains(pixelFormat) }

    private static let tenBitFormats: Set<UInt32> = [
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_422YpCbCr10,
        0x7030_3130 // 'p010'
    ]

    var fpsLabel: String {
        abs(fps - fps.rounded()) < 0.02 ? "\(Int(fps.rounded()))" : String(format: "%.2f", fps)
    }

    var pixelFormatLabel: String {
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return "NV12"
        case kCVPixelFormatType_422YpCbCr8, kCVPixelFormatType_422YpCbCr8_yuvs:
            return "YUV 4:2:2"
        case kCVPixelFormatType_32BGRA:
            return "BGRA"
        case kCMVideoCodecType_JPEG, kCMVideoCodecType_JPEG_OpenDML:
            return "MJPEG"
        default:
            let bytes = [24, 16, 8, 0].map { UInt8((pixelFormat >> $0) & 0xFF) }
            let printable = bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
            let code = printable ? String(decoding: bytes, as: UTF8.self) : String(format: "0x%08X", pixelFormat)
            return isTenBit ? "10-bit \(code)" : code
        }
    }

    var label: String { "\(width)×\(height) · \(fpsLabel) fps · \(pixelFormatLabel)" }

    /// Tie-breaker between modes with equal resolution and frame rate.
    fileprivate func formatPriority(preferTenBit: Bool) -> Int {
        if isTenBit { return preferTenBit ? 10 : 1 }
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: return 4
        case kCVPixelFormatType_32BGRA: return 3
        case kCVPixelFormatType_422YpCbCr8, kCVPixelFormatType_422YpCbCr8_yuvs: return 2
        default: return 1
        }
    }

    /// Automatic choice: the highest resolution that still reaches ~60 fps, then the highest frame rate.
    /// A 30 fps 4K mode therefore never wins over a 60 fps 1080p one.
    /// `preferTenBit` restricts the choice to 10-bit modes when the card has any that reach the same rate tier.
    static func automatic(from modes: [CaptureMode], preferTenBit: Bool = false) -> CaptureMode? {
        let fast = modes.filter { $0.fps >= 59.5 }
        var pool = fast.isEmpty ? modes : fast
        if preferTenBit {
            let tenBit = pool.filter(\.isTenBit)
            if !tenBit.isEmpty { pool = tenBit }
        }
        return pool.max { lhs, rhs in
            if lhs.pixels != rhs.pixels { return lhs.pixels < rhs.pixels }
            if abs(lhs.fps - rhs.fps) > 0.5 { return lhs.fps < rhs.fps }
            return lhs.formatPriority(preferTenBit: preferTenBit) < rhs.formatPriority(preferTenBit: preferTenBit)
        }
    }

    /// Finds the saved mode in a card's current list, tolerating tiny frame-rate rounding differences.
    static func match(_ saved: CaptureMode, in modes: [CaptureMode]) -> CaptureMode? {
        modes.first {
            $0.width == saved.width && $0.height == saved.height &&
            $0.pixelFormat == saved.pixelFormat && abs($0.fps - saved.fps) < 0.05
        }
    }

    /// Frame rates worth offering for a supported range: its maximum plus common rates strictly inside it.
    static func offeredRates(min minimum: Double, max maximum: Double) -> [Double] {
        let common: [Double] = [30, 50, 60, 120, 144, 240]
        return common.filter { $0 >= minimum - 0.01 && $0 < maximum - 0.5 } + [maximum]
    }

    /// Whether two frame durations mean the same rate. Keeps 59.94 and 60 fps apart.
    static func isSameRate(_ lhs: CMTime, _ rhs: CMTime) -> Bool {
        guard lhs.isNumeric, rhs.isNumeric, lhs.seconds > 0, rhs.seconds > 0 else { return false }
        return abs(1 / lhs.seconds - 1 / rhs.seconds) < 0.01
    }

    /// "1920×1080 · 60 fps", without the rate if the device reports no usable duration.
    static func summary(width: Int, height: Int, frameDuration: CMTime) -> String {
        let size = "\(width)×\(height)"
        guard frameDuration.isNumeric, frameDuration.seconds > 0 else { return size }
        return "\(size) · \(Int((1 / frameDuration.seconds).rounded())) fps"
    }

    struct Resolved {
        let mode: CaptureMode
        let format: AVCaptureDevice.Format
        let frameDuration: CMTime
    }

    static func resolvedModes(for device: AVCaptureDevice) -> [Resolved] {
        var seen = Set<String>()
        var result: [Resolved] = []
        for format in device.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width > 0, dims.height > 0 else { continue }
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            for range in format.videoSupportedFrameRateRanges {
                for rate in offeredRates(min: range.minFrameRate, max: range.maxFrameRate) {
                    let mode = CaptureMode(
                        width: Int(dims.width), height: Int(dims.height), fps: rate, pixelFormat: subtype
                    )
                    guard seen.insert(mode.id).inserted else { continue }
                    // The device's own duration must be used for the maximum rate; a rounded one can be rejected.
                    let duration = rate == range.maxFrameRate
                        ? range.minFrameDuration
                        : CMTime(value: 1_000, timescale: CMTimeScale((rate * 1_000).rounded()))
                    result.append(Resolved(mode: mode, format: format, frameDuration: duration))
                }
            }
        }
        return result
    }
}

/// Remembers the manually chosen mode for each capture card.
struct CaptureModeStore {
    private static let key = "com.metalcast.captureModes.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var all: [String: CaptureMode] {
        guard let data = defaults.data(forKey: Self.key) else { return [:] }
        return (try? JSONDecoder().decode([String: CaptureMode].self, from: data)) ?? [:]
    }

    func mode(forDevice id: String) -> CaptureMode? { all[id] }

    func setMode(_ mode: CaptureMode?, forDevice id: String) {
        var modes = all
        modes[id] = mode
        if let data = try? JSONEncoder().encode(modes) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
