// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// Copies short excerpts of selected channels while the session streams by.
final class ExcerptCollector {
    let starts: [Int]
    let length: Int
    let channels: [Int]  // 0-indexed
    /// Per channel: excerpts back to back, `starts.count * length` samples.
    private(set) var samples: [Int: [Float]] = [:]

    init(channels: [Int], totalFrames: Int,
         length: Int = AnalysisConstants.Lag.excerptFrames,
         candidates: Int = AnalysisConstants.Lag.candidates) {
        self.channels = channels
        self.length = length
        starts = Self.spread(totalFrames: totalFrames, length: length, count: candidates)
        for ch in channels {
            samples[ch] = [Float](repeating: 0, count: starts.count * length)
        }
    }

    /// `count` excerpt starts evenly spread, none overlapping the session end.
    static func spread(totalFrames: Int, length: Int, count: Int) -> [Int] {
        guard totalFrames >= length, count > 0 else { return [] }

        let usable = min(count, totalFrames / length)
        let span = totalFrames - length
        return (0 ..< usable).map { i in
            usable == 1 ? 0 : span * i / (usable - 1)
        }
    }

    func capture(_ meters: [ChannelMeter], blockStart: Int, count: Int) {
        let blockEnd = blockStart + count
        for (e, start) in starts.enumerated() {
            let lo = max(start, blockStart)
            let hi = min(start + length, blockEnd)
            if lo >= hi {
                continue
            }

            for ch in channels {
                let src = meters[ch].buffer + (lo - blockStart)
                samples[ch]!.withUnsafeMutableBufferPointer { dst in
                    let at = e * length + (lo - start)
                    (dst.baseAddress! + at).update(from: src, count: hi - lo)
                }
            }
        }
    }
}

/// Delay and polarity between two channels, aggregated over the excerpts.
public struct LagEstimate: Codable, Equatable {
    /// Delay of the second channel relative to the first, in frames. Positive: the
    /// second channel hears the source later (its microphone is further away).
    public var lagFrames: Int
    /// Median normalized cross-correlation at the best lag, -1...1.
    public var correlation: Double
    public var excerpts: Int
    public var inverted: Bool
    /// Median energy of the first channel over the second on the excerpts, in dB.
    public var levelDiffDB: Double
}

/// One excerpt where the two channels correlate.
private struct LagHit {
    let lag: Int
    let r: Double
    let levelDiffDB: Double
}

enum LagEstimator {
    private struct Spectrum {
        var re: [Double]
        var im: [Double]
        let energy: Double
    }

    /// One estimate per pair of 0-indexed channels; nil without enough correlated excerpts.
    static func estimate(_ collector: ExcerptCollector, pairs: [(Int, Int)], maxLag: Int) -> [LagEstimate?] {
        guard !collector.starts.isEmpty, !pairs.isEmpty else {
            return pairs.map { _ in nil }
        }

        let fft = FFT(size: FFT.size(atLeast: collector.length + maxLag))
        var hits: [[LagHit]] = pairs.map { _ in [] }

        for e in 0 ..< collector.starts.count {
            var spectra: [Int: Spectrum] = [:]
            for ch in collector.channels {
                spectra[ch] = spectrum(collector, ch: ch, excerpt: e, fft: fft)
            }

            for (p, pair) in pairs.enumerated() {
                guard let x = spectra[pair.0], let y = spectra[pair.1] else { continue }
                let best = bestLag(x, y, fft: fft, maxLag: maxLag)
                if abs(best.r) >= AnalysisConstants.Lag.minCorrelation {
                    hits[p].append(LagHit(lag: best.lag, r: best.r, levelDiffDB: 10 * log10(x.energy / y.energy)))
                }
            }
        }

        return hits.map(aggregate)
    }

    /// Nil when the excerpt is too quiet to say anything.
    private static func spectrum(_ collector: ExcerptCollector, ch: Int, excerpt e: Int, fft: FFT) -> Spectrum? {
        let n = collector.length
        let slice = collector.samples[ch]![(e * n) ..< ((e + 1) * n)]
        let mean = slice.reduce(0.0) { $0 + Double($1) } / Double(n)

        var re = [Double](repeating: 0, count: fft.size)
        var energy = 0.0
        for (i, s) in slice.enumerated() {
            let v = Double(s) - mean
            re[i] = v
            energy += v * v
        }

        let rms = (energy / Double(n)).squareRoot()
        guard let db = amplitudeDB(rms), db >= AnalysisConstants.Lag.minExcerptDB else { return nil }

        var im = [Double](repeating: 0, count: fft.size)
        fft.transform(re: &re, im: &im, .forward)
        return Spectrum(re: re, im: im, energy: energy)
    }

    /// c[τ] = Σ x[n] y[n + τ]: peaks at τ = d when y is x delayed by d.
    private static func bestLag(_ x: Spectrum, _ y: Spectrum, fft: FFT, maxLag: Int) -> (lag: Int, r: Double) {
        var re = [Double](repeating: 0, count: fft.size)
        var im = [Double](repeating: 0, count: fft.size)
        for k in 0 ..< fft.size {
            re[k] = x.re[k] * y.re[k] + x.im[k] * y.im[k]
            im[k] = x.re[k] * y.im[k] - x.im[k] * y.re[k]
        }
        fft.transform(re: &re, im: &im, .inverse)

        let norm = (x.energy * y.energy).squareRoot()
        var best = (lag: 0, r: 0.0)
        for lag in -maxLag ... maxLag {
            let c = re[lag >= 0 ? lag : fft.size + lag] / norm
            if abs(c) > abs(best.r) {
                best = (lag, c)
            }
        }
        return best
    }

    private static func aggregate(_ hits: [LagHit]) -> LagEstimate? {
        guard hits.count >= AnalysisConstants.Lag.minExcerpts else { return nil }

        let negative = Double(hits.filter { $0.r < 0 }.count) / Double(hits.count)
        return LagEstimate(
            lagFrames: median(hits.map { Double($0.lag) }).map { Int($0.rounded()) } ?? 0,
            correlation: median(hits.map(\.r)) ?? 0,
            excerpts: hits.count,
            inverted: negative >= AnalysisConstants.Lag.polarityAgreement,
            levelDiffDB: median(hits.map(\.levelDiffDB)) ?? 0)
    }
}

func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }

    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}
