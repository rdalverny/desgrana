// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import DesgranaCore

struct RowCursorModifier: ViewModifier {
    let kind: OutputRow.Kind
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(pointerStyle15)
        } else {
            content
        }
    }
    @available(macOS 15, *)
    private var pointerStyle15: PointerStyle {
        switch kind {
        case .stereo:                          return .columnResize
        case .monoLinkable, .monoLinkablePrev: return .link
        case .mono:                            return .default
        }
    }
}

struct TrackListView: View {
    @EnvironmentObject private var vm: SplitViewModel
    @State private var hoveredGroupIDs: Set<Int> = []

    private static let visibleRows = 10
    private static let rowPadding: CGFloat = 2
    private static let listInset: CGFloat = 6

    private static var maxListHeight: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .body)
        let line = NSLayoutManager().defaultLineHeight(for: font)
        return CGFloat(visibleRows) * (line + 2 * rowPadding) + 2 * listInset
    }

    private func buildRows() -> [OutputRow] {
        let pairs          = vm.effectivePairs
        let names          = vm.effectiveChannelNames
        let colors         = vm.channelColors
        let total          = vm.sessionInfo?.numChannels ?? vm.inferredChannels ?? 0
        let pairedChannels = Set(pairs.flatMap { [$0.left, $0.right] })
        var rows: [OutputRow] = []

        for pair in pairs {
            let nameStr = stereoDisplayName(left: names[pair.left] ?? "", right: names[pair.right] ?? "")
            rows.append(OutputRow(
                id: pair.left,
                chLabel: "ch \(pair.left)–\(pair.right)",
                nameLabel: nameStr,
                color: colors[pair.left],
                kind: .stereo(left: pair.left)
            ))
        }
        if total > 0 {
            for ch in 1...total where !pairedChannels.contains(ch) {
                let nextFree = ch + 1 <= total && !pairedChannels.contains(ch + 1)
                let prevFree = ch - 1 >= 1 && !pairedChannels.contains(ch - 1)
                let kind: OutputRow.Kind = nextFree ? .monoLinkable(ch: ch)
                    : prevFree ? .monoLinkablePrev(ch: ch)
                    : .mono
                rows.append(OutputRow(
                    id: ch,
                    chLabel: "ch \(ch)",
                    nameLabel: names[ch] ?? "",
                    color: colors[ch],
                    kind: kind
                ))
            }
        }
        return rows.sorted { $0.id < $1.id }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Color.clear.frame(height: Self.listInset)
                ForEach(buildRows()) { row in
                    HStack(alignment: .center, spacing: 8) {
                        TrackDots(row: row)
                        Text(row.nameLabel.isEmpty ? row.chLabel : row.nameLabel)
                            .foregroundStyle(row.nameLabel.isEmpty ? .tertiary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if case .stereo = row.kind {
                            Text("stereo").foregroundStyle(.secondary)
                        }
                        Text(row.chLabel)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .frame(width: 64, alignment: .trailing)
                    }
                    .font(.body)
                    .padding(.vertical, Self.rowPadding)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(hoveredGroupIDs.contains(row.id) ? Color.primary.opacity(0.06) : Color.clear)
                            .padding(.leading, -4)
                            .padding(.trailing, -4)
                    )
                    .modifier(RowCursorModifier(kind: row.kind))
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        switch row.kind {
                        case .stereo(let left): vm.unlinkPair(left: left)
                        case .monoLinkable(let ch): vm.linkChannels(ch, ch + 1)
                        case .monoLinkablePrev(let ch): vm.linkChannels(ch - 1, ch)
                        case .mono: break
                        }
                    }
                    .onHover { hovered in
                        guard hovered else { return }
                        switch row.kind {
                        case .stereo:
                            hoveredGroupIDs = [row.id]
                        case .monoLinkable(let ch):
                            hoveredGroupIDs = [ch, ch + 1]
                        case .monoLinkablePrev(let ch):
                            hoveredGroupIDs = [ch - 1, ch]
                        case .mono:
                            hoveredGroupIDs = []
                        }
                    }
                    .help({
                        switch row.kind {
                        case .stereo: return "Click to split into two mono channels"
                        case .monoLinkable(let ch): return "Click to pair with ch \(ch + 1) as stereo"
                        case .monoLinkablePrev(let ch): return "Click to pair with ch \(ch - 1) as stereo"
                        case .mono: return ""
                        }
                    }())
                }
                Color.clear.frame(height: Self.listInset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { if !$0 { hoveredGroupIDs = [] } }
        }
        .frame(maxHeight: Self.maxListHeight)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.06),
                    .init(color: .black, location: 0.94),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

/// One dot per channel: two for a stereo pair. Right-aligned against the name.
private struct TrackDots: View {
    let row: OutputRow

    private static let size: CGFloat = 9
    private static let spacing: CGFloat = -2
    /// Room for two dots, so names line up whatever the row kind.
    private static let width = size * 2 + spacing

    private var isStereo: Bool {
        if case .stereo = row.kind {
            return true
        }
        return false
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(0 ..< (isStereo ? 2 : 1), id: \.self) { _ in
                Circle()
                    .fill(row.color.map(Color.init) ?? Color.secondary.opacity(0.3))
                    .frame(width: Self.size, height: Self.size)
            }
        }
        .frame(width: Self.width, alignment: .trailing)
        .padding(.leading, 3)
        .help(isStereo ? "stereo" : "mono")
    }
}

private extension Color {
    private static let componentMax = Double(UInt8.max)

    init(_ track: TrackColor) {
        self.init(.sRGB,
                  red: Double(track.red) / Self.componentMax,
                  green: Double(track.green) / Self.componentMax,
                  blue: Double(track.blue) / Self.componentMax)
    }
}
