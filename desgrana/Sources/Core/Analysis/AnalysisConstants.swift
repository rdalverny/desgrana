// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT

/// Window sizes and warning thresholds of the recording diagnostics.
public enum AnalysisConstants {
    enum Window {
        /// Base window for RMS, noise floor and loudness: the BS.1770 gating step.
        static let seconds = 0.1
        /// BS.1770 gating block: 4 base windows = 400 ms with 75 % overlap.
        static let loudnessBlockWindows = 4
        /// 0.5 s gives 2 Hz Goertzel bins: 100 Hz and 120 Hz stay apart.
        static let humSeconds = 0.5
    }

    enum Clip {
        /// Consecutive samples held at the track peak to count as a flat top.
        static let minRun = 3
        /// Below this peak, a plateau is not clipping.
        static let minPeakDB = -1.0
        /// Flat tops closer than this merge into one clip incident: a clipped
        /// 100 Hz note gives a flat top every 5 ms, read as one incident.
        static let incidentGapSeconds = 0.05
        /// Clip incidents kept per channel in the report.
        static let maxListed = 100
    }

    /// Targets of the starting gains, one per measure.
    enum Gain {
        static let targetLUFS = -18.0
        /// About 0 VU on a console calibrated at -18 dBFS.
        static let targetActiveRMSDB = -18.0
        static let targetPeakDB = -6.0
    }

    enum Level {
        static let lowPeakDB = -30.0
        /// A track whose peak stays under this is probably noise only.
        static let nearEmptyPeakDB = -45.0
        /// Noise floor = this percentile of the base window RMS values.
        static let noiseFloorPercentile = 0.1
        /// A window counts as active when it is this far above the noise floor.
        static let activityMarginDB = 20.0
        /// Floor reported for windows of pure digital silence.
        static let silenceDB = -200.0
    }

    enum Offset {
        static let maxDB = -50.0
        /// Shown as worth a look in the report, below the warning.
        static let watchDB = -60.0
    }

    enum Dropout {
        /// Shorter zero runs happen in real signals (zero crossings of low-bit audio).
        static let minSeconds = 0.005
        /// Longer runs are treated as an intentional silence (playback stopped).
        static let maxSeconds = 2.0
        /// Dropouts kept per channel in the report.
        static let maxListed = 100
        /// Dropouts kept per channel for the cross-channel check.
        static let maxTracked = 10_000
        /// Share of active channels dropping out together to suspect the recorder.
        static let simultaneousRatio = 0.8
    }

    enum Hum {
        static let mains50: [Double] = [50, 100, 150]
        static let mains60: [Double] = [60, 120, 180]
        /// Hum is measured in the quietest windows, where the music does not mask it.
        static let quietWindowFraction = 0.1
        /// Share of the quiet-window energy carried by the mains harmonics.
        static let minRatio = 0.5
        static let minLevelDB = -90.0
        /// Shown as worth a look in the report, below the warning.
        static let watchRatio = 0.25
    }

    enum Stereo {
        static let phaseCorrelation = -0.2
        /// Above this, the pair carries little width.
        static let nearMonoCorrelation = 0.9
        /// Under this magnitude, the two sides share almost nothing.
        static let unrelatedCorrelation = 0.1
        static let dualMonoCorrelation = 0.999
        static let dualMonoBalanceDB = 0.1
        static let imbalanceDB = 12.0
        /// Shown as worth a look in the report, below the warning.
        static let watchBalanceDB = 6.0
    }

    enum Lag {
        /// 15 ms is about 5 m of extra distance between two microphones.
        static let maxSeconds = 0.015
        static let excerptFrames = 8192
        /// Excerpts spread evenly over the session; quiet ones are skipped.
        static let candidates = 48
        static let minExcerptDB = -50.0
        static let minCorrelation = 0.3
        static let minExcerpts = 3
        static let polarityAgreement = 2.0 / 3.0
        /// Under this, two microphones count as aligned.
        static let alignedMs = 0.1
        /// Speed of sound at 20 °C, to turn a delay into a distance.
        static let soundCmPerMs = 34.3
        /// Comb filtering ripple (peak to notch) under which a delay is inaudible.
        static let negligibleRippleDB = 3.0
    }

    enum Boundary {
        /// Jump between the last and first sample of two takes, in units of the
        /// channel's typical sample-to-sample step.
        static let jumpFactor = 8.0
        static let minJumpDB = -40.0
        static let channelRatio = 0.5
    }

    enum Loudness {
        static let absoluteGateLUFS = -70.0
        static let relativeGateLU = -10.0
        static let offset = -0.691
    }
}
