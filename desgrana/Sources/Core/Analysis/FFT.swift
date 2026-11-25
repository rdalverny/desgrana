// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// In-place iterative radix-2 complex FFT. Cross-platform (no Accelerate).
struct FFT {
    enum Direction {
        case forward
        case inverse
    }

    let size: Int
    private let cosTable: [Double]
    private let sinTable: [Double]
    private let bitReversed: [Int]

    /// `size` must be a power of two.
    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0)
        self.size = size

        let half = size / 2
        cosTable = (0 ..< half).map { cos(2 * Double.pi * Double($0) / Double(size)) }
        sinTable = (0 ..< half).map { sin(2 * Double.pi * Double($0) / Double(size)) }

        let bits = size.trailingZeroBitCount
        bitReversed = (0 ..< size).map { i in
            var r = 0
            var v = i
            for _ in 0 ..< bits {
                r = r << 1 | v & 1
                v >>= 1
            }
            return r
        }
    }

    /// The inverse is scaled by 1/size, so inverse(forward(x)) == x.
    func transform(re: inout [Double], im: inout [Double], _ direction: Direction) {
        precondition(re.count == size && im.count == size)

        for i in 0 ..< size {
            let j = bitReversed[i]
            if j > i {
                re.swapAt(i, j)
                im.swapAt(i, j)
            }
        }

        let sign: Double = direction == .forward ? -1 : 1
        var length = 2
        while length <= size {
            let half = length / 2
            let step = size / length
            var start = 0
            while start < size {
                for k in 0 ..< half {
                    let wr = cosTable[k * step]
                    let wi = sign * sinTable[k * step]
                    let p = start + k
                    let q = p + half
                    let tr = re[q] * wr - im[q] * wi
                    let ti = re[q] * wi + im[q] * wr
                    re[q] = re[p] - tr
                    im[q] = im[p] - ti
                    re[p] += tr
                    im[p] += ti
                }
                start += length
            }
            length *= 2
        }

        guard direction == .inverse else { return }
        let scale = 1 / Double(size)
        for i in 0 ..< size {
            re[i] *= scale
            im[i] *= scale
        }
    }

    static func size(atLeast n: Int) -> Int {
        var s = 2
        while s < n {
            s <<= 1
        }
        return s
    }
}
