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

/// Generates the session for the extracted files and opens it. `onLaunched` runs once
/// the DAW has the session; `onError` gets the reason when it could not be built.
func openInDAW(
    _ daw: DAWInfo,
    dir: URL,
    duration: Double,
    sampleRate: Double,
    markers: [(time: Double, name: String)],
    colors: [String: TrackColor],
    onLaunched: @escaping () -> Void,
    onError: @escaping (String) -> Void
) {
    let (wavs, midiURL) = collectOutputFiles(in: dir)
    guard !wavs.isEmpty else { return }

    switch daw.mode {
    case .reaper:
        guard let rppURL = try? generateRPP(wavs: wavs.map { ($0, channelCount(of: $0)) },
                                            duration: duration, sampleRate: sampleRate,
                                            markers: markers, outputDir: dir, colors: colors)
        else { return }
        NSWorkspace.shared.open(rppURL)
        onLaunched()

    case .ardour:
        // Copying can take a while: off the main thread.
        Task.detached {
            do {
                let copies = try copyIntoArdourMedia(wavs, outputDir: dir)
                let ardourURL = try generateArdourSession(wavs: copies.map { ($0, channelCount(of: $0)) },
                                                          duration: duration, sampleRate: sampleRate,
                                                          markers: markers, outputDir: dir, colors: colors)
                await MainActor.run {
                    NSWorkspace.shared.open(ardourURL)
                    onLaunched()
                }
            } catch {
                let reason = "\(error)"
                await MainActor.run { onError(reason) }
            }
        }

    case .audacity:
        guard let lofURL = try? generateAudacityLOF(wavs: wavs.map { ($0, channelCount(of: $0)) },
                                                    duration: duration, sampleRate: sampleRate,
                                                    markers: markers, outputDir: dir)
        else { return }
        openLOFInAudacity(lofURL, appURL: daw.appURL, onOpened: onLaunched)

    case .openURLs:
        var urls = wavs
        if let mid = midiURL { urls.append(mid) }
        NSWorkspace.shared.open(
            urls,
            withApplicationAt: daw.appURL,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            guard error == nil else { return }
            DispatchQueue.main.async(execute: onLaunched)
        }
    }
}

// MARK: - SwiftUI button row

struct DAWButtonsView: View {
    let dir: URL
    let duration: Double
    let sampleRate: Double
    let markers: [(time: Double, name: String)]
    let colors: [String: TrackColor]
    /// The workflow ends once a DAW has the session.
    let onLaunched: () -> Void

    @State private var daws: [DAWInfo] = []
    @State private var ardourToConfirm: DAWInfo?
    @State private var copyBytes: UInt64 = 0
    @State private var conflicts = 0
    @State private var exporting = false
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 4) {
            if !daws.isEmpty {
                Text("Open in DAW")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(daws) { daw in
                        Button(daw.name) { open(daw) }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(exporting)
                    }
                }
            }
        }
        .onAppear { daws = installedDAWs() }
        .confirmationDialog("Open in Ardour",
                            isPresented: Binding(get: { ardourToConfirm != nil },
                                                 set: { if !$0 { ardourToConfirm = nil } }),
                            presenting: ardourToConfirm) { daw in
            if conflicts > 0 {
                Button("Replace and Open", role: .destructive) { replaceAndLaunch(daw) }
            } else {
                Button("Copy and Open") { launch(daw) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(ardourMessage)
        }
        .alert("Could not open the session",
               isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var ardourMessage: String {
        var lines: [String] = []
        if conflicts > 0 {
            lines.append("The output folder's \"interchange\" folder holds \(conflicts) item(s) "
                         + "that are not from this extraction. Replace deletes them.")
        }
        if copyBytes > 0 {
            let size = ByteCountFormatter.string(fromByteCount: Int64(copyBytes), countStyle: .file)
            lines.append("Ardour needs its own copy of the extracted files (\(size)), inside the "
                         + "output folder, to keep the session working if the folder moves.")
        }
        return lines.joined(separator: "\n\n")
    }

    /// Ardour opens a moved session only when it holds its own copy of the files: ask first.
    private func open(_ daw: DAWInfo) {
        guard daw.mode == .ardour else {
            launch(daw)
            return
        }

        let wavs = collectOutputFiles(in: dir).wavs
        conflicts = ardourMediaConflicts(wavs, outputDir: dir).count
        copyBytes = ardourCopyBytes(wavs, outputDir: dir)
        if conflicts == 0, copyBytes == 0 {
            launch(daw)
            return
        }

        ardourToConfirm = daw
    }

    private func replaceAndLaunch(_ daw: DAWInfo) {
        do {
            try removeArdourConflicts(collectOutputFiles(in: dir).wavs, outputDir: dir)
        } catch {
            exportError = "\(error)"
            return
        }

        launch(daw)
    }

    private func launch(_ daw: DAWInfo) {
        exporting = true
        openInDAW(daw, dir: dir, duration: duration, sampleRate: sampleRate,
                  markers: markers, colors: colors,
                  onLaunched: onLaunched,
                  onError: { reason in
                      exporting = false
                      exportError = reason
                  })
    }
}
