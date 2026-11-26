// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - Starting gains
//
// Gain that brings a track to a common level before mixing. It never raises
// the peak above full scale: a track that already clips gets no boost, the rest
// is mixing work.

public struct SuggestedGain: Equatable {
    public var db: Double
    /// The gain toward the target would push the peak above full scale.
    public var limitedByPeak: Bool
}

/// Gain from `level` to `target`, capped by the headroom above `peakDB`.
public func startingGain(level: Double?, target: Double, peakDB: Double?) -> SuggestedGain? {
    guard let level, let peakDB else { return nil }

    let wanted = target - level
    let headroom = max(-peakDB, 0)
    if wanted <= headroom {
        return SuggestedGain(db: wanted, limitedByPeak: false)
    }
    return SuggestedGain(db: headroom, limitedByPeak: true)
}

private let targetStepDB = 0.1

/// Highest loudness every track reaches without its peak passing 0 dBFS,
/// rounded down to `targetStepDB` so no gain toward it hits the cap.
/// A kick at -30 LUFS with no headroom sets it to -30 for all.
public func commonLUFSTarget(_ tracks: [(lufs: Double, peakDB: Double)]) -> Double? {
    guard let reach = tracks.map({ $0.lufs + max(-$0.peakDB, 0) }).min() else { return nil }
    return (reach / targetStepDB).rounded(.down) * targetStepDB
}
