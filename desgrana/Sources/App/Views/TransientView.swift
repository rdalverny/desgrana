// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import SwiftUI
import DesgranaCore

/// The splitting / done / error states, shown in place of the drop zone.
struct TransientView: View {
    @EnvironmentObject private var vm: SplitViewModel

    var body: some View {
        ZStack {
            switch vm.state {
            case .splitting(let take, let total, let fraction):
                VStack(spacing: 12) {
                    ProgressView(value: fraction > 0 ? fraction : nil)
                        .progressViewStyle(.linear)
                        .frame(width: 280)
                    if total > 0 {
                        Text("Take \(take)/\(total) - \(Int(fraction * 100)) %")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Extracting \(vm.sessionName)…")
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel") { vm.cancelSplit() }
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                    AnalysisStatusView()
                        .padding(.top, 8)
                }

            case .done(_, let duration, let extractedMono, let extractedStereo, let silentMono, let silentStereo, let dir):
                VStack(spacing: 14) {
                    Spacer(minLength: 12)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                    Text("Extraction complete")
                        .font(.title2)
                    VStack(spacing: 2) {
                        Text(summary(mono: extractedMono, stereo: extractedStereo, duration: duration))
                        let silent = silentMono + silentStereo
                        if silent > 0 {
                            Text("\(silent) silent track\(silent == 1 ? "" : "s") skipped")
                        }
                    }
                    .foregroundStyle(.secondary)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.open(dir)
                        vm.quitWhenFinished()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 4)
                    DAWButtonsView(dir: dir,
                                  duration: duration,
                                  sampleRate: Double(vm.sessionInfo?.sampleRate ?? 48_000),
                                  markers: vm.lastMarkers,
                                  colors: vm.lastOutputColors,
                                  onLaunched: vm.quitWhenFinished)
                    HStack {
                        AnalysisStatusView()
                        Spacer()
                        Button("New session \u{203A}") { vm.reset() }
                            .buttonStyle(.link)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    Spacer(minLength: 12)
                }

            case .error(let msg):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.red)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button("Start over") { vm.reset() }
                        .font(.caption)
                }

            default:
                EmptyView()
            }
        }
    }
}

/// "7 tracks (2 stereo, 5 mono) · 43 min 33 s".
private func summary(mono: Int, stereo: Int, duration: Double) -> String {
    let tracks = mono + stereo
    var kinds: [String] = []
    if stereo > 0 {
        kinds.append("\(stereo) stereo")
    }
    if mono > 0 {
        kinds.append("\(mono) mono")
    }
    let detail = kinds.isEmpty ? "" : " (\(kinds.joined(separator: ", ")))"
    return "\(tracks) track\(tracks == 1 ? "" : "s")\(detail) · \(formatDuration(duration))"
}

/// Progress, then outcome, of the recording analysis. Empty when it is off.
private struct AnalysisStatusView: View {
    @EnvironmentObject private var vm: SplitViewModel

    var body: some View {
        switch vm.analysis {
        case .idle:
            EmptyView()

        case .queued:
            Text("Analysis starts after extraction")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .running(let fraction):
            VStack(spacing: 6) {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 280)
                Text("Analyzing recording - \(Int(fraction * 100)) %")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

        case .done(let warnings, let report):
            Button {
                NSWorkspace.shared.open(report)
            } label: {
                Text((warnings == 0 ? "Diagnostics: all OK" : "Diagnostics: \(warnings) warning\(warnings == 1 ? "" : "s")")
                     + " \u{203A}")
            }
            .buttonStyle(.link)
            .help("Open the diagnostics report")

        case .failed(let message):
            Text("Analysis failed: \(message)")
                .font(.caption)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }
}
