// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - HTML report
//
// One self-contained page (inline CSS, no network): findings, session checks,
// then per channel, per stereo pair, per correlation group, and the starting
// gains. The only script recomputes the LUFS gains when the target is edited.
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

/// Narrow no-break space between thousands: "33 553 920".
private let thousandsSeparator = "&#8239;"
private let digitGroup = 3

private func grouped(_ value: Int) -> String {
    let digits = Array(String(abs(value)))
    var out = ""
    for (i, digit) in digits.enumerated() {
        if i > 0 && (digits.count - i) % digitGroup == 0 {
            out += thousandsSeparator
        }
        out.append(digit)
    }
    return value < 0 ? "-" + out : out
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

/// "+1.000 0.00 dBFS" on top of its timecode.
private func signedSample(_ s: TimedLevel?) -> String {
    guard let s, let value = s.value else { return timed(s) }
    return "\(sampleText(value)) <span class=\"dim\">\(s.dBFS.map(dbfsText) ?? missing) dBFS</span><br>\(at(s.timeSec))"
}

/// Count, the first timecodes, then the full list folded.
private func events(_ ranges: [TimeRange], total: Int, unit: DurationUnit, detail: String = "") -> String {
    guard total > 0 else { return "0" }

    func line(_ r: TimeRange) -> String {
        "\(formatTime(r.startSec)) <span class=\"dim\">\(durationText(r.durationSec, unit))</span>"
    }

    var html = "\(grouped(total))\(detail)<br><small>" + ranges.prefix(timecodesInline).map(line).joined(separator: "<br>") + "</small>"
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
    static let maxMin = "Most positive (max) and most negative (min) samples, -1 to +1, their level in dBFS and timecodes. "
        + "+1.000 and -1.000 are the limits of the file. Very different levels mean an asymmetric waveform "
        + "(brass, voice, some DIs)."
    static let crest = "Peak minus RMS, in dB: about 3 for a pure sine, 15-20 for a natural drum, under 10 for a heavily "
        + "compressed source."
    static let active = "Share of the session more than 20 dB above the noise floor: an MC mic used 2 minutes in a 2-hour "
        + "show reads about 2 %."
    static let clips = "Flat tops (3 or more identical samples above -1 dBFS) less than 50 ms apart, counted as one "
        + "incident: the converter ran out of range. Incidents, flat tops, first timecodes and durations."
    static let hum = "Energy at the mains frequency and its harmonics (50/100/150 or 60/120/180 Hz) in the quietest "
        + "passages, and its share of their energy."
    static let loudest = "Loudest and quietest 100 ms (RMS), digital silence excluded, with their timecodes."
    static let dc = "Constant offset of the waveform. Above -50 dBFS it wastes headroom and upsets compressors and gates."
    static let dropouts = "Runs of exact digital zero between 5 ms and 2 s inside the signal: cable, connector or "
        + "digital link fault."
    static let gainLUFS = "Gain in dB that brings the track to this loudness: tracks sound about as loud as each other. "
        + "The target starts at the highest loudness every track reaches without passing 0 dBFS; edit it to "
        + "recompute. " + Help.peakLimit
    static let gainRMS = "Gain in dB that brings the average level of the played passages to this level, about 0 VU "
        + "on a console calibrated at -18 dBFS. " + Help.peakLimit
    static let gainPeak = "Gain in dB that brings the loudest sample to this level. Tracks with sharp transients "
        + "(snare, kick) end up quieter to the ear than compressed ones."
    static let peakLimit = "Peak limit: the gain stops where the peak would pass 0 dBFS; a track that already clips "
        + "gets no boost."
    static let correlation = "Similarity over the whole session without time alignment, -1 to 1. Low values are normal for "
        + "distant mics."
}

private let style = """
    body { font: 15px/1.45 -apple-system, BlinkMacSystemFont, system-ui, "Segoe UI", Ubuntu, Cantarell,
           "Noto Sans", "DejaVu Sans", "Helvetica Neue", Arial, sans-serif;
           margin: 2rem auto; max-width: 1280px; padding: 0 1rem; color: #222; }
    h1 { margin-bottom: .2rem; }
    h2 { margin-top: 2.2rem; border-bottom: 1px solid #ddd; padding-bottom: .3rem; }
    .meta, .intro, .dim, small { color: #666; }
    .intro { max-width: 60rem; }
    .badge { display: inline-block; padding: .25rem .7rem; border-radius: 1rem; font-weight: 600; }
    .ok { background: #e3f6e8; color: #1d6b33; }
    .scroll { overflow-x: auto; }
    table { border-collapse: collapse; width: 100%; font-size: 14px; font-variant-numeric: tabular-nums; }
    th, td { padding: .3rem .45rem; border-bottom: 1px solid #eee; text-align: right; vertical-align: top;
             white-space: nowrap; }
    th { background: #f6f6f6; font-weight: 600; }
    tr.gap td { height: 1em; padding: 0; border: none; }
    #lufs-target { width: 4.5rem; font: inherit; text-align: right; }
    th[title] { text-decoration: underline dotted; cursor: help; }
    td.name, th.name { text-align: left; white-space: normal; }
    td.meaning { text-align: left; white-space: normal; min-width: 18rem; }
    td.good { background: #e6f4ea; }
    td.watch { background: #fff4c7; }
    td.bad { background: #fddcd5; color: #8a2a12; font-weight: 600; }
    tr.todo td { text-align: left; white-space: normal; background: #fffaf3; color: #6b3b00;
                 border-bottom: 2px solid #f3dcbc; }
    details summary { cursor: pointer; color: #3a6ea5; }
    ol.findings li { margin: .35rem 0; }
    li.warning::marker { content: counter(list-item) ". ⚠ "; color: #c26a00; }
    li.info::marker { content: counter(list-item) ". ℹ "; color: #3a6ea5; }
    .advice { color: #555; }
    footer { margin: 3rem 0 1rem; padding-top: .6rem; border-top: 1px solid #ddd; color: #888; font-size: 13px; }
    @media (prefers-color-scheme: dark) {
      body { background: #1e1e1e; color: #ddd; }
      th { background: #2a2a2a; } th, td { border-color: #333; }
      .meta, .intro, .dim, small, .advice { color: #aaa; }
      td.good { background: #1f3326; }
      td.watch { background: #3d3618; }
      td.bad { background: #4a2219; color: #ffb29e; }
      tr.todo td { background: #2e2518; color: #ffc078; border-color: #4a3215; }
      .ok { background: #1f3d27; color: #8fd9a3; }
    }
    """

private let dayFormat = "yyyy-MM-dd"
private let timeFormat = "HH:mm"

/// Local time zone date, in `dayFormat` or `timeFormat`.
private func localDate(_ date: Date, format: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = format
    return f.string(from: date)
}

private let hertzPerKHz = 1000.0
private let secondsPerHour = 3600
private let secondsPerMinute = 60

/// "48 kHz", "44.1 kHz".
private func kiloHertz(_ rate: Int) -> String {
    let khz = Double(rate) / hertzPerKHz
    return khz.rounded() == khz ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
}

/// "11 min 39 s", "1 h 02 min 05 s".
private func length(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let h = total / secondsPerHour
    let m = total % secondsPerHour / secondsPerMinute
    let s = total % secondsPerMinute
    if h > 0 {
        return String(format: "%d h %02d min %02d s", h, m, s)
    }
    return "\(m) min \(s) s"
}

/// "Recorded on 2026-04-21 at 17:34 (date of file 00000001.WAV)".
private func recordedLine(_ d: Diagnostics) -> String {
    guard let date = d.recordedAt.flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return "" }

    let source = d.recordedAtSource.map { " (date of file \(esc($0)))" } ?? ""
    return "Recorded on \(localDate(date, format: dayFormat)) at \(localDate(date, format: timeFormat))\(source)<br>"
}

/// "Audio: 32 channels, 48 kHz, 32-bit integer · 4 takes, 4.29 GB · Length 11 min 39 s".
private func audioLine(_ d: Diagnostics) -> String {
    var parts = ["\(d.channels.count) channels", kiloHertz(d.sampleRate)]
    if let take = d.session.takes.first {
        parts.append("\(take.bitsPerSample)-bit \(take.isFloat ? "float" : "integer")")
    }

    let takes = d.session.takes
    let sizes = takes.compactMap(\.sizeBytes)
    var files = "\(takes.count) take\(takes.count == 1 ? "" : "s")"
    if !sizes.isEmpty {
        files += ", \(fileSize(sizes.reduce(0, +)))"
    }
    return "Audio: \(parts.joined(separator: ", ")) · \(files) · Length \(length(d.durationSec))"
}

public func renderDiagnosticsHTML(_ d: Diagnostics, title: String, generatedAt: Date = Date()) -> String {
    let names = Dictionary(uniqueKeysWithValues: d.channels.map { ($0.channel, $0.name) })

    var html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Quick analysis of session \(esc(title))</title>
        <style>\(style)\(waveformStyle)</style></head><body>
        <h1>Quick analysis of session \(esc(title))</h1>
        <p class="meta">\(recordedLine(d))\(audioLine(d))</p>

        """
    html += summary(d)
    html += findings(d)
    html += session(d)
    html += channels(d)
    html += stereoPairs(d, names: names)
    html += groups(d, names: names)
    html += gains(d)
    html += "<footer>Analysis by <a href=\"\(Constants.URLs.github)\">Desgrana</a> \(esc(BuildInfo.version)) "
        + "on \(localDate(generatedAt, format: dayFormat)) at \(localDate(generatedAt, format: timeFormat))</footer>\n"
    html += "</body></html>\n"
    return html
}

private func summary(_ d: Diagnostics) -> String {
    d.warningCount == 0 ? "<p><span class=\"badge ok\">All OK</span></p>\n" : ""
}

private func findings(_ d: Diagnostics) -> String {
    guard !d.findings.isEmpty else { return "" }

    let sorted = d.findings.filter { $0.severity == .warning } + d.findings.filter { $0.severity == .info }
    let items = sorted.map { "<li class=\"\($0.severity.rawValue)\">\(esc($0.message))</li>" }
    return """
        <h2>Findings</h2>
        <ol class="findings">
        \(items.joined(separator: "\n"))
        </ol>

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
            + cell(grouped(take.frames), tone: take.expectedFrames == nil ? .neutral : (mismatch ? .bad : .good))
            + cell(take.expectedFrames.map(grouped) ?? missing)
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

    // Waveform mark swatch before the column title it refers to.
    let mark = { (key: String) in d.overview == nil ? "" : key }

    let header = """
        <tr class="head">\
        \(th("Ch", "Channel number on the recorder."))\
        \(th("Name", "Channel name from the console snapshot or the WAV file.", name: true))\
        \(th(mark(WaveformKey.peak) + "Peak", Help.peak))\
        \(th(mark(WaveformKey.maxMin) + "Max / min", Help.maxMin))\
        \(th("RMS", "Average energy over the whole session."))\
        \(th("Crest", Help.crest))\
        \(th("LUFS", "Perceived loudness (ITU-R BS.1770), silences excluded. Streaming platforms play mixes at about -14 LUFS."))\
        \(th(mark(WaveformKey.loudest) + "Loudest / " + mark(WaveformKey.quietest) + "quietest", Help.loudest))\
        \(th("Active", Help.active))\
        \(th(mark(WaveformKey.clips) + "Clips", Help.clips))\
        \(th(mark(WaveformKey.dropouts) + "Dropouts", Help.dropouts))\
        \(th(mark(WaveformKey.noiseFloor) + "Noise floor", "Level of the quietest 10 % of the session: preamp hiss, room, bleed."))\
        \(th(mark(WaveformKey.dc) + "DC", Help.dc))\
        \(th(mark(WaveformKey.hum) + "Hum", Help.hum))</tr>
        """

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

        if !rows.isEmpty {
            rows += "<tr class=\"gap\"><td colspan=\"\(columns)\"></td></tr>\n"
        }
        rows += header + "\n<tr>"
            + cell(String(c.channel))
            + cell(esc(c.name.isEmpty ? missing : c.name), name: true)
            + cell(peak, tone: tones.peak)
            + cell("max \(signedSample(c.maxSample))<br>min \(signedSample(c.minSample))")
            + cell(num(c.rmsDBFS))
            + cell(num(c.crestDB))
            + cell(num(c.loudnessLUFS))
            + cell("\(timed(c.loudestWindow))<br>\(timed(c.quietestWindow))")
            + cell(String(format: "%.0f %%", c.activity * 100))
            + cell(events(c.clips, total: c.clipIncidents, unit: .samplesOrMilliseconds(rate: d.sampleRate),
                              detail: " <small>(\(grouped(c.clipEvents)) flat tops)</small>"), tone: tones.clips)
            + cell(events(c.dropouts, total: c.dropoutCount, unit: .milliseconds), tone: tones.dropouts)
            + cell(num(c.noiseFloorDBFS))
            + cell(num(c.dcOffsetDBFS), tone: tones.dc)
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
        <div class="scroll"><table>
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

/// "+4.2", "-8.0"; "-0.0" and "+0.0" read as a change: shown as "0.0".
private func gainText(_ db: Double) -> String {
    let text = String(format: "%+.1f", db)
    return Double(text) == 0 ? "0.0" : text
}

private let peakLimitNote = "<br><small>peak limit</small>"

private func gainCell(_ gain: SuggestedGain?) -> String {
    guard let gain else { return cell(missing) }
    guard gain.limitedByPeak else { return cell(gainText(gain.db)) }
    return cell(gainText(gain.db) + peakLimitNote, tone: .watch)
}

/// Carries its LUFS and headroom, so the page script can recompute it.
private func lufsGainCell(_ c: ChannelDiagnostics, target: Double) -> String {
    guard let lufs = c.loudnessLUFS, let peak = c.peakDBFS,
          let gain = startingGain(level: lufs, target: target, peakDB: peak) else { return cell(missing) }

    let tone = gain.limitedByPeak ? " \(Tone.watch.rawValue)" : ""
    let text = gainText(gain.db) + (gain.limitedByPeak ? peakLimitNote : "")
    return "<td class=\"lufs-gain\(tone)\" data-lufs=\"\(lufs)\" data-headroom=\"\(max(-peak, 0))\">\(text)</td>"
}

/// Same rule as `startingGain` and `gainText`, run in the page.
private let lufsGainScript = """
    <script>
    (() => {
      const input = document.getElementById("lufs-target");
      const text = v => {
        const t = v.toFixed(1);
        return Number(t) === 0 ? "0.0" : (Number(t) > 0 ? "+" + t : t);
      };
      input.addEventListener("input", () => {
        const target = parseFloat(input.value);
        if (isNaN(target)) { return; }
        for (const td of document.querySelectorAll("td.lufs-gain")) {
          const wanted = target - parseFloat(td.dataset.lufs);
          const headroom = parseFloat(td.dataset.headroom);
          const limited = wanted > headroom;
          td.classList.toggle("watch", limited);
          td.innerHTML = text(limited ? headroom : wanted) + (limited ? '\(peakLimitNote)' : "");
        }
      });
    })();
    </script>
    """

private func gains(_ d: Diagnostics) -> String {
    let audible = d.channels.filter { !$0.silent }
    guard !audible.isEmpty else { return "" }

    typealias Target = AnalysisConstants.Gain
    let tracks = audible.compactMap { c in c.loudnessLUFS.flatMap { l in c.peakDBFS.map { (lufs: l, peakDB: $0) } } }
    let lufsTarget = commonLUFSTarget(tracks) ?? Target.targetLUFS

    var rows = ""
    for c in audible {
        rows += "<tr>" + cell(String(c.channel))
            + cell(esc(c.name.isEmpty ? missing : c.name), name: true)
            + cell(c.peakDBFS.map(dbfsText) ?? missing)
            + cell(num(c.loudnessLUFS))
            + lufsGainCell(c, target: lufsTarget)
            + cell(num(c.activeRMSDBFS))
            + gainCell(startingGain(level: c.activeRMSDBFS, target: Target.targetActiveRMSDB, peakDB: c.peakDBFS))
            + gainCell(startingGain(level: c.peakDBFS, target: Target.targetPeakDB, peakDB: c.peakDBFS))
            + "</tr>\n"
    }

    return """
        <h2>Starting gains</h2>
        <div class="scroll"><table><tr>\
        \(th("Ch", "Channel number on the recorder."))\
        \(th("Name", "Channel name from the console snapshot or the WAV file.", name: true))\
        \(th("Peak", "Loudest sample, in dBFS. At 0.00 the track has no headroom left."))\
        \(th("LUFS", "Perceived loudness (ITU-R BS.1770), silences excluded."))\
        \(th("Gain to <input id=\"lufs-target\" type=\"number\" step=\"0.1\" value=\"\(num(lufsTarget))\"> LUFS", Help.gainLUFS))\
        \(th("Active RMS", "Average energy of the passages more than 20 dB above the noise floor, in dBFS."))\
        \(th("Gain to \(num(Target.targetActiveRMSDB)) dBFS RMS", Help.gainRMS))\
        \(th("Gain to \(num(Target.targetPeakDB)) dBFS peak", Help.gainPeak))</tr>
        \(rows)</table></div>
        \(lufsGainScript)

        """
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
