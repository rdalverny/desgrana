// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Dispatch
import Foundation

// MARK: - Session analysis
//
// Reads the source takes once, independently of the split, and measures every
// channel. Each block is decoded and measured per channel in parallel, then the
// pair meters and the excerpt collector read the decoded buffers.
//
//   take WAVs ──> block ──┬─> ChannelMeter x N  (parallel) ──┬─> PairMeter x P (parallel)
//                         │                                  └─> ExcerptCollector
//                         └─> progress
//   end: measures ──> Diagnostics ──> findings

public struct AnalysisRequest {
    public var takes: [URL]
    public var stereoPairs: [StereoPair]
    public var channelNames: [Int: String]
    public var groups: [ResolvedGroup]
    /// Frames per take from SE_LOG, indexed by take number - 1. Nil without SE_LOG.
    public var expectedTakeFrames: [Int]?
    /// SE_LOG marker positions, in session frames.
    public var markers: [Int]

    public init(takes: [URL], stereoPairs: [StereoPair] = [], channelNames: [Int: String] = [:],
                groups: [ResolvedGroup] = [], expectedTakeFrames: [Int]? = nil, markers: [Int] = []) {
        self.takes = takes
        self.stereoPairs = stereoPairs
        self.channelNames = channelNames
        self.groups = groups
        self.expectedTakeFrames = expectedTakeFrames
        self.markers = markers
    }
}

public typealias AnalysisProgress = (_ fraction: Double) -> Void

extension SessionInfo {
    /// Frames per take. takeSizes count interleaved samples (frames x channels).
    public var takeFrames: [Int] {
        let ch = max(numChannels, 1)
        return takeSizes.prefix(numTakes).map { Int($0) / ch }
    }
}

private struct PairKey: Hashable {
    let a: Int
    let b: Int
}

private func openTake(_ url: URL) throws -> WAVReader {
    do {
        return try WAVReader(url: url)
    } catch {
        throw SplitError.cannotOpenInput("\(url.lastPathComponent): \(error)")
    }
}

// swiftlint:disable cyclomatic_complexity
/// Measures every channel of the session. Throws `CancellationError` when the
/// enclosing task is cancelled.
public func analyzeSession(_ request: AnalysisRequest, progress: AnalysisProgress? = nil) throws -> Diagnostics {
    guard let first = request.takes.first else { throw SplitError.noWavFiles }

    let probe = try openTake(first)
    let format = probe.format
    probe.close()

    var declaredFrames = 0
    var takeFormats: [WAVFormat] = []
    for url in request.takes {
        let reader = try openTake(url)
        defer { reader.close() }
        guard reader.format.channels == format.channels else {
            throw SplitError.channelMismatch(expected: format.channels, got: reader.format.channels,
                                             file: url.lastPathComponent)
        }
        let f = reader.format
        guard f.sampleRate == format.sampleRate, f.bitsPerSample == format.bitsPerSample,
              f.isFloat == format.isFloat else {
            throw SplitError.formatMismatch(file: url.lastPathComponent)
        }
        declaredFrames += Int(reader.frameCount)
        takeFormats.append(reader.format)
    }

    let numChannels = format.channels
    let sampleRate = Double(format.sampleRate)
    let blockFrames = max(Constants.Block.minFrames, Constants.Block.targetBytes / format.blockAlign)

    let meters = (0 ..< numChannels).map {
        ChannelMeter(channel: $0, sampleRate: sampleRate, capacity: blockFrames)
    }

    let stereo = validateStereoPairs(request.stereoPairs, channelCount: numChannels).0
    let groups = request.groups.map { group in
        var seen = Set<Int>()
        let channels = group.channels.filter { $0 >= 1 && $0 <= numChannels && seen.insert($0).inserted }
        return ResolvedGroup(name: group.name, channels: channels, sources: group.sources)
    }

    var pairKeys: [PairKey] = stereo.map { PairKey(a: $0.left - 1, b: $0.right - 1) }
    var groupKeys: [PairKey] = []
    for group in groups {
        for (i, a) in group.channels.enumerated() {
            for b in group.channels[(i + 1)...] {
                groupKeys.append(PairKey(a: a - 1, b: b - 1))
            }
        }
    }
    let uniqueGroupKeys = Array(Set(groupKeys))
    pairKeys += uniqueGroupKeys.filter { !pairKeys.contains($0) }
    let pairMeters = pairKeys.map { PairMeter(a: $0.a, b: $0.b) }
    let pairIndex = Dictionary(uniqueKeysWithValues: pairKeys.enumerated().map { ($1, $0) })

    let excerptChannels = Set(uniqueGroupKeys.flatMap { [$0.a, $0.b] }).sorted()
    let collector = ExcerptCollector(channels: excerptChannels, totalFrames: declaredFrames)

    let raw = UnsafeMutableRawPointer.allocate(byteCount: blockFrames * format.blockAlign,
                                               alignment: MemoryLayout<Double>.alignment)
    defer { raw.deallocate() }

    var processed = 0
    var takeFrames: [Int] = []
    for (t, url) in request.takes.enumerated() {
        let reader = try openTake(url)
        defer { reader.close() }

        var position: BlockPosition = t == 0 ? .continuing : .takeStart(t)
        var framesInTake = 0
        while true {
            try Task.checkCancellation()

            let bytes = try reader.read(into: UnsafeMutableRawBufferPointer(
                start: raw, count: blockFrames * format.blockAlign))
            if bytes == 0 {
                break
            }

            let frames = bytes / format.blockAlign
            let block = UnsafeRawPointer(raw)
            let blockPosition = position
            DispatchQueue.concurrentPerform(iterations: meters.count) { i in
                meters[i].process(raw: block, frames: frames, format: format, position: blockPosition)
            }
            DispatchQueue.concurrentPerform(iterations: pairMeters.count) { i in
                pairMeters[i].measure(meters, count: frames)
            }
            collector.capture(meters, blockStart: processed, count: frames)

            processed += frames
            framesInTake += frames
            position = .continuing
            if declaredFrames > 0 {
                progress?(min(Double(processed) / Double(declaredFrames), 1))
            }
        }
        takeFrames.append(framesInTake)
    }

    meters.forEach { $0.finish() }

    let maxLag = Int(sampleRate * AnalysisConstants.Lag.maxSeconds)
    let lagPairs = uniqueGroupKeys.map { ($0.a, $0.b) }
    let lags = LagEstimator.estimate(collector, pairs: lagPairs, maxLag: maxLag)
    let lagByKey = Dictionary(uniqueKeysWithValues: zip(uniqueGroupKeys, lags))

    let channels = meters.map {
        channelDiagnostics($0.measures, channel: $0.channel + 1,
                           name: request.channelNames[$0.channel + 1] ?? "", sampleRate: sampleRate)
    }

    let stereoDiagnostics = stereo.map { pair -> PairDiagnostics in
        let meter = pairMeters[pairIndex[PairKey(a: pair.left - 1, b: pair.right - 1)]!]
        let loudness = summedLoudness(meters[pair.left - 1].measures, meters[pair.right - 1].measures)
        return PairDiagnostics(left: pair.left, right: pair.right, correlation: meter.correlation,
                               balanceDB: meter.balanceDB, loudnessLUFS: loudness)
    }

    let groupDiagnostics = groups.map { group -> GroupDiagnostics in
        var pairs: [NeighbourDiagnostics] = []
        for (i, a) in group.channels.enumerated() {
            for b in group.channels[(i + 1)...] {
                let key = PairKey(a: a - 1, b: b - 1)
                let lag = lagByKey[key] ?? nil
                pairs.append(NeighbourDiagnostics(
                    a: a, b: b,
                    correlation: pairMeters[pairIndex[key]!].correlation,
                    lagMs: lag.map { Double($0.lagFrames) * 1000 / sampleRate },
                    lagCorrelation: lag?.correlation,
                    excerpts: lag?.excerpts ?? 0,
                    polarityInverted: lag?.inverted ?? false,
                    levelDiffDB: lag?.levelDiffDB,
                    sameSource: group.sameSource(a, b)))
            }
        }
        return GroupDiagnostics(name: group.name, channels: group.channels, pairs: pairs)
    }

    let active = meters.filter { $0.measures.peak > 0 }.map(\.measures)
    let session = SessionDiagnostics(
        takes: takeDiagnostics(request.takes, formats: takeFormats, frames: takeFrames,
                               expected: request.expectedTakeFrames),
        expectedTakes: request.expectedTakeFrames?.count,
        simultaneousDropouts: simultaneousDropouts(active, sampleRate: sampleRate),
        boundaryJumps: boundaryJumps(meters, takeFrames: takeFrames, sampleRate: sampleRate))

    let recorded = fileDate(first)
    var diagnostics = Diagnostics(
        recordedAt: recorded.map { ISO8601DateFormatter().string(from: $0) },
        recordedAtSource: recorded == nil ? nil : first.lastPathComponent,
        sampleRate: format.sampleRate, totalFrames: processed,
        durationSec: sampleRate > 0 ? Double(processed) / sampleRate : 0,
        channels: channels, stereoPairs: stereoDiagnostics, groups: groupDiagnostics,
        session: session, findings: [], warningCount: 0,
        overview: buildOverview(meters, takeFrames: takeFrames, markers: request.markers, sampleRate: sampleRate))
    diagnostics.findings = buildFindings(diagnostics)
    diagnostics.warningCount = diagnostics.findings.filter { $0.severity == .warning }.count
    return diagnostics
}
// swiftlint:enable cyclomatic_complexity

/// Creation date, else modification date. Copying from the card with Finder keeps both.
private func fileDate(_ url: URL) -> Date? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return attributes?[.creationDate] as? Date ?? attributes?[.modificationDate] as? Date
}

// MARK: - Per channel

private func channelDiagnostics(_ m: ChannelMeasures, channel: Int, name: String,
                                sampleRate: Double) -> ChannelDiagnostics {
    let frames = Double(max(m.frames, 1))
    let peakDB = amplitudeDB(Double(m.peak))
    let rmsDB = powerDB(m.sumSquares / frames)
    let crest = peakDB.flatMap { p in rmsDB.map { p - $0 } }

    let audible = m.windowPowers.filter { $0 > 0 }.sorted()
    var floor: Double?
    var activity = 0.0
    if !audible.isEmpty {
        let index = Int(Double(audible.count - 1) * AnalysisConstants.Level.noiseFloorPercentile)
        floor = audible[index]
        let threshold = audible[index] * pow(10, AnalysisConstants.Level.activityMarginDB / 10)
        activity = Double(m.windowPowers.filter { $0 > threshold }.count) / Double(m.windowPowers.count)
    }

    let silent = m.peak == 0
    func seconds(_ frame: Int) -> Double { Double(frame) / sampleRate }
    func sample(_ value: Float, _ frame: Int) -> TimedLevel? {
        silent ? nil : TimedLevel(timeSec: seconds(frame), dBFS: amplitudeDB(Double(abs(value))))
    }
    func window(_ pick: ([Double]) -> Double?) -> TimedLevel? {
        guard let power = pick(audible), let index = m.windowPowers.firstIndex(of: power) else { return nil }
        return TimedLevel(timeSec: seconds(index * m.windowLength), dBFS: powerDB(power))
    }

    return ChannelDiagnostics(
        channel: channel, name: name, silent: silent,
        peakDBFS: peakDB, peakSec: silent ? nil : seconds(m.peakFrame),
        maxSample: sample(m.maxSample, m.maxFrame), minSample: sample(m.minSample, m.minFrame),
        loudestWindow: window { $0.last }, quietestWindow: window { $0.first },
        rmsDBFS: rmsDB, crestDB: crest,
        dcOffsetDBFS: amplitudeDB(abs(m.sum / frames)),
        noiseFloorDBFS: floor.flatMap(powerDB),
        activity: activity,
        loudnessLUFS: Loudness.integrated(Loudness.blocks(m.windowKPowers)),
        clipEvents: m.clipEvents, clippedSamples: m.clippedSamples,
        clips: m.clips.map { timeRange($0, sampleRate) },
        dropoutCount: m.dropoutCount,
        dropouts: m.dropouts.prefix(AnalysisConstants.Dropout.maxListed).map { timeRange($0, sampleRate) },
        hum: hum(m.humWindows))
}

/// Mains hum in the quietest non-silent windows, where music does not mask it.
private func hum(_ windows: [HumWindow]) -> HumDiagnostics? {
    let quiet = windows.filter { $0.meanSquare > 0 }.sorted { $0.meanSquare < $1.meanSquare }
    guard !quiet.isEmpty else { return nil }

    let take = quiet.prefix(max(1, Int(Double(quiet.count) * AnalysisConstants.Hum.quietWindowFraction)))
    let energy = take.reduce(0) { $0 + $1.meanSquare }
    let p50 = take.reduce(0) { $0 + $1.mains50 }
    let p60 = take.reduce(0) { $0 + $1.mains60 }
    let (mains, power) = p50 >= p60 ? (50, p50) : (60, p60)
    guard let level = powerDB(power / Double(take.count)) else { return nil }

    return HumDiagnostics(mainsHz: mains, levelDBFS: level, ratio: min(power / energy, 1))
}

private func summedLoudness(_ l: ChannelMeasures, _ r: ChannelMeasures) -> Double? {
    let windows = zip(l.windowKPowers, r.windowKPowers).map { $0 + $1 }
    return Loudness.integrated(Loudness.blocks(windows))
}

private func timeRange(_ range: FrameRange, _ sampleRate: Double) -> TimeRange {
    TimeRange(startSec: Double(range.start) / sampleRate, durationSec: Double(range.length) / sampleRate)
}

// MARK: - Session level

private func takeDiagnostics(_ takes: [URL], formats: [WAVFormat], frames: [Int],
                             expected: [Int]?) -> [TakeDiagnostics] {
    zip(zip(takes, formats), frames).map { take, count in
        let (url, format) = take
        // Take files are named by their 1-based number in hex: 0000000A.WAV is take 10.
        let number = Int(url.deletingPathExtension().lastPathComponent, radix: 16)
        let expectedFrames = number.flatMap { n in
            expected.flatMap { n >= 1 && n <= $0.count ? $0[n - 1] : nil }
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int
        return TakeDiagnostics(file: url.lastPathComponent, sizeBytes: size,
                               channels: format.channels, sampleRate: format.sampleRate,
                               bitsPerSample: format.bitsPerSample, isFloat: format.isFloat,
                               frames: count, expectedFrames: expectedFrames)
    }
}

/// Spans where most active channels are in a dropout at once: a recorder fault
/// rather than a source fault.
private func simultaneousDropouts(_ active: [ChannelMeasures], sampleRate: Double) -> [TimeRange] {
    guard active.count >= 2 else { return [] }

    let need = max(2, Int((Double(active.count) * AnalysisConstants.Dropout.simultaneousRatio).rounded(.up)))
    var edges: [(frame: Int, delta: Int)] = []
    for m in active {
        for d in m.dropouts {
            edges.append((d.start, 1))
            edges.append((d.end, -1))
        }
    }
    // Ends before starts at the same frame: touching ranges do not overlap.
    edges.sort { $0.frame != $1.frame ? $0.frame < $1.frame : $0.delta < $1.delta }

    var spans: [FrameRange] = []
    var depth = 0
    var openedAt: Int?
    for edge in edges {
        depth += edge.delta
        if depth >= need && openedAt == nil {
            openedAt = edge.frame
            continue
        }
        if depth < need, let start = openedAt {
            spans.append(FrameRange(start: start, length: edge.frame - start))
            openedAt = nil
        }
    }

    return spans.map { timeRange($0, sampleRate) }
}

private func boundaryJumps(_ meters: [ChannelMeter], takeFrames: [Int], sampleRate: Double) -> [BoundaryJump] {
    let active = meters.filter { $0.measures.peak > 0 }
    guard !active.isEmpty, takeFrames.count > 1 else { return [] }

    let minJump = linearAmplitude(db: AnalysisConstants.Boundary.minJumpDB)
    let need = max(1, Int((Double(active.count) * AnalysisConstants.Boundary.channelRatio).rounded(.up)))

    var jumps: [BoundaryJump] = []
    var offset = 0
    for k in 0 ..< takeFrames.count - 1 {
        offset += takeFrames[k]
        let channels = active.compactMap { meter -> Int? in
            let m = meter.measures
            guard let jump = m.boundaryJumps[k + 1], m.frames > 0 else { return nil }
            let step = (m.diffSquares / Double(m.frames)).squareRoot()
            return jump > minJump && jump > step * AnalysisConstants.Boundary.jumpFactor ? meter.channel + 1 : nil
        }
        if channels.count >= need {
            jumps.append(BoundaryJump(afterTake: k + 1, timeSec: Double(offset) / sampleRate, channels: channels))
        }
    }
    return jumps
}
