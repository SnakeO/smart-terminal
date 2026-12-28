import SwiftUI
import SmartTerminalCore

/// Picks how a session shows its group in the All Sessions list. The sidebar re-lays live.
struct GroupMarkerSettings: View {
    @State private var store = GroupMarkerStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Group marker").font(.system(size: 15, weight: .semibold))
                Text("How each session shows which group it's in, in the All Sessions list.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(GroupMarkerStyle.allCases, id: \.self) { s in
                    MarkerCard(style: s, selected: store.style == s) { store.style = s }
                }
            }
        }
    }
}

private struct MarkerCard: View {
    let style: GroupMarkerStyle
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                MarkerPreview(style: style).frame(height: 56).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 1) {
                    Text(style.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
                    Text(style.blurb).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11).fill(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(hovering ? 0.12 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(hovering ? 0.38 : 0.18), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A small schematic of the style: two tiles, optionally with a left bar, header, or box.
private struct MarkerPreview: View {
    let style: GroupMarkerStyle
    private let accent = Color(red: 0.49, green: 0.9, blue: 0.53)

    var body: some View {
        switch style {
        case .bar, .none:
            tiles(bar: style == .bar)
        case .headers:
            VStack(alignment: .leading, spacing: 5) { header; tiles(bar: false) }
        case .box:
            VStack(alignment: .leading, spacing: 5) { header; tiles(bar: false) }
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.5), lineWidth: 1))
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Circle().fill(accent).frame(width: 6, height: 6)
            RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.45)).frame(width: 30, height: 4)
        }
    }

    private func tiles(bar: Bool) -> some View {
        VStack(spacing: 5) { tile(bar: bar); tile(bar: bar) }
    }

    private func tile(bar: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)).frame(height: 15)
            .overlay(alignment: .leading) {
                if bar { RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 3).padding(.vertical, 2.5) }
            }
    }
}
