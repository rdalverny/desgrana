// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

private func db(_ value: Double) -> String {
    String(format: "%.1f", value)
}

/// Above this, a level rounds to "-0.0" with one decimal: shown with two.
private let nearFullScaleDB = -0.05

/// Sample level in dBFS: "-12.3", and near full scale "-0.02" or "0.00", never "-0.0".
func dbfsText(_ value: Double) -> String {
    guard value > nearFullScaleDB else { return db(value) }

    let text = String(format: "%.2f", value)
    return text == "-0.00" ? "0.00" : text
}

/// "+1.000", "-0.512": a sample value with its sign. "-0.000" reads as negative: shown as "0.000".
func sampleText(_ value: Double) -> String {
    let text = String(format: "%+.3f", value)
    return Double(text) == 0 ? "0.000" : text
}

/// How long a run lasts. Clips last a few samples, under 0.1 ms.
enum DurationUnit {
    case milliseconds
    case samples(rate: Int)
    /// Samples under 1 ms, milliseconds above: a lone flat top or a whole clip incident.
    case samplesOrMilliseconds(rate: Int)
}

private let secondsPerMs = 0.001

/// "12 ms" or "3 smp".
func durationText(_ seconds: Double, _ unit: DurationUnit) -> String {
    switch unit {
    case .milliseconds:
        return String(format: "%.0f ms", seconds * 1000)
    case .samples(let rate):
        return "\(Int((seconds * Double(rate)).rounded())) smp"
    case .samplesOrMilliseconds(let rate):
        return durationText(seconds, seconds < secondsPerMs ? .samples(rate: rate) : .milliseconds)
    }
}

private func percent(_ ratio: Double) -> String {
    String(format: "%.0f %%", ratio * 100)
}

/// "ch 3 Kick", or "ch 3" without a name.
func channelLabel(_ channel: Int, _ names: [Int: String]) -> String {
    let name = names[channel] ?? ""
    return name.isEmpty ? "ch \(channel)" : "ch \(channel) \(name)"
}

/// Timecodes listed in a finding message; the report lists them all.
private let timecodesInMessage = 3

/// "00:12.500, 01:03.250, 02:00.000 and 4 more".
func timecodes(_ ranges: [TimeRange], total: Int, limit: Int = timecodesInMessage) -> String {
    let shown = ranges.prefix(limit).map { formatTime($0.startSec) }.joined(separator: ", ")
    let more = total - min(limit, ranges.count)
    return more > 0 ? "\(shown) and \(more) more" : shown
}

extension Finding {
    init(severity: Severity, kind: FindingKind, channels: [Int], message: String) {
        self.init(severity: severity, kind: kind, channels: channels, message: message, advice: kind.advice)
    }
}

func buildFindings(_ d: Diagnostics) -> [Finding] {
    let names = Dictionary(uniqueKeysWithValues: d.channels.map { ($0.channel, $0.name) })
    return sessionFindings(d.session)
        + d.channels.flatMap { channelFindings($0, names) }
        + d.stereoPairs.flatMap { pairFindings($0, names) }
        + d.groups.flatMap { groupFindings($0, names) }
}

private func sessionFindings(_ s: SessionDiagnostics) -> [Finding] {
    var out: [Finding] = []

    if let expected = s.expectedTakes, s.takes.count < expected {
        out.append(Finding(severity: .warning, kind: .missingTakes, channels: [],
                           message: "\(expected - s.takes.count) of \(expected) takes missing"))
    }

    for take in s.takes {
        guard let expected = take.expectedFrames, expected != take.frames else { continue }
        out.append(Finding(severity: .warning, kind: .takeSizeMismatch, channels: [],
                           message: "\(take.file): \(take.frames) frames, SE_LOG expects \(expected)"))
    }

    for span in s.simultaneousDropouts {
        let ms = String(format: "%.0f", span.durationSec * 1000)
        out.append(Finding(severity: .warning, kind: .simultaneousDropout, channels: [],
                           message: "Most channels drop to digital silence at \(formatTime(span.startSec)) "
                               + "for \(ms) ms: likely a recorder write error"))
    }

    for jump in s.boundaryJumps {
        out.append(Finding(severity: .warning, kind: .takeBoundaryJump, channels: jump.channels,
                           message: "Signal jumps on \(jump.channels.count) channels between take "
                               + "\(jump.afterTake) and \(jump.afterTake + 1) (\(formatTime(jump.timeSec)))"))
    }

    return out
}

private func channelFindings(_ c: ChannelDiagnostics, _ names: [Int: String]) -> [Finding] {
    guard !c.silent, let peak = c.peakDBFS else { return [] }

    let label = channelLabel(c.channel, names)
    var out: [Finding] = []
    func add(_ kind: FindingKind, _ message: String) {
        out.append(Finding(severity: .warning, kind: kind, channels: [c.channel], message: "\(label): \(message)"))
    }

    if c.clipEvents > 0 && peak >= AnalysisConstants.Clip.minPeakDB {
        add(.clipping, "\(c.clipIncidents) clip incident\(c.clipIncidents == 1 ? "" : "s") (\(c.clipEvents) flat tops, "
            + "\(c.clippedSamples) samples) at \(dbfsText(peak)) dBFS: " + timecodes(c.clips, total: c.clipIncidents))
    }

    let at = c.peakSec.map { " at \(formatTime($0))" } ?? ""
    if peak < AnalysisConstants.Level.nearEmptyPeakDB {
        add(.nearEmpty, "peak \(dbfsText(peak)) dBFS\(at), probably noise only")
    } else if peak < AnalysisConstants.Level.lowPeakDB {
        add(.lowLevel, "peak \(dbfsText(peak)) dBFS\(at), input gain could be raised")
    }

    if let dc = c.dcOffsetDBFS, dc > AnalysisConstants.Offset.maxDB {
        add(.dcOffset, "DC offset at \(db(dc)) dBFS")
    }

    if c.dropoutCount > 0 {
        add(.dropout, "\(c.dropoutCount) dropouts to digital silence: " + timecodes(c.dropouts, total: c.dropoutCount))
    }

    if let hum = c.hum, hum.ratio >= AnalysisConstants.Hum.minRatio, hum.levelDBFS >= AnalysisConstants.Hum.minLevelDB {
        add(.hum, "\(hum.mainsHz) Hz hum at \(db(hum.levelDBFS)) dBFS "
            + "(\(percent(hum.ratio)) of the quiet passages)")
    }

    return out
}

private func pairFindings(_ p: PairDiagnostics, _ names: [Int: String]) -> [Finding] {
    let label = "\(channelLabel(p.left, names)) / \(channelLabel(p.right, names))"
    let channels = [p.left, p.right]
    var out: [Finding] = []

    if let r = p.correlation, r <= AnalysisConstants.Stereo.phaseCorrelation {
        out.append(Finding(severity: .warning, kind: .phaseInverted, channels: channels,
                           message: "\(label): L/R correlation \(String(format: "%.2f", r)), "
                               + "one side probably polarity inverted"))
    }

    if let r = p.correlation, let balance = p.balanceDB,
       r >= AnalysisConstants.Stereo.dualMonoCorrelation, abs(balance) <= AnalysisConstants.Stereo.dualMonoBalanceDB {
        out.append(Finding(severity: .info, kind: .dualMono, channels: channels,
                           message: "\(label): L and R identical (dual mono)"))
    }

    if let balance = p.balanceDB, abs(balance) >= AnalysisConstants.Stereo.imbalanceDB {
        let side = balance > 0 ? "L" : "R"
        out.append(Finding(severity: .warning, kind: .imbalance, channels: channels,
                           message: "\(label): \(side) is \(db(abs(balance))) dB louder"))
    }

    return out
}

private func groupFindings(_ g: GroupDiagnostics, _ names: [Int: String]) -> [Finding] {
    g.pairs.compactMap { p in
        guard p.polarityInverted, p.sameSource, let r = p.lagCorrelation, let lag = p.lagMs else { return nil }
        return Finding(severity: .warning, kind: .polarity, channels: [p.a, p.b],
                       message: "\(g.name): \(channelLabel(p.a, names)) / \(channelLabel(p.b, names)) "
                           + "polarity inverted (correlation \(String(format: "%.2f", r)) "
                           + "at \(String(format: "%.1f", lag)) ms)")
    }
}
