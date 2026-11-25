// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation
import DesgranaCore

// MARK: - Probe

/// Scans a session directory and fills basic metadata.
/// Returns 0 on success, -1 if no WAV takes are found (fills errBuf).
@_cdecl("desgrana_probe")
public func desgrana_probe(
    _ sessionPath: UnsafePointer<CChar>,
    _ outChannels: UnsafeMutablePointer<Int32>,
    _ outDuration: UnsafeMutablePointer<Double>,
    _ sceneNameBuf: UnsafeMutablePointer<CChar>?,
    _ sceneNameLen: Int32,
    _ outPairLefts: UnsafeMutablePointer<Int32>?,
    _ outPairRights: UnsafeMutablePointer<Int32>?,
    _ pairCapacity: Int32,
    _ outPairCount: UnsafeMutablePointer<Int32>?,
    _ outChKeys: UnsafeMutablePointer<Int32>?,
    _ outChNames: UnsafeMutablePointer<CChar>?,
    _ chCapacity: Int32,
    _ outChCount: UnsafeMutablePointer<Int32>?,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32,
    _ outSnapFound: UnsafeMutablePointer<Int32>?,
    _ suggestedSnapBuf: UnsafeMutablePointer<CChar>?,
    _ suggestedSnapLen: Int32
) -> Int32 {
    let input = URL(fileURLWithPath: String(cString: sessionPath))

    // Shared loading + pair derivation (identical to the macOS app, via Core's Session).
    let session: Session
    switch Session.load(input: input) {
    case .ambiguous:
        cStringCopy("Several WAV files here. Drop a single file, or a session folder.",
                    into: errBuf, maxLen: Int(errLen))
        return -1
    case .empty:
        cStringCopy("No WAV takes found", into: errBuf, maxLen: Int(errLen))
        return -1
    case .ok(let s, _):
        session = s
    }

    outChannels.pointee = Int32(session.channelCount)
    outDuration.pointee = session.sessionInfo?.totalDuration ?? session.inferredDuration ?? 0
    outSnapFound?.pointee = session.snapInfo != nil ? 1 : 0

    cStringCopy(session.suggestedSnapURL?.path ?? "", into: suggestedSnapBuf, maxLen: Int(suggestedSnapLen))

    if let buf = sceneNameBuf, sceneNameLen > 1 {
        // Only fill when the snap provides a non-empty scene name.
        // Callers are responsible for generating a fallback (e.g. NONAME_) when empty.
        let name = session.snapInfo?.sceneName.flatMap { $0.isEmpty ? nil : $0 } ?? ""
        cStringCopy(name, into: buf, maxLen: Int(sceneNameLen))
    }

    if let pL = outPairLefts, let pR = outPairRights, let pC = outPairCount, pairCapacity > 0 {
        // Snap-derived pairs: USB hardware pairs merged with name-detected pairs.
        let pairs = session.snapDerivedPairs
        let n = min(pairs.count, Int(pairCapacity))
        for i in 0..<n {
            pL[i] = Int32(pairs[i].left)
            pR[i] = Int32(pairs[i].right)
        }
        pC.pointee = Int32(n)
    }

    let chNameMax = 64
    if let keys = outChKeys, let buf = outChNames, let cnt = outChCount, chCapacity > 0 {
        // Snap names, or WAV-embedded (iXML) names when there is no snap.
        let chNames = session.snapInfo?.channelNames ?? session.fallbackChannelNames
        let sorted = chNames.sorted { $0.key < $1.key }
        let n = min(sorted.count, Int(chCapacity))
        for i in 0..<n {
            keys[i] = Int32(sorted[i].key)
            cStringCopy(sorted[i].value, into: buf.advanced(by: i * chNameMax), maxLen: chNameMax)
        }
        cnt.pointee = Int32(n)
    }

    return 0
}

// MARK: - Split

/// Splits a session directory into per-channel WAV files.
/// stereoPairs: parallel arrays of left/right channel numbers (1-indexed), length pairCount.
/// channelNames: parallel arrays of channel numbers and name strings, length chNameCount.
/// progressCb: called with (currentTake, totalTakes, userData) after each take; may be NULL.
/// Returns 0 on success, -1 on error (fills errBuf).
@_cdecl("desgrana_split")
// swiftlint:disable cyclomatic_complexity
public func desgrana_split(
    _ sessionPath: UnsafePointer<CChar>,
    _ outputPath: UnsafePointer<CChar>,
    _ prefix: UnsafePointer<CChar>?,
    _ pairLefts: UnsafePointer<Int32>?,
    _ pairRights: UnsafePointer<Int32>?,
    _ pairCount: Int32,
    _ chNameKeys: UnsafePointer<Int32>?,
    _ chNameValues: UnsafePointer<UnsafePointer<CChar>?>?,
    _ chNameCount: Int32,
    _ progressCb: (@convention(c) (Int32, Int32, Double, UnsafeMutableRawPointer?) -> Void)?,
    _ userData: UnsafeMutableRawPointer?,
    _ outSilentSkipped: UnsafeMutablePointer<Int32>?,
    _ outKeptMono: UnsafeMutablePointer<Int32>?,
    _ outKeptStereo: UnsafeMutablePointer<Int32>?,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32,
    _ writeReport: Int32,
    _ outReportPath: UnsafeMutablePointer<CChar>?,
    _ outReportLen: Int32
) -> Int32 {
    let input      = URL(fileURLWithPath: String(cString: sessionPath))
    let outputDir  = URL(fileURLWithPath: String(cString: outputPath))
    let pfx        = prefix.map { String(cString: $0) } ?? ""

    // The pairs and names to write come from the caller (the user's current edits);
    // Session only provides the takes and the SE_LOG-derived progress offsets.
    let session: Session
    let sessionDir: URL
    switch Session.load(input: input) {
    case .ambiguous:
        cStringCopy("Several WAV files here. Drop a single file, or a session folder.",
                    into: errBuf, maxLen: Int(errLen))
        return -1
    case .empty:
        cStringCopy("No WAV takes found", into: errBuf, maxLen: Int(errLen))
        return -1
    case .ok(let s, let dir):
        session = s
        sessionDir = dir
    }
    let takes = session.takes

    var pairs: [StereoPair] = []
    if let lefts = pairLefts, let rights = pairRights, pairCount > 0 {
        for i in 0..<Int(pairCount) {
            pairs.append(StereoPair(left: Int(lefts[i]), right: Int(rights[i])))
        }
    }

    var names: [Int: String] = [:]
    if let keys = chNameKeys, let vals = chNameValues, chNameCount > 0 {
        for i in 0..<Int(chNameCount) {
            if let v = vals[i] { names[Int(keys[i])] = String(cString: v) }
        }
    }

    // Per-take frame offsets from SE_LOG for deterministic progress.
    let seInfo = session.sessionInfo
    let totalFrames = Double(seInfo?.totalLength ?? 0)
    let framesBeforeTake = session.frameOffsetsBeforeTakes()

    do {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let result = try splitSession(
            sessionDir: sessionDir,
            outputDir: outputDir,
            prefix: pfx,
            stereoPairs: pairs,
            channelNames: names,
            useShortFilenames: pfx.isEmpty,
            takes: takes,
            markers: seInfo?.markerSamples ?? [],
            progress: { take, total, framesInTake in
                let fraction: Double
                if totalFrames > 0 {
                    let before = framesBeforeTake[take] ?? 0
                    fraction = min((before + Double(framesInTake)) / totalFrames, 1.0)
                } else {
                    fraction = total > 0 ? Double(take - 1) / Double(total) : 0
                }
                progressCb?(Int32(take), Int32(total), fraction, userData)
            }
        )
        // iXML track names, bext and cue (markers) are embedded before `data` at
        // file creation by splitSession.
        if let p = outSilentSkipped { p.pointee = Int32(result.silentSkipped) }
        if let p = outKeptMono      { p.pointee = Int32(result.keptMono) }
        if let p = outKeptStereo    { p.pointee = Int32(result.keptStereo) }

        // Optional machine-readable report (off by default): written alongside the WAVs.
        if writeReport != 0 {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: input.path, isDirectory: &isDir)
            let report = buildExtractionReport(
                session: session, sessionDir: sessionDir, outputDir: outputDir,
                prefix: pfx, shortNames: pfx.isEmpty, isSingleFile: !isDir.boolValue,
                pairs: pairs, channelNames: names, result: result, format: result.sourceFormat)
            let reportURL = outputDir.appendingPathComponent("\(pfx)report.json")
            try? report.jsonString().write(to: reportURL, atomically: true, encoding: .utf8)
            cStringCopy(reportURL.path, into: outReportPath, maxLen: Int(outReportLen))
        }
        return 0
    } catch {
        cStringCopy("\(error)", into: errBuf, maxLen: Int(errLen))
        return -1
    }
}
// swiftlint:enable cyclomatic_complexity

// MARK: - Load snap

/// Parses a single .snap or .scn file and fills snap metadata (scene name, pairs, channel names).
/// Returns 0 on success, -1 if the file cannot be parsed.
@_cdecl("desgrana_load_snap")
public func desgrana_load_snap(
    _ snapPath: UnsafePointer<CChar>,
    _ sceneNameBuf: UnsafeMutablePointer<CChar>?,
    _ sceneNameLen: Int32,
    _ outPairLefts: UnsafeMutablePointer<Int32>?,
    _ outPairRights: UnsafeMutablePointer<Int32>?,
    _ pairCapacity: Int32,
    _ outPairCount: UnsafeMutablePointer<Int32>?,
    _ outChKeys: UnsafeMutablePointer<Int32>?,
    _ outChNames: UnsafeMutablePointer<CChar>?,
    _ chCapacity: Int32,
    _ outChCount: UnsafeMutablePointer<Int32>?
) -> Int32 {
    let url = URL(fileURLWithPath: String(cString: snapPath))
    guard let snap = try? parseSnapOrScene(at: url) else { return -1 }

    if let buf = sceneNameBuf, sceneNameLen > 1 {
        cStringCopy(snap.sceneName ?? "", into: buf, maxLen: Int(sceneNameLen))
    }

    if let pL = outPairLefts, let pR = outPairRights, let pC = outPairCount, pairCapacity > 0 {
        let pairs = detectStereoPairsFromNames(snap.channelNames, channelCount: snap.channelNames.keys.max() ?? 0)
        let n = min(pairs.count, Int(pairCapacity))
        for i in 0..<n { pL[i] = Int32(pairs[i].left); pR[i] = Int32(pairs[i].right) }
        pC.pointee = Int32(n)
    }

    let chNameMax = 64
    if let keys = outChKeys, let buf = outChNames, let cnt = outChCount, chCapacity > 0 {
        let sorted = snap.channelNames.sorted { $0.key < $1.key }
        let n = min(sorted.count, Int(chCapacity))
        for i in 0..<n {
            keys[i] = Int32(sorted[i].key)
            cStringCopy(sorted[i].value, into: buf.advanced(by: i * chNameMax), maxLen: chNameMax)
        }
        cnt.pointee = Int32(n)
    }

    return 0
}

// MARK: - Update check

private let unsetSetting: Int32 = -1

/// Returns 1 when an update check is due, 0 otherwise. Applies Core's policy
/// and defaults: pass -1 for any setting the user never set, 0 for "never checked".
@_cdecl("desgrana_update_due")
public func desgrana_update_due(
    _ enabled: Int32,
    _ intervalDays: Int32,
    _ lastCheckEpoch: Int64
) -> Int32 {
    let due = UpdateCheck.isDue(
        enabled: enabled == unsetSetting ? nil : enabled != 0,
        intervalDays: intervalDays == unsetSetting ? nil : Int(intervalDays),
        lastCheck: lastCheckEpoch > 0 ? Date(timeIntervalSince1970: TimeInterval(lastCheckEpoch)) : nil)

    return due ? 1 : 0
}

/// Core's update-check defaults, for UIs that display unset settings.
@_cdecl("desgrana_update_defaults")
public func desgrana_update_defaults(
    _ outEnabled: UnsafeMutablePointer<Int32>,
    _ outIntervalDays: UnsafeMutablePointer<Int32>
) {
    outEnabled.pointee = UpdateCheck.defaultEnabled ? 1 : 0
    outIntervalDays.pointee = Int32(UpdateCheck.defaultIntervalDays)
}

/// Fetches the remote version feed and reports the result via `callback`.
/// Designed to be called from a background thread - blocks until the HTTP
/// response is received (or times out / errors).
///
/// `callback` is invoked exactly once:
///   - latest / notes / url are non-nil when a newer version is available.
///   - All three are nil when the current version is up to date (or on error).
@_cdecl("desgrana_check_update")
public func desgrana_check_update(
    _ current: UnsafePointer<CChar>,
    _ callback: @convention(c) (
        UnsafePointer<CChar>?,   // latest version, or nil
        UnsafePointer<CChar>?,   // release notes, or nil
        UnsafePointer<CChar>?,   // release URL, or nil
        UnsafeMutableRawPointer? // user_data
    ) -> Void,
    _ userData: UnsafeMutableRawPointer?
) {
    let currentStr = String(cString: current)
    // Convert async → sync. The box + semaphore pattern is intentional:
    // the semaphore provides the memory barrier that makes the write in the
    // Task visible to the read below.
    final class Box: @unchecked Sendable { var value: UpdateInfo? }
    let box  = Box()
    let sema = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await fetchUpdate(current: currentStr)
        sema.signal()
    }
    sema.wait()

    guard let info = box.value else {
        callback(nil, nil, nil, userData)
        return
    }
    info.version.withCString { versionPtr in
        info.notes.withCString { notesPtr in
            let urlStr = info.url?.absoluteString ?? ""
            urlStr.withCString { urlPtr in
                callback(versionPtr, notesPtr, urlStr.isEmpty ? nil : urlPtr, userData)
            }
        }
    }
}

// MARK: - DAW session export

/// Generates a DAW session file (Reaper / Ardour / Audacity) referencing the WAVs
/// already extracted in `outputDir`. Channels and sample rate are read from the WAV
/// headers via cross-platform RIFF parsing (no AVFoundation on Linux). Markers are
/// optional. On success writes the generated file's path into `outSessionPath` and
/// returns 0; returns -1 on error (fills errBuf).
@_cdecl("desgrana_export_daw_session")
public func desgrana_export_daw_session(
    _ outputDir: UnsafePointer<CChar>,
    _ sessionDir: UnsafePointer<CChar>?,
    _ dawKind: Int32,
    _ durationSec: Double,
    _ outSessionPath: UnsafeMutablePointer<CChar>?,
    _ outPathLen: Int32,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32
) -> Int32 {
    let dir = URL(fileURLWithPath: String(cString: outputDir))

    // Collect extracted WAVs in sorted filename order (matches the macOS path).
    let contents = (try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil)) ?? []
    let wavURLs = contents
        .filter { $0.pathExtension.lowercased() == "wav" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard !wavURLs.isEmpty else {
        cStringCopy("no WAV files in output directory", into: errBuf, maxLen: Int(errLen))
        return -1
    }

    // Channels per WAV + session sample rate from the first WAV (RIFF, cross-platform).
    var wavs: [(url: URL, channels: Int)] = []
    var sampleRate = 48_000.0
    for (i, url) in wavURLs.enumerated() {
        let header = probeWavHeader(at: url)
        wavs.append((url, max(header?.channels ?? 1, 1)))
        if i == 0, let sr = header?.sampleRate, sr > 0 { sampleRate = sr }
    }

    // Markers from the session's SE_LOG (position = sample / sampleRate, "Marker N"),
    // matching the macOS app. The output dir holds only WAVs, so read the session dir.
    var markers: [(time: Double, name: String)] = []
    if let sp = sessionDir {
        let sdir = sessionDirectory(from: URL(fileURLWithPath: String(cString: sp)))
        let selogURL = seLogCandidates
            .lazy.map { sdir.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        if let info = selogURL.flatMap({ try? parseSELog(at: $0) }), !info.markerSamples.isEmpty {
            let sr = Double(info.sampleRate > 0 ? info.sampleRate : 48_000)
            markers = info.markerSamples.enumerated().map { i, s in
                (time: Double(s) / sr, name: "Marker \(i + 1)")
            }
        }
    }

    do {
        let generated: URL
        switch dawKind {
        case 0:
            generated = try generateRPP(wavs: wavs, duration: durationSec,
                                        sampleRate: sampleRate, markers: markers, outputDir: dir)
        case 1:
            generated = try generateArdourSession(wavs: wavs, duration: durationSec,
                                                  sampleRate: sampleRate, markers: markers, outputDir: dir)
        case 2:
            generated = try generateAudacityLOF(wavs: wavs, duration: durationSec,
                                                sampleRate: sampleRate, markers: markers, outputDir: dir)
        default:
            cStringCopy("unknown DAW kind \(dawKind)", into: errBuf, maxLen: Int(errLen))
            return -1
        }
        cStringCopy(generated.path, into: outSessionPath, maxLen: Int(outPathLen))
        return 0
    } catch {
        cStringCopy("\(error)", into: errBuf, maxLen: Int(errLen))
        return -1
    }
}

// MARK: - Session handle
//
// One opaque handle per loaded session: the caller keeps no copy of pairs or names,
// so pairing and naming rules live in Core only. Not thread-safe: the caller must
// not edit the session while a split runs on another thread.

private final class SessionBox {
    var session: Session
    let input: URL
    let dir: URL
    var lastResult: SplitResult?
    var lastOutputDir: URL?

    init(session: Session, input: URL, dir: URL) {
        self.session = session
        self.input = input
        self.dir = dir
    }
}

/// One line of the track list: a stereo pair, or a mono channel (`right` 0).
private struct TrackRow {
    let left: Int
    let right: Int
    let label: String
}

/// Mirrors `desgrana_report` in desgrana_bridge.h.
private enum ReportKind: Int32 {
    case none = 0
    case json = 1
}

/// Mirrors `desgrana_daw_kind` in desgrana_bridge.h.
private enum DAWKind: Int32 {
    case reaper = 0
    case ardour = 1
    case audacity = 2
}

private let ambiguousInputMessage = "Several WAV files here. Drop a single file, or a session folder."
private let noTakesMessage = "No WAV takes found"
private let defaultSampleRate = 48_000.0

private func unbox(_ handle: UnsafeMutableRawPointer) -> SessionBox {
    Unmanaged<SessionBox>.fromOpaque(handle).takeUnretainedValue()
}

/// Stereo pairs, then unpaired channels, ordered by first channel.
private func trackRows(_ session: Session) -> [TrackRow] {
    let names = session.effectiveChannelNames
    let pairs = session.effectivePairs
    let paired = Set(pairs.flatMap { [$0.left, $0.right] })

    var rows = pairs.map { pair in
        TrackRow(left: pair.left, right: pair.right,
                 label: stereoDisplayName(left: names[pair.left] ?? "", right: names[pair.right] ?? ""))
    }
    for ch in stride(from: 1, through: session.channelCount, by: 1) where !paired.contains(ch) {
        rows.append(TrackRow(left: ch, right: 0, label: names[ch] ?? ""))
    }

    return rows.sorted { $0.left < $1.left }
}

/// Loads a session folder or a single WAV. Returns NULL on error (fills errBuf).
@_cdecl("desgrana_session_open")
public func desgrana_session_open(
    _ path: UnsafePointer<CChar>,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32
) -> UnsafeMutableRawPointer? {
    let input = URL(fileURLWithPath: String(cString: path))

    switch Session.load(input: input) {
    case .ambiguous:
        cStringCopy(ambiguousInputMessage, into: errBuf, maxLen: Int(errLen))
        return nil
    case .empty:
        cStringCopy(noTakesMessage, into: errBuf, maxLen: Int(errLen))
        return nil
    case .ok(let session, let dir):
        let box = SessionBox(session: session, input: input, dir: dir)
        return Unmanaged.passRetained(box).toOpaque()
    }
}

@_cdecl("desgrana_session_close")
public func desgrana_session_close(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else {
        return
    }

    Unmanaged<SessionBox>.fromOpaque(handle).release()
}

/// Applies a .snap/.scn file, clearing manual pair edits. Returns -1 if it does not parse.
@_cdecl("desgrana_session_load_snap")
public func desgrana_session_load_snap(
    _ handle: UnsafeMutableRawPointer,
    _ snapPath: UnsafePointer<CChar>
) -> Int32 {
    let url = URL(fileURLWithPath: String(cString: snapPath))
    return unbox(handle).session.loadSnap(url: url) ? 0 : -1
}

@_cdecl("desgrana_session_channels")
public func desgrana_session_channels(_ handle: UnsafeMutableRawPointer) -> Int32 {
    Int32(unbox(handle).session.channelCount)
}

@_cdecl("desgrana_session_duration")
public func desgrana_session_duration(_ handle: UnsafeMutableRawPointer) -> Double {
    let session = unbox(handle).session
    return session.sessionInfo?.totalDuration ?? session.inferredDuration ?? 0
}

@_cdecl("desgrana_session_has_snap")
public func desgrana_session_has_snap(_ handle: UnsafeMutableRawPointer) -> Int32 {
    unbox(handle).session.snapInfo != nil ? 1 : 0
}

/// Scene name, else the file name for a single WAV, else a NONAME_ timestamp.
@_cdecl("desgrana_session_name")
public func desgrana_session_name(
    _ handle: UnsafeMutableRawPointer,
    _ buf: UnsafeMutablePointer<CChar>?,
    _ len: Int32
) {
    cStringCopy(unbox(handle).session.sessionName, into: buf, maxLen: Int(len))
}

/// Snapshot found near the session but not applied; "" if none.
@_cdecl("desgrana_session_suggested_snap")
public func desgrana_session_suggested_snap(
    _ handle: UnsafeMutableRawPointer,
    _ buf: UnsafeMutablePointer<CChar>?,
    _ len: Int32
) {
    cStringCopy(unbox(handle).session.suggestedSnapURL?.path ?? "", into: buf, maxLen: Int(len))
}

@_cdecl("desgrana_session_track_count")
public func desgrana_session_track_count(_ handle: UnsafeMutableRawPointer) -> Int32 {
    Int32(trackRows(unbox(handle).session).count)
}

/// Fills one track list row. Returns -1 when index is out of range.
@_cdecl("desgrana_session_track")
public func desgrana_session_track(
    _ handle: UnsafeMutableRawPointer,
    _ index: Int32,
    _ outLeft: UnsafeMutablePointer<Int32>?,
    _ outRight: UnsafeMutablePointer<Int32>?,
    _ labelBuf: UnsafeMutablePointer<CChar>?,
    _ labelLen: Int32
) -> Int32 {
    let rows = trackRows(unbox(handle).session)
    guard rows.indices.contains(Int(index)) else {
        return -1
    }

    let row = rows[Int(index)]
    outLeft?.pointee = Int32(row.left)
    outRight?.pointee = Int32(row.right)
    cStringCopy(row.label, into: labelBuf, maxLen: Int(labelLen))
    return 0
}

/// The channel a mono channel would pair with: its next channel if mono, else its
/// previous one. 0 when the channel is paired or has no mono neighbor.
private func linkPartner(_ session: Session, _ ch: Int) -> Int {
    let paired = Set(session.effectivePairs.flatMap { [$0.left, $0.right] })
    guard ch >= 1, ch <= session.channelCount, !paired.contains(ch) else {
        return 0
    }

    let neighbors = [ch + 1, ch - 1].filter { $0 >= 1 && $0 <= session.channelCount }
    return neighbors.first { !paired.contains($0) } ?? 0
}

@_cdecl("desgrana_session_link_partner")
public func desgrana_session_link_partner(_ handle: UnsafeMutableRawPointer, _ channel: Int32) -> Int32 {
    Int32(linkPartner(unbox(handle).session, Int(channel)))
}

/// Unlinks the pair whose left channel is `channel`, or links a mono channel with
/// its link partner.
@_cdecl("desgrana_session_toggle_link")
public func desgrana_session_toggle_link(_ handle: UnsafeMutableRawPointer, _ channel: Int32) {
    let box = unbox(handle)
    let ch = Int(channel)

    if box.session.effectivePairs.contains(where: { $0.left == ch }) {
        box.session.unlinkPair(left: ch)
        return
    }

    let partner = linkPartner(box.session, ch)
    guard partner != 0 else {
        return
    }

    box.session.linkChannels(min(ch, partner), max(ch, partner))
}

/// Splits with the session's current pairs and names, then writes marker sidecars
/// and, on request, the JSON report. Returns -1 on error (fills errBuf).
@_cdecl("desgrana_session_split")
public func desgrana_session_split(
    _ handle: UnsafeMutableRawPointer,
    _ outputPath: UnsafePointer<CChar>,
    _ prefix: UnsafePointer<CChar>?,
    _ progressCb: (@convention(c) (Int32, Int32, Double, UnsafeMutableRawPointer?) -> Void)?,
    _ userData: UnsafeMutableRawPointer?,
    _ outSilentSkipped: UnsafeMutablePointer<Int32>?,
    _ outKeptMono: UnsafeMutablePointer<Int32>?,
    _ outKeptStereo: UnsafeMutablePointer<Int32>?,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32,
    _ report: Int32,
    _ outReportPath: UnsafeMutablePointer<CChar>?,
    _ outReportLen: Int32
) -> Int32 {
    let box = unbox(handle)
    let session = box.session
    let outputDir = URL(fileURLWithPath: String(cString: outputPath))
    let pfx = prefix.map { String(cString: $0) } ?? ""
    let shortNames = pfx.isEmpty
    let pairs = session.effectivePairs
    let names = session.effectiveChannelNames

    let seInfo = session.sessionInfo
    let totalFrames = Double(seInfo?.totalLength ?? 0)
    let framesBeforeTake = session.frameOffsetsBeforeTakes()

    do {
        let result = try splitSession(
            sessionDir: box.dir,
            outputDir: outputDir,
            prefix: pfx,
            stereoPairs: pairs,
            channelNames: names,
            useShortFilenames: shortNames,
            takes: session.takes,
            markers: seInfo?.markerSamples ?? [],
            progress: { take, total, framesInTake in
                let fraction: Double
                if totalFrames > 0 {
                    let before = framesBeforeTake[take] ?? 0
                    fraction = min((before + Double(framesInTake)) / totalFrames, 1.0)
                } else {
                    fraction = total > 0 ? Double(take - 1) / Double(total) : 0
                }
                progressCb?(Int32(take), Int32(total), fraction, userData)
            }
        )
        box.lastResult = result
        box.lastOutputDir = outputDir

        if let info = seInfo, !info.markerSamples.isEmpty {
            exportMarkers(info, to: outputDir, prefix: pfx)
            exportMIDIMarkers(info, to: outputDir, prefix: pfx)
        }

        outSilentSkipped?.pointee = Int32(result.silentSkipped)
        outKeptMono?.pointee = Int32(result.keptMono)
        outKeptStereo?.pointee = Int32(result.keptStereo)

        guard ReportKind(rawValue: report) == .json else {
            return 0
        }

        var isDir: ObjCBool = false
        let isFolder = FileManager.default.fileExists(atPath: box.input.path, isDirectory: &isDir) && isDir.boolValue
        let extraction = buildExtractionReport(
            session: session, sessionDir: box.dir, outputDir: outputDir,
            prefix: pfx, shortNames: shortNames, isSingleFile: !isFolder,
            pairs: pairs, channelNames: names, result: result, format: result.sourceFormat)
        let reportURL = outputDir.appendingPathComponent("\(pfx)report.json")
        try? extraction.jsonString().write(to: reportURL, atomically: true, encoding: .utf8)
        cStringCopy(reportURL.path, into: outReportPath, maxLen: Int(outReportLen))
        return 0
    } catch {
        cStringCopy("\(error)", into: errBuf, maxLen: Int(errLen))
        return -1
    }
}

/// Generates a DAW session for the files of the last split, with the snap's track
/// colors and the SE_LOG markers. Returns -1 before any split or on error.
@_cdecl("desgrana_session_export_daw")
public func desgrana_session_export_daw(
    _ handle: UnsafeMutableRawPointer,
    _ dawKind: Int32,
    _ outSessionPath: UnsafeMutablePointer<CChar>?,
    _ outPathLen: Int32,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32
) -> Int32 {
    let box = unbox(handle)
    guard let result = box.lastResult, let dir = box.lastOutputDir, !result.outputs.isEmpty else {
        cStringCopy("nothing extracted yet", into: errBuf, maxLen: Int(errLen))
        return -1
    }

    guard let kind = DAWKind(rawValue: dawKind) else {
        cStringCopy("unknown DAW kind \(dawKind)", into: errBuf, maxLen: Int(errLen))
        return -1
    }

    let session = box.session
    let wavs = result.outputs
        .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
        .map { (url: $0.url, channels: $0.channels.count) }
    let sampleRate = result.sampleRate > 0 ? result.sampleRate : defaultSampleRate
    let duration = session.sessionInfo?.totalDuration ?? Double(result.totalFrames) / sampleRate
    let colors = session.outputColors(result.outputs)

    var markers: [(time: Double, name: String)] = []
    if let info = session.sessionInfo {
        let markerRate = info.sampleRate > 0 ? Double(info.sampleRate) : defaultSampleRate
        markers = info.markerSamples.enumerated().map { i, s in
            (time: Double(s) / markerRate, name: "Marker \(i + 1)")
        }
    }

    do {
        let generated: URL
        switch kind {
        case .reaper:
            generated = try generateRPP(wavs: wavs, duration: duration, sampleRate: sampleRate,
                                        markers: markers, outputDir: dir, colors: colors)
        case .ardour:
            generated = try generateArdourSession(wavs: wavs, duration: duration, sampleRate: sampleRate,
                                                  markers: markers, outputDir: dir, colors: colors)
        case .audacity:
            generated = try generateAudacityLOF(wavs: wavs, duration: duration, sampleRate: sampleRate,
                                                markers: markers, outputDir: dir)
        }
        cStringCopy(generated.path, into: outSessionPath, maxLen: Int(outPathLen))
        return 0
    } catch {
        cStringCopy("\(error)", into: errBuf, maxLen: Int(errLen))
        return -1
    }
}

// MARK: - Helpers

/// Returns `url` if it is a directory, otherwise its parent directory.
private func sessionDirectory(from url: URL) -> URL {
    var isDir: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    return (exists && isDir.boolValue) ? url : url.deletingLastPathComponent()
}

private func cStringCopy(_ str: String, into buf: UnsafeMutablePointer<CChar>?, maxLen: Int) {
    guard let buf = buf, maxLen > 1 else { return }
    let bytes = Array(str.utf8.prefix(maxLen - 1)) + [0]
    bytes.withUnsafeBytes { UnsafeMutableRawPointer(buf).copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
}
