// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// Coarse level-over-time picture of each channel, for the HTML report only
/// (left out of the JSON: about 3000 numbers per channel).
public struct Overview {
    public var columns: Int
    public var secondsPerColumn: Double
    /// Keyed by 1-indexed channel; silent channels have none.
    public var channels: [Int: ChannelEnvelope]
    /// Start of every take after the first, in seconds.
    public var takeBoundaries: [Double]
    /// SE_LOG markers, in seconds.
    public var markers: [Double]
}

/// Per column, linear amplitudes in 0...1.
public struct ChannelEnvelope {
    /// Largest sample magnitude, positive or negative.
    public var peak: [Float]
    /// Mean RMS of the column.
    public var rms: [Float]
    /// RMS of the quietest 100 ms window of the column: the mean hides the quiet
    /// passages, this edge shows them (0 for digital silence).
    public var quiet: [Float]
}

extension AnalysisConstants {
    enum Overview {
        /// Horizontal resolution: 2 hours read at about 7 s per column.
        static let columns = 1000
    }
}

func buildOverview(_ meters: [ChannelMeter], takeFrames: [Int], markers: [Int], sampleRate: Double) -> Overview? {
    guard let first = meters.first?.measures, !first.windowPowers.isEmpty else { return nil }

    let windows = first.windowPowers.count
    let columns = min(AnalysisConstants.Overview.columns, windows)
    let windowSeconds = Double(first.windowLength) / sampleRate

    var envelopes: [Int: ChannelEnvelope] = [:]
    for meter in meters where meter.measures.peak > 0 {
        envelopes[meter.channel + 1] = envelope(meter.measures, columns: columns)
    }

    var boundaries: [Double] = []
    var offset = 0
    for frames in takeFrames.dropLast() {
        offset += frames
        boundaries.append(Double(offset) / sampleRate)
    }

    return Overview(columns: columns,
                    secondsPerColumn: Double(windows) * windowSeconds / Double(columns),
                    channels: envelopes,
                    takeBoundaries: boundaries,
                    markers: markers.map { Double($0) / sampleRate })
}

private func envelope(_ m: ChannelMeasures, columns: Int) -> ChannelEnvelope {
    let windows = m.windowPowers.count
    var result = ChannelEnvelope(peak: [], rms: [], quiet: [])

    for c in 0 ..< columns {
        let range = (c * windows / columns) ..< max((c + 1) * windows / columns, c * windows / columns + 1)
        var peak: Float = 0
        var power = 0.0
        var quietest = Double.greatestFiniteMagnitude
        for w in range {
            peak = max(peak, m.windowMax[w], -m.windowMin[w])
            power += m.windowPowers[w]
            quietest = min(quietest, m.windowPowers[w])
        }
        result.peak.append(peak)
        result.quiet.append(Float(quietest.squareRoot()))
        result.rms.append(Float((power / Double(range.count)).squareRoot()))
    }
    return result
}
