// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import XCTest
@testable import DesgranaCore

private let rate = 48_000

/// Deterministic white noise in -amplitude...amplitude.
private func noise(_ count: Int, amplitude: Float, seed: UInt64 = 1) -> [Float] {
    var state = seed
    return (0 ..< count).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let unit = Float(state >> 40) / Float(1 << 24)
        return (unit * 2 - 1) * amplitude
    }
}

private func sine(_ count: Int, frequency: Double, amplitude: Float, phase: Double = 0) -> [Float] {
    (0 ..< count).map { Float(Double(amplitude) * sin(2 * .pi * frequency * Double($0) / Double(rate) + phase)) }
}

private func delayed(_ x: [Float], by d: Int) -> [Float] {
    [Float](repeating: 0, count: d) + x.dropLast(d)
}

final class AnalysisTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Float32 WAV with one array per channel.
    private func writeTake(_ name: String, _ channels: [[Float]], sampleRate: Int = rate) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let format = WAVFormat(channels: channels.count, sampleRate: sampleRate, bitsPerSample: 32, isFloat: true)
        let writer = try WAVWriter(url: url, format: format)
        var interleaved: [Float] = []
        interleaved.reserveCapacity(channels.count * channels[0].count)
        for f in 0 ..< (channels.first?.count ?? 0) {
            for ch in channels {
                interleaved.append(ch[f])
            }
        }
        try writer.append(interleaved.withUnsafeBytes { Data($0) })
        try writer.finalize()
        return url
    }

    private func analyze(_ channels: [[Float]], pairs: [StereoPair] = [],
                         groups: [ResolvedGroup] = []) throws -> Diagnostics {
        let take = try writeTake("00000001.WAV", channels)
        return try analyzeSession(AnalysisRequest(takes: [take], stereoPairs: pairs, groups: groups))
    }

    private func kinds(_ d: Diagnostics) -> Set<FindingKind> {
        Set(d.findings.map(\.kind))
    }

    // MARK: - Building blocks

    func testDecodeIntegerFormats() {
        func decode(_ bytes: [UInt8], _ bytesPerSample: Int) -> Float {
            var out: Float = 0
            bytes.withUnsafeBytes { raw in
                decodeChannel(raw.baseAddress!, frames: 1, numChannels: 1, ch: 0,
                              bytesPerSample: bytesPerSample, isFloat: false, into: &out)
            }
            return out
        }

        XCTAssertEqual(decode([0x00, 0xC0], 2), -0.5)
        XCTAssertEqual(decode([0x00, 0x00, 0x40], 3), 0.5)
        XCTAssertEqual(decode([0xFF, 0xFF, 0xFF], 3), -1 / 8_388_608)
        XCTAssertEqual(decode([0x00, 0x00, 0x00, 0x80], 4), -1)
    }

    // Reference values: ITU-R BS.1770-4, tables 1 and 2 (48 kHz).
    func testKWeightingMatchesBS1770At48k() {
        let k = KWeighting(sampleRate: 48_000)
        XCTAssertEqual(k.shelf.b0, 1.53512485958697, accuracy: 1e-8)
        XCTAssertEqual(k.shelf.b1, -2.69169618940638, accuracy: 1e-8)
        XCTAssertEqual(k.shelf.b2, 1.19839281085285, accuracy: 1e-8)
        XCTAssertEqual(k.shelf.a1, -1.69065929318241, accuracy: 1e-8)
        XCTAssertEqual(k.shelf.a2, 0.73248077421585, accuracy: 1e-8)
        XCTAssertEqual(k.highPass.a1, -1.99004745483398, accuracy: 1e-8)
        XCTAssertEqual(k.highPass.a2, 0.99007225036621, accuracy: 1e-8)
    }

    // BS.1770: a 0 dBFS 997 Hz sine on one channel reads -3.01 LKFS.
    func testFullScaleSineLoudness() throws {
        let d = try analyze([sine(rate * 5, frequency: 997, amplitude: 1)])
        XCTAssertEqual(try XCTUnwrap(d.channels[0].loudnessLUFS), -3.01, accuracy: 0.05)
    }

    func testFFTRoundTrip() {
        let fft = FFT(size: 64)
        let x = noise(64, amplitude: 1).map(Double.init)
        var re = x
        var im = [Double](repeating: 0, count: 64)
        fft.transform(re: &re, im: &im, .forward)
        fft.transform(re: &re, im: &im, .inverse)
        for (a, b) in zip(re, x) {
            XCTAssertEqual(a, b, accuracy: 1e-9)
        }
    }

    func testGroupPatternMatching() {
        let drums = CorrelationGroup.defaults[0]
        let vocals = CorrelationGroup.defaults[1]
        XCTAssertTrue(drums.matches("SN TOP"))
        XCTAssertTrue(drums.matches("Tom1"))
        XCTAssertTrue(drums.matches("OH L"))
        XCTAssertTrue(drums.matches("Bass Drum"))
        XCTAssertFalse(drums.matches("Bass"))
        XCTAssertTrue(vocals.matches("Lead Vox"))
        XCTAssertFalse(vocals.matches("Lead Gtr"))
        XCTAssertEqual(CorrelationGroup.parsePatterns("kick, SN ,, oh"), ["kick", "sn", "oh"])

        let names = [1: "Kick", 2: "Bass", 3: "Snare", 4: "Vox"]
        XCTAssertEqual(ResolvedGroup.resolve(CorrelationGroup.defaults, names: names),
                       [ResolvedGroup(name: "Drums", channels: [1, 3], sources: [1: "kick", 3: "snare"])])
    }

    // MARK: - Per channel

    func testCleanSignalHasNoFinding() throws {
        let d = try analyze([sine(rate * 2, frequency: 440, amplitude: 0.5)])
        XCTAssertEqual(d.findings.count, 0, "\(d.findings.map(\.message))")
        XCTAssertEqual(try XCTUnwrap(d.channels[0].peakDBFS), -6.02, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(d.channels[0].rmsDBFS), -9.03, accuracy: 0.01)
    }

    func testClippedSineIsReported() throws {
        let clipped = sine(rate, frequency: 100, amplitude: 1.5).map { max(-1, min(1, $0)) }
        let d = try analyze([clipped])
        XCTAssertGreaterThan(d.channels[0].clipEvents, 0)
        XCTAssertTrue(kinds(d).contains(.clipping))
    }

    func testSilentChannelHasNoFinding() throws {
        let d = try analyze([sine(rate, frequency: 440, amplitude: 0.5), [Float](repeating: 0, count: rate)])
        XCTAssertTrue(d.channels[1].silent)
        XCTAssertTrue(d.findings.allSatisfy { !$0.channels.contains(2) })
    }

    func testQuietNoiseIsNearEmpty() throws {
        let d = try analyze([noise(rate, amplitude: 0.003)])
        XCTAssertTrue(kinds(d).contains(.nearEmpty))
    }

    func testDCOffset() throws {
        let d = try analyze([sine(rate, frequency: 440, amplitude: 0.5).map { $0 + 0.05 }])
        XCTAssertTrue(kinds(d).contains(.dcOffset))
    }

    func testDropoutInsideSignalOnly() throws {
        var x = noise(rate * 2, amplitude: 0.5)
        let gap = rate / 100
        for i in rate ..< rate + gap {
            x[i] = 0
        }
        for i in 0 ..< gap {
            x[i] = 0
        }

        let d = try analyze([x])
        XCTAssertEqual(d.channels[0].dropoutCount, 1)
        XCTAssertEqual(try XCTUnwrap(d.channels[0].dropouts.first?.startSec), 1, accuracy: 1e-6)
    }

    func testMainsHumInQuietPassages() throws {
        let floor = zip(noise(rate * 10, amplitude: 0.0001), sine(rate * 10, frequency: 50, amplitude: 0.001))
            .map { $0 + $1 }
        let d = try analyze([floor])
        let hum = try XCTUnwrap(d.channels[0].hum)
        XCTAssertEqual(hum.mainsHz, 50)
        XCTAssertGreaterThan(hum.ratio, 0.9)
        XCTAssertTrue(kinds(d).contains(.hum))
    }

    // MARK: - Pairs and groups

    func testInvertedStereoPair() throws {
        let left = noise(rate, amplitude: 0.5)
        let d = try analyze([left, left.map { -$0 }], pairs: [StereoPair(left: 1, right: 2)])
        XCTAssertEqual(try XCTUnwrap(d.stereoPairs[0].correlation), -1, accuracy: 1e-6)
        XCTAssertTrue(kinds(d).contains(.phaseInverted))
    }

    func testDualMonoIsInfoOnly() throws {
        let left = noise(rate, amplitude: 0.5)
        let d = try analyze([left, left], pairs: [StereoPair(left: 1, right: 2)])
        XCTAssertTrue(kinds(d).contains(.dualMono))
        XCTAssertEqual(d.warningCount, 0)
    }

    func testGroupLagAndPolarity() throws {
        let source = noise(rate * 10, amplitude: 0.5)
        let far = delayed(source, by: 48)
        let inverted = delayed(source, by: 96).map { -$0 }
        let d = try analyze([source, far, inverted],
                            groups: [ResolvedGroup(name: "Drums", channels: [1, 2, 3])])

        let pairs = d.groups[0].pairs
        let nearFar = try XCTUnwrap(pairs.first { $0.a == 1 && $0.b == 2 })
        XCTAssertEqual(try XCTUnwrap(nearFar.lagMs), 1, accuracy: 1e-9)
        XCTAssertFalse(nearFar.polarityInverted)

        let nearInv = try XCTUnwrap(pairs.first { $0.a == 1 && $0.b == 3 })
        XCTAssertEqual(try XCTUnwrap(nearInv.lagMs), 2, accuracy: 1e-9)
        XCTAssertTrue(nearInv.polarityInverted)
        XCTAssertEqual(d.findings.filter { $0.kind == .polarity }.count, 2)
    }

    // MARK: - Session

    func testSimultaneousDropouts() throws {
        var channels = (1 ... 3).map { noise(rate * 2, amplitude: 0.5, seed: UInt64($0)) }
        for c in 0 ..< channels.count {
            for i in rate ..< rate + rate / 50 {
                channels[c][i] = 0
            }
        }

        let d = try analyze(channels)
        XCTAssertEqual(d.session.simultaneousDropouts.count, 1)
        XCTAssertTrue(kinds(d).contains(.simultaneousDropout))
    }

    func testTakeSizeMismatchAndMissingTake() throws {
        let take = try writeTake("00000001.WAV", [sine(rate, frequency: 440, amplitude: 0.5)])
        let d = try analyzeSession(AnalysisRequest(takes: [take], expectedTakeFrames: [rate + 10, rate]))
        XCTAssertEqual(d.session.takes[0].expectedFrames, rate + 10)
        let fileSize = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: take.path)[.size] as? Int)
        XCTAssertEqual(d.session.takes[0].sizeBytes, fileSize)
        XCTAssertEqual(d.session.takes[0].bitsPerSample, 32)
        XCTAssertTrue(d.session.takes[0].isFloat)
        XCTAssertTrue(renderDiagnosticsHTML(d, title: "Show").contains("1 ch · 48000 Hz · 32-bit float"))
        XCTAssertTrue(kinds(d).contains(.takeSizeMismatch))
        XCTAssertTrue(kinds(d).contains(.missingTakes))
    }

    func testJumpAtTakeBoundary() throws {
        let slow = sine(rate * 2, frequency: 5, amplitude: 0.5)
        let first = try writeTake("00000001.WAV", [Array(slow[..<rate]), Array(slow[..<rate])])
        // Second take restarts the waveform half a period later: a step at the boundary.
        let shifted = sine(rate, frequency: 5, amplitude: 0.5, phase: .pi / 2)
        let second = try writeTake("00000002.WAV", [shifted, shifted])

        let d = try analyzeSession(AnalysisRequest(takes: [first, second]))
        XCTAssertEqual(d.session.boundaryJumps.first?.afterTake, 1)
        XCTAssertTrue(kinds(d).contains(.takeBoundaryJump))
    }

    // MARK: - Outputs

    func testTimecodesOfPeakMinMaxAndWindows() throws {
        var x = sine(rate * 2, frequency: 440, amplitude: 0.1)
        x[rate / 2] = 0.8
        x[rate + rate / 4] = -0.9
        for i in (rate * 3 / 2) ..< (rate * 3 / 2 + rate / 10) {
            x[i] *= 5
        }

        let c = try analyze([x]).channels[0]
        XCTAssertEqual(try XCTUnwrap(c.peakSec), 1.25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(c.maxSample?.timeSec), 0.5, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(c.minSample?.timeSec), 1.25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(c.loudestWindow?.timeSec), 1.5, accuracy: 1e-6)
    }

    func testClipsOnBothRailsAreKept() throws {
        // 24-bit positive full scale: 8388607 / 8388608.
        let positiveRail: Float = 8_388_607.0 / 8_388_608.0
        var x = sine(rate, frequency: 440, amplitude: 0.5)
        for start in [1_000, 2_000, 3_000] {
            x.replaceSubrange(start ..< start + 4, with: [Float](repeating: positiveRail, count: 4))
        }
        for start in [30_000, 40_000] {
            x.replaceSubrange(start ..< start + 4, with: [Float](repeating: -1, count: 4))
        }

        let c = try analyze([x]).channels[0]
        XCTAssertEqual(c.clipEvents, 5)
        XCTAssertEqual(c.clippedSamples, 20)
    }

    func testStartingGainNeverRaisesPeakAboveFullScale() {
        XCTAssertEqual(startingGain(level: -30, target: -18, peakDB: -6), SuggestedGain(db: 6, limitedByPeak: true))
        XCTAssertEqual(startingGain(level: -30, target: -18, peakDB: -20), SuggestedGain(db: 12, limitedByPeak: false))
        XCTAssertEqual(startingGain(level: -10, target: -18, peakDB: 0), SuggestedGain(db: -8, limitedByPeak: false))
        XCTAssertEqual(startingGain(level: -24, target: -18, peakDB: 0), SuggestedGain(db: 0, limitedByPeak: true))
        XCTAssertNil(startingGain(level: nil, target: -18, peakDB: 0))
    }

    func testCommonLUFSTargetIsReachableByEveryTrack() {
        // Kick: -30 LUFS, no headroom. Voice: -40 LUFS, 19.2 dB of headroom.
        let target = commonLUFSTarget([(lufs: -30.04, peakDB: 0), (lufs: -40.2, peakDB: -19.2)])
        XCTAssertEqual(try XCTUnwrap(target), -30.1, accuracy: 1e-9, "rounded down to 0.1 dB, so no gain hits the cap")
        XCTAssertNil(commonLUFSTarget([]))
    }

    func testGainTableListsAudibleChannels() throws {
        // Played half then a quiet half, 80 dB lower: only the played half is active.
        let lead = sine(rate, frequency: 440, amplitude: 0.1) + sine(rate, frequency: 440, amplitude: 0.000_01)
        let take = try writeTake("00000001.WAV", [lead, [Float](repeating: 0, count: rate * 2)])
        let d = try analyzeSession(AnalysisRequest(takes: [take], channelNames: [1: "Lead", 2: "Spare"]))
        XCTAssertEqual(try XCTUnwrap(d.channels[0].activeRMSDBFS), -23.0, accuracy: 0.1)

        let html = renderDiagnosticsHTML(d, title: "Show")
        let gains = try XCTUnwrap(html.components(separatedBy: "<h2>Starting gains</h2>").last)
        XCTAssertTrue(gains.contains("Lead"))
        XCTAssertFalse(gains.contains("Spare"))
        XCTAssertTrue(gains.contains("<td>+5.0</td>"), "-23 dBFS RMS to -18")
        XCTAssertTrue(gains.contains("<td>+14.0</td>"), "-20 dBFS peak to -6")
        XCTAssertTrue(gains.contains("id=\"lufs-target\" type=\"number\" step=\"0.1\" value=\""))
        XCTAssertTrue(gains.contains("<td class=\"lufs-gain\" data-lufs="), "the only track sets the target: no cap")
    }

    func testCloseFlatTopsMergeIntoIncidents() throws {
        // Two bursts of 100 Hz clipping (a flat top every 5 ms), 1 s apart.
        let burst = sine(rate / 4, frequency: 100, amplitude: 1.5).map { max(-1, min(1, $0)) }
        let gap = [Float](repeating: 0, count: rate)
        let c = try analyze([burst + gap + burst]).channels[0]

        XCTAssertGreaterThan(c.clipEvents, 2)
        XCTAssertEqual(c.clipIncidents, 2)
        XCTAssertEqual(c.clips.count, 2)
        XCTAssertEqual(try XCTUnwrap(c.clips.first?.durationSec), 0.25, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(c.clips.last?.startSec), 1.25, accuracy: 0.01)
    }

    func testClipTimecodesAreListed() throws {
        // A 4-sample flat top every 60 ms: each one an incident of its own.
        let spacing = rate * 6 / 100
        var clipped = sine(rate * 8, frequency: 440, amplitude: 0.5)
        for start in stride(from: 0, to: clipped.count - 4, by: spacing) {
            clipped.replaceSubrange(start ..< start + 4, with: [Float](repeating: -1, count: 4))
        }
        let d = try analyze([clipped])
        let c = d.channels[0]
        XCTAssertEqual(c.clipIncidents, c.clipEvents)
        XCTAssertEqual(c.clips.count, AnalysisConstants.Clip.maxListed)
        XCTAssertLessThan(try XCTUnwrap(c.clips.first?.startSec), 0.005)

        let clipping = try XCTUnwrap(d.findings.first { $0.kind == .clipping })
        XCTAssertTrue(clipping.message.contains("more"))
        XCTAssertEqual(clipping.advice, FindingKind.clipping.advice)

        let html = renderDiagnosticsHTML(d, title: "Show")
        XCTAssertTrue(html.contains("<details><summary>all (first 100)</summary>"))
        XCTAssertTrue(html.contains(" smp</span>"), "clip durations in samples")
        XCTAssertFalse(html.contains("-0.0<"))
        XCTAssertTrue(html.contains("class=\"todo\""))
    }

    func testMeaningOfPairsAndGroups() {
        let inverted = PairDiagnostics(left: 1, right: 2, correlation: -0.9, balanceDB: 0, loudnessLUFS: nil)
        XCTAssertTrue(stereoMeaning(inverted).hasPrefix("Out of phase"))
        let normal = PairDiagnostics(left: 1, right: 2, correlation: 0.5, balanceDB: 15, loudnessLUFS: nil)
        XCTAssertTrue(stereoMeaning(normal).contains("Left is 15.0 dB louder"))

        let names = [1: "Kick In", 2: "Kick Out", 3: "Snare"]
        let late = NeighbourDiagnostics(a: 1, b: 2, correlation: 0.4, lagMs: 1.5, lagCorrelation: -0.7,
                                        excerpts: 10, polarityInverted: true, levelDiffDB: 3, sameSource: true)
        XCTAssertEqual(groupMeaning(late, names: names),
                       "Flip Ø on ch 2 Kick Out. Move ch 2 Kick Out 1.50 ms earlier if the mix sounds hollow.")

        let quiet = NeighbourDiagnostics(a: 1, b: 2, correlation: 0.4, lagMs: 1.5, lagCorrelation: 0.7,
                                         excerpts: 10, polarityInverted: false, levelDiffDB: 18, sameSource: true)
        XCTAssertTrue(groupMeaning(quiet, names: names)
            .hasSuffix("Negligible: with 18.0 dB between them, the comb filtering stays under 2.2 dB."))

        let bleed = NeighbourDiagnostics(a: 1, b: 3, correlation: 0.2, lagMs: -3.38, lagCorrelation: -0.5,
                                         excerpts: 10, polarityInverted: true, levelDiffDB: -18, sameSource: false)
        XCTAssertEqual(groupMeaning(bleed, names: names),
                       "Probably two instruments: bleed. If both are on the same instrument, "
                           + "move ch 1 Kick In 3.38 ms earlier if the mix sounds hollow.")

        let aligned = NeighbourDiagnostics(a: 1, b: 2, correlation: 0.9, lagMs: 0, lagCorrelation: 0.9,
                                           excerpts: 10, polarityInverted: false, levelDiffDB: 0, sameSource: true)
        XCTAssertEqual(groupMeaning(aligned, names: names), "")
        XCTAssertEqual(stereoMeaning(PairDiagnostics(left: 1, right: 2, correlation: 0.5, balanceDB: 1,
                                                     loudnessLUFS: nil)), "Normal stereo image.")
    }

    func testSilentChannelsHiddenAndProvenance() throws {
        let take = try writeTake("00000001.WAV", [sine(rate, frequency: 440, amplitude: 0.5),
                                                  [Float](repeating: 0, count: rate)])
        let d = try analyzeSession(AnalysisRequest(takes: [take], channelNames: [1: "Lead", 2: "Spare"]))
        XCTAssertNotNil(d.recordedAt)
        XCTAssertEqual(d.recordedAtSource, "00000001.WAV")

        let html = renderDiagnosticsHTML(d, title: "Show")
        XCTAssertTrue(html.contains("Lead"))
        XCTAssertFalse(html.contains("Spare"))
        XCTAssertTrue(html.contains("(date of file 00000001.WAV)"))
        XCTAssertTrue(html.contains("<footer>Analysis by <a href=\"\(Constants.URLs.github)\">Desgrana</a> "))
        XCTAssertFalse(html.contains("position: sticky"))
    }

    func testOverviewWaveform() throws {
        let clipped = sine(rate * 2, frequency: 100, amplitude: 1.5).map { max(-1, min(1, $0)) }
        let first = try writeTake("00000001.WAV", [Array(clipped[..<rate]), [Float](repeating: 0, count: rate)])
        let second = try writeTake("00000002.WAV", [Array(clipped[rate...]), [Float](repeating: 0, count: rate)])
        let d = try analyzeSession(AnalysisRequest(takes: [first, second], markers: [rate / 2]))

        let o = try XCTUnwrap(d.overview)
        XCTAssertEqual(o.columns, 20, "2 s of 100 ms windows")
        XCTAssertEqual(o.secondsPerColumn, 0.1, accuracy: 1e-9)
        XCTAssertEqual(o.takeBoundaries, [1])
        XCTAssertEqual(o.markers, [0.5])
        XCTAssertNil(o.channels[2], "silent channel has no envelope")
        let e = try XCTUnwrap(o.channels[1])
        XCTAssertEqual(e.peak.max(), 1)

        let html = renderDiagnosticsHTML(d, title: "Show")
        XCTAssertEqual(html.components(separatedBy: "<tr class=\"wave\">").count - 1, 1)
        XCTAssertTrue(html.contains("<title>Take 2 starts at 00:01.000</title>"))
        XCTAssertTrue(html.contains("<title>Marker 1 at 00:00.500</title>"))
        XCTAssertTrue(html.contains("<title>Clip at 00:00."), "2 s of clipping drawn as one incident")
        XCTAssertTrue(html.contains(" ms)</title>"), "incident duration in ms")
        XCTAssertTrue(html.contains("<polygon class=\"m-clip\""))
        XCTAssertTrue(html.contains("<span style=\"top: 3.0%\">0</span>"), "0 dBFS at the top")
        XCTAssertTrue(html.contains("<span style=\"top: 97.0%\">-80</span>"), "-80 dBFS on the baseline")

        let json = try XCTUnwrap(String(bytes: try JSONEncoder().encode(d), encoding: .utf8))
        XCTAssertFalse(json.contains("overview"))
    }

    func testDropoutZoneSpansFullHeight() throws {
        var x = noise(rate * 2, amplitude: 0.5)
        for i in rate ..< rate + rate / 50 {
            x[i] = 0
        }
        let html = renderDiagnosticsHTML(try analyze([x]), title: "Show")
        XCTAssertTrue(html.contains("<title>Dropout at 00:01.000 (20 ms)</title><rect class=\"m-drop\" x=\"10\" "
            + "y=\"0\" width=\"1.0\" height=\"100.0\"/>"))
    }

    func testQuietEdgeAndOutOfScaleLines() throws {
        var x = noise(rate * 2, amplitude: 0.5)
        for i in rate ..< rate + rate / 10 {
            x[i] = 0
        }
        let d = try analyze([x])
        let e = try XCTUnwrap(d.overview?.channels[1])
        XCTAssertEqual(e.quiet[10], 0, "silent window drops the lower edge to the baseline")
        XCTAssertGreaterThan(e.quiet[5], 0.2)
        XCTAssertTrue(zip(e.quiet, e.rms).allSatisfy { $0 <= $1 })

        // Whole periods of a sine: DC far below -80 dBFS, not drawn on the baseline.
        let clean = try analyze([sine(rate * 2, frequency: 100, amplitude: 0.5)])
        XCTAssertLessThan(try XCTUnwrap(clean.channels[0].dcOffsetDBFS), -80)
        XCTAssertFalse(renderDiagnosticsHTML(clean, title: "Show").contains("<title>DC offset"))
    }

    func testLevelAndDurationText() {
        XCTAssertEqual(dbfsText(-12.34), "-12.3")
        XCTAssertEqual(dbfsText(-0.02), "-0.02")
        XCTAssertEqual(dbfsText(-0.000_000_004), "0.00")
        XCTAssertEqual(dbfsText(0), "0.00")
        XCTAssertEqual(durationText(3.0 / 48_000, .samples(rate: 48_000)), "3 smp")
        XCTAssertEqual(durationText(0.02, .milliseconds), "20 ms")
    }

    func testCellTones() throws {
        let left = noise(rate, amplitude: 0.5)
        let d = try analyze([left, left.map { -$0 }], pairs: [StereoPair(left: 1, right: 2)])
        let html = renderDiagnosticsHTML(d, title: "Show")
        XCTAssertTrue(html.contains("<td class=\"bad\">-1.00</td>"))
        XCTAssertTrue(html.contains("<td class=\"good\">0.0</td>"), "balance of equal sides is normal")
    }

    func testMaxMinSignsAndNegativeZero() throws {
        let left = sine(rate, frequency: 440, amplitude: 0.5)
        let right = left.map { $0 * 1.002 }
        let d = try analyze([left, right], pairs: [StereoPair(left: 1, right: 2)])
        let html = renderDiagnosticsHTML(d, title: "Show")
        XCTAssertTrue(html.contains("max +0.500 <span class=\"dim\">-6.0 dBFS</span><br>"))
        XCTAssertTrue(html.contains("min -0.500 <span class=\"dim\">-6.0 dBFS</span><br>"))
        XCTAssertTrue(html.contains("Min sample -0.500 (-6.0 dBFS)"))
        XCTAssertEqual(sampleText(-0.0001), "0.000")
        XCTAssertFalse(html.contains("+ -"))
        XCTAssertFalse(html.contains("--6"))
        XCTAssertTrue(html.contains("<td class=\"good\">0.0</td>"), "-0.0 balance shown as 0.0")
    }

    func testPartialWindowIgnored() throws {
        var x = sine(rate, frequency: 440, amplitude: 0.1)
        x.append(0.9)
        let c = try analyze([x]).channels[0]
        XCTAssertLessThan(try XCTUnwrap(c.loudestWindow?.timeSec), 1)
    }

    func testTakeFormatMismatchThrows() throws {
        let first = try writeTake("00000001.WAV", [sine(rate, frequency: 440, amplitude: 0.5)])
        let second = try writeTake("00000002.WAV", [sine(44_100, frequency: 440, amplitude: 0.5)], sampleRate: 44_100)
        XCTAssertThrowsError(try analyzeSession(AnalysisRequest(takes: [first, second]))) { error in
            guard case SplitError.formatMismatch(let file) = error else {
                return XCTFail("unexpected \(error)")
            }
            XCTAssertEqual(file, "00000002.WAV")
        }
    }

    func testJumpAfterEmptyTake() throws {
        let slow = sine(rate * 2, frequency: 5, amplitude: 0.5)
        let first = try writeTake("00000001.WAV", [Array(slow[..<rate])])
        let empty = try writeTake("00000002.WAV", [[]])
        let shifted = sine(rate, frequency: 5, amplitude: 0.5, phase: .pi / 2)
        let third = try writeTake("00000003.WAV", [shifted])

        let d = try analyzeSession(AnalysisRequest(takes: [first, empty, third]))
        XCTAssertEqual(d.session.boundaryJumps.map(\.afterTake), [2])
    }

    func testDuplicateGroupChannelsIgnored() throws {
        let source = noise(rate, amplitude: 0.5)
        let group = ResolvedGroup(name: "Drums", channels: [2, 1, 2], sources: [:])
        let d = try analyze([source, delayed(source, by: 48)], groups: [group])
        XCTAssertEqual(d.groups[0].channels, [2, 1])
        XCTAssertEqual(d.groups[0].pairs.map { [$0.a, $0.b] }, [[2, 1]])
    }

    func testCombRipple() {
        XCTAssertEqual(combRippleDB(levelGapDB: 6), 9.57, accuracy: 0.01)
        XCTAssertEqual(combRippleDB(levelGapDB: -20), 1.74, accuracy: 0.01)
    }

    func testPolarityWarningOnlyForSameSource() throws {
        let source = noise(rate * 10, amplitude: 0.5)
        let inverted = delayed(source, by: 48).map { -$0 }
        let group = ResolvedGroup(name: "Drums", channels: [1, 2], sources: [1: "kick", 2: "sn"])
        let d = try analyze([source, inverted], groups: [group])

        let pair = d.groups[0].pairs[0]
        XCTAssertTrue(pair.polarityInverted)
        XCTAssertFalse(pair.sameSource)
        XCTAssertEqual(try XCTUnwrap(pair.levelDiffDB), 0, accuracy: 0.1)
        XCTAssertFalse(kinds(d).contains(.polarity))
    }

    func testSilentChannelEncodesToJSON() throws {
        let d = try analyze([sine(rate, frequency: 440, amplitude: 0.5), [Float](repeating: 0, count: rate)])
        let json = try XCTUnwrap(String(bytes: try JSONEncoder().encode(d), encoding: .utf8))
        XCTAssertTrue(json.contains("\"silent\":true"))
    }

    func testHTMLEscapesNames() throws {
        let take = try writeTake("00000001.WAV", [noise(rate, amplitude: 0.003)])
        let d = try analyzeSession(AnalysisRequest(takes: [take], channelNames: [1: "<Kick & Co>"]))
        let html = renderDiagnosticsHTML(d, title: "Show")
        XCTAssertTrue(html.contains("&lt;Kick &amp; Co&gt;"))
        XCTAssertFalse(html.contains("<Kick"))
    }

    func testContinuousTakesHaveNoJump() throws {
        let slow = sine(rate * 2, frequency: 5, amplitude: 0.5)
        let first = try writeTake("00000001.WAV", [Array(slow[..<rate])])
        let second = try writeTake("00000002.WAV", [Array(slow[rate...])])

        let d = try analyzeSession(AnalysisRequest(takes: [first, second]))
        XCTAssertTrue(d.session.boundaryJumps.isEmpty)
    }
}
