// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Foundation

/// A set of channels expected to pick up the same source (drum kit, vocal mics),
/// selected by channel-name patterns.
public struct CorrelationGroup: Codable, Equatable {
    public var name: String
    /// Lowercase. One word matches the start of any word of the channel name
    /// ("sn" matches "SN TOP" and "Snare"); several words match a phrase.
    public var patterns: [String]

    public init(name: String, patterns: [String]) {
        self.name = name
        self.patterns = patterns
    }

    public static let defaults: [CorrelationGroup] = [
        CorrelationGroup(name: "Drums", patterns: [
            "kick", "kik", "bd", "bass drum", "snare", "sn", "sd", "tom", "ft",
            "oh", "overhead", "hh", "hat", "hihat", "ride", "crash", "room"
        ]),
        CorrelationGroup(name: "Vocals", patterns: [
            "vox", "voc", "voice", "voix", "chant", "bv", "choir"
        ])
    ]

    /// "kick, SN ,, oh" -> ["kick", "sn", "oh"].
    public static func parsePatterns(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// 1-indexed channels whose name matches one of the patterns.
    public func channels(names: [Int: String]) -> [Int] {
        names.compactMap { ch, name in matches(name) ? ch : nil }.sorted()
    }

    func matches(_ name: String) -> Bool {
        matchedPattern(name) != nil
    }

    /// First pattern matching the name: two channels matching the same one
    /// ("kick" for "Kick In" and "Kick Out") are taken as the same source.
    func matchedPattern(_ name: String) -> String? {
        let words = name.lowercased()
            .split { !$0.isLetter }
            .map(String.init)
        let phrase = words.joined(separator: " ")

        return patterns.first { pattern in
            pattern.contains(" ")
                ? phrase.contains(pattern)
                : words.contains { $0.hasPrefix(pattern) }
        }
    }
}

/// A group bound to the channels of one session.
public struct ResolvedGroup: Codable, Equatable {
    public var name: String
    public var channels: [Int]  // 1-indexed
    /// Channel to the pattern it matched. Empty for a hand-picked group, whose
    /// channels are all taken as the same source.
    public var sources: [Int: String]

    public init(name: String, channels: [Int], sources: [Int: String] = [:]) {
        self.name = name
        self.channels = channels
        self.sources = sources
    }

    func sameSource(_ a: Int, _ b: Int) -> Bool {
        guard !sources.isEmpty else { return true }
        guard let pa = sources[a], let pb = sources[b] else { return false }
        return pa == pb
    }

    /// Groups with at least two matching channels.
    public static func resolve(_ groups: [CorrelationGroup], names: [Int: String]) -> [ResolvedGroup] {
        groups.compactMap { group in
            let channels = group.channels(names: names)
            guard channels.count >= 2 else { return nil }

            var sources: [Int: String] = [:]
            for ch in channels {
                sources[ch] = group.matchedPattern(names[ch] ?? "")
            }
            return ResolvedGroup(name: group.name, channels: channels, sources: sources)
        }
    }
}
