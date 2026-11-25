// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation
import DesgranaCore

/// When the recording analysis reads the takes, relative to the extraction.
enum AnalysisTiming: String, CaseIterable, Identifiable {
    case off
    /// Extraction first at full speed, then the analysis: no disk contention.
    case afterExtraction
    /// Both read the takes at once: faster overall on SSD, slower on SD cards.
    case alongside

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off:             return "Off"
        case .afterExtraction: return "After extraction"
        case .alongside:       return "Alongside extraction"
        }
    }
}

enum AnalysisState: Equatable {
    case idle
    case queued
    case running(fraction: Double)
    case done(warnings: Int, report: URL)
    case failed(String)
}

/// A correlation group as edited in Settings: patterns kept as typed text, so a
/// trailing comma survives while typing. Parsed when the analysis starts.
struct GroupSetting: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var patterns: String

    static var defaults: [GroupSetting] {
        CorrelationGroup.defaults.map {
            GroupSetting(name: $0.name, patterns: $0.patterns.joined(separator: ", "))
        }
    }

    var group: CorrelationGroup {
        CorrelationGroup(name: name, patterns: CorrelationGroup.parsePatterns(patterns))
    }
}

/// Inputs of one analysis run, captured on the main actor.
struct AnalysisJob {
    let request: AnalysisRequest
    let outputDir: URL
    let prefix: String
    let title: String

    var reportURL: URL {
        outputDir.appendingPathComponent("\(prefix)diagnostics.html")
    }
}
