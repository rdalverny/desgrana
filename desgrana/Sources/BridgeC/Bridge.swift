// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation
import DesgranaCore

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

/// Mirrors `DESGRANA_SPLIT_CANCELLED` in desgrana_bridge.h.
private let splitCancelled: Int32 = -2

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

/// Take files found, and takes the recorder logged in SE_LOG (0 without it).
@_cdecl("desgrana_session_takes")
public func desgrana_session_takes(
    _ handle: UnsafeMutableRawPointer,
    _ outFound: UnsafeMutablePointer<Int32>?,
    _ outExpected: UnsafeMutablePointer<Int32>?
) {
    let session = unbox(handle).session
    outFound?.pointee = Int32(session.takes.count)
    outExpected?.pointee = Int32(session.sessionInfo?.numTakes ?? 0)
}

/// Snapshot color of a channel as 0xRRGGBB; -1 when it has none.
@_cdecl("desgrana_session_channel_color")
public func desgrana_session_channel_color(_ handle: UnsafeMutableRawPointer, _ channel: Int32) -> Int32 {
    guard let c = unbox(handle).session.channelColors[Int(channel)] else {
        return -1
    }
    return Int32(c.red) << 16 | Int32(c.green) << 8 | Int32(c.blue)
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
/// and, on request, the JSON report. `cancelCb` is asked before each block: non-zero
/// stops the split. Returns -1 on error (fills errBuf), `splitCancelled` on cancel.
@_cdecl("desgrana_session_split")
public func desgrana_session_split(
    _ handle: UnsafeMutableRawPointer,
    _ outputPath: UnsafePointer<CChar>,
    _ prefix: UnsafePointer<CChar>?,
    _ progressCb: (@convention(c) (Int32, Int32, Double, UnsafeMutableRawPointer?) -> Void)?,
    _ cancelCb: (@convention(c) (UnsafeMutableRawPointer?) -> Int32)?,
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
            isCancelled: { (cancelCb?(userData) ?? 0) != 0 },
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
    } catch is CancellationError {
        return splitCancelled
    } catch {
        cStringCopy("\(error)", into: errBuf, maxLen: Int(errLen))
        return -1
    }
}

/// Bytes an Ardour export would copy into the session's media folder: 0 before any
/// split, or once copied.
@_cdecl("desgrana_session_ardour_copy_bytes")
public func desgrana_session_ardour_copy_bytes(_ handle: UnsafeMutableRawPointer) -> Int64 {
    let box = unbox(handle)
    guard let result = box.lastResult, let dir = box.lastOutputDir else {
        return 0
    }

    return Int64(ardourCopyBytes(result.outputs.map(\.url), outputDir: dir))
}

/// Items in the way of an Ardour export (another session's folder, files that are
/// not copies of the last split): 0 before any split.
@_cdecl("desgrana_session_ardour_conflicts")
public func desgrana_session_ardour_conflicts(_ handle: UnsafeMutableRawPointer) -> Int32 {
    let box = unbox(handle)
    guard let result = box.lastResult, let dir = box.lastOutputDir else {
        return 0
    }

    return Int32(ardourMediaConflicts(result.outputs.map(\.url), outputDir: dir).count)
}

/// Deletes those items. Only on the user's confirmation. Returns -1 on error.
@_cdecl("desgrana_session_remove_ardour_conflicts")
public func desgrana_session_remove_ardour_conflicts(
    _ handle: UnsafeMutableRawPointer,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int32
) -> Int32 {
    let box = unbox(handle)
    guard let result = box.lastResult, let dir = box.lastOutputDir else {
        return 0
    }

    do {
        try removeArdourConflicts(result.outputs.map(\.url), outputDir: dir)
        return 0
    } catch {
        cStringCopy("\(error)", into: errBuf, maxLen: Int(errLen))
        return -1
    }
}

/// Generates a DAW session for the files of the last split, with the snap's track
/// colors and the SE_LOG markers. For Ardour, first copies the files into the
/// session's media folder. Returns -1 before any split or on error.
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
            let copies = try copyIntoArdourMedia(wavs.map(\.url), outputDir: dir)
            let media = zip(copies, wavs).map { (url: $0, channels: $1.channels) }
            generated = try generateArdourSession(wavs: media, duration: duration, sampleRate: sampleRate,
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

private func cStringCopy(_ str: String, into buf: UnsafeMutablePointer<CChar>?, maxLen: Int) {
    guard let buf = buf, maxLen > 1 else { return }
    let bytes = Array(str.utf8.prefix(maxLen - 1)) + [0]
    bytes.withUnsafeBytes { UnsafeMutableRawPointer(buf).copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
}
