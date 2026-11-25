// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

private enum FullScale {
    static let int8: Float = 128
    static let int16: Float = 32_768
    static let int24: Float = 8_388_608
    static let int32: Float = 2_147_483_648
    static let int64: Float = 9_223_372_036_854_775_808
}

private let int24SignBit: Int32 = 0x80_0000
private let int24Range: Int32 = 0x100_0000

// swiftlint:disable cyclomatic_complexity
/// Decodes channel `ch` of an interleaved block into floats in -1...1.
/// Integer sizes above 4 bytes keep their 4 most significant bytes.
func decodeChannel(
    _ raw: UnsafeRawPointer,
    frames: Int,
    numChannels: Int,
    ch: Int,
    bytesPerSample: Int,
    isFloat: Bool,
    into out: UnsafeMutablePointer<Float>
) {
    let stride = numChannels * bytesPerSample
    var p = raw + ch * bytesPerSample

    switch (bytesPerSample, isFloat) {
    case (4, true):
        for f in 0 ..< frames {
            out[f] = p.loadUnaligned(as: Float.self)
            p += stride
        }

    case (8, true):
        for f in 0 ..< frames {
            out[f] = Float(p.loadUnaligned(as: Double.self))
            p += stride
        }

    case (1, _):
        // 8-bit WAV is unsigned, centred on 128.
        for f in 0 ..< frames {
            out[f] = (Float(p.load(as: UInt8.self)) - FullScale.int8) / FullScale.int8
            p += stride
        }

    case (2, _):
        for f in 0 ..< frames {
            out[f] = Float(p.loadUnaligned(as: Int16.self)) / FullScale.int16
            p += stride
        }

    case (3, _):
        for f in 0 ..< frames {
            var v = Int32(p.load(as: UInt8.self))
                | Int32(p.load(fromByteOffset: 1, as: UInt8.self)) << 8
                | Int32(p.load(fromByteOffset: 2, as: UInt8.self)) << 16
            if v & int24SignBit != 0 {
                v -= int24Range
            }
            out[f] = Float(v) / FullScale.int24
            p += stride
        }

    case (4, _):
        for f in 0 ..< frames {
            out[f] = Float(p.loadUnaligned(as: Int32.self)) / FullScale.int32
            p += stride
        }

    case (8, _):
        for f in 0 ..< frames {
            out[f] = Float(p.loadUnaligned(as: Int64.self)) / FullScale.int64
            p += stride
        }

    default:
        let top = bytesPerSample - MemoryLayout<Int32>.size
        for f in 0 ..< frames {
            out[f] = Float(p.loadUnaligned(fromByteOffset: top, as: Int32.self)) / FullScale.int32
            p += stride
        }
    }
}
// swiftlint:enable cyclomatic_complexity
