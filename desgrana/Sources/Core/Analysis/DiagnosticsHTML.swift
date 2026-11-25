// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - HTML report
//
// One self-contained page (inline CSS, no script, no network): summary, findings,
// session checks, then per channel, per stereo pair and per correlation group.
// Each section explains itself: an intro line, column titles with a tooltip,
// and what to do next to what was found.

private let missing = "-"
/// Timecodes shown in a cell before the full list folds into a <details>.
private let timecodesInline = 3

private func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

/// "-0.0" reads as a negative value: shown as "0.0".
private func num(_ value: Double?, _ format: String = "%.1f") -> String {
    guard let value else { return missing }
    let text = String(format: format, value)
    return Double(text) == 0 ? text.replacingOccurrences(of: "-", with: "") : text
}

/// Pastel background of a value: normal, worth a look, or a problem.
private enum Tone: String {
    case neutral = ""
    case good
    case watch
    case bad
}

private func cell(_ html: String, tone: Tone = .neutral, name: Bool = false) -> String {
    var classes: [String] = []
    if tone != .neutral {
        classes.append(tone.rawValue)
    }
    if name {
        classes.append("name")
    }
    return classes.isEmpty ? "<td>\(html)</td>" : "<td class=\"\(classes.joined(separator: " "))\">\(html)</td>"
}

/// Column title with its explanation as a tooltip.
private func th(_ title: String, _ help: String, name: Bool = false) -> String {
    "<th\(name ? " class=\"name\"" : "") title=\"\(esc(help))\">\(title)</th>"
}

private let bytesPerMB = 1_000_000.0
private let bytesPerGB = 1_000_000_000.0

/// Decimal units, as Finder shows them: "737.3 MB", "4.29 GB".
private func fileSize(_ bytes: Int?) -> String {
    guard let bytes else { return missing }
    let b = Double(bytes)
    return b >= bytesPerGB ? String(format: "%.2f GB", b / bytesPerGB) : String(format: "%.1f MB", b / bytesPerMB)
}

/// "32 ch · 48000 Hz · 32-bit int".
private func formatLabel(_ t: TakeDiagnostics) -> String {
    "\(t.channels) ch · \(t.sampleRate) Hz · \(t.bitsPerSample)-bit \(t.isFloat ? "float" : "int")"
}

private func at(_ seconds: Double?) -> String {
    seconds.map { "<small>\(formatTime($0))</small>" } ?? ""
}

/// "-12.0 dBFS" on top of its timecode.
private func timed(_ level: TimedLevel?) -> String {
    guard let level else { return missing }
    return "\(level.dBFS.map(dbfsText) ?? missing)<br>\(at(level.timeSec))"
}

/// Count, the first timecodes, then the full list folded.
private func events(_ ranges: [TimeRange], total: Int, unit: DurationUnit) -> String {
    guard total > 0 else { return "0" }

    func line(_ r: TimeRange) -> String {
        "\(formatTime(r.startSec)) <span class=\"dim\">\(durationText(r.durationSec, unit))</span>"
    }

    var html = "\(total)<br><small>" + ranges.prefix(timecodesInline).map(line).joined(separator: "<br>") + "</small>"
    if ranges.count > timecodesInline {
        let more = total > ranges.count ? " (first \(ranges.count))" : ""
        html += "<details><summary>all\(more)</summary><small>"
            + ranges.map(line).joined(separator: "<br>") + "</small></details>"
    }
    return html
}

/// Column tooltips too long to sit inline.
private enum Help {
    static let levelGap = "RMS level of A minus RMS level of B on the excerpts, in dB. The larger the gap, the weaker "
        + "the comb filtering when both are mixed: 6 dB gives 9.6 dB of ripple, 20 dB only 1.7 dB."
    static let delay = "Time shift that best lines B up with A, in ms. Positive: B is late. Negative: A is late. "
        + "Between two instruments it measures bleed, not the instrument."
    static let distance = "The delay as extra distance travelled by sound (34.3 cm per ms at 20 °C)."
    static let aligned = "Correlation of A and B once shifted by the delay, -1 to 1. Close to 1: the same sound. "
        + "Negative: the same sound with inverted polarity. Close to 0: little in common."
    static let source = "Same: both names match the same pattern (kick / kick), so alignment and polarity apply. "
        + "Different: probably two instruments, the delay measures bleed and is for information."
    static let peak = "Loudest sample and when it first occurs. Under -30 dBFS the gain was low; under -45 dBFS the "
        + "track is probably noise only."
    static let maxMin = "Most positive (max) and most negative (min) samples, with their timecodes. Very different levels "
        + "mean an asymmetric waveform (brass, voice, some DIs)."
    static let crest = "Peak minus RMS, in dB: about 3 for a pure sine, 15-20 for a natural drum, under 10 for a heavily "
        + "compressed source."
    static let active = "Share of the session more than 20 dB above the noise floor: an MC mic used 2 minutes in a 2-hour "
        + "show reads about 2 %."
    static let clips = "Runs of 3 or more identical samples above -1 dBFS: the converter ran out of range. Count, "
        + "first timecodes and durations."
    static let hum = "Energy at the mains frequency and its harmonics (50/100/150 or 60/120/180 Hz) in the quietest "
        + "passages, and its share of their energy."
    static let correlation = "Similarity over the whole session without time alignment, -1 to 1. Low values are normal for "
        + "distant mics."
}

private let style = """
    body { font: 14px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
           margin: 2rem auto; max-width: 1280px; padding: 0 1rem; color: #222; }
    h1 { margin-bottom: .2rem; }
    h2 { margin-top: 2.2rem; border-bottom: 1px solid #ddd; padding-bottom: .3rem; }
    .meta, .intro, .dim, small { color: #666; }
    .intro { max-width: 60rem; }
    .badge { display: inline-block; padding: .25rem .7rem; border-radius: 1rem; font-weight: 600; }
    .ok { background: #e3f6e8; color: #1d6b33; }
    .bad { background: #fdecd8; color: #8a4b00; }
    .scroll { overflow-x: auto; }
    table { border-collapse: collapse; width: 100%; font-size: 13px; font-variant-numeric: tabular-nums; }
    th, td { padding: .3rem .45rem; border-bottom: 1px solid #eee; text-align: right; vertical-align: top;
             white-space: nowrap; }
    th { background: #f6f6f6; font-weight: 600; }
    th[title] { text-decoration: underline dotted; cursor: help; }
    td.name, th.name { text-align: left; white-space: normal; }
    td.meaning { text-align: left; white-space: normal; min-width: 18rem; }
    td.good, .swatch.good { background: #e6f4ea; }
    td.watch, .swatch.watch { background: #fff4c7; }
    td.bad, .swatch.bad { background: #fddcd5; color: #8a2a12; font-weight: 600; }
    .swatch { display: inline-block; padding: 0 .5rem; border-radius: .25rem; }
    tr.todo td { text-align: left; white-space: normal; background: #fffaf3; color: #6b3b00;
                 border-bottom: 2px solid #f3dcbc; }
    details summary { cursor: pointer; color: #3a6ea5; }
    ul.findings li { margin: .35rem 0; }
    li.warning::marker { content: "⚠ "; color: #c26a00; }
    li.info::marker { content: "ℹ "; color: #3a6ea5; }
    .advice { color: #555; }
    footer { margin: 3rem 0 1rem; padding-top: .6rem; border-top: 1px solid #ddd; color: #888; font-size: 12px; }
    @media (prefers-color-scheme: dark) {
      body { background: #1e1e1e; color: #ddd; }
      th { background: #2a2a2a; } th, td { border-color: #333; }
      .meta, .intro, .dim, small, .advice { color: #aaa; }
      .bad { background: #4a3215; color: #ffc078; }
      td.good, .swatch.good { background: #1f3326; }
      td.watch, .swatch.watch { background: #3d3618; }
      td.bad, .swatch.bad { background: #4a2219; color: #ffb29e; }
      tr.todo td { background: #2e2518; color: #ffc078; border-color: #4a3215; }
      .ok { background: #1f3d27; color: #8fd9a3; }
    }
    """

/// "2026-11-23 10:54" in the local time zone.
private func localDate(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: date)
}

public func renderDiagnosticsHTML(_ d: Diagnostics, title: String, generatedAt: Date = Date()) -> String {
    let recorded = d.recordedAt.flatMap { ISO8601DateFormatter().date(from: $0) }.map { date in
        "Recorded \(localDate(date))" + (d.recordedAtSource.map { " (date of \(esc($0)))" } ?? "") + " · "
    } ?? ""
    let names = Dictionary(uniqueKeysWithValues: d.channels.map { ($0.channel, $0.name) })

    var html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(esc(title)) - recording diagnostics</title>
        <style>\(style)\(waveformStyle)</style></head><body>
        <h1>\(esc(title))</h1>
        <p class="meta">\(recorded)\(d.channels.count) channels · \(d.sampleRate) Hz ·
        \(formatTime(d.durationSec))</p>

        """
    html += summary(d)
    html += findings(d)
    html += session(d)
    html += channels(d)
    html += stereoPairs(d, names: names)
    html += groups(d, names: names)
    html += "<footer>Analysis by <a href=\"\(Constants.URLs.github)\">Desgrana</a> \(esc(BuildInfo.version)) "
        + "at \(localDate(generatedAt))</footer>\n"
    html += "</body></html>\n"
    return html
}

private func summary(_ d: Diagnostics) -> String {
    let badge = d.warningCount == 0
        ? "<span class=\"badge ok\">All OK</span>"
        : "<span class=\"badge bad\">\(d.warningCount) warning\(d.warningCount == 1 ? "" : "s")</span>"
    return "<p>\(badge)</p>\n<p class=\"intro\">Cell colors: <span class=\"swatch good\">normal</span> "
        + "<span class=\"swatch watch\">worth a look</span> <span class=\"swatch bad\">problem</span>. "
        + "Uncolored values are given for reference.</p>\n"
}

private func findings(_ d: Diagnostics) -> String {
    guard !d.findings.isEmpty else { return "" }

    let sorted = d.findings.filter { $0.severity == .warning } + d.findings.filter { $0.severity == .info }
    let items = sorted.map {
        "<li class=\"\($0.severity.rawValue)\">\(esc($0.message))<div class=\"advice\">→ \(esc($0.advice))</div></li>"
    }
    return """
        <h2>Findings</h2>
        <ul class="findings">
        \(items.joined(separator: "\n"))
        </ul>

        """
}

private func session(_ d: Diagnostics) -> String {
    let s = d.session
    var rows = ""
    for take in s.takes {
        let mismatch = take.expectedFrames.map { $0 != take.frames } ?? false
        rows += "<tr>" + cell(esc(take.file), name: true)
            + cell(fileSize(take.sizeBytes))
            + cell(formatLabel(take))
            + cell(String(take.frames), tone: take.expectedFrames == nil ? .neutral : (mismatch ? .bad : .good))
            + cell(take.expectedFrames.map(String.init) ?? missing)
            + cell(formatTime(Double(take.frames) / Double(max(d.sampleRate, 1))))
            + "</tr>\n"
        if mismatch {
            rows += "<tr class=\"todo\"><td colspan=\"6\">→ \(esc(FindingKind.takeSizeMismatch.advice))</td></tr>\n"
        }
    }

    var html = """
        <h2>Session</h2>
        <table><tr>\(th("Take", "Take file on the card, in recording order.", name: true))\
        \(th("Size", "File size on disk. A take cut at the 4 GB FAT32 limit reads about 4.29 GB."))\
        \(th("Format", "Channels, sample rate and sample format stored in the file header."))\
        \(th("Frames", "Samples per channel actually in the file."))\
        \(th("SE_LOG frames", "Samples per channel the recorder logged in SE_LOG.bin. A difference means a truncated or damaged file."))\
        \(th("Duration", "Length of the take."))</tr>
        \(rows)</table>

        """
    if let expected = s.expectedTakes, expected > s.takes.count {
        html += "<p>\(expected - s.takes.count) of \(expected) takes missing on disk. "
            + "→ \(esc(FindingKind.missingTakes.advice))</p>\n"
    }

    if s.simultaneousDropouts.isEmpty {
        html += "<p>No simultaneous dropout: the recorder wrote without interruption.</p>\n"
    } else {
        let items = s.simultaneousDropouts.map {
            "<li>\(formatTime($0.startSec)), \(String(format: "%.0f", $0.durationSec * 1000)) ms</li>"
        }
        html += "<p>Most channels drop to digital silence at the same time, a recorder fault rather than "
            + "a source fault:</p><ul>\(items.joined())</ul>"
            + "<p class=\"advice\">→ \(esc(FindingKind.simultaneousDropout.advice))</p>\n"
    }

    guard s.takes.count > 1 else { return html }

    if s.boundaryJumps.isEmpty {
        html += "<p>Takes join without discontinuity.</p>\n"
    } else {
        let items = s.boundaryJumps.map {
            "<li>Between take \($0.afterTake) and \($0.afterTake + 1) (\(formatTime($0.timeSec))): "
                + "channels \($0.channels.map(String.init).joined(separator: ", "))</li>"
        }
        html += "<p>The signal jumps where one take file ends and the next begins, heard as a click:</p>"
            + "<ul>\(items.joined())</ul>"
            + "<p class=\"advice\">→ \(esc(FindingKind.takeBoundaryJump.advice))</p>\n"
    }
    return html
}

// swiftlint:disable:next function_body_length
private func channels(_ d: Diagnostics) -> String {
    var warnings: [Int: [Finding]] = [:]
    for finding in d.findings where finding.severity == .warning && finding.channels.count == 1 {
        warnings[finding.channels[0], default: []].append(finding)
    }

    let columns = 14
    var rows = ""
    for c in d.channels where !c.silent {
        let found = warnings[c.channel] ?? []
        let kinds = Set(found.map(\.kind))
        let hum = c.hum.map {
            "\($0.mainsHz) Hz \(num($0.levelDBFS))<br><small>\(String(format: "%.0f", $0.ratio * 100)) %</small>"
        }
        let peak = "\(c.peakDBFS.map(dbfsText) ?? missing)<br>\(at(c.peakSec))"
        let tones = ChannelTones(c, kinds: kinds)

        rows += "<tr>"
            + cell(String(c.channel))
            + cell(esc(c.name.isEmpty ? missing : c.name), name: true)
            + cell(peak, tone: tones.peak)
            + cell("max \(timed(c.maxSample))<br>min \(timed(c.minSample))")
            + cell(num(c.rmsDBFS))
            + cell(num(c.crestDB))
            + cell(num(c.loudnessLUFS))
            + cell("\(timed(c.loudestWindow))<br>\(timed(c.quietestWindow))")
            + cell(num(c.noiseFloorDBFS))
            + cell(num(c.dcOffsetDBFS), tone: tones.dc)
            + cell(String(format: "%.0f %%", c.activity * 100))
            + cell(events(c.clips, total: c.clipEvents, unit: .samples(rate: d.sampleRate)), tone: tones.clips)
            + cell(events(c.dropouts, total: c.dropoutCount, unit: .milliseconds), tone: tones.dropouts)
            + cell(hum ?? missing, tone: tones.hum)
            + "</tr>\n"

        if let o = d.overview, let envelope = o.channels[c.channel] {
            rows += "<tr class=\"wave\"><td></td><td colspan=\"\(columns - 1)\">"
                + waveformSVG(c, envelope: envelope, overview: o, sampleRate: d.sampleRate) + "</td></tr>\n"
        }

        if !found.isEmpty {
            let todo = found.map { "→ \(esc($0.advice))" }.joined(separator: "<br>")
            rows += "<tr class=\"todo\"><td></td><td colspan=\"\(columns - 1)\">\(todo)</td></tr>\n"
        }
    }

    return """
        <h2>Channels</h2>
        \(d.overview.map(waveformLegend) ?? "")
        <div class="scroll"><table><tr>\
        \(th("Ch", "Channel number on the recorder."))\
        \(th("Name", "Channel name from the console snapshot or the WAV file.", name: true))\
        \(th("Peak", Help.peak))\
        \(th("Max / min", Help.maxMin))\
        \(th("RMS", "Average energy over the whole session."))\
        \(th("Crest", Help.crest))\
        \(th("LUFS", "Perceived loudness (ITU-R BS.1770), silences excluded. Streaming platforms play mixes at about -14 LUFS."))\
        \(th("Loudest / quietest", "Loudest and quietest 100 ms (RMS), digital silence excluded, with their timecodes."))\
        \(th("Noise floor", "Level of the quietest 10 % of the session: preamp hiss, room, bleed."))\
        \(th("DC", "Constant offset of the waveform. Above -50 dBFS it wastes headroom and upsets compressors and gates."))\
        \(th("Active", Help.active))\
        \(th("Clips", Help.clips))\
        \(th("Dropouts", "Runs of exact digital zero between 5 ms and 2 s inside the signal: cable, connector or digital link fault."))\
        \(th("Hum", Help.hum))\
        </tr>
        \(rows)</table></div>

        """
}

private func stereoPairs(_ d: Diagnostics, names: [Int: String]) -> String {
    let silent = silentChannels(d)
    guard d.stereoPairs.contains(where: { !(silent.contains($0.left) && silent.contains($0.right)) }) else {
        return ""
    }

    var rows = ""
    for p in d.stereoPairs where !(silent.contains(p.left) && silent.contains(p.right)) {
        let r = p.correlation
        let balance = p.balanceDB
        rows += "<tr>" + cell(esc(channelLabel(p.left, names)), name: true)
            + cell(esc(channelLabel(p.right, names)), name: true)
            + cell(num(r, "%.2f"), tone: correlationTone(p))
            + cell(num(balance), tone: balanceTone(balance))
            + cell(num(p.loudnessLUFS))
            + "<td class=\"meaning\">\(esc(stereoMeaning(p)))</td>"
            + "</tr>\n"
    }

    return """
        <h2>Stereo pairs</h2>
        <div class="scroll"><table><tr>\(th("Left", "Left channel of the pair.", name: true))\
        \(th("Right", "Right channel of the pair.", name: true))\
        \(th("Correlation", "Similarity of the two sides, -1 to 1, over the whole session."))\
        \(th("L/R balance", "Left energy minus right energy, in dB. Beyond 12 dB, suspect a cable or a gain."))\
        \(th("LUFS", "Perceived loudness of the pair (ITU-R BS.1770)."))\
        <th class="name">What it means</th></tr>
        \(rows)</table></div>

        """
}

private func groups(_ d: Diagnostics, names: [Int: String]) -> String {
    guard !d.groups.isEmpty else { return "" }

    var html = """
        <h2>Correlation groups</h2>
        """
    let silent = silentChannels(d)
    for g in d.groups {
        let pairs = g.pairs.filter { !silent.contains($0.a) && !silent.contains($0.b) }
        if pairs.isEmpty {
            continue
        }

        var rows = ""
        for p in pairs {
            let delay = delayTone(p)
            let todo = groupMeaning(p, names: names)
            rows += "<tr>" + cell(esc(channelLabel(p.a, names)), name: true)
                + cell(esc(channelLabel(p.b, names)), name: true)
                + cell(num(p.correlation, "%.2f"))
                + cell(num(p.lagMs, "%.2f"), tone: delay)
                + cell(num(p.lagMs.map { $0 * AnalysisConstants.Lag.soundCmPerMs }, "%.0f"), tone: delay)
                + cell(num(p.lagCorrelation, "%.2f"))
                + cell(num(p.levelDiffDB))
                + cell(String(p.excerpts))
                + cell(p.sameSource ? "same" : "different")
                + cell(p.lagMs == nil ? missing : (p.polarityInverted ? "inverted" : "same"), tone: polarityTone(p))
                + "<td class=\"meaning\">\(todo.isEmpty ? missing : esc(todo))</td>"
                + "</tr>\n"
        }
        html += """
            <h3>\(esc(g.name))</h3>
            <div class="scroll"><table><tr>\(th("A", "Reference channel.", name: true))\
            \(th("B", "Compared channel.", name: true))\
            \(th("Correlation", Help.correlation))\
            \(th("Delay of B ms", Help.delay))\
            \(th("Distance cm", Help.distance))\
            \(th("Corr. aligned", Help.aligned))\
            \(th("Level A-B dB", Help.levelGap))\
            \(th("Excerpts", "Loud excerpts where both mics share enough signal to measure (at least 3 needed)."))\
            \(th("Source", Help.source))\
            \(th("Polarity", "Same or inverted, by majority over the excerpts."))\
            <th class="name">What to do</th></tr>
            \(rows)</table></div>

            """
    }
    return html
}

private func silentChannels(_ d: Diagnostics) -> Set<Int> {
    Set(d.channels.filter(\.silent).map(\.channel))
}

// MARK: - Tones

/// Background tones of a channel row.
private struct ChannelTones {
    var peak = Tone.neutral
    var dc = Tone.neutral
    var clips = Tone.neutral
    var dropouts = Tone.neutral
    var hum = Tone.neutral

    init(_ c: ChannelDiagnostics, kinds: Set<FindingKind>) {
        guard !c.silent, let peakDB = c.peakDBFS else { return }

        if kinds.contains(.clipping) || kinds.contains(.nearEmpty) {
            peak = .bad
        } else if kinds.contains(.lowLevel) || peakDB >= AnalysisConstants.Clip.minPeakDB {
            peak = .watch
        } else {
            peak = .good
        }

        if kinds.contains(.dcOffset) {
            dc = .bad
        } else if let dcDB = c.dcOffsetDBFS, dcDB > AnalysisConstants.Offset.watchDB {
            dc = .watch
        } else {
            dc = .good
        }

        clips = kinds.contains(.clipping) ? .bad : .good
        dropouts = kinds.contains(.dropout) ? .bad : .good

        guard let h = c.hum else { return }
        if kinds.contains(.hum) {
            hum = .bad
        } else if h.ratio >= AnalysisConstants.Hum.watchRatio && h.levelDBFS >= AnalysisConstants.Hum.minLevelDB {
            hum = .watch
        } else {
            hum = .good
        }
    }
}

private func correlationTone(_ p: PairDiagnostics) -> Tone {
    guard let r = p.correlation else { return .bad }

    if r <= AnalysisConstants.Stereo.phaseCorrelation {
        return .bad
    }
    if abs(r) < AnalysisConstants.Stereo.unrelatedCorrelation || r >= AnalysisConstants.Stereo.dualMonoCorrelation {
        return .watch
    }
    return .good
}

private func balanceTone(_ balance: Double?) -> Tone {
    guard let balance else { return .neutral }

    if abs(balance) >= AnalysisConstants.Stereo.imbalanceDB {
        return .bad
    }
    return abs(balance) >= AnalysisConstants.Stereo.watchBalanceDB ? .watch : .good
}

/// Between two instruments the delay is bleed: no judgement.
private func delayTone(_ p: NeighbourDiagnostics) -> Tone {
    guard p.sameSource, let lag = p.lagMs else { return .neutral }

    if abs(lag) < AnalysisConstants.Lag.alignedMs {
        return .good
    }
    if let gap = p.levelDiffDB, isNegligible(levelGapDB: gap) {
        return .good
    }
    return .watch
}

private func polarityTone(_ p: NeighbourDiagnostics) -> Tone {
    guard p.sameSource, p.lagMs != nil else { return .neutral }
    return p.polarityInverted ? .bad : .good
}
