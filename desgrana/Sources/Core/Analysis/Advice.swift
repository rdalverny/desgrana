// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - What the measures mean, and what to do

extension FindingKind {
    var advice: String {
        switch self {
        case .clipping:
            return "Listen at these timecodes. Lower the preamp gain next time; a declipper can partly repair it."
        case .lowLevel:
            return "Raise the preamp gain next time. Normalizing in post also raises the noise."
        case .nearEmpty:
            return "Check whether the source was used at all; if not, leave this track out of the mix."
        case .dcOffset:
            return "Apply a 20-30 Hz high-pass filter or a DC removal in the DAW."
        case .dropout:
            return "Listen at these timecodes; check the cable, stagebox or digital link of this input."
        case .hum:
            return "Likely a ground loop: try a ground lift on the DI next time. In post, a notch or de-hum filter."
        case .phaseInverted:
            return "Flip the polarity (Ø) of one side and check the mono sum gets fuller."
        case .dualMono:
            return "Same signal twice: import it as a single mono track."
        case .imbalance:
            return "Check the cable and the gain of the quieter side."
        case .polarity:
            return "Flip the polarity (Ø) of the second channel and check the low end gets fuller."
        case .takeSizeMismatch:
            return "The file length differs from the recorder log: check the card for write errors."
        case .missingTakes:
            return "Copy the missing take files from the card."
        case .simultaneousDropout:
            return "The recorder failed to write: use a faster card or a backup recorder."
        case .takeBoundaryJump:
            return "Listen at the take boundary; a click can be fixed with a short crossfade."
        }
    }
}

/// Plain-language reading of a stereo pair.
public func stereoMeaning(_ p: PairDiagnostics) -> String {
    guard let r = p.correlation, let balance = p.balanceDB else {
        return "One side is silent: check the wiring, or use the other side as a mono track."
    }

    var text: String
    if r <= AnalysisConstants.Stereo.phaseCorrelation {
        text = "Out of phase: the two sides cancel when summed to mono. Flip the polarity (Ø) of one side."
    } else if r >= AnalysisConstants.Stereo.dualMonoCorrelation
                && abs(balance) <= AnalysisConstants.Stereo.dualMonoBalanceDB {
        text = "Same signal on both sides (dual mono): import it as one mono track."
    } else if r >= AnalysisConstants.Stereo.nearMonoCorrelation {
        text = "Nearly mono, little width. Normal for a centred source; check it is not one mic wired twice."
    } else if abs(r) < AnalysisConstants.Stereo.unrelatedCorrelation {
        text = "The sides share almost nothing: very wide, or two different sources. Check they really form a pair."
    } else {
        text = "Normal stereo image."
    }

    if abs(balance) >= AnalysisConstants.Stereo.imbalanceDB {
        let side = balance > 0 ? "Left" : "Right"
        text += " \(side) is \(String(format: "%.1f", abs(balance))) dB louder: check the cable and gain of the other side."
    }
    return text
}

/// Peak-to-notch ripple of the comb filter made by summing two copies of a sound
/// `gapDB` apart in level: 6 dB gap -> 9.6 dB ripple, 20 dB gap -> 1.7 dB.
func combRippleDB(levelGapDB gapDB: Double) -> Double {
    let k = pow(10, -abs(gapDB) / 20)
    return 20 * log10((1 + k) / (1 - k))
}

/// What to do about two microphones of a group; empty when nothing.
public func groupMeaning(_ p: NeighbourDiagnostics, names: [Int: String]) -> String {
    guard let lag = p.lagMs else {
        return "Not enough common signal to measure."
    }

    let aligned = abs(lag) < AnalysisConstants.Lag.alignedMs
    let late = channelLabel(lag > 0 ? p.b : p.a, names)
    let shift = "\(late) \(String(format: "%.2f", abs(lag))) ms earlier if the mix sounds hollow"

    guard p.sameSource else {
        let ifSame = aligned ? "" : " If both are on the same instrument, move \(shift)."
        return "Probably two instruments: bleed." + ifSame
    }

    var parts: [String] = []
    if p.polarityInverted {
        parts.append("Flip Ø on \(channelLabel(p.b, names)).")
    }
    if !aligned {
        parts.append("Move \(shift).")
    }
    if !parts.isEmpty, let gap = p.levelDiffDB, isNegligible(levelGapDB: gap) {
        parts.append("Negligible: with \(String(format: "%.1f", abs(gap))) dB between them, the comb filtering "
            + "stays under \(String(format: "%.1f", combRippleDB(levelGapDB: gap))) dB.")
    }
    return parts.joined(separator: " ")
}

func isNegligible(levelGapDB gap: Double) -> Bool {
    combRippleDB(levelGapDB: gap) < AnalysisConstants.Lag.negligibleRippleDB
}
