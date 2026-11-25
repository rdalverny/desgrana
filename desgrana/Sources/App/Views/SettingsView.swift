// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import SwiftUI
import DesgranaCore

struct SettingsView: View {
    @EnvironmentObject private var vm: SplitViewModel
    @AppStorage(updateCheckEnabledKey) private var updateEnabled: Bool = UpdateCheck.defaultEnabled
    @AppStorage(updateCheckIntervalKey) private var updateIntervalDays: Int = UpdateCheck.defaultIntervalDays

    var body: some View {
        Form {
            Section {
                Toggle("Use short filenames", isOn: $vm.shortFilenames)
                Text(vm.shortFilenames
                    ? "Channel name only: KICK.wav, ch01.wav"
                    : "Session prefix: MyShow_KICK.wav, MyShow_ch01.wav")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Write JSON report", isOn: $vm.writeReport)
                Text("Saves report.json in the output folder: formats, takes, chosen "
                    + "extractions, markers and skipped tracks (for tools and AI agents).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            analysisSection
            if vm.analysisTiming != .off {
                groupsSection
            }
            Section {
                LabeledContent("Save sessions to") {
                    Text(vm.customOutputDir?.path ?? "~/Desktop")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack {
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        panel.title = "Choose where to create session folders"
                        panel.prompt = "Choose"
                        if panel.runModal() == .OK { vm.customOutputDir = panel.url }
                    }
                    if vm.customOutputDir != nil {
                        Button("Reset to default") { vm.customOutputDir = nil }
                    }
                }
            }

            Section {
                Toggle("Check for updates automatically", isOn: $updateEnabled)
                if updateEnabled {
                    Picker("Every", selection: $updateIntervalDays) {
                        Text("Week").tag(7)
                        Text("Month").tag(30)
                        Text("6 months").tag(180)
                    }
                    .pickerStyle(.menu)
                }
            }
            Section {
                HStack {
                    Spacer()
                    Button("Reset to defaults") {
                        vm.shortFilenames = true
                        vm.writeReport = false
                        vm.analysisTiming = .off
                        vm.correlationGroups = GroupSetting.defaults
                        vm.customOutputDir = nil
                        updateEnabled = true
                        updateIntervalDays = 30
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }

    private var analysisSection: some View {
        Section {
            Picker("Analyze recording", selection: $vm.analysisTiming) {
                ForEach(AnalysisTiming.allCases) { timing in
                    Text(timing.label).tag(timing)
                }
            }
            Text(analysisCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var analysisCaption: String {
        switch vm.analysisTiming {
        case .off:
            return "No diagnostics."
        case .afterExtraction:
            return "Reads the takes again once the extraction is done, and saves diagnostics.html "
                + "(clipping, levels, dropouts, hum, stereo and group correlation)."
        case .alongside:
            return "Reads the takes during the extraction: faster on SSD, slower on SD cards or USB "
                + "drives. Saves diagnostics.html."
        }
    }

    private var groupsSection: some View {
        Section {
            ForEach($vm.correlationGroups) { $group in
                HStack(alignment: .firstTextBaseline) {
                    TextField("Group", text: $group.name)
                        .frame(width: 90)
                    TextField("Name patterns", text: $group.patterns)
                    Button {
                        vm.correlationGroups.removeAll { $0.id == group.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
                .labelsHidden()
            }
            HStack {
                Button("Add group") {
                    vm.correlationGroups.append(GroupSetting(name: "", patterns: ""))
                }
                Spacer()
                Button("Restore default groups") {
                    vm.correlationGroups = GroupSetting.defaults
                }
            }
        } header: {
            Text("Correlation groups")
        } footer: {
            Text("Channels whose name starts a word with a pattern are compared pairwise "
                + "for delay and polarity: \"sn\" matches \"SN TOP\" and \"Snare Bot\".")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
