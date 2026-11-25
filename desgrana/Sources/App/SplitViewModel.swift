// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import Combine
import SwiftUI
import DesgranaCore

// MARK: - State

enum SplitState: Equatable {
    case idle
    case ready(URL)
    case splitting(take: Int, totalTakes: Int, fraction: Double)
    case done(
        channelCount: Int, duration: Double,
        extractedMono: Int, extractedStereo: Int,
        silentMono: Int, silentStereo: Int,
        outputDir: URL
    )
    case error(String)
}

// MARK: - Output row model

struct OutputRow: Identifiable {
    let id: Int  // left channel (or channel number for mono)
    let chLabel: String
    let nameLabel: String
    let color: TrackColor?
    enum Kind { case stereo(left: Int), monoLinkable(ch: Int), monoLinkablePrev(ch: Int), mono }
    let kind: Kind
}

// MARK: - ViewModel

@MainActor
class SplitViewModel: ObservableObject {
    /// The loaded recording session — single source of truth for all domain state.
    /// Parsing, stereo-pair derivation and progress offsets live in `Session` (Core),
    /// shared verbatim with the C bridge (Qt). This view model only adds UI/platform
    /// concerns: the state machine, preference persistence, and the split task.
    @Published var session = Session()
    @Published var state: SplitState = .idle
    @Published var customOutputDir: URL?
    /// Folder name typed by the user; nil follows the session name. Reset per session.
    @Published var customFolderName: String?
    @Published var shortFilenames: Bool = true
    /// When on, a machine-readable `<prefix>report.json` is written into the output
    /// folder after each extraction. Off by default (nothing is emitted).
    @Published var writeReport: Bool = false
    @Published private(set) var lastMarkers: [(time: Double, name: String)] = []
    /// Output file name to snap color, for the DAW sessions.
    @Published private(set) var lastOutputColors: [String: TrackColor] = [:]
    private var cancellables = Set<AnyCancellable>()

    init() {
        shortFilenames = UserDefaults.standard.object(forKey: "shortFilenames") as? Bool ?? true
        writeReport = UserDefaults.standard.object(forKey: "writeReport") as? Bool ?? false
        if let path = UserDefaults.standard.string(forKey: "outputDirPath") {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) { customOutputDir = url }
        }
        $shortFilenames
            .sink { UserDefaults.standard.set($0, forKey: "shortFilenames") }
            .store(in: &cancellables)
        $writeReport
            .sink { UserDefaults.standard.set($0, forKey: "writeReport") }
            .store(in: &cancellables)
        $customOutputDir
            .sink { UserDefaults.standard.set($0?.path, forKey: "outputDirPath") }
            .store(in: &cancellables)
    }

    // MARK: - Forwarding accessors (keep the view API stable; `session` is the truth)

    var sessionInfo: SessionInfo? { session.sessionInfo }
    var snapInfo: SnapInfo? { session.snapInfo }
    var snapName: String? { session.snapName }
    var suggestedSnapURL: URL? { session.suggestedSnapURL }
    var wavFiles: [URL] { session.takes }
    var resolvedTakes: [URL] { session.takes }
    var inferredChannels: Int? { session.inferredChannels }
    var fallbackChannelNames: [Int: String] { session.fallbackChannelNames }
    var effectivePairs: [StereoPair] { session.effectivePairs }
    var effectiveChannelNames: [Int: String] { session.effectiveChannelNames }
    var channelColors: [Int: TrackColor] { session.channelColors }
    var isCustomized: Bool { session.isCustomized }

    var sessionName: String {
        get { session.sessionName }
        set { session.sessionName = newValue }
    }

    func unlinkPair(left: Int) { session.unlinkPair(left: left) }
    func linkChannels(_ left: Int, _ right: Int) { session.linkChannels(left, right) }
    func resetPairs() { session.resetPairs() }

    var outputParent: URL {
        customOutputDir ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
    }

    func folderName(for sessionDir: URL) -> String {
        if let custom = customFolderName, !sessionFolderName(custom).isEmpty {
            return sessionFolderName(custom)
        }
        return sessionFolderName(sessionName.isEmpty ? sessionDir.lastPathComponent : sessionName)
    }

    func outputDir(for sessionDir: URL) -> URL {
        outputParent.appendingPathComponent(folderName(for: sessionDir))
    }

    // MARK: - Loading

    func loadSession(url: URL) {
        customFolderName = nil
        switch Session.load(input: url) {
        case .ambiguous:
            session = Session()
            lastMarkers = []
            lastOutputColors = [:]
            state = .error("This folder contains several WAV files. Drop a single file, or a session folder.")
        case .empty:
            session = Session()
            lastMarkers = []
            lastOutputColors = [:]
            state = .error("No WAV takes found in this directory.")
        case .ok(let loaded, let dir):
            session = loaded
            lastMarkers = []
            lastOutputColors = [:]
            state = .ready(dir)
        }
    }

    func loadSnap(url: URL) {
        session.loadSnap(url: url)
    }

    /// Dismisses a nearby-snapshot suggestion without applying it.
    func ignoreSuggestion() { session.suggestedSnapURL = nil }

    // MARK: - Splitting

    /// Applies a progress tick only while a split is still running. Progress callbacks hop
    /// to the main actor as independent tasks, so a late tick can otherwise land after the
    /// final `.done`/`.error` and revert the UI to `.splitting` — guard against that here.
    private func applyProgress(take: Int, totalTakes: Int, fraction: Double) {
        guard case .splitting = state else { return }
        state = .splitting(take: take, totalTakes: totalTakes, fraction: fraction)
    }

    func split(sessionDir: URL) {
        let outputDir = self.outputDir(for: sessionDir)

        let pfx: String
        if shortFilenames {
            pfx = ""
        } else {
            let name = sessionName.isEmpty ? sessionDir.lastPathComponent : sessionName
            pfx = name.replacingOccurrences(of: " ", with: "_") + "_"
        }

        let info      = session.sessionInfo
        let pairs     = session.effectivePairs
        let names     = session.effectiveChannelNames
        let shortNames = shortFilenames
        let pairedChs = Set(pairs.flatMap { [$0.left, $0.right] })

        state = .splitting(take: 0, totalTakes: 0, fraction: 0)

        let totalFrames = Double(info?.totalLength ?? 0)
        // framesBeforeTake[N] = total frames already processed before take N starts (1-based).
        let framesBeforeTake = session.frameOffsetsBeforeTakes()

        let capturedTakes = session.takes
        let fallbackCh = session.inferredChannels
        let capturedSession = session
        let shouldWriteReport = writeReport
        Task.detached { [weak self] in
            do {
                let result = try splitSession(
                    sessionDir: sessionDir,
                    outputDir: outputDir,
                    prefix: pfx,
                    stereoPairs: pairs,
                    channelNames: names,
                    useShortFilenames: shortNames,
                    takes: capturedTakes,
                    markers: info?.markerSamples ?? [],
                    progress: { take, total, framesInTake in
                        let before = framesBeforeTake[take] ?? 0
                        let fraction = totalFrames > 0
                            ? min((before + Double(framesInTake)) / totalFrames, 1.0)
                            : 0
                        Task { @MainActor in
                            self?.applyProgress(take: take, totalTakes: total, fraction: fraction)
                        }
                    }
                )

                // iXML track names, bext and cue (markers) are embedded before `data`
                // at file creation by splitSession.
                if let info, !info.markerSamples.isEmpty {
                    exportMarkers(info, to: outputDir, prefix: pfx)
                    exportMIDIMarkers(info, to: outputDir, prefix: pfx)
                }

                // Optional machine-readable report (off by default), written alongside the WAVs.
                if shouldWriteReport {
                    let report = buildExtractionReport(
                        session: capturedSession, sessionDir: sessionDir,
                        outputDir: outputDir, prefix: pfx, shortNames: shortNames,
                        isSingleFile: false, pairs: pairs, channelNames: names,
                        result: result, format: result.sourceFormat)
                    try? report.jsonString().write(
                        to: outputDir.appendingPathComponent("\(pfx)report.json"),
                        atomically: true, encoding: .utf8)
                }

                let totalCh = info?.numChannels ?? fallbackCh ?? 0
                let channelCount = totalCh
                let duration = info?.totalDuration
                    ?? (result.sampleRate > 0 ? Double(result.totalFrames) / result.sampleRate : 0)
                let extractedMono = result.keptMono
                let extractedStereo = result.keptStereo
                let silentStereo = pairs.count - extractedStereo
                let monoTrackCount = max(totalCh - pairedChs.count, 0)
                let silentMono = monoTrackCount - extractedMono

                let markerList: [(time: Double, name: String)] = (info?.markerSamples ?? [])
                    .enumerated()
                    .map { i, s in (time: Double(s) / Double(info?.sampleRate ?? 48_000), name: "Marker \(i + 1)") }

                let outputColors = capturedSession.outputColors(result.outputs)

                await MainActor.run { [weak self] in
                    self?.lastMarkers = markerList
                    self?.lastOutputColors = outputColors
                    self?.state = .done(
                        channelCount: channelCount,
                        duration: duration,
                        extractedMono: extractedMono,
                        extractedStereo: extractedStereo,
                        silentMono: silentMono,
                        silentStereo: silentStereo,
                        outputDir: outputDir
                    )
                }
            } catch {
                let msg = "\(error)"
                await MainActor.run { [weak self] in
                    self?.state = .error(msg)
                }
            }
        }
    }

    func reset() {
        customFolderName = nil
        session = Session()
        state = .idle
        lastMarkers = []
        lastOutputColors = [:]
    }
}
