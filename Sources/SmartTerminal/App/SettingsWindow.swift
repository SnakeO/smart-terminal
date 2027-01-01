import AppKit
import SwiftUI
import SmartTerminalCore

/// Smart Terminal's Settings window: a toolbar of panes over grouped settings, after the macOS
/// System Settings pattern. Only controls with real backing are shown — nothing is a mock switch.
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var pane: SettingsPane = .appearance
    @State private var profiles: [TerminalProfile] = []
    @State private var themeStore = StatusThemeStore.shared
    @State private var colorStore = ColorSetStore.shared
    @State private var shortcutStore = ShortcutStore.shared
    @AppStorage(ScrollSwitchKey.defaultsKey) private var scrollKeyRaw = ScrollSwitchKey.option.rawValue
    @AppStorage(AttentionSound.enabledKey) private var agentSoundOn = false
    @AppStorage(AttentionSound.nameKey) private var agentSoundName = AttentionSound.defaultName
    @AppStorage(AttentionSound.repeatKey) private var agentSoundRepeat = 1
    @State private var shortcutRecorder = ShortcutRecorderController()
    @State private var voiceStore = VoiceSettingsStore.shared
    @State private var voicePermissions = SpeechTranscriber.authorizationStatus()

    var body: some View {
        let _ = model.profileRevision
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsPane.allCases) { p in
                    PaneTab(pane: p, selected: pane == p) { pane = p }
                }
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch pane {
                    case .general:    generalPane
                    case .appearance: appearancePane
                    case .sessions:   sessionsPane
                    case .agents:     agentsPane
                    case .voice:      voicePane
                    case .keyboard:   keyboardPane
                    case .privacy:    privacyPane
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 460, idealHeight: 560)
        .onAppear { profiles = model.availableProfiles }
    }

    // MARK: Panes

    @ViewBuilder private var generalPane: some View {
        SettingsGroup("Tabs") {
            SettingsRow("Tab layout", "Where open tabs live") {
                Picker("", selection: Binding(
                    get: { TabLayout.current },
                    set: { UserDefaults.standard.set($0.rawValue, forKey: TabLayout.defaultsKey) }
                )) {
                    Text("Sidebar").tag(TabLayout.sidebar)
                    Text("Tab strip").tag(TabLayout.strip)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
        }
    }

    @ViewBuilder private var appearancePane: some View {
        PaneSection("Profile") {
            if profiles.isEmpty {
                Text("No Terminal profiles found.").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 190), spacing: 12)], spacing: 12) {
                    ForEach(profiles, id: \.name) { profile in
                        ProfileCard(profile: profile, selected: profile.name == model.activeProfileName) {
                            model.selectTerminalProfile(profile.name)
                        }
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary).font(.caption)
                    Text("Profiles — colors, font and cursor — come from the macOS Terminal app, read-only here. To add or edit one, open Terminal \u{203A} Settings \u{203A} Profiles.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button { SettingsView.openTerminal() } label: { Label("Open Terminal", systemImage: "arrow.up.forward.app") }
                    .controlSize(.regular)
            }
        }
        PaneSection("Status icons") {
            Text("The little indicator on each tab, across its states (working, idle, needs you, done). Working animates.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 196), spacing: 12)], spacing: 12) {
                ForEach(StatusIconTheme.allCases, id: \.self) { theme in
                    ThemeCard(theme: theme, selected: themeStore.theme == theme) { themeStore.theme = theme }
                }
            }
        }
        PaneSection("Tab colors") {
            Text("A tab keeps its slot (1 to 12); a set defines what each slot looks like, so switching recolors every tab and group at once.")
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
                    ), supportsOpacity: false).labelsHidden().help("Add your own color")
                }
                Spacer(minLength: 0)
            }
        }
        IndicatorSettings()
        GroupMarkerSettings()
        TileFieldSettings()
    }

    @ViewBuilder private var sessionsPane: some View {
        SettingsGroup("Resuming") {
            SettingsRow("Resume sessions when opened", "Respawn the shell, or re-attach an agent, as a tab is shown") {
                Toggle("", isOn: Binding(get: { AppModel.resumesOnOpen }, set: { AppModel.resumesOnOpen = $0 }))
                    .labelsHidden().toggleStyle(.switch)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Resume all on launch", "Bring every saved session up at startup (3 at a time), not just the ones you open") {
                Toggle("", isOn: Binding(get: { AppModel.resumesAllOnLaunch }, set: { AppModel.resumesAllOnLaunch = $0 }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        SettingsGroup("Idle") {
            SettingsRow("Unload idle background sessions", "Free up idle tabs you haven't opened; they resume when shown") {
                Toggle("", isOn: Binding(get: { AppModel.unloadsIdleTabs }, set: { AppModel.unloadsIdleTabs = $0 }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
    }

    @ViewBuilder private var agentsPane: some View {
        SettingsGroup("Alerts") {
            SettingsRow("Play a sound when an agent needs you", "Plays when a session starts waiting on you — a permission prompt or a question — while it isn't the front tab.") {
                Toggle("", isOn: $agentSoundOn).labelsHidden().toggleStyle(.switch)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Alert sound", "Which system sound to play; choosing one previews it.") {
                HStack(spacing: 8) {
                    Picker("", selection: $agentSoundName) {
                        ForEach(AttentionSound.choices, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(maxWidth: 150)
                    .onChange(of: agentSoundName) { _, name in AttentionSound.preview(name) }
                    Button { AttentionSound.preview(agentSoundName) } label: { Image(systemName: "play.circle") }
                        .buttonStyle(.borderless).help("Preview the sound")
                }
            }
            Divider().padding(.leading, 12)
            SettingsRow("Repeat", "How many times to play per alert. “Until I open it” keeps playing until you click the tile (or it goes idle).") {
                Picker("", selection: $agentSoundRepeat) {
                    Text("Once").tag(1)
                    Text("2×").tag(2)
                    Text("3×").tag(3)
                    Text("5×").tag(5)
                    Text("10×").tag(10)
                    Text("Until I open it").tag(0)
                }.labelsHidden().frame(maxWidth: 150)
            }
        }
        SettingsGroup("Coding agents watched") {
            AgentRow("Claude Code", "Status, title & tokens", on: true)
            Divider().padding(.leading, 12)
            AgentRow("oh-my-pi", "Status & last prompt", on: true)
            Divider().padding(.leading, 12)
            AgentRow("OpenAI Codex", "Status via its rollout file", on: true)
            Divider().padding(.leading, 12)
            AgentRow("Antigravity", "Status line", on: true)
        }
        infoNote("Smart Terminal watches these automatically — it reads each agent's own status, it doesn't run them. Command hand-off and the MonitorRoom iPad plugin run on their own too.")
        infoNote("Letting the agents in a group talk to each other (\u{201C}Rooms\u{201D}) is a per-group switch — right-click a group and tick \u{201C}Agents can talk freely.\u{201D}")
    }

    @ViewBuilder private var voicePane: some View {
        let ptt = voiceStore.settings.pushToTalkModifier.symbol
        SettingsGroup("Voice dictation") {
            SettingsRow("Dictate to agents", "Hold \(ptt)\(ptt) (tap the shortcut key twice, keep the second held) to talk; release to send. Your speech becomes a message routed to the session you named.") {
                Toggle("", isOn: Binding(
                    get: { voiceStore.settings.enabled },
                    set: { on in
                        if on {
                            Task {
                                let granted = await SpeechTranscriber.requestAuthorization()
                                voicePermissions = SpeechTranscriber.authorizationStatus()
                                voiceStore.update { $0.enabled = granted }
                            }
                        } else {
                            voiceStore.update { $0.enabled = false }
                        }
                    }))
                    .labelsHidden().toggleStyle(.switch)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Shortcut key", "Which modifier to double-tap-and-hold. Pick one you don't hold often, so it won't trigger by accident.") {
                Picker("", selection: voiceBinding(\.pushToTalkModifier)) {
                    ForEach(PushToTalkModifier.allCases, id: \.self) { m in
                        Text("\(m.symbol)  \(m.title)").tag(m)
                    }
                }.labelsHidden().frame(maxWidth: 160)
            }
            if !(voicePermissions.speech && voicePermissions.mic) {
                Divider().padding(.leading, 12)
                SettingsRow("Permissions", "Dictation needs the microphone and speech recognition. macOS asks the first time; you can also grant them in System Settings \u{203A} Privacy.") {
                    Button("Grant Access\u{2026}") {
                        Task { _ = await SpeechTranscriber.requestAuthorization(); voicePermissions = SpeechTranscriber.authorizationStatus() }
                    }
                }
            }
        }
        SettingsGroup("Interpreter") {
            SettingsRow("Command", "The CLI that reads your words plus the open sessions and picks the target + drafts the message. It receives everything on stdin \u{2014} never on the command line.") {
                Picker("", selection: Binding(
                    get: { voiceStore.settings.preset },
                    set: { p in voiceStore.update { $0.applyPreset(p) } })) {
                    ForEach(InterpreterPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 160)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Executable", "Name on your PATH, or an absolute path.") {
                TextField("", text: voiceBinding(\.executable))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .disabled(voiceStore.settings.preset != .custom)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Arguments", "Non-interactive flags, space-separated. The prompt itself is fed on stdin.") {
                TextField("", text: voiceArgsBinding)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .disabled(voiceStore.settings.preset != .custom)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Timeout", "How long to wait for the interpreter before giving up.") {
                Picker("", selection: voiceBinding(\.timeoutSeconds)) {
                    Text("15s").tag(15); Text("30s").tag(30); Text("60s").tag(60); Text("120s").tag(120)
                }.labelsHidden().frame(maxWidth: 110)
            }
        }
        SettingsGroup("Recognition") {
            SettingsRow("On-device only", "Transcribe locally, never sending audio to Apple. Off lets macOS fall back to its server recognizer for languages without an on-device model.") {
                Toggle("", isOn: voiceBinding(\.onDeviceOnly)).labelsHidden().toggleStyle(.switch)
            }
            Divider().padding(.leading, 12)
            SettingsRow("Send recent context", "Include each session's last prompt and what it's waiting on, so references like \u{201C}the other codex\u{201D} resolve. Off sends only the names.") {
                Toggle("", isOn: voiceBinding(\.includeRecentContext)).labelsHidden().toggleStyle(.switch)
            }
        }
        infoNote("Audio is captured only while you hold the shortcut and is never written to disk. The interpreter only proposes a destination and message \u{2014} Smart Terminal checks the session still runs that agent and the message is a single safe line before sending.")
    }

    private func voiceBinding<T>(_ keyPath: WritableKeyPath<VoiceSettings, T>) -> Binding<T> {
        Binding(get: { voiceStore.settings[keyPath: keyPath] },
                set: { value in voiceStore.update { $0[keyPath: keyPath] = value } })
    }

    private var voiceArgsBinding: Binding<String> {
        Binding(get: { voiceStore.settings.arguments.joined(separator: " ") },
                set: { text in voiceStore.update { $0.arguments = text.split(separator: " ").map(String.init) } })
    }

    @ViewBuilder private var keyboardPane: some View {
        SettingsGroup("Editing in a terminal") {
            SettingsRow("Word keys", "\u{2325}\u{232B} deletes the previous word; \u{2325}\u{2190} / \u{2325}\u{2192} jump by word — always on, whatever the Option-as-Meta setting") {
                Text("On").font(.callout).foregroundStyle(.secondary)
            }
        }
        SettingsGroup("Move between tabs") {
            ShortcutRecorderRow(action: .nextTab, recorder: shortcutRecorder)
            Divider().padding(.leading, 12)
            ShortcutRecorderRow(action: .previousTab, recorder: shortcutRecorder)
            Divider().padding(.leading, 12)
            ShortcutRow("Jump to a tab", ["\u{2318}\u{2325}", "1\u{2013}0"])
            Divider().padding(.leading, 12)
            ShortcutRow("Jump to tabs 11\u{2013}20", ["\u{2318}\u{2303}", "1\u{2013}0"])
            Divider().padding(.leading, 12)
            ShortcutRow("Select a group", ["\u{2318}", "1\u{2013}9"])
            Divider().padding(.leading, 12)
            SettingsRow("Scroll to switch session", "Which modifier + scroll-wheel moves between sessions in the sidebar list") {
                Picker("", selection: Binding(
                    get: { ScrollSwitchKey(rawValue: scrollKeyRaw) ?? .option },
                    set: { scrollKeyRaw = $0.rawValue })) {
                    ForEach(ScrollSwitchKey.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 190)
            }
        }
        SettingsGroup("Shortcuts") {
            ShortcutRow("New tab", ["\u{2318}", "T"])
            Divider().padding(.leading, 12)
            ShortcutRow("Rename tab", ["\u{2318}", "\u{21E7}", "R"])
            Divider().padding(.leading, 12)
            ShortcutRow("Toggle sidebar", ["\u{2318}", "\\"])
            Divider().padding(.leading, 12)
            ShortcutRow("Settings", ["\u{2318}", ","])
        }
    }

    @ViewBuilder private var privacyPane: some View {
        SettingsGroup("Lock") {
            SettingsRow("App lock", "The terminals hide behind a lock until you unlock — Touch ID (login password as fallback), or a YubiKey if you use one. The unlock dialog opens on its own.") {
                EmptyView()
            }
            Divider().padding(.leading, 12)
            SettingsRow("Lock automatically", "Lock at launch and when the screen locks or the Mac sleeps. Off, it only locks from the Lock command (\u{21E7}\u{2318}L).") {
                if AppLock.shared.enabled {
                    Toggle("", isOn: Binding(get: { AppLock.autoLocks }, set: { AppLock.autoLocks = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                } else {
                    Text("Unavailable").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        infoNote("The lock is only on the installed app. Shells, tmux and agents keep running behind it; nothing of them shows and no keystroke reaches them.")
    }

    // MARK: helpers

    @ViewBuilder private func infoNote(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).font(.caption)
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func openTerminal() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, sessions, agents, voice, keyboard, privacy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"; case .appearance: return "Appearance"; case .sessions: return "Sessions"
        case .agents: return "Agents"; case .voice: return "Voice"; case .keyboard: return "Keyboard"; case .privacy: return "Privacy"
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"; case .appearance: return "paintpalette"; case .sessions: return "rectangle.stack"
        case .agents: return "sparkles"; case .voice: return "mic.fill"; case .keyboard: return "keyboard"; case .privacy: return "lock"
        }
    }
}

private struct PaneTab: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: pane.icon).font(.system(size: 18)).frame(height: 22)
                Text(pane.title).font(.system(size: 11))
            }
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            .frame(width: 66, height: 48)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A rounded group box of rows, like the grouped lists in macOS Settings.
private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption.weight(.semibold)).textCase(.uppercase)
                .foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.secondary.opacity(0.12)))
        }
    }
}

private struct SettingsRow<Control: View>: View {
    let label: String
    let sub: String?
    @ViewBuilder let control: Control
    init(_ label: String, _ sub: String? = nil, @ViewBuilder control: () -> Control) {
        self.label = label; self.sub = sub; self.control = control()
    }
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 13))
                if let sub { Text(sub).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

private struct AgentRow: View {
    let name: String, detail: String, on: Bool
    init(_ name: String, _ detail: String, on: Bool) { self.name = name; self.detail = detail; self.on = on }
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(on ? Color.green : Color.secondary).frame(width: 7, height: 7)
            Text(name).font(.system(size: 13))
            Spacer(minLength: 8)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

private struct ShortcutRow: View {
    let label: String, keys: [String]
    init(_ label: String, _ keys: [String]) { self.label = label; self.keys = keys }
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 13))
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                    Text(k).font(.system(size: 12))
                        .frame(minWidth: 20).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.14)))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.2)))
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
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
                    Text("~ % \u{2588}").foregroundStyle(Color(nsColor: profile.text))
                    Spacer(minLength: 0)
                    HStack(spacing: 2) { swatches }
                }
                .font(.system(size: 9, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(8).frame(height: 70)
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
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: selected ? 2 : 1))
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
                .frame(maxWidth: .infinity).background(Color(nsColor: .controlBackgroundColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Status icon theme \(theme.displayName)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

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
                .frame(maxWidth: .infinity).background(Color(nsColor: .controlBackgroundColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Color set \(set.displayName)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A plain section header + content, used for the card grids in Appearance.
private struct PaneSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.weight(.semibold)).textCase(.uppercase)
                .foregroundStyle(.secondary).padding(.leading, 4)
            content
        }
    }
}
