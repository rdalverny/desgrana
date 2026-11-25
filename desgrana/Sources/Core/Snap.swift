// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - Wing snapshot (.snap) parser
//
// A Wing snapshot is a JSON file produced by the Behringer Wing console.
// Documented in "WING Remote Protocols" by Patrick-Gilles Maillot.
//
// A recorded WAV track resolves to a source two ways:
//  - Card routing (WLive / SD): track N comes from ae_data.io.out.CRD.N.{grp,in}.
//    The source is an input (io.in) or a bus like MAIN (ae_data.main). Used when
//    the snap has an io.out.CRD section.
//  - Channel strips (ae_data.ch): track N follows USB input numbers for USB
//    stereo, channel numbers otherwise. Used when there is no CRD.
//
// Names key on WAV track number. Card routing names every routed track, so both
// halves of a stereo pair share a name; channel strips name only the pair's left.

/// JSON keys and enumerated values used across the Wing snapshot.
private enum SnapKey {
    static let card   = "CRD"   // card recorder output routing group (ae_data.io.out.CRD)
    static let usb    = "USB"
    static let off    = "OFF"   // "no source" placeholder for an unrouted output
    static let group  = "grp"
    static let input  = "in"
    static let name    = "name"
    static let mode    = "mode"
    static let busMono = "busmono" // ae_data.<bus>.N.busmono: true when the bus is mono
    static let color   = "col"
}

/// Wing color index to sRGB. Values sampled from the swatches in
/// "WING remote protocols" v3.1.0-3, appendix "WING Colors" (indexes 1..18).
/// Index 1 (gray blue) is the console default on every entry: treated as unset.
private enum WingPalette {
    static let unset = 1

    // swiftlint:disable colon
    static let colors: [Int: TrackColor] = [
        2:  rgb(0x0380FF), 3:  rgb(0x5C32FE), 4:  rgb(0x00CDD2), 5:  rgb(0x01B23E),
        6:  rgb(0x97CC00), 7:  rgb(0xF2DE01), 8:  rgb(0xC06A1F), 9:  rgb(0xDE1F40),
        10: rgb(0xFF7A79), 11: rgb(0xFF34F7), 12: rgb(0xA534FE), 13: rgb(0xFDB91A),
        14: rgb(0x26C4FF), 15: rgb(0xFF5A30), 16: rgb(0x33E6A5), 17: rgb(0x707070),
        18: rgb(0xE0E0E0)
    ]
    // swiftlint:enable colon

    /// Color for a raw `col` value; nil when absent, unset or outside the palette.
    static func color(_ raw: Any?) -> TrackColor? {
        guard let index = raw as? Int, index != unset else { return nil }
        return colors[index]
    }

    private static func rgb(_ hex: UInt32) -> TrackColor {
        TrackColor(red: UInt8(hex >> 16 & 0xFF), green: UInt8(hex >> 8 & 0xFF), blue: UInt8(hex & 0xFF))
    }
}

/// Input modes that make an input occupy two consecutive slots (a stereo pair).
private enum SnapMode {
    static let stereo   = "ST"
    static let midSide  = "M/S"

    static func isStereo(_ mode: String?) -> Bool {
        mode == stereo || mode == midSide
    }
}

/// Bus source groups routable to the card: CRD group token → ae_data table key.
private enum BusTable {
    static let byGroup: [String: String] = ["MAIN": "main", "BUS": "bus", "MTX": "mtx"]
}

public struct SnapInfo {
    /// Hardware stereo source pairs (explicit routing), 1-indexed.
    public let hwStereoPairs: [StereoPair]
    /// Channel names keyed by 1-based WAV track number. Empty-string names are omitted.
    public let channelNames: [Int: String]
    /// Scene name extracted from active_scene path (e.g. "LIVE TRIPLE B").
    public let sceneName: String?
    /// Show (folder) name extracted from active_scene path (e.g. "ROCK THE END").
    public let showName: String?
    /// Channel colors keyed by 1-based WAV track number. Unset colors are omitted.
    public var channelColors: [Int: TrackColor] = [:]
}

public enum SnapError: Error, CustomStringConvertible {
    case cannotRead(String)
    case invalidJSON(String)
    case missingChannelData

    public var description: String {
        switch self {
        case .cannotRead(let p):    return "Cannot read snap file: \(p)"
        case .invalidJSON(let m):  return "Invalid JSON in snap file: \(m)"
        case .missingChannelData:  return "Snap file has no ae_data.ch section"
        }
    }
}

public func parseSnap(at url: URL) throws -> SnapInfo {
    try guardSnapshotSize(at: url)

    let data: Data
    do { data = try Data(contentsOf: url) } catch {
        throw SnapError.cannotRead(url.path)
    }

    let root: Any
    do { root = try JSONSerialization.jsonObject(with: data) } catch {
        throw SnapError.invalidJSON(error.localizedDescription)
    }

    guard let dict = root as? [String: Any],
          let ae   = dict["ae_data"] as? [String: Any],
          let ch   = ae["ch"] as? [String: Any]
    else { throw SnapError.missingChannelData }

    let io    = ae["io"] as? [String: Any]
    let ioIn  = io.flatMap { $0["in"] as? [String: Any] }
    let ioOut = io.flatMap { $0["out"] as? [String: Any] }
    let (sceneName, showName) = sceneAndShow(from: dict["active_scene"] as? String)

    // The card routing decides which input lands on each recorded track.
    if let routing = cardRouting(ioOut) {
        let busTables = collectBusTables(ae)
        let names = cardNames(routing: routing, ioIn: ioIn, busTables: busTables)
        let pairs = cardStereoPairs(routing: routing, ioIn: ioIn, busTables: busTables)
        let colors = cardColors(routing: routing, ioIn: ioIn, busTables: busTables)
        return SnapInfo(hwStereoPairs: pairs, channelNames: names, sceneName: sceneName, showName: showName,
                        channelColors: colors)
    }

    // Otherwise, derive names and pairs from the channel strips.
    let sorted   = ch.keys.compactMap(Int.init).sorted()
    let usbIO    = ioIn?[SnapKey.usb] as? [String: Any]
    let routes   = channelRoutes(channels: ch, sorted: sorted, usbIO: usbIO)
    let usbPairs = collectUsbPairs(sorted: sorted, routes: routes)
    let names    = collectNames(sorted: sorted, routes: routes, usbPairs: usbPairs, ioIn: ioIn)
    let colors   = collectColors(sorted: sorted, routes: routes, usbPairs: usbPairs, ioIn: ioIn)

    return SnapInfo(hwStereoPairs: usbPairs, channelNames: names, sceneName: sceneName, showName: showName,
                    channelColors: colors)
}

// MARK: - Card recorder routing
//
// ae_data.io.out.CRD maps each card output (= recorded WAV track) to a source
// {grp, in}; names and stereo linking come from ae_data.io.in.[grp][in].

/// A physical source feeding one card output.
private struct CardSource {
    let group: String
    let input: Int
}

/// Reads ae_data.io.out.CRD into [trackNumber: CardSource].
/// Track number = card output number.
/// Returns nil when the snap has no card routing (fall back to the channel-strip path).
/// Unrouted outputs (grp == "OFF") are dropped: they carry no source and stay unnamed.
private func cardRouting(_ ioOut: [String: Any]?) -> [Int: CardSource]? {
    guard let crd = ioOut?[SnapKey.card] as? [String: Any] else { return nil }

    var result: [Int: CardSource] = [:]
    for (key, value) in crd {
        guard let track = Int(key),
              let entry = value as? [String: Any],
              let group = entry[SnapKey.group] as? String,
              group != SnapKey.off,
              let input = entry[SnapKey.input] as? Int
        else { continue }
        result[track] = CardSource(group: group, input: input)
    }
    return result
}

/// Looks up the input dictionary ae_data.io.in.[grp][in] for a card source.
private func inputInfo(for src: CardSource, ioIn: [String: Any]?) -> [String: Any]? {
    (ioIn?[src.group] as? [String: Any])?["\(src.input)"] as? [String: Any]
}

/// One leg of a stereo bus routed to the card. Bus number = (in-1)/2+1; odd in = left.
private struct BusLeg {
    let entry: [String: Any] // ae_data.<table>.<busNumber>
    let isLeft: Bool
}

/// ae_data bus tables that can source a card output
private func collectBusTables(_ ae: [String: Any]) -> [String: [String: Any]] {
    var tables: [String: [String: Any]] = [:]
    for (group, key) in BusTable.byGroup {
        if let table = ae[key] as? [String: Any] { tables[group] = table }
    }
    return tables
}

/// Bus-table leg for a card source, or nil when the source is an io.in input.
private func busLeg(for src: CardSource, busTables: [String: [String: Any]]) -> BusLeg? {
    guard let table = busTables[src.group] else { return nil }
    let busNumber = (src.input - 1) / 2 + 1
    guard let entry = table["\(busNumber)"] as? [String: Any] else { return nil }
    return BusLeg(entry: entry, isLeft: src.input % 2 == 1)
}

/// Names each track from its source, keyed by WAV track number.
private func cardNames(routing: [Int: CardSource], ioIn: [String: Any]?, busTables: [String: [String: Any]]) -> [Int: String] {
    var names: [Int: String] = [:]
    for (track, src) in routing {
        names[track] = cardSourceName(for: src, ioIn: ioIn, busTables: busTables)
    }
    return names
}

/// One card source's name (never empty): bus name for a bus, io.in name for an input,
/// else "group index". Both legs of a stereo source share it, so the file collapses.
private func cardSourceName(for src: CardSource, ioIn: [String: Any]?, busTables: [String: [String: Any]]) -> String {
    // Bus source: named bus, else the group alone (still shared across legs).
    if let leg = busLeg(for: src, busTables: busTables) {
        if let raw = leg.entry[SnapKey.name] as? String,
           case let named = sanitizeChannelName(raw), !named.isEmpty {
            return named
        }
        return sanitizeChannelName(src.group)
    }

    // Input source: name from io.in, else "group index".
    if let raw = inputInfo(for: src, ioIn: ioIn)?[SnapKey.name] as? String,
       case let named = sanitizeChannelName(raw), !named.isEmpty {
        return named
    }
    return sanitizeChannelName("\(src.group) \(src.input)")
}

/// Colors each track from its source: the bus entry for a bus, io.in for an input.
private func cardColors(routing: [Int: CardSource], ioIn: [String: Any]?, busTables: [String: [String: Any]]) -> [Int: TrackColor] {
    var colors: [Int: TrackColor] = [:]
    for (track, src) in routing {
        let entry = busLeg(for: src, busTables: busTables)?.entry ?? inputInfo(for: src, ioIn: ioIn)
        colors[track] = WingPalette.color(entry?[SnapKey.color])
    }
    return colors
}

/// Pairs consecutive card outputs carrying the L/R legs of one stereo source:
/// (grp, in) and (grp, in+1). Stereo inputs (mode ST/M/S) and stereo buses.
private func cardStereoPairs(routing: [Int: CardSource], ioIn: [String: Any]?, busTables: [String: [String: Any]]) -> [StereoPair] {
    var pairs: [StereoPair] = []
    var claimed = Set<Int>()

    for track in routing.keys.sorted() {
        guard !claimed.contains(track), let left = routing[track] else { continue }

        // The source must be the left leg of a stereo source.
        guard sourceIsStereoLeft(left, ioIn: ioIn, busTables: busTables) else { continue }

        // The next card output must carry its right leg.
        guard let right = routing[track + 1],
              right.group == left.group,
              right.input == left.input + 1
        else { continue }

        pairs.append(StereoPair(left: track, right: track + 1))
        claimed.insert(track)
        claimed.insert(track + 1)
    }
    return pairs
}

/// True when a card source is the left leg of a stereo source: a stereo bus's odd leg,
/// or a stereo input (mode ST/M/S).
private func sourceIsStereoLeft(_ src: CardSource, ioIn: [String: Any]?, busTables: [String: [String: Any]]) -> Bool {
    if let leg = busLeg(for: src, busTables: busTables) {
        let isMono = leg.entry[SnapKey.busMono] as? Bool ?? false
        return !isMono && leg.isLeft
    }
    let mode = inputInfo(for: src, ioIn: ioIn)?[SnapKey.mode] as? String
    return SnapMode.isStereo(mode)
}

// MARK: - Helpers

/// Parsed data for one Wing channel, keyed by channel number.
private struct ChannelRoute {
    let trackKey: Int       // 1-based WAV track number (= USB input for USB stereo, channel number otherwise)
    let isUsbStereo: Bool
    let name: String?
    let color: Int?         // ae_data.ch.N.col
    let inputGroup: String? // ae_data.ch.N.in.conn.grp
    let inputNumber: Int?   // ae_data.ch.N.in.conn.in
}

/// Parses each Wing channel into a typed ChannelRoute. Single point of contact with the raw JSON.
private func channelRoutes(
    channels: [String: Any],
    sorted: [Int],
    usbIO: [String: Any]?
) -> [Int: ChannelRoute] {
    var result: [Int: ChannelRoute] = [:]
    for n in sorted {
        guard let info = channels["\(n)"] as? [String: Any] else { continue }
        let conn  = (info["in"] as? [String: Any]).flatMap { $0["conn"] as? [String: Any] }
        let name  = info["name"] as? String
        let color = info[SnapKey.color] as? Int
        let grp   = conn?["grp"] as? String
        let inNum = conn?["in"] as? Int
        if grp == SnapKey.usb,
           let usbIn = inNum,
           let mode  = (usbIO?["\(usbIn)"] as? [String: Any])?[SnapKey.mode] as? String,
           SnapMode.isStereo(mode) {
            result[n] = ChannelRoute(trackKey: usbIn, isUsbStereo: true,
                                     name: name, color: color, inputGroup: grp, inputNumber: inNum)
        } else {
            result[n] = ChannelRoute(trackKey: n, isUsbStereo: false,
                                     name: name, color: color, inputGroup: grp, inputNumber: inNum)
        }
    }
    return result
}

/// Collects USB stereo pairs. Each USB stereo channel occupies two consecutive WAV tracks.
/// Claimed set prevents duplicates when multiple Wing channels share the same USB input.
private func collectUsbPairs(sorted: [Int], routes: [Int: ChannelRoute]) -> [StereoPair] {
    var pairs: [StereoPair] = []
    var claimed = Set<Int>()
    for n in sorted {
        guard let route = routes[n], route.isUsbStereo,
              !claimed.contains(route.trackKey) else { continue }
        let pair = StereoPair(left: route.trackKey, right: route.trackKey + 1)
        pairs.append(pair)
        claimed.insert(route.trackKey)
        claimed.insert(route.trackKey + 1)
    }
    return pairs
}

/// Collects channel names keyed by WAV track number.
/// Primary source: ae_data.ch.N.name. Fallback: ae_data.io.in.[grp][in].name.
/// Right sides of USB stereo pairs are skipped - no Wing channel strip maps to them.
private func collectNames(
    sorted: [Int],
    routes: [Int: ChannelRoute],
    usbPairs: [StereoPair],
    ioIn: [String: Any]?
) -> [Int: String] {
    var names: [Int: String] = [:]
    let usbRightTracks = Set(usbPairs.map(\.right))

    for n in sorted {
        guard let route = routes[n],
              !usbRightTracks.contains(route.trackKey),
              names[route.trackKey] == nil,
              let raw = route.name
        else { continue }
        let s = sanitizeChannelName(raw)
        if !s.isEmpty { names[route.trackKey] = s }
    }

    guard let ioIn else { return names }
    for n in sorted {
        guard let route  = routes[n],
              !usbRightTracks.contains(route.trackKey),
              names[route.trackKey] == nil,
              let grp    = route.inputGroup,
              let inNum  = route.inputNumber,
              let grpMap = ioIn[grp] as? [String: Any],
              let inInfo = grpMap["\(inNum)"] as? [String: Any],
              let raw    = inInfo["name"] as? String
        else { continue }
        let s = sanitizeChannelName(raw)
        if !s.isEmpty { names[route.trackKey] = s }
    }

    return names
}

/// Collects channel colors keyed by WAV track number, mirroring collectNames.
/// Primary source: ae_data.ch.N.col. Fallback: ae_data.io.in.[grp][in].col.
/// A USB stereo strip colors both tracks of its pair.
private func collectColors(
    sorted: [Int],
    routes: [Int: ChannelRoute],
    usbPairs: [StereoPair],
    ioIn: [String: Any]?
) -> [Int: TrackColor] {
    var colors: [Int: TrackColor] = [:]
    let usbRightTracks = Set(usbPairs.map(\.right))

    for n in sorted {
        guard let route = routes[n],
              !usbRightTracks.contains(route.trackKey),
              colors[route.trackKey] == nil,
              let color = WingPalette.color(route.color) ?? inputColor(for: route, ioIn: ioIn)
        else { continue }

        colors[route.trackKey] = color
        if route.isUsbStereo { colors[route.trackKey + 1] = color }
    }
    return colors
}

/// Color of the io.in source a channel strip is connected to.
private func inputColor(for route: ChannelRoute, ioIn: [String: Any]?) -> TrackColor? {
    guard let group = route.inputGroup, let input = route.inputNumber else { return nil }
    let info = inputInfo(for: CardSource(group: group, input: input), ioIn: ioIn)
    return WingPalette.color(info?[SnapKey.color])
}

/// Extracts scene and show names from an active_scene path
/// (e.g. "I:/ROCK THE END/LIVE TRIPLE B.snap" → ("LIVE TRIPLE B", "ROCK THE END")).
private func sceneAndShow(from activeScene: String?) -> (scene: String?, show: String?) {
    guard let activeScene, !activeScene.isEmpty else { return (nil, nil) }
    let parts = activeScene
        .replacingOccurrences(of: "\\", with: "/")
        .components(separatedBy: "/")
        .filter { !$0.isEmpty }
    let scene = parts.last.map { ($0 as NSString).deletingPathExtension }.flatMap { $0.isEmpty ? nil : $0 }
    let show: String? = parts.count >= 2 && parts[parts.count - 2].count > 2
        ? parts[parts.count - 2]
        : nil
    return (scene, show)
}

// MARK: - File discovery

/// Returns the first .snap file found in `dir`, or nil.
public func findSnap(in dir: URL) -> URL? {
    firstFile(in: dir, withExtension: "snap")
}

// MARK: - Auto-detect helpers

/// Returns the first console snapshot in `dir`: .snap first, then .scn.
public func findConsoleSnapshot(in dir: URL) -> URL? {
    findSnap(in: dir) ?? findX32Scene(in: dir)
}

/// Console snapshots (.snap and .scn) directly in `dir`, sorted. Non-recursive.
func consoleSnapshots(in dir: URL) -> [URL] {
    let snapshotExts: Set<String> = ["snap", "scn"]
    guard let contents = try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil
    ) else { return [] }
    return contents
        .filter { snapshotExts.contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

/// Where a console snapshot was located relative to the session folder.
public enum SnapDiscovery: Equatable {
    case inSession(URL)   // beside the takes: authoritative, apply as today
    case suggested(URL)   // exactly one found nearby: offer it, do not apply
    case none             // nothing, or several candidates (ambiguous): stay silent
}

/// Escalates outward only when the session folder has no snapshot: a snapshot
/// beside the takes is applied, one found in the parent or volume root is only
/// suggested, and only when unambiguous. Lists and counts, never parses.
public func discoverSnapshot(sessionDir: URL) -> SnapDiscovery {
    if let here = findConsoleSnapshot(in: sessionDir) {
        return .inSession(here)
    }

    let parent = sessionDir.deletingLastPathComponent()
    let volumeRoot = (try? sessionDir.resourceValues(forKeys: [.volumeURLKey]))?.volume
    let sessionStd = sessionDir.standardizedFileURL

    let nearby = [parent, volumeRoot]
        .compactMap { $0 }
        .filter { $0.standardizedFileURL != sessionStd }
        .flatMap { consoleSnapshots(in: $0) }

    // Parent and volume root can be the same dir; count distinct files.
    let unique = Set(nearby.map { $0.standardizedFileURL })

    return unique.count == 1 ? .suggested(unique.first!) : .none
}

/// Parses a Wing .snap or X32 .scn file, dispatching on the file extension.
public func parseSnapOrScene(at url: URL) throws -> SnapInfo {
    switch url.pathExtension.lowercased() {
    case "scn": return try parseX32Scene(at: url)
    default:    return try parseSnap(at: url)
    }
}
