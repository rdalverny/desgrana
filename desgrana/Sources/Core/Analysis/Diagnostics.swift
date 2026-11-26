// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

// MARK: - Recording diagnostics
//
// Result of `analyzeSession`: per channel, per stereo pair, per correlation group
// and per session, plus the findings worth showing. Levels are nil for silence
// (no finite dB value), so the JSON never holds -inf.

public struct Diagnostics: Codable {
    /// Capture date, ISO-8601: creation date of the first take file (its
    /// modification date where the file system keeps no creation date).
    public var recordedAt: String?
    /// File the capture date comes from.
    public var recordedAtSource: String?
    public var sampleRate: Int
    public var totalFrames: Int
    public var durationSec: Double
    public var channels: [ChannelDiagnostics]
    public var stereoPairs: [PairDiagnostics]
    public var groups: [GroupDiagnostics]
    public var session: SessionDiagnostics
    public var findings: [Finding]
    public var warningCount: Int
    /// HTML report only: not encoded.
    public var overview: Overview?

    private enum CodingKeys: String, CodingKey {
        case recordedAt, recordedAtSource, sampleRate, totalFrames, durationSec
        case channels, stereoPairs, groups, session, findings, warningCount
    }
}

public struct TimeRange: Codable, Equatable {
    public var startSec: Double
    public var durationSec: Double
}

/// A level at a point in time.
public struct TimedLevel: Codable, Equatable {
    public var timeSec: Double
    /// Nil for digital silence.
    public var dBFS: Double?
    /// Signed sample value, -1...1, for a single sample; nil for a window.
    public var value: Double?
}

public struct ChannelDiagnostics: Codable {
    public var channel: Int  // 1-indexed
    public var name: String
    public var silent: Bool
    public var peakDBFS: Double?
    /// First time the peak is reached.
    public var peakSec: Double?
    /// Most positive and most negative samples. Very different levels mean an
    /// asymmetric waveform.
    public var maxSample: TimedLevel?
    public var minSample: TimedLevel?
    /// Loudest and quietest 100 ms windows (RMS), digital silence excluded.
    public var loudestWindow: TimedLevel?
    public var quietestWindow: TimedLevel?
    public var rmsDBFS: Double?
    /// Peak to RMS ratio. Low (under 10 dB) on heavily compressed sources.
    public var crestDB: Double?
    public var dcOffsetDBFS: Double?
    public var noiseFloorDBFS: Double?
    /// Share of the session spent well above the noise floor, 0...1.
    public var activity: Double
    public var loudnessLUFS: Double?
    /// RMS of the active windows only, so pauses do not pull it down.
    public var activeRMSDBFS: Double?
    public var clipEvents: Int
    public var clippedSamples: Int
    /// Flat tops less than `AnalysisConstants.Clip.incidentGapSeconds` apart, merged.
    public var clipIncidents: Int
    /// First clip incidents, up to `AnalysisConstants.Clip.maxListed`.
    public var clips: [TimeRange]
    public var dropoutCount: Int
    public var dropouts: [TimeRange]
    public var hum: HumDiagnostics?
}

public struct HumDiagnostics: Codable {
    public var mainsHz: Int
    public var levelDBFS: Double
    /// Share of the quiet-passage energy carried by the mains harmonics, 0...1.
    public var ratio: Double
}

public struct PairDiagnostics: Codable {
    public var left: Int   // 1-indexed
    public var right: Int  // 1-indexed
    public var correlation: Double?
    /// Left energy over right energy.
    public var balanceDB: Double?
    public var loudnessLUFS: Double?
}

public struct GroupDiagnostics: Codable {
    public var name: String
    public var channels: [Int]
    public var pairs: [NeighbourDiagnostics]
}

public struct NeighbourDiagnostics: Codable {
    public var a: Int  // 1-indexed
    public var b: Int  // 1-indexed
    /// Zero-lag correlation over the whole session.
    public var correlation: Double?
    /// Positive: `b` hears the source after `a`. Nil without enough correlated excerpts.
    public var lagMs: Double?
    public var lagCorrelation: Double?
    public var excerpts: Int
    public var polarityInverted: Bool
    /// Energy of `a` over `b` on the excerpts, in dB.
    public var levelDiffDB: Double?
    /// Both channels picked up as the same source (same name pattern, or a
    /// hand-picked group). Otherwise the delay measures bleed.
    public var sameSource: Bool
}

public struct SessionDiagnostics: Codable {
    public var takes: [TakeDiagnostics]
    public var expectedTakes: Int?
    public var simultaneousDropouts: [TimeRange]
    public var boundaryJumps: [BoundaryJump]
}

public struct TakeDiagnostics: Codable {
    public var file: String
    public var sizeBytes: Int?
    public var channels: Int
    public var sampleRate: Int
    public var bitsPerSample: Int
    public var isFloat: Bool
    public var frames: Int
    /// From SE_LOG; nil without it.
    public var expectedFrames: Int?
}

public struct BoundaryJump: Codable {
    /// 1-based take after which the jump occurs.
    public var afterTake: Int
    public var timeSec: Double
    public var channels: [Int]
}

public enum Severity: String, Codable {
    case warning
    case info
}

public enum FindingKind: String, Codable {
    case clipping
    case lowLevel
    case nearEmpty
    case dcOffset
    case dropout
    case hum
    case phaseInverted
    case dualMono
    case imbalance
    case polarity
    case takeSizeMismatch
    case missingTakes
    case simultaneousDropout
    case takeBoundaryJump
}

public struct Finding: Codable {
    public var severity: Severity
    public var kind: FindingKind
    /// 1-indexed channels concerned; empty for the whole session.
    public var channels: [Int]
    public var message: String
    /// What to check or do about it.
    public var advice: String
}
