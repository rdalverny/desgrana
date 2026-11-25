// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - DAW session file generators

/// Quotes a string for an RPP token using Reaper's convention: pick a quote
/// character (`"`, `'`, then backtick) that the string does not contain. If it
/// contains all three, fall back to backticks with inner backticks turned into
/// apostrophes. Always quoted, so spaces and empty strings are safe.
/// A file beside the session by bare name, so the folder can move; others by full path.
private func sessionPath(_ file: URL, folder: URL) -> String {
    let beside = file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
    return beside ? file.lastPathComponent : file.path
}

func rppQuote(_ s: String) -> String {
    for q in ["\"", "'", "`"] where !s.contains(q) {
        return q + s + q
    }
    return "`" + s.replacingOccurrences(of: "`", with: "'") + "`"
}

/// Generates a Reaper .rpp session file referencing the given WAV files.
/// Note: verify MARKER line syntax against a real .rpp saved by Reaper before shipping -
/// the structure below matches Reaper 6+ community docs but minor version differences exist.
/// Track color encodings of the DAW session formats.
private extension TrackColor {
    /// REAPER "custom color" flag: without it the color is stored but not used.
    static let reaperCustomFlag: UInt32 = 0x0100_0000
    static let opaqueAlpha: UInt32 = 0xFF

    /// REAPER PEAKCOL: native color | custom flag. Native is 0xRRGGBB on macOS/Linux
    /// (SWELL RGB macro); Windows uses 0xBBGGRR, so colors show R/B swapped there.
    var reaperPeakColor: UInt32 {
        Self.reaperCustomFlag | rgb
    }

    /// Ardour PresentationInfo color: 0xRRGGBBAA.
    var ardourColor: UInt32 {
        rgb << 8 | Self.opaqueAlpha
    }

    private var rgb: UInt32 {
        UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
    }
}

public func generateRPP(
    wavs: [(url: URL, channels: Int)],
    duration: Double,
    sampleRate: Double,
    markers: [(time: Double, name: String)],
    outputDir: URL,
    colors: [String: TrackColor] = [:]
) throws -> URL {
    let timestamp = Int(Date().timeIntervalSince1970)

    var lines: [String] = [
        "<REAPER_PROJECT 0.1 \"6.0\" \(timestamp)",
        "  SAMPLERATE \(Int(sampleRate)) 0 0",
        "  TEMPO 120 4 4"
    ]

    func guid() -> String { "{\(UUID().uuidString)}" }

    for wav in wavs {
        let trackName = wav.url.deletingPathExtension().lastPathComponent
        lines += [
            "  <TRACK \(guid())",
            "    NAME \(rppQuote(trackName))"
        ]
        if let color = colors[wav.url.lastPathComponent] {
            lines.append("    PEAKCOL \(color.reaperPeakColor)")
        }
        lines += [
            "    <ITEM",
            "      POSITION 0",
            String(format: "      LENGTH %.6f", duration),
            "      LOOP 0",
            "      GUID \(guid())",
            "      <SOURCE WAVE",
            "        FILE \(rppQuote(sessionPath(wav.url, folder: outputDir)))",
            "      >",
            "    >",
            "  >"
        ]
    }

    for (i, marker) in markers.enumerated() {
        lines.append(String(format:
            "  MARKER %d %.6f %@ 0 0 1",
            i + 1, marker.time, rppQuote(marker.name)))
    }

    lines.append(">")
    let content = lines.joined(separator: "\n") + "\n"
    let rppURL = outputDir.appendingPathComponent(outputDir.lastPathComponent + ".rpp")
    try content.write(to: rppURL, atomically: true, encoding: .utf8)
    return rppURL
}

/// Writes an Audacity labels file (`<name>.txt`, tab-separated start/end/name) next to
/// the session. Point labels use start == end. Returns the written file name, or nil
/// when there are no markers (no file is created in that case).
@discardableResult
public func writeAudacityLabels(
    _ markers: [(time: Double, name: String)],
    outputDir: URL,
    name: String
) throws -> String? {
    guard !markers.isEmpty else { return nil }
    let lines = markers.map { marker -> String in
        // Audacity label track format: start <tab> end <tab> name (point label: start == end).
        String(format: "%.6f\t%.6f\t%@", marker.time, marker.time, marker.name)
    }
    let url = outputDir.appendingPathComponent(name + ".txt")
    try (lines.joined(separator: "\n") + "\n")
        .write(to: url, atomically: true, encoding: .utf8)
    return url.lastPathComponent
}

/// Generates an Audacity LOF ("List Of Files") session referencing the given WAV files.
///
/// LOF is Audacity-specific (not an interchange format). Each `file` line imports as a
/// new track in the same window; all tracks are placed at offset 0 so they line up.
///
/// LOF carries no markers. When markers are present, a sibling Audacity labels file
/// (`<name>.txt`, tab-separated start/end/name) is written next to the LOF so the user
/// can import them via File > Import > Labels. The LOF header points at that file.
///
/// Verified against the LOF format documented in the Audacity manual
/// (commands `file` / `window`, `#` comments, optional `offset`).
public func generateAudacityLOF(
    wavs: [(url: URL, channels: Int)],
    duration: Double,
    sampleRate: Double,
    markers: [(time: Double, name: String)],
    outputDir: URL
) throws -> URL {
    let sessionName = outputDir.lastPathComponent

    // Markers cannot live in a LOF; write a sibling Audacity labels file instead.
    let labelsNote = try writeAudacityLabels(markers, outputDir: outputDir, name: sessionName)

    var lines: [String] = ["# Audacity session generated by desgrana"]
    if let note = labelsNote {
        lines.append("# Markers in \"\(note)\" - import via File > Import > Labels")
    }
    // All at offset 0 (parallel tracks).
    for wav in wavs {
        lines.append("file \"\(sessionPath(wav.url, folder: outputDir))\"")
    }

    let content = lines.joined(separator: "\n") + "\n"
    let lofURL = outputDir.appendingPathComponent(sessionName + ".lof")
    try content.write(to: lofURL, atomically: true, encoding: .utf8)
    return lofURL
}

/// Ardour 7 session format, checked with Ardour 7.3 (scripts/ardour-check).
private enum Ardour {
    static let sessionVersion = "7002"
    /// Ardour 7 positions are superclock ticks ("a<ticks>"), not samples.
    static let superclocksPerSecond = 282_240_000.0
    static let mainBus = "Master"
    static let busChannels = 2
    static let defaultColor: UInt32 = 0
}

public enum DAWExportError: Error, CustomStringConvertible {
    case ardourMediaInUse(Int)

    public var description: String {
        switch self {
        case .ardourMediaInUse(let count):
            return "\(count) item(s) in 'interchange' are not from this extraction"
        }
    }
}

/// Where Ardour looks up a session's audio files by name: a session holding its files
/// there still opens after its folder moves.
public func ardourMediaDir(_ outputDir: URL) -> URL {
    outputDir.appendingPathComponent("interchange")
        .appendingPathComponent(outputDir.lastPathComponent)
        .appendingPathComponent("audiofiles")
}

private func fileSize(_ url: URL) -> UInt64? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64
}

/// A copy of the same size counts as done, so a second export copies nothing.
private func isCopied(_ wav: URL, to copy: URL) -> Bool {
    guard let copied = fileSize(copy) else {
        return false
    }

    return copied == fileSize(wav)
}

private func visibleEntries(_ dir: URL) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return names.filter { !$0.hasPrefix(".") }.sorted().map { dir.appendingPathComponent($0) }
}

/// What stands in the way of an Ardour export: another session's folder in
/// `interchange` (Ardour then refuses to open), or a media file that is not an
/// identical copy of one of `wavs`.
public func ardourMediaConflicts(_ wavs: [URL], outputDir: URL) -> [URL] {
    let interchange = outputDir.appendingPathComponent("interchange")
    let foreign = visibleEntries(interchange).filter { $0.lastPathComponent != outputDir.lastPathComponent }

    let byName = Dictionary(wavs.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
    let stale = visibleEntries(ardourMediaDir(outputDir)).filter { file in
        guard let wav = byName[file.lastPathComponent] else {
            return true
        }

        return !isCopied(wav, to: file)
    }

    return foreign + stale
}

/// Deletes what `ardourMediaConflicts` lists. Only on the user's confirmation.
public func removeArdourConflicts(_ wavs: [URL], outputDir: URL) throws {
    for item in ardourMediaConflicts(wavs, outputDir: outputDir) {
        try FileManager.default.removeItem(at: item)
    }
}

/// Bytes `copyIntoArdourMedia` would copy.
public func ardourCopyBytes(_ wavs: [URL], outputDir: URL) -> UInt64 {
    let media = ardourMediaDir(outputDir)
    return wavs
        .filter { !isCopied($0, to: media.appendingPathComponent($0.lastPathComponent)) }
        .reduce(0) { $0 + (fileSize($1) ?? 0) }
}

/// Copies the WAVs into the session's media folder, skipping those already there.
/// Returns the copies, in order. Refuses while `ardourMediaConflicts` lists anything.
public func copyIntoArdourMedia(_ wavs: [URL], outputDir: URL) throws -> [URL] {
    let fm = FileManager.default
    let conflicts = ardourMediaConflicts(wavs, outputDir: outputDir)
    guard conflicts.isEmpty else {
        throw DAWExportError.ardourMediaInUse(conflicts.count)
    }

    let media = ardourMediaDir(outputDir)
    try fm.createDirectory(at: media, withIntermediateDirectories: true)

    return try wavs.map { wav in
        let copy = media.appendingPathComponent(wav.lastPathComponent)
        if isCopied(wav, to: copy) {
            return copy
        }

        try fm.copyItem(at: wav, to: copy)
        return copy
    }
}

/// Generates an Ardour 7 session file (.ardour) referencing the given WAV files.
public func generateArdourSession(
    wavs: [(url: URL, channels: Int)],
    duration: Double,
    sampleRate: Double,
    markers: [(time: Double, name: String)],
    outputDir: URL,
    colors: [String: TrackColor] = [:]
) throws -> URL {
    var idCounter = 1
    func nextID() -> Int { defer { idCounter += 1 }; return idCounter }

    func position(_ seconds: Double) -> String {
        "a\(Int64((seconds * Ardour.superclocksPerSecond).rounded()))"
    }

    func x(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    func tag(_ name: String, _ attrs: [(String, String)], selfClosing: Bool = true) -> String {
        let a = attrs.map { "\($0.0)=\"\($0.1)\"" }.joined(separator: " ")
        return selfClosing ? "<\(name) \(a)/>" : "<\(name) \(a)>"
    }

    /// An input or output with one port per channel, each optionally connected.
    func io(_ route: String, input: Bool, channels: Int, connections: [String] = []) -> [String] {
        let direction = input ? "Input" : "Output"
        let portPrefix = input ? "audio_in" : "audio_out"
        var lines = ["      " + tag("IO", [("name", x(route)), ("id", "\(nextID())"),
                                           ("direction", direction), ("default-type", "audio")],
                                    selfClosing: false)]
        for ch in 0 ..< channels {
            let port = tag("Port", [("type", "audio"), ("name", "\(x(route))/\(portPrefix) \(ch + 1)")],
                           selfClosing: false)
            let link = connections.indices.contains(ch)
                ? tag("Connection", [("other", x(connections[ch]))]) : ""
            lines.append("        " + port + link + "</Port>")
        }
        return lines + ["      </IO>"]
    }

    /// Ardour logs an error and adds a fader when a route has none.
    func fader() -> String {
        tag("Processor", [("id", "\(nextID())"), ("name", "Amp"), ("active", "1"), ("type", "amp")],
            selfClosing: false)
            + tag("Controllable", [("name", "gaincontrol"), ("id", "\(nextID())"),
                                   ("flags", "GainLike"), ("value", "1")])
            + "</Processor>"
    }

    let length = position(duration) + "@a0"
    let mainBusInputs = (1 ... Ardour.busChannels).map { "\(Ardour.mainBus)/audio_in \($0)" }

    var sources: [String] = []
    var regions: [String] = []
    var playlists: [String] = []
    var routes: [String] = []

    routes.append("    " + tag("Route", [
        ("version", Ardour.sessionVersion), ("id", "\(nextID())"), ("name", Ardour.mainBus),
        ("default-type", "audio"), ("strict-io", "1"), ("active", "1")
    ], selfClosing: false) + ">")
    routes.append("      " + tag("PresentationInfo", [("order", "0"), ("flags", "MasterOut,OrderSet"),
                                                        ("color", "\(Ardour.defaultColor)")]))
    routes += io(Ardour.mainBus, input: true, channels: Ardour.busChannels)
    routes += io(Ardour.mainBus, input: false, channels: Ardour.busChannels)
    routes += ["      " + fader(), "    </Route>"]

    for (order, wav) in wavs.enumerated() {
        let name = x(wav.url.deletingPathExtension().lastPathComponent)
        let path = x(sessionPath(wav.url, folder: ardourMediaDir(outputDir)))

        // One Source per channel of the same file.
        let sourceIDs = (0 ..< wav.channels).map { _ in nextID() }
        for (ch, id) in sourceIDs.enumerated() {
            sources.append("    " + tag("Source", [
                ("name", path), ("type", "audio"), ("flags", ""), ("id", "\(id)"),
                ("channel", "\(ch)"), ("origin", path), ("gain", "1")
            ]))
        }

        let sourceAttrs = sourceIDs.enumerated().flatMap { ch, id in
            [("source-\(ch)", "\(id)"), ("master-source-\(ch)", "\(id)")]
        }
        func region(wholeFile: Bool) -> String {
            tag("Region", [
                ("name", name), ("whole-file", wholeFile ? "1" : "0"),
                ("start", "a0"), ("length", length), ("position", "a0"),
                ("id", "\(nextID())"), ("type", "audio")
            ] + sourceAttrs + [("channels", "\(wav.channels)")])
        }

        regions.append("    " + region(wholeFile: true))

        let routeID = nextID()
        let playlistID = nextID()
        playlists += [
            "    " + tag("Playlist", [
                ("id", "\(playlistID)"), ("name", name), ("type", "audio"),
                ("orig-track-id", "\(routeID)"), ("shared-with-ids", ""),
                ("frozen", "0"), ("combine-ops", "0")
            ], selfClosing: false) + ">",
            "      " + region(wholeFile: false),
            "    </Playlist>"
        ]

        let color = colors[wav.url.lastPathComponent]?.ardourColor ?? Ardour.defaultColor
        routes.append("    " + tag("Route", [
            ("version", Ardour.sessionVersion), ("id", "\(routeID)"), ("name", name),
            ("default-type", "audio"), ("strict-io", "0"), ("active", "1"),
            ("audio-playlist", "\(playlistID)"), ("mode", "Normal")
        ], selfClosing: false) + ">")
        routes.append("      " + tag("PresentationInfo", [("order", "\(order + 1)"),
                                                            ("flags", "AudioTrack,OrderSet"),
                                                            ("color", "\(color)")]))
        routes += io(name, input: true, channels: wav.channels)
        routes += io(name, input: false, channels: Ardour.busChannels, connections: mainBusInputs)
        routes += ["      " + fader(), "    </Route>"]
    }

    var locations = ["    " + tag("Location", [
        ("id", "\(nextID())"), ("name", "session"), ("start", "a0"),
        ("end", position(duration)), ("flags", "IsSessionRange"), ("locked", "0")
    ])]
    for marker in markers {
        locations.append("    " + tag("Location", [
            ("id", "\(nextID())"), ("name", x(marker.name)), ("start", position(marker.time)),
            ("end", position(marker.time)), ("flags", "IsMark"), ("locked", "0")
        ]))
    }

    let sessionName = outputDir.lastPathComponent
    var lines = [
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
        tag("Session", [
            ("version", Ardour.sessionVersion), ("name", x(sessionName)),
            ("sample-rate", "\(Int(sampleRate))"), ("id-counter", "\(idCounter)"),
            ("name-counter", "1"), ("event-counter", "0"), ("vca-counter", "1")
        ], selfClosing: false) + ">",
        "  <Config>",
        "    " + tag("Option", [("name", "native-file-data-format"), ("value", "FormatFloat")]),
        "    " + tag("Option", [("name", "native-file-header-format"), ("value", "WAVE")]),
        "  </Config>"
    ]
    lines += ["  <Sources>"] + sources + ["  </Sources>"]
    lines += ["  <Regions>"] + regions + ["  </Regions>"]
    lines += ["  <Locations>"] + locations + ["  </Locations>"]
    lines += ["  <Routes>"] + routes + ["  </Routes>"]
    lines += ["  <Playlists>"] + playlists + ["  </Playlists>"]
    lines += [
        "  <UnusedPlaylists/>",
        "  <RouteGroups/>",
        "  <TempoMap superclocks-per-second=\"\(Int(Ardour.superclocksPerSecond))\">",
        "    <Tempos>",
        "      " + tag("Tempo", [
            ("npm", "120"), ("enpm", "120"), ("note-type", "4"), ("type", "Tempo::Constant"),
            ("active", "1"), ("locked-to-meter", "0"), ("continuing", "0"), ("sclock", "0"),
            ("quarters", "0:0"), ("bbt", "1|1|0"), ("omega", "0")
        ]),
        "    </Tempos>",
        "    <Meters>",
        "      " + tag("Meter", [("note-value", "4"), ("divisions-per-bar", "4"), ("sclock", "0"),
                                 ("quarters", "0:0"), ("bbt", "1|1|0")]),
        "    </Meters>",
        "    <MusicTimes/>",
        "  </TempoMap>",
        "</Session>"
    ]

    let content = lines.joined(separator: "\n") + "\n"
    let ardourURL = outputDir.appendingPathComponent(sessionName + ".ardour")
    try content.write(to: ardourURL, atomically: true, encoding: .utf8)
    return ardourURL
}
