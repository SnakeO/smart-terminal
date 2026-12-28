import SwiftUI
import SmartTerminalCore

/// Settings for which rows every sidebar tile shows. Global; the sidebar updates live, so the
/// real tiles are the preview.
struct TileFieldSettings: View {
    @State private var store = TileFieldStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Tile content").font(.system(size: 15, weight: .semibold))
                Text("Which rows every session tile shows. The sidebar updates live as you toggle.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("Start from").font(.system(size: 12)).foregroundStyle(.secondary)
                preset("Compact", [.icon, .name, .status])
                preset("Normal", TileField.defaults)
                preset("Detailed", [.icon, .name, .folder, .agentKind, .branch, .counts, .prompt, .status, .tokens])
                preset("Everything", TileField.allCases)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(TileField.allCases.enumerated()), id: \.element) { i, f in
                    if i > 0 { Divider() }
                    Toggle(isOn: Binding(get: { store.isOn(f) }, set: { store.set(f, $0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.title).font(.system(size: 13))
                            Text(f.blurb).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                }
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.05)))
        }
    }

    @ViewBuilder private func preset(_ label: String, _ fields: [TileField]) -> some View {
        Button(label) { store.setAll(fields) }.buttonStyle(.bordered).controlSize(.small)
    }
}
