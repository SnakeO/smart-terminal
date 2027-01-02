import AppKit
import SwiftUI
import SmartTerminalCore

/// Smart Terminal's Settings window. For now it hosts the Appearance pane — a read-only picker
/// of the macOS Terminal app's profiles, shown as live previews. Editing happens in Terminal.
struct SettingsView: View {
    @Bindable var model: AppModel
    /// Read once when shown; Terminal's profiles rarely change while this window is open.
    @State private var profiles: [TerminalProfile] = []
    @State private var themeStore = StatusThemeStore.shared
    @State private var colorStore = ColorSetStore.shared

    var body: some View {
        let _ = model.profileRevision // keep the selected card in sync after a pick
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Status icons")
                    .font(.caption.weight(.semibold)).textCase(.uppercase)
                    .foregroundStyle(.secondary).padding(.leading, 2)
                Text("The little indicator on each tab, across its states (working · idle · needs you · done). Pick a themed set — working animates.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 196), spacing: 12)], spacing: 12) {
                    ForEach(StatusIconTheme.allCases, id: \.self) { theme in
                        ThemeCard(theme: theme, selected: themeStore.theme == theme) { themeStore.theme = theme }
                    }
                }

                Divider().padding(.vertical, 6)

                Text("Tab colors")
                    .font(.caption.weight(.semibold)).textCase(.uppercase)
                    .foregroundStyle(.secondary).padding(.leading, 2)
                Text("Right-click a tab or group ▸ Color. A tab keeps its slot (1–12); a set defines what each slot looks like, so switching recolors every tab and group at once.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 196), spacing: 12)], spacing: 12) {
                    ForEach(TabColorSet.allCases, id: \.self) { s in
                        ColorSetCard(set: s, selected: colorStore.set == s) { colorStore.set = s }
                    }
                }
                HStack(spacing: 9) {
                    Text("Your colors").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    ForEach(GroupColor.customs, id: \.self) { c in
                        ColorPicker("", selection: Binding(
                            get: { colorStore.customColor(c) ?? Color(white: 0.55) },
                            set: { colorStore.setCustom(c, to: $0) }
                        ), supportsOpacity: false)
                        .labelsHidden().help("Add your own color")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)

                Divider().padding(.vertical, 6)

                Text("Profile")
                    .font(.caption.weight(.semibold)).textCase(.uppercase)
                    .foregroundStyle(.secondary).padding(.leading, 2)

                if profiles.isEmpty {
                    Text("No Terminal profiles found.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 190), spacing: 12)], spacing: 12) {
                        ForEach(profiles, id: \.name) { profile in
                            ProfileCard(profile: profile, selected: profile.name == model.activeProfileName) {
                                model.selectTerminalProfile(profile.name)
                            }
                        }
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary).font(.caption)
                    Text("Profiles — colors, font and cursor — come from the macOS Terminal app, read-only here. To add or edit one, open Terminal and choose Settings ▸ Profiles.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)

                Button {
                    SettingsView.openTerminal()
                } label: {
                    Label("Open Terminal", systemImage: "arrow.up.forward.app")
                }
                .controlSize(.regular)
            }
            .padding(20)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 440, idealHeight: 520)
        .onAppear { profiles = model.availableProfiles }
    }

    /// Bring Terminal.app to the front so the person can open Settings ▸ Profiles there.
    static func openTerminal() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// One profile shown as a tiny terminal in its own colors, selectable.
private struct ProfileCard: View {
    let profile: TerminalProfile
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("~ % git status").foregroundStyle(Color(nsColor: profile.text))
                    Text("On branch main").foregroundStyle(accent)
                    Text("~ % ▮").foregroundStyle(Color(nsColor: profile.text))
                    Spacer(minLength: 0)
                    HStack(spacing: 2) { swatches }
                }
                .font(.system(size: 9, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(8)
                .frame(height: 70)
                .background(Color(nsColor: profile.background))

                HStack(spacing: 4) {
                    Text(profile.name).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 2)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).font(.system(size: 12)) }
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22),
                                  lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Profile \(profile.name)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder private var swatches: some View {
        let colors = profile.ansi.map { Array($0.prefix(8)) } ?? []
        ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
            RoundedRectangle(cornerRadius: 1).fill(Color(nsColor: c)).frame(width: 10, height: 5)
        }
    }

    /// Green (ANSI 2) if the profile defines it, else the text color.
    private var accent: Color {
        if let ansi = profile.ansi, ansi.count > 2 { return Color(nsColor: ansi[2]) }
        return Color(nsColor: profile.text)
    }
}

/// One status-icon theme shown as its four states on a dark strip, selectable.
private struct ThemeCard: View {
    let theme: StatusIconTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ForEach(StatusIconState.allCases, id: \.self) { state in
                        ThemeStatePreview(theme: theme, state: state)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 48)
                .background(Color(red: 0.07, green: 0.08, blue: 0.10))

                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(theme.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text(theme.blurb).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).font(.system(size: 12)) }
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22),
                                  lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Status icon theme \(theme.displayName)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// One state of one theme at a legible preview size: the raster asset for a themed set, or
/// the native drawn glyph for Claude Star — independent of the live selection, so each card
/// previews its own theme.
private struct ThemeStatePreview: View {
    let theme: StatusIconTheme
    let state: StatusIconState
    private let orange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        Group {
            if theme.usesNativeGlyph {
                nativeStar
            } else if let img = StatusThemeStore.shared.image(theme, state) {
                Image(nsImage: img).resizable().interpolation(.high).frame(width: 18, height: 18)
            } else {
                Color.clear.frame(width: 18, height: 18)
            }
        }
        .help(state.help)
    }

    @ViewBuilder private var nativeStar: some View {
        switch state {
        case .working:
            Image(systemName: "asterisk").font(.system(size: 13, weight: .bold)).foregroundStyle(orange).frame(width: 18, height: 18)
        case .idle:
            Image(systemName: "asterisk").font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary).frame(width: 18, height: 18)
        case .needsYou:
            Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(orange).frame(width: 18, height: 18)
        case .done:
            Image(systemName: "asterisk.circle.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(orange).frame(width: 18, height: 18)
        }
    }
}

/// One tab color set shown as its twelve colors on a strip, selectable.
private struct ColorSetCard: View {
    let set: TabColorSet
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(set.colors.enumerated()), id: \.offset) { _, hex in
                        Rectangle().fill(Color(nsColor: NSColor(hex: hex))).frame(height: 34).frame(maxWidth: .infinity)
                    }
                }
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(set.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text(set.blurb).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).font(.system(size: 12)) }
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Color set \(set.displayName)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}
