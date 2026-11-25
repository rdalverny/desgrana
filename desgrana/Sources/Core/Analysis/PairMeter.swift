// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// Zero-lag correlation and energy balance of two channels over the whole session.
final class PairMeter {
    let a: Int  // 0-indexed
    let b: Int  // 0-indexed
    private var sums = Sums()

    struct Sums {
        var count = 0
        var x = 0.0
        var y = 0.0
        var xx = 0.0
        var yy = 0.0
        var xy = 0.0

        mutating func add(_ xs: UnsafePointer<Float>, _ ys: UnsafePointer<Float>, count n: Int) {
            for i in 0 ..< n {
                let u = Double(xs[i])
                let v = Double(ys[i])
                x += u
                y += v
                xx += u * u
                yy += v * v
                xy += u * v
            }
            count += n
        }
    }

    init(a: Int, b: Int) {
        self.a = a
        self.b = b
    }

    func measure(_ meters: [ChannelMeter], count: Int) {
        sums.add(meters[a].buffer, meters[b].buffer, count: count)
    }

    /// Pearson correlation, -1...1. Nil when either channel is constant.
    var correlation: Double? {
        let n = Double(sums.count)
        guard n > 0 else { return nil }

        let cov = sums.xy - sums.x * sums.y / n
        let varX = sums.xx - sums.x * sums.x / n
        let varY = sums.yy - sums.y * sums.y / n
        guard varX > 0, varY > 0 else { return nil }

        return cov / (varX * varY).squareRoot()
    }

    /// Energy of `a` over `b` in dB. Nil when either is silent.
    var balanceDB: Double? {
        guard sums.xx > 0, sums.yy > 0 else { return nil }
        return 10 * log10(sums.xx / sums.yy)
    }
}
