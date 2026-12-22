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
}
