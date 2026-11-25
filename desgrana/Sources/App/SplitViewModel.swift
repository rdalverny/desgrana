// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import AppKit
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
    /// The loaded recording session - single source of truth for all domain state.
    /// Parsing, stereo-pair derivation and progress offsets live in `Session` (Core),
    /// shared verbatim with the C bridge (Qt). This view model only adds UI/platform
    /// concerns: the state machine, preference persistence, and the split task.
    @Published var session = Session()
    @Published var state: SplitState = .idle
    /// Parent folder chosen by the user; extraction goes into `<parent>/<folder name>`.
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
    @Published var analysisTiming: AnalysisTiming = .off
    @Published var correlationGroups: [GroupSetting] = GroupSetting.defaults
    @Published private(set) var analysis: AnalysisState = .idle
    private var analysisTask: Task<Diagnostics?, Never>?
    /// The extraction task, which goes on with the analysis and the report after `.done`.
    private var finishing: Task<Void, Never>?
    /// Identifies the current run, so ticks from a cancelled one are ignored.
    private var analysisRun = UUID()
    private var cancellables = Set<AnyCancellable>()

    private enum Key {
        static let analysisTiming = "analysisTiming"
        static let correlationGroups = "correlationGroups"
    }

    /// Minimum progress step forwarded to the UI, to limit main-actor hops.
    private static let analysisProgressStep = 0.005

    init() {
        shortFilenames = UserDefaults.standard.object(forKey: "shortFilenames") as? Bool ?? true
        writeReport = UserDefaults.standard.object(forKey: "writeReport") as? Bool ?? false
        if let raw = UserDefaults.standard.string(forKey: Key.analysisTiming),
           let timing = AnalysisTiming(rawValue: raw) {
            analysisTiming = timing
        }
        if let data = UserDefaults.standard.data(forKey: Key.correlationGroups),
           let groups = try? JSONDecoder().decode([GroupSetting].self, from: data) {
            correlationGroups = groups
        }
        $analysisTiming
            .sink { UserDefaults.standard.set($0.rawValue, forKey: Key.analysisTiming) }
            .store(in: &cancellables)
        $correlationGroups
            .sink { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: Key.correlationGroups) }
            .store(in: &cancellables)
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
        cancelAnalysis()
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
    /// final `.done`/`.error` and revert the UI to `.splitting` - guard against that here.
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

        let timing = analysisTiming
        let job = analysisJob(sessionDir: sessionDir, outputDir: outputDir, prefix: pfx)
        cancelAnalysis()
        let run = analysisRun
        var alongside: Task<Diagnostics?, Never>?
        switch timing {
        case .off:
            break
        case .afterExtraction:
            analysis = .queued
        case .alongside:
            alongside = startAnalysis(job, run: run)
        }

        finishing = Task.detached { [weak self] in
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
                    isCancelled: { Task.isCancelled },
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

                // Optional machine-readable report (off by default), written alongside the WAVs
                // once, after the analysis when there is one.
                let reportURL = outputDir.appendingPathComponent("\(pfx)report.json")
                var report: ExtractionReport?
                if shouldWriteReport {
                    report = buildExtractionReport(
                        session: capturedSession, sessionDir: sessionDir,
                        outputDir: outputDir, prefix: pfx, shortNames: shortNames,
                        isSingleFile: false, pairs: pairs, channelNames: names,
                        result: result, format: result.sourceFormat)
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

                var analysisTask = alongside
                if timing == .afterExtraction {
                    analysisTask = await self?.startAnalysis(job, run: run) ?? nil
                }
                guard var report else { return }
                if let analysisTask {
                    report.diagnostics = await analysisTask.value
                }
                try? report.jsonString().write(to: reportURL, atomically: true, encoding: .utf8)
            } catch {
                // A cancelled extraction returns to the ready screen.
                let next: SplitState = error is CancellationError ? .ready(sessionDir) : .error("\(error)")
                await MainActor.run { [weak self] in
                    self?.cancelAnalysis()
                    self?.state = next
                }
            }
        }
    }

    var isSplitting: Bool {
        if case .splitting = state { return true }
        return false
    }

    /// Stops a running extraction; it removes the files it wrote.
    func cancelSplit() {
        guard isSplitting else {
            return
        }

        finishing?.cancel()
    }

    /// Before quitting: a running extraction is cancelled and its files removed first.
    func cancelSplitAndWait() async {
        guard isSplitting else {
            return
        }

        finishing?.cancel()
        await finishing?.value
    }

    /// Quits once the extraction's remaining work (analysis, report) is written: the
    /// user has moved on to the folder or a DAW.
    func quitWhenFinished() {
        let pending = finishing
        Task {
            await pending?.value
            NSApplication.shared.terminate(nil)
        }
    }

    func reset() {
        cancelAnalysis()
        customFolderName = nil
        session = Session()
        state = .idle
        lastMarkers = []
        lastOutputColors = [:]
    }

    // MARK: - Analysis

    private func analysisJob(sessionDir: URL, outputDir: URL, prefix: String) -> AnalysisJob {
        let names = session.effectiveChannelNames
        let request = AnalysisRequest(
            takes: session.takes,
            stereoPairs: session.effectivePairs,
            channelNames: names,
            groups: ResolvedGroup.resolve(correlationGroups.map(\.group), names: names),
            expectedTakeFrames: session.sessionInfo?.takeFrames,
            markers: (session.sessionInfo?.markerSamples ?? []).map(Int.init))
        let title = sessionName.isEmpty ? sessionDir.lastPathComponent : sessionName
        return AnalysisJob(request: request, outputDir: outputDir, prefix: prefix, title: title)
    }

    /// Runs the analysis off the main actor and writes the HTML report. Returns nil
    /// when the run failed or was cancelled.
    private func startAnalysis(_ job: AnalysisJob, run: UUID) -> Task<Diagnostics?, Never>? {
        guard run == analysisRun else { return nil }

        analysis = .running(fraction: 0)
        let step = Self.analysisProgressStep
        let task = Task.detached { [weak self] () -> Diagnostics? in
            do {
                var sent = 0.0
                let diagnostics = try analyzeSession(job.request) { fraction in
                    guard fraction - sent >= step else { return }
                    sent = fraction
                    Task { @MainActor in self?.applyAnalysis(.running(fraction: fraction), run: run) }
                }

                try FileManager.default.createDirectory(at: job.outputDir, withIntermediateDirectories: true)
                try renderDiagnosticsHTML(diagnostics, title: job.title)
                    .write(to: job.reportURL, atomically: true, encoding: .utf8)
                await MainActor.run { [weak self] in
                    self?.applyAnalysis(.done(warnings: diagnostics.warningCount, report: job.reportURL), run: run)
                }
                return diagnostics
            } catch is CancellationError {
                return nil
            } catch {
                let msg = "\(error)"
                await MainActor.run { [weak self] in self?.applyAnalysis(.failed(msg), run: run) }
                return nil
            }
        }
        analysisTask = task
        return task
    }

    /// Ignores ticks from a cancelled run, and late progress after the end.
    private func applyAnalysis(_ next: AnalysisState, run: UUID) {
        guard run == analysisRun else { return }
        if case .running = next, case .done = analysis { return }
        if case .running = next, case .failed = analysis { return }
        analysis = next
    }

    private func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        analysisRun = UUID()
        analysis = .idle
    }
}
