import CoreVideo
import Foundation

/// Sparse 8-bit luma grid read from a capture buffer on the CPU. Cheap enough to take per frame and
/// available before any GPU work, so repeated frames can be skipped instead of interpolated.
struct FrameSignature: Equatable, Sendable {
    static let columns = 128
    static let rows = 72

    var samples: [UInt8]

    struct Difference: Equatable, Sendable {
        /// Fraction of samples that changed by more than capture noise.
        var changedFraction: Double
        /// Mean absolute difference, 0...1.
        var mean: Double
        /// Fraction of samples that moved to another brightness bin, 0...1. Low for camera pans.
        var histogramShift: Double

        var isDuplicate: Bool { changedFraction < 0.0004 }
        /// Both the pixels and the overall brightness distribution changed: a cut, not motion.
        var isSceneCut: Bool { mean > 0.12 && histogramShift > 0.35 }
    }

    init(samples: [UInt8]) {
        self.samples = samples
    }

    init?(pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let planar = CVPixelBufferIsPlanar(pixelBuffer)
        let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) : CVPixelBufferGetBaseAddress(pixelBuffer)
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : CVPixelBufferGetBytesPerRow(pixelBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard let base, width > 0, height > 0 else { return nil }

        let bytesPerSample: Int
        let byteOffset: Int
        switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            (bytesPerSample, byteOffset) = (2, 1) // High byte of the little-endian 16-bit sample.
        case kCVPixelFormatType_32BGRA:
            (bytesPerSample, byteOffset) = (4, 1) // Green stands in for luma.
        default:
            guard planar else { return nil }
            (bytesPerSample, byteOffset) = (1, 0)
        }

        let pointer = base.assumingMemoryBound(to: UInt8.self)
        samples = [UInt8](unsafeUninitializedCapacity: Self.columns * Self.rows) { buffer, count in
            for row in 0..<Self.rows {
                let line = pointer + ((row * 2 + 1) * height / (Self.rows * 2)) * stride + byteOffset
                for column in 0..<Self.columns {
                    buffer[row * Self.columns + column] =
                        line[((column * 2 + 1) * width / (Self.columns * 2)) * bytesPerSample]
                }
            }
            count = Self.columns * Self.rows
        }
    }

    func difference(from other: FrameSignature) -> Difference {
        let count = min(samples.count, other.samples.count)
        guard count > 0 else { return Difference(changedFraction: 1, mean: 1, histogramShift: 1) }
        var changed = 0
        var total = 0
        var bins = [Int](repeating: 0, count: 16)
        samples.withUnsafeBufferPointer { lhs in
            other.samples.withUnsafeBufferPointer { rhs in
                for index in 0..<count {
                    let delta = abs(Int(lhs[index]) - Int(rhs[index]))
                    total += delta
                    if delta > 3 { changed += 1 }
                    bins[Int(lhs[index] >> 4)] += 1
                    bins[Int(rhs[index] >> 4)] -= 1
                }
            }
        }
        return Difference(
            changedFraction: Double(changed) / Double(count),
            mean: Double(total) / Double(count) / 255,
            histogramShift: Double(bins.reduce(0) { $0 + abs($1) }) / Double(2 * count)
        )
    }
}

/// Finds the game's real frame rate inside a faster capture feed (30-in-60, 40-in-120, ...) and
/// tells the renderer which capture frames carry new content.
struct CadenceDetector: Sendable {
    enum Decision: Equatable, Sendable {
        case newFrame
        case repeatedFrame
        /// New content that must not be interpolated from the previous frame.
        case sceneCut
    }

    /// Consecutive matching gaps needed before repeated frames are dropped.
    private static let gapsToLock = 8
    /// Mismatching gaps, while locked, that end the lock.
    private static let missesToUnlock = 2

    private(set) var captureInterval: Double = 1.0 / 60
    /// Capture frames per unique game frame once a stable repeat pattern is found, otherwise 1.
    private(set) var repeatCount = 1

    private var lastArrival: Double?
    private var lastAccepted: Double?
    private var reference: FrameSignature?
    /// The immediately preceding capture frame, when a manual rate skipped it.
    private var skipped: FrameSignature?
    private var framesSinceUnique = 0
    private var candidateGap = 0
    private var matchingGaps = 0
    private var misses = 0

    /// Interval between unique game frames, when it is known to differ from the capture interval.
    func contentInterval(for setting: GameFrameRate) -> Double? {
        if let manual = setting.interval { return max(manual, captureInterval) }
        return repeatCount > 1 ? captureInterval * Double(repeatCount) : nil
    }

    mutating func classify(_ signature: FrameSignature, at time: Double, setting: GameFrameRate) -> Decision {
        if let lastArrival {
            let delta = time - lastArrival
            if delta <= 0 || delta > 0.25 {
                self = CadenceDetector()
            } else {
                // Capped so one late USB frame does not distort the estimate.
                captureInterval += 0.1 * (min(delta, captureInterval * 2) - captureInterval)
            }
        }
        lastArrival = time

        guard let reference, let lastAccepted else {
            accept(signature, at: time)
            return .newFrame
        }
        let difference = signature.difference(from: reference)

        var acceptedAt = time
        if let manual = setting.interval {
            repeatCount = 1
            if time - lastAccepted < manual - captureInterval * 0.5 {
                skipped = signature
                return .repeatedFrame
            }
            // This frame repeats the one just skipped, so we are taking the late copy of each game
            // frame. Back-date it by one capture frame so the next one is taken on arrival.
            if let skipped, !difference.isDuplicate, signature.difference(from: skipped).isDuplicate {
                acceptedAt -= captureInterval
            }
            skipped = nil
        } else {
            updatePattern(isDuplicate: difference.isDuplicate)
            // Until a pattern locks, every frame passes through.
            if repeatCount > 1 && difference.isDuplicate { return .repeatedFrame }
        }

        // The reference only advances on changed content, so slow drift is not mistaken for repeats.
        accept(difference.isDuplicate ? reference : signature, at: acceptedAt)
        return difference.isSceneCut ? .sceneCut : .newFrame
    }

    private mutating func accept(_ signature: FrameSignature, at time: Double) {
        reference = signature
        lastAccepted = time
    }

    private mutating func updatePattern(isDuplicate: Bool) {
        framesSinceUnique += 1
        guard !isDuplicate else { return }
        let gap = framesSinceUnique
        framesSinceUnique = 0

        if gap == candidateGap {
            matchingGaps += 1
            misses = 0
        } else if gap > 8 {
            // A still image or pause menu says nothing about cadence.
            return
        } else {
            misses += 1
            if misses >= Self.missesToUnlock || repeatCount == 1 {
                candidateGap = gap
                matchingGaps = 1
                misses = 0
                repeatCount = 1
            }
        }
        if candidateGap > 1, matchingGaps >= Self.gapsToLock {
            repeatCount = candidateGap
        } else if candidateGap <= 1 {
            repeatCount = 1
        }
    }
}
