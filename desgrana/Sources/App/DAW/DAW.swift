// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import AppKit
import DesgranaCore
import Foundation
import SwiftUI

// MARK: - DAW detection

struct DAWInfo: Identifiable {
    let name: String
    let appURL: URL
    enum OpenMode { case reaper, openURLs, ardour, audacity }
    let mode: OpenMode
    var id: String { name }
}

func installedDAWs() -> [DAWInfo] {
    [installedLogicPro(), installedReaper(), installedArdour(), installedAudacity()]
        .compactMap { $0 }
}

// MARK: - Output file collection

func channelCount(of wav: URL) -> Int {
    // Parse the RIFF header directly (RF64-aware) rather than AVAudioFile, which can
    // refuse RF64 outputs (>4 GB) and would silently report a stereo file as mono.
    probeWavHeader(at: wav)?.channels ?? 1
}

func collectOutputFiles(in dir: URL) -> (wavs: [URL], midiURL: URL?) {
    let contents = (try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil)) ?? []
    let wavs = contents
        .filter { $0.pathExtension.lowercased() == "wav" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    let midi = contents.first { $0.pathExtension.lowercased() == "mid" }
    return (wavs, midi)
}

// MARK: - Open in DAW

func openInDAW(
    _ daw: DAWInfo,
    dir: URL,
    duration: Double,
    sampleRate: Double,
    markers: [(time: Double, name: String)],
    colors: [String: TrackColor]
) {
    switch daw.mode {
    case .reaper:
        let (wavs, _) = collectOutputFiles(in: dir)
        guard !wavs.isEmpty,
              let rppURL = try? generateRPP(wavs: wavs.map { ($0, channelCount(of: $0)) },
                                            duration: duration, sampleRate: sampleRate,
                                            markers: markers, outputDir: dir, colors: colors)
        else { return }
        NSWorkspace.shared.open(rppURL)

    case .ardour:
        let (wavs, _) = collectOutputFiles(in: dir)
        guard !wavs.isEmpty,
              let ardourURL = try? generateArdourSession(wavs: wavs.map { ($0, channelCount(of: $0)) },
                                                        duration: duration, sampleRate: sampleRate,
                                                        markers: markers, outputDir: dir, colors: colors)
        else { return }
        NSWorkspace.shared.open(ardourURL)

    case .audacity:
        let (wavs, _) = collectOutputFiles(in: dir)
        guard !wavs.isEmpty,
              let lofURL = try? generateAudacityLOF(wavs: wavs.map { ($0, channelCount(of: $0)) },
                                                    duration: duration, sampleRate: sampleRate,
                                                    markers: markers, outputDir: dir)
        else { return }
        openLOFInAudacity(lofURL, appURL: daw.appURL)

    case .openURLs:
        let (wavs, midiURL) = collectOutputFiles(in: dir)
        var urls = wavs
        if let mid = midiURL { urls.append(mid) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.open(
            urls,
            withApplicationAt: daw.appURL,
            configuration: NSWorkspace.OpenConfiguration(),
            completionHandler: nil
        )
    }
}

// MARK: - SwiftUI button row

struct DAWButtonsView: View {
    let dir: URL
    let duration: Double
    let sampleRate: Double
    let markers: [(time: Double, name: String)]
    let colors: [String: TrackColor]

    @State private var daws: [DAWInfo] = []

    var body: some View {
        VStack(spacing: 4) {
            if !daws.isEmpty {
                Text("Open in DAW")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(daws) { daw in
                        Button(daw.name) {
                            openInDAW(daw, dir: dir, duration: duration, sampleRate: sampleRate,
                                      markers: markers, colors: colors)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }
            }
        }
        .onAppear { daws = installedDAWs() }
    }
}
