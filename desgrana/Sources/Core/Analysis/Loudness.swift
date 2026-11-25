// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// Second-order IIR filter, transposed direct form II.
struct Biquad {
    let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0
    private var z2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// ITU-R BS.1770 K-weighting: a high shelf (head acoustics) then a high pass.
/// Coefficients derived for any rate, matching the BS.1770 table at 48 kHz.
struct KWeighting {
    private enum Shelf {
        static let f0 = 1681.974450955533
        static let gainDB = 3.999843853973347
        static let q = 0.7071752369554196
        static let bandExponent = 0.4996667741545416
    }

    private enum HighPass {
        static let f0 = 38.13547087602444
        static let q = 0.5003270373238773
    }

    private(set) var shelf: Biquad
    private(set) var highPass: Biquad

    init(sampleRate: Double) {
        var k = tan(Double.pi * Shelf.f0 / sampleRate)
        let vh = pow(10, Shelf.gainDB / 20)
        let vb = pow(vh, Shelf.bandExponent)
        var a0 = 1 + k / Shelf.q + k * k
        shelf = Biquad(
            b0: (vh + vb * k / Shelf.q + k * k) / a0,
            b1: 2 * (k * k - vh) / a0,
            b2: (vh - vb * k / Shelf.q + k * k) / a0,
            a1: 2 * (k * k - 1) / a0,
            a2: (1 - k / Shelf.q + k * k) / a0)

        k = tan(Double.pi * HighPass.f0 / sampleRate)
        a0 = 1 + k / HighPass.q + k * k
        highPass = Biquad(
            b0: 1, b1: -2, b2: 1,
            a1: 2 * (k * k - 1) / a0,
            a2: (1 - k / HighPass.q + k * k) / a0)
    }

    mutating func process(_ x: Double) -> Double {
        highPass.process(shelf.process(x))
    }
}

enum Loudness {
    /// 400 ms gating blocks (mean square) from 100 ms windows, step 100 ms.
    static func blocks(_ windows: [Double]) -> [Double] {
        let span = AnalysisConstants.Window.loudnessBlockWindows
        guard windows.count >= span else { return [] }

        var out: [Double] = []
        out.reserveCapacity(windows.count - span + 1)
        var sum = windows[0 ..< span].reduce(0, +)
        out.append(sum / Double(span))
        for i in span ..< windows.count {
            sum += windows[i] - windows[i - span]
            out.append(sum / Double(span))
        }
        return out
    }

    /// Gated integrated loudness (LUFS) of K-weighted block powers already summed
    /// over channels. Nil when every block is below the absolute gate.
    static func integrated(_ blocks: [Double]) -> Double? {
        func lufs(_ power: Double) -> Double {
            AnalysisConstants.Loudness.offset + 10 * log10(power)
        }

        let loud = blocks.filter { $0 > 0 && lufs($0) > AnalysisConstants.Loudness.absoluteGateLUFS }
        guard !loud.isEmpty else { return nil }

        let gate = lufs(loud.reduce(0, +) / Double(loud.count)) + AnalysisConstants.Loudness.relativeGateLU
        let gated = loud.filter { lufs($0) > gate }
        guard !gated.isEmpty else { return nil }

        return lufs(gated.reduce(0, +) / Double(gated.count))
    }
}

/// Power of one frequency over a window (single-bin DFT).
struct Goertzel {
    private let coeff: Double
    private var s1 = 0.0
    private var s2 = 0.0

    init(frequency: Double, sampleRate: Double) {
        coeff = 2 * cos(2 * Double.pi * frequency / sampleRate)
    }

    mutating func process(_ x: Double) {
        let s = x + coeff * s1 - s2
        s2 = s1
        s1 = s
    }

    /// Mean square of the sinusoid at this frequency over `count` samples, then resets.
    mutating func takeMeanSquare(count: Int) -> Double {
        let power = s1 * s1 + s2 * s2 - coeff * s1 * s2
        s1 = 0
        s2 = 0
        let n = Double(count)
        return 2 * power / (n * n)
    }
}

/// 20 log10 of an amplitude, nil for zero.
func amplitudeDB(_ value: Double) -> Double? {
    value > 0 ? 20 * log10(value) : nil
}

/// 10 log10 of a power (mean square), nil for zero.
func powerDB(_ value: Double) -> Double? {
    value > 0 ? 10 * log10(value) : nil
}

func linearAmplitude(db: Double) -> Double {
    pow(10, db / 20)
}
