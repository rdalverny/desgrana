// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// Where a block sits in the session: the first block of a take after the
/// first one marks a take boundary.
enum BlockPosition: Equatable {
    case continuing
    case takeStart(Int)
}

/// Frame range [start, start + length) in session frames.
public struct FrameRange: Codable, Equatable {
    public var start: Int
    public var length: Int

    public var end: Int { start + length }
}

/// Mains hum measured over one 0.5 s window.
struct HumWindow {
    let meanSquare: Double
    let mains50: Double
    let mains60: Double
}

/// Accumulators of one channel. A value type so the per-sample loop runs on
/// `inout self`, free of per-access class exclusivity checks.
struct ChannelMeasures {
    let windowLength: Int
    private let humLength: Int
    private let minDropout: Int
    private let maxDropout: Int
    private let clipFloor: Float
    private let clipIncidentGap: Int

    private(set) var frames = 0
    private(set) var sum = 0.0
    private(set) var sumSquares = 0.0
    private(set) var peak: Float = 0
    private(set) var peakFrame = 0
    private(set) var maxSample = -Float.greatestFiniteMagnitude
    private(set) var maxFrame = 0
    private(set) var minSample = Float.greatestFiniteMagnitude
    private(set) var minFrame = 0
    private(set) var clipEvents = 0
    private(set) var clippedSamples = 0
    private(set) var clipIncidents = 0
    /// First clip incidents, up to `AnalysisConstants.Clip.maxListed`.
    private(set) var clips: [FrameRange] = []
    private var clipRun = 0
    private var lastClipEnd: Int?
    /// The open incident is the last of `clips`, so it can still grow.
    private var clipIncidentListed = false

    private(set) var dropouts: [FrameRange] = []
    private(set) var dropoutCount = 0
    private var zeroRunStart: Int?
    private var hasSignal = false

    private var previous: Float = 0
    private(set) var diffSquares = 0.0
    /// |last sample before take N - first sample of take N|, keyed by the 0-based take N.
    private(set) var boundaryJumps: [Int: Double] = [:]

    private var kWeighting: KWeighting
    private var windowSum = 0.0
    private var windowKSum = 0.0
    private var windowCount = 0
    private(set) var windowPowers: [Double] = []
    /// Most positive and most negative sample per window, for the waveform overview.
    private(set) var windowMax: [Float] = []
    private(set) var windowMin: [Float] = []
    private var windowHigh: Float = 0
    private var windowLow: Float = 0
    private(set) var windowKPowers: [Double] = []

    private var hum50: [Goertzel]
    private var hum60: [Goertzel]
    private var humSum = 0.0
    private var humCount = 0
    private(set) var humWindows: [HumWindow] = []

    init(sampleRate: Double) {
        windowLength = max(1, Int((sampleRate * AnalysisConstants.Window.seconds).rounded()))
        humLength = max(1, Int((sampleRate * AnalysisConstants.Window.humSeconds).rounded()))
        minDropout = Int(sampleRate * AnalysisConstants.Dropout.minSeconds)
        maxDropout = Int(sampleRate * AnalysisConstants.Dropout.maxSeconds)
        clipFloor = Float(linearAmplitude(db: AnalysisConstants.Clip.minPeakDB))
        clipIncidentGap = Int(sampleRate * AnalysisConstants.Clip.incidentGapSeconds)
        kWeighting = KWeighting(sampleRate: sampleRate)
        hum50 = AnalysisConstants.Hum.mains50.map { Goertzel(frequency: $0, sampleRate: sampleRate) }
        hum60 = AnalysisConstants.Hum.mains60.map { Goertzel(frequency: $0, sampleRate: sampleRate) }
    }

    mutating func measure(_ samples: UnsafePointer<Float>, count n: Int, position: BlockPosition) {
        guard n > 0 else { return }

        if case .takeStart(let take) = position, frames > 0 {
            boundaryJumps[take] = Double(abs(samples[0] - previous))
        }

        for i in 0 ..< n {
            let x = samples[i]
            let index = frames + i
            measureLevel(x, index: index)
            measureClip(x, index: index)
            measureZeros(x, index: index)
            measureWindows(x)
            previous = x
        }

        frames += n
    }

    private mutating func measureLevel(_ x: Float, index: Int) {
        if x > maxSample {
            maxSample = x
            maxFrame = index
        }
        if x < minSample {
            minSample = x
            minFrame = index
        }

        let d = Double(x)
        sum += d
        sumSquares += d * d
        let step = Double(x - previous)
        diffSquares += step * step
    }

    /// A clip is a run of identical samples near full scale, on either rail:
    /// 16/24-bit positive full scale sits 1 LSB under the negative one.
    private mutating func measureClip(_ x: Float, index: Int) {
        let a = abs(x)
        if a > peak {
            peak = a
            peakFrame = index
        }

        if a >= clipFloor && x == previous && clipRun > 0 {
            clipRun += 1
            return
        }

        closeClipRun(endingAt: index)
        if a >= clipFloor {
            clipRun = 1
        }
    }

    private mutating func closeClipRun(endingAt end: Int) {
        if clipRun >= AnalysisConstants.Clip.minRun {
            clipEvents += 1
            clippedSamples += clipRun
            addToIncident(FrameRange(start: end - clipRun, length: clipRun))
        }
        clipRun = 0
    }

    private mutating func addToIncident(_ run: FrameRange) {
        defer { lastClipEnd = run.end }

        if let last = lastClipEnd, run.start - last <= clipIncidentGap {
            if clipIncidentListed {
                clips[clips.count - 1].length = run.end - clips[clips.count - 1].start
            }
            return
        }

        clipIncidents += 1
        clipIncidentListed = clips.count < AnalysisConstants.Clip.maxListed
        if clipIncidentListed {
            clips.append(run)
        }
    }

    private mutating func measureZeros(_ x: Float, index: Int) {
        if x == 0 {
            if zeroRunStart == nil {
                zeroRunStart = index
            }
            return
        }

        if let start = zeroRunStart {
            let length = index - start
            if hasSignal && length >= minDropout && length <= maxDropout {
                dropoutCount += 1
                if dropouts.count < AnalysisConstants.Dropout.maxTracked {
                    dropouts.append(FrameRange(start: start, length: length))
                }
            }
            zeroRunStart = nil
        }
        hasSignal = true
    }

    private mutating func measureWindows(_ sample: Float) {
        windowHigh = max(windowHigh, sample)
        windowLow = min(windowLow, sample)

        let x = Double(sample)
        let k = kWeighting.process(x)
        windowSum += x * x
        windowKSum += k * k
        windowCount += 1
        if windowCount == windowLength {
            closeWindow()
        }

        for j in 0 ..< hum50.count {
            hum50[j].process(x)
            hum60[j].process(x)
        }
        humSum += x * x
        humCount += 1
        if humCount == humLength {
            closeHumWindow()
        }
    }

    private mutating func closeWindow() {
        guard windowCount > 0 else { return }
        windowPowers.append(windowSum / Double(windowCount))
        windowKPowers.append(windowKSum / Double(windowCount))
        windowMax.append(windowHigh)
        windowMin.append(windowLow)
        resetWindow()
    }

    private mutating func resetWindow() {
        windowHigh = 0
        windowLow = 0
        windowSum = 0
        windowKSum = 0
        windowCount = 0
    }

    private mutating func closeHumWindow() {
        let count = humCount
        var p50 = 0.0
        var p60 = 0.0
        for j in 0 ..< hum50.count {
            p50 += hum50[j].takeMeanSquare(count: count)
            p60 += hum60[j].takeMeanSquare(count: count)
        }
        humWindows.append(HumWindow(meanSquare: humSum / Double(count), mains50: p50, mains60: p60))
        humSum = 0
        humCount = 0
    }

    /// Closes the partial windows and the pending clip run. Call once, at the end.
    mutating func finish() {
        closeClipRun(endingAt: frames)
        // A partial window would compete with full ones for loudest and quietest:
        // kept only when the session is shorter than one window.
        if windowPowers.isEmpty {
            closeWindow()
        } else {
            resetWindow()
        }
        // A partial hum window has too few cycles for a clean Goertzel bin: dropped.
        humCount = 0
        humSum = 0
    }
}

/// One channel of the session: its decode buffer and its measures. One thread at a time.
final class ChannelMeter {
    let channel: Int  // 0-indexed
    /// Decoded samples of the current block, read by the pair meters afterwards.
    let buffer: UnsafeMutablePointer<Float>
    private let capacity: Int
    private(set) var measures: ChannelMeasures

    init(channel: Int, sampleRate: Double, capacity: Int) {
        self.channel = channel
        self.capacity = capacity
        buffer = .allocate(capacity: capacity)
        measures = ChannelMeasures(sampleRate: sampleRate)
    }

    deinit { buffer.deallocate() }

    /// Decodes this channel out of an interleaved block, then measures it.
    func process(raw: UnsafeRawPointer, frames n: Int, format: WAVFormat, position: BlockPosition) {
        precondition(n <= capacity)
        decodeChannel(raw, frames: n, numChannels: format.channels, ch: channel,
                      bytesPerSample: format.bitsPerSample / 8, isFloat: format.isFloat, into: buffer)
        // One mutating call: a single exclusivity check for the whole block.
        measures.measure(buffer, count: n, position: position)
    }

    func finish() {
        measures.finish()
    }
}
