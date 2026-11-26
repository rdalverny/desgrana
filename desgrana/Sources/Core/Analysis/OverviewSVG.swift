// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - Waveform overview, inline SVG
//
// One column per `Overview` column, sample magnitude in dB on the same fixed
// scale for every channel: the baseline is -80 dBFS, the top 0 dBFS. Marks are
// grouped per column and carry a native tooltip (<title>), so the page needs
// no script.
//
//          ▼ clip   ╷ marker / take start (top ticks)
//    0 dB ┬    ░░  ┃┃ dropout (full-height zone)
//   -40   │  ░░▓▓░ ┃┃   light: peaks   dark: RMS
//   -80   ┴ ────────── baseline
//
// The SVG stretches to the table width (preserveAspectRatio="none"), so the
// dB labels live in HTML beside it, and the clip triangles are sized in
// fractions of the width rather than in columns.

private enum Geometry {
    static let height = 100.0
    static let margin = 3.0
    static let floorDB = -80.0
    /// dB labels and grid lines of the scale.
    static let scaleStepDB = 20.0
    /// Time labels under the waveform: start, quarters, end.
    static let rulerTicks = 4
    /// Length of the marker and take-start ticks from the top.
    static let tickHeight = 16.0
    /// Clip triangle: width as a share of the plot width, height in plot units.
    static let clipWidthShare = 0.006
    static let clipHeight = 10.0
}

private let baseline = Geometry.height - Geometry.margin
private let span = baseline - Geometry.margin

private func f(_ v: Double) -> String {
    String(format: "%.1f", v)
}

/// Height of a linear amplitude above the baseline.
private func reach(_ amplitude: Double) -> Double {
    guard amplitude > 0 else { return 0 }
    let db = 20 * log10(amplitude)
    return min(max((db - Geometry.floorDB) / -Geometry.floorDB, 0), 1) * span
}

private func y(db: Double) -> Double {
    baseline - reach(linearAmplitude(db: db))
}

/// Filled area between two curves, `bottom` under `top` in every column.
private func band(_ top: [Float], over bottom: [Float], cls: String) -> String {
    guard !top.isEmpty, top.count == bottom.count else { return "" }

    var d = "M"
    for (c, v) in top.enumerated() {
        d += "\(f(Double(c) + 0.5)),\(f(baseline - reach(Double(v)))) "
    }
    for (c, v) in bottom.enumerated().reversed() {
        d += "\(f(Double(c) + 0.5)),\(f(baseline - reach(Double(v)))) "
    }
    return "<path class=\"\(cls)\" d=\"\(d)Z\"/>"
}

/// Levels under the scale floor would be drawn on the baseline, reading as -80 dBFS.
private func inScale(_ db: Double) -> Bool {
    db > Geometry.floorDB
}

/// A shape with its tooltip and, for thin lines, a wider invisible hover target.
private func titled(_ title: String, _ shapes: String) -> String {
    "<g><title>\(title)</title>\(shapes)</g>"
}

private func vline(_ x: Double, _ cls: String, _ title: String, to bottom: Double = Geometry.height) -> String {
    let line = { (c: String) in "<line class=\"\(c)\" x1=\"\(f(x))\" x2=\"\(f(x))\" y1=\"0\" y2=\"\(f(bottom))\"/>" }
    return titled(title, line(cls) + line("hit"))
}

private func hline(_ y: Double, width: Int, _ cls: String, _ title: String) -> String {
    let line = { (c: String) in "<line class=\"\(c)\" x1=\"0\" x2=\"\(width)\" y1=\"\(f(y))\" y2=\"\(f(y))\"/>" }
    return titled(title, line(cls) + line("hit"))
}

/// A round dot at a time and level: a zero-length line with round caps keeps
/// its shape although the SVG is stretched.
private func dot(_ x: Double, db: Double, _ cls: String, _ title: String) -> String {
    let point = { (c: String) in
        "<line class=\"\(c)\" x1=\"\(f(x))\" x2=\"\(f(x))\" y1=\"\(f(y(db: db)))\" y2=\"\(f(y(db: db)))\"/>"
    }
    return titled(title, point("dot \(cls)") + point("hit"))
}

private func level(_ db: Double?) -> String {
    db.map { "\(dbfsText($0)) dBFS" } ?? "silence"
}

/// Ranges sharing a column, in column order.
private func byColumn(_ ranges: [TimeRange], _ o: Overview) -> [(column: Int, items: [TimeRange])] {
    var groups: [Int: [TimeRange]] = [:]
    for r in ranges {
        groups[min(Int(r.startSec / o.secondsPerColumn), o.columns - 1), default: []].append(r)
    }
    return groups.keys.sorted().map { ($0, groups[$0]!) }
}

/// "Clip at 01:02.300 (3 smp)" or "12 clips, 01:02.300 to 01:09.800".
private func groupTitle(_ items: [TimeRange], noun: String, unit: DurationUnit) -> String {
    items.count == 1
        ? "\(noun) at \(formatTime(items[0].startSec)) (\(durationText(items[0].durationSec, unit)))"
        : "\(items.count) \(noun.lowercased())s, \(formatTime(items[0].startSec)) to \(formatTime(items.last!.startSec))"
}

/// Downward red triangles along the top edge.
private func clipMarks(_ clips: [TimeRange], _ o: Overview, sampleRate: Int) -> String {
    let half = Double(o.columns) * Geometry.clipWidthShare / 2
    return byColumn(clips, o).map { column, items in
        let x = Double(column) + 0.5
        let points = "\(f(x - half)),0 \(f(x + half)),0 \(f(x)),\(f(Geometry.clipHeight))"
        let title = groupTitle(items, noun: "Clip", unit: .samplesOrMilliseconds(rate: sampleRate))
        return titled(title, "<polygon class=\"m-clip\" points=\"\(points)\"/>")
    }.joined()
}

/// Dark zones over the full height, at least one column wide to stay visible.
private func dropoutZones(_ dropouts: [TimeRange], _ o: Overview) -> String {
    byColumn(dropouts, o).map { column, items in
        let end = items.map { ($0.startSec + $0.durationSec) / o.secondsPerColumn }.max() ?? 0
        let width = max(end - Double(column), 1)
        return titled(groupTitle(items, noun: "Dropout", unit: .milliseconds),
                      "<rect class=\"m-drop\" x=\"\(column)\" y=\"0\" width=\"\(f(width))\" height=\"\(f(Geometry.height))\"/>")
    }.joined()
}

private var scaleLevels: [Double] {
    stride(from: 0, through: Geometry.floorDB, by: -Geometry.scaleStepDB).map { $0 }
}

func waveformSVG(_ c: ChannelDiagnostics, envelope e: ChannelEnvelope, overview o: Overview, sampleRate: Int) -> String {
    func x(_ seconds: Double) -> Double {
        min(seconds / o.secondsPerColumn, Double(o.columns))
    }

    var parts = scaleLevels.dropFirst().dropLast().map {
        "<line class=\"grid\" x1=\"0\" x2=\"\(o.columns)\" y1=\"\(f(y(db: $0)))\" y2=\"\(f(y(db: $0)))\"/>"
    }
    parts += [
        band(e.peak, over: e.quiet, cls: "env"),
        band(e.rms, over: e.quiet, cls: "rms"),
        "<line class=\"baseline\" x1=\"0\" x2=\"\(o.columns)\" y1=\"\(f(baseline))\" y2=\"\(f(baseline))\"/>",
        dropoutZones(c.dropouts, o)
    ]

    if let floor = c.noiseFloorDBFS, inScale(floor) {
        parts.append(hline(y(db: floor), width: o.columns, "h-floor", "Noise floor \(level(floor))"))
    }
    if let hum = c.hum, inScale(hum.levelDBFS) {
        parts.append(hline(y(db: hum.levelDBFS), width: o.columns, "h-hum", "\(hum.mainsHz) Hz hum \(level(hum.levelDBFS))"))
    }
    if let dc = c.dcOffsetDBFS, inScale(dc) {
        parts.append(hline(y(db: dc), width: o.columns, "h-dc", "DC offset \(level(dc))"))
    }

    if let t = c.peakSec {
        parts.append(vline(x(t), "m-peak", "Peak \(level(c.peakDBFS)) at \(formatTime(t))"))
    }

    func addDot(_ timed: TimedLevel?, _ cls: String, _ label: String) {
        guard let timed, let db = timed.dBFS, inScale(db) else { return }
        let text = timed.value.map { "\(sampleText($0)) (\(level(db)))" } ?? level(db)
        parts.append(dot(x(timed.timeSec), db: db, cls, "\(label) \(text) at \(formatTime(timed.timeSec))"))
    }

    addDot(c.quietestWindow, "m-quiet", "Quietest 100 ms:")
    addDot(c.loudestWindow, "m-loud", "Loudest 100 ms:")
    addDot(c.minSample, "m-minmax", "Min sample")
    addDot(c.maxSample, "m-minmax", "Max sample")

    for (i, t) in o.takeBoundaries.enumerated() {
        parts.append(vline(x(t), "take", "Take \(i + 2) starts at \(formatTime(t))", to: Geometry.tickHeight))
    }
    for (i, t) in o.markers.enumerated() {
        parts.append(vline(x(t), "marker", "Marker \(i + 1) at \(formatTime(t))", to: Geometry.tickHeight))
    }
    parts.append(clipMarks(c.clips, o, sampleRate: sampleRate))

    let labels = scaleLevels.map { db in
        "<span style=\"top: \(f(y(db: db) / Geometry.height * 100))%\">\(Int(db))</span>"
    }
    let duration = o.secondsPerColumn * Double(o.columns)
    let ticks = (0 ... Geometry.rulerTicks).map {
        "<span>\(formatTime(duration * Double($0) / Double(Geometry.rulerTicks)))</span>"
    }

    return "<div class=\"wavebox\"><div class=\"dbscale\" title=\"dBFS\">\(labels.joined())</div><div class=\"plot\">"
        + "<svg viewBox=\"0 0 \(o.columns) \(f(Geometry.height))\" preserveAspectRatio=\"none\" role=\"img\" "
        + "aria-label=\"Level over time, channel \(c.channel)\">\(parts.joined())</svg>"
        + "<div class=\"ruler\">\(ticks.joined())</div></div></div>"
}

/// Swatches of the waveform marks, shown in the channel table header before
/// the column title they refer to. Each is drawn the way the mark is drawn.
enum WaveformKey {
    private static func key(_ shape: String) -> String {
        "<span class=\"key\"><svg viewBox=\"0 0 14 14\">\(shape)</svg></span>"
    }

    private static func vertical(_ cls: String) -> String {
        key("<line class=\"\(cls)\" x1=\"7\" x2=\"7\" y1=\"0\" y2=\"14\"/>")
    }

    private static func horizontal(_ cls: String) -> String {
        key("<line class=\"\(cls)\" x1=\"0\" x2=\"14\" y1=\"7\" y2=\"7\"/>")
    }

    private static func dot(_ cls: String) -> String {
        key("<line class=\"dot \(cls)\" x1=\"7\" x2=\"7\" y1=\"7\" y2=\"7\"/>")
    }

    static let peak = vertical("m-peak")
    static let maxMin = dot("m-minmax")
    static let loudest = dot("m-loud")
    static let quietest = dot("m-quiet")
    static let clips = key("<polygon class=\"m-clip\" points=\"2,0 12,0 7,8\"/>")
    static let dropouts = key("<rect class=\"m-drop\" x=\"4\" y=\"0\" width=\"6\" height=\"14\"/>")
    static let noiseFloor = horizontal("h-floor")
    static let hum = horizontal("h-hum")
    static let dc = horizontal("h-dc")
}

let waveformStyle = """
    tr.wave td { padding: 0 .45rem .6rem; border-bottom: 1px solid #eee; }
    .wavebox { display: flex; gap: .3rem; }
    .dbscale { position: relative; width: 2rem; height: 72px; font-size: 11px; color: #888; flex: none; }
    .dbscale span { position: absolute; right: 0; transform: translateY(-50%); line-height: 1; }
    .plot { flex: 1; min-width: 0; }
    .plot svg { display: block; width: 100%; height: 72px; background: #fafbfc; }
    .ruler { display: flex; justify-content: space-between; font-size: 12px; color: #888; }
    .key { display: inline-flex; vertical-align: middle; margin-right: .25rem; }
    .key svg { width: 14px; height: 14px; }
    .env { fill: #c9d6e8; } .rms { fill: #6f8db5; }
    line { vector-effect: non-scaling-stroke; stroke-width: 1.5; }
    line.hit { stroke: transparent; stroke-width: 8; stroke-linecap: round; }
    line.dot { stroke-width: 7; stroke-linecap: round; }
    .baseline { stroke: #d0d4da; stroke-width: 1; } .grid { stroke: #e9ecef; stroke-width: 1; }
    .m-peak { stroke: #e8590c; } .m-minmax { stroke: #f2a900; }
    .m-loud { stroke: #e03131; } .m-quiet { stroke: #000; }
    .m-clip { fill: #e03131; } .m-drop { fill: #343a40; fill-opacity: .55; }
    .h-floor { stroke: #868e96; stroke-dasharray: 4 3; } .h-hum { stroke: #d6336c; stroke-dasharray: 2 3; }
    .h-dc { stroke: #f08c00; stroke-dasharray: 6 3; }
    .take { stroke: #495057; stroke-width: 2; } .marker { stroke: #37b24d; stroke-width: 2; }
    @media (prefers-color-scheme: dark) {
      .plot svg { background: #232323; } tr.wave td { border-color: #333; }
      .env { fill: #3a4a60; } .rms { fill: #7f9dc6; } .baseline { stroke: #444; } .grid { stroke: #2e2e2e; }
      .take { stroke: #ccc; } .m-quiet { stroke: #fff; } .m-drop { fill: #000; fill-opacity: .6; }
    }
    """
