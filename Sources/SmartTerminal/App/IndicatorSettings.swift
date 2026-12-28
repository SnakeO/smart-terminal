import SwiftUI
import SmartTerminalCore

/// Settings UI for the selected + needs-attention tile styles: a preview color, then a grid of
/// live previews for each option that you click to choose. Each preview is the real tile
/// rendering (MiniTile), so what you pick is what the sidebar shows.
struct IndicatorSettings: View {
    @State private var store = IndicatorStore.shared
    @State private var previewColor = Color(red: 0.88, green: 0.64, blue: 0.35)

    private let swatches: [Color] = [
        Color(red: 0.88, green: 0.64, blue: 0.35), Color(red: 0.30, green: 0.74, blue: 0.70),
        Color(red: 0.40, green: 0.60, blue: 0.95), Color(red: 0.86, green: 0.44, blue: 0.70),
        Color(red: 0.52, green: 0.78, blue: 0.40), Color(red: 0.62, green: 0.62, blue: 0.68),
    ]
    private let cols = [GridItem(.adaptive(minimum: 212), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Text("Preview color").font(.system(size: 13))
                ColorPicker("", selection: $previewColor, supportsOpacity: false).labelsHidden()
                ForEach(Array(swatches.enumerated()), id: \.offset) { _, c in
                    Button { previewColor = c } label: {
                        Circle().fill(c).frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                Text("previews only").font(.caption).foregroundStyle(.tertiary)
            }

            section("Selected session", "How the active tile is marked — click one. The first is for comparison.") {
                LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
                    RefCell(label: "Not selected") { MiniTile(color: previewColor) }
                    ForEach(SelectionStyle.allCases, id: \.self) { s in
                        StyleCell(title: s.title, blurb: s.blurb, selected: store.selection == s) { store.selection = s } preview: {
                            MiniTile(color: previewColor, selection: s)
                        }
                    }
                }
            }

            section("Needs attention", "How a waiting session calls you — click one. Previews animate live.") {
                LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
                    RefCell(label: "Calm (no alert)") { MiniTile(color: previewColor) }
                    ForEach(AttentionStyle.allCases, id: \.self) { s in
                        StyleCell(title: s.title, blurb: s.blurb, selected: store.attention == s) { store.attention = s } preview: {
                            MiniTile(color: previewColor, attention: s)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ subtitle: String, @ViewBuilder _ body: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            body()
        }
    }
}

private struct StyleCell<Preview: View>: View {
    let title: String, blurb: String, selected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                preview.frame(maxWidth: .infinity, alignment: .center).frame(height: 66)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
                    Text(blurb).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11).fill(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(hovering ? 0.12 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(hovering ? 0.38 : 0.18), lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 11)) // whole cell is the hit target, not just the text
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct RefCell<Preview: View>: View {
    let label: String
    @ViewBuilder let preview: Preview
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            preview.frame(maxWidth: .infinity, alignment: .center).frame(height: 66)
            Text(label).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.secondary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.secondary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}
