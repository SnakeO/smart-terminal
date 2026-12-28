import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SmartTerminalCore

struct TabItemView: View {
    let windowID: UUID
    let tab: TerminalTab
    let group: TabGroup?
    let isActive: Bool
    let width: CGFloat
    let model: AppModel

    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private var isRenaming: Bool { model.renamingTabID == tab.id }
    private var tint: Color { tab.effectiveColor(in: group)?.color ?? .accentColor }

    var body: some View {
        HStack(spacing: 6) {
            indicator
            if isRenaming {
                TextField("Tab name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($fieldFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { model.renamingTabID = nil }
                    .onChange(of: fieldFocused) { _, focused in if !focused { commitRename() } }
                    .onAppear {
                        draft = tab.customTitle ?? tab.displayTitle
                        DispatchQueue.main.async { fieldFocused = true }
                    }
            } else {
                (claudePrefix + Text(tab.displayTitle))
                    .font(.system(size: 12, weight: isActive ? .medium : .regular))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            closeButton
        }
        .padding(.horizontal, 8)
        .frame(width: width, height: StripMetrics.height - 8)
        .background(background)
        .attention(IndicatorStore.shared.attention, color: tab.effectiveColor(in: group)?.color ?? .orange,
                   active: needsAttention && !isActive, cornerRadius: 7)
        .selectionLift(IndicatorStore.shared.selection, isActive)
        .overlay(alignment: .bottom) {
            if let group {
                // Group membership stripe, like Chrome's underline.
                Rectangle().fill(group.color.color).frame(height: 2).padding(.horizontal, 2)
            }
        }
        .overlay(alignment: .leading) { if hint == .beforeTab(tab.id) { DropBar(color: tint).offset(x: -2) } }
        .overlay(alignment: .trailing) { if hint == .afterTab(tab.id) { DropBar(color: tint).offset(x: 2) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // A drag moves views out from under the pointer without a hover-exit.
        .onChange(of: model.currentDrag) { _, _ in hovering = false }
        .onTapGesture(count: 2) { model.renamingTabID = tab.id }
        .simultaneousGesture(TapGesture().onEnded { model.select(tab.id) })
        .onDrag {
            model.beginDrag(.tab(tab.id))
            return NSItemProvider(item: tab.id.uuidString as NSString,
                                  typeIdentifier: UTType.smartTerminalTab.identifier)
        } preview: {
            TabDragPreview(title: tab.displayTitle, color: tab.effectiveColor(in: group)?.color)
        }
        .onDrop(of: [.smartTerminalTab, .smartTerminalGroup],
                delegate: StripDropDelegate(windowID: windowID, model: model) { point in
                    point.x < width / 2 ? .beforeTab(tab.id) : .afterTab(tab.id)
                })
        .contextMenu { TabContextMenu(tab: tab, windowID: windowID, model: model) }
        .help(tooltip)
    }

    private var tooltip: String {
        var lines = [tab.displayTitle]
        if let agent = model.agents[tab.id] {
            let name = AgentProviderCatalog.provider(for: agent.providerID)?.displayName ?? "Agent"
            switch agent.status {
            case .busy: lines.append("\(name) · working")
            case .waiting: lines.append("\(name) · needs your answer" + (agent.waitingFor.map { " (\($0))" } ?? ""))
            case .idle: lines.append("\(name) · idle")
            }
            if let t = agent.title, t != tab.displayTitle { lines.append(t) }
            if let p = agent.lastPrompt { lines.append("Last prompt: " + String(p.prefix(140))) }
            if let n = agent.prNumber { lines.append("PR #\(n)" + (agent.prURL.map { " · \($0)" } ?? "")) }
        }
        if let cwd = tab.cwd { lines.append(cwd) }
        return lines.joined(separator: "\n")
    }

    private var hint: DropTarget? {
        model.activeDropHint?.windowID == windowID ? model.activeDropHint?.target : nil
    }

    /// On the active tab the fill is a solid, light color → dark on-color text for contrast.
    private var titleColor: Color {
        isActive ? (tab.effectiveColor(in: group)?.onColor ?? .primary) : .secondary
    }

    @ViewBuilder private var background: some View {
        // Active: brighter tint + colored glow, over the terminal background so it reads as
        // attached. Inactive: a dull tint, no glow. Untinted tabs fall back to neutral grey.
        TabSelectionBackground(
            tint: tab.effectiveColor(in: group)?.color ?? .gray,
            isActive: isActive, hovering: hovering, selection: IndicatorStore.shared.selection, cornerRadius: 7,
            base: isActive ? Color(nsColor: model.sessions.profile.background.withAlphaComponent(1)) : nil)
    }

    /// Claude's own animated status glyph (◐ ◑ while working, ✳ idle), taken live from
    /// the title it sets, so it stays in the tab even when you renamed it, like Terminal.app.
    private var claudePrefix: Text {
        guard let agent = model.agents[tab.id],
              let program = model.titleBars[tab.id]?.programTitle,
              let glyph = program.trimmingCharacters(in: .whitespaces).first,
              AgentProviderCatalog.parseAnyTitle(program) != nil else { return Text("") }
        return Text("\(String(glyph)) ").foregroundColor(AgentBranding.color(agent.providerID))
    }

    /// An agent on this tab is waiting on the person (needs an answer, or finished and unseen).
    private var needsAttention: Bool {
        if let agent = model.agents[tab.id] { return agent.status == .waiting || model.attention.contains(tab.id) }
        return model.attention.contains(tab.id)
    }

    @ViewBuilder private var indicator: some View {
        if let agent = model.agents[tab.id] {
            // The ◐/✳ prefix in the title shows working/idle; the icon only marks what needs you.
            if agent.status == .waiting || model.attention.contains(tab.id) {
                ClaudeGlyph(status: agent.status, waiting: model.attention.contains(tab.id), tint: AgentBranding.color(agent.providerID))
            } else if model.titleBars[tab.id]?.programTitle.flatMap(AgentProviderCatalog.parseAnyTitle) == nil {
                ClaudeGlyph(status: agent.status, waiting: false, tint: AgentBranding.color(agent.providerID)) // no title glyph yet (before first prompt)
            }
        } else if model.attention.contains(tab.id) {
            Image(systemName: "bell.fill").font(.system(size: 9)).foregroundStyle(.orange)
        } else if model.activity.contains(tab.id) {
            Circle().fill(tint).frame(width: 6, height: 6)
        }
    }

    private var closeButton: some View {
        Button { model.requestCloseTab(tab.id) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(hovering || isActive ? 1 : 0)
        .help("Close Tab (⌘W)")
    }

    private func commitRename() {
        guard isRenaming else { return }
        // Renaming to the automatic title (or blank) clears the custom name.
        let value = draft == tab.autoTitle ? nil : draft
        model.rename(tab: tab.id, to: value)
        model.renamingTabID = nil
    }
}

private struct TabDragPreview: View {
    let title: String
    let color: Color?
    var body: some View {
        HStack(spacing: 6) {
            if let color { Circle().fill(color).frame(width: 8, height: 8) }
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

struct TabContextMenu: View {
    let tab: TerminalTab
    let windowID: UUID
    let model: AppModel

    var body: some View {
        let window = model.window(windowID)
        Button("Rename Tab…") { model.renamingTabID = tab.id }
        if tab.customTitle != nil {
            Button("Use Automatic Name") { model.rename(tab: tab.id, to: nil) }
        }
        Divider()
        Menu("Color") {
            Button((tab.color == nil ? "✓ " : "") + "Default") { model.setTabColor(tab.id, to: nil) }
            Divider()
            ForEach(ColorSetStore.shared.pickerColors, id: \.self) { c in
                Button { model.setTabColor(tab.id, to: c) } label: {
                    Label { Text((tab.color == c ? "✓ " : "") + c.displayName) } icon: { Image(nsImage: ColorSetStore.shared.swatchImage(c)) }
                }
            }
        }
        Divider()
        Button("Add Tab to New Group") { model.createGroup(with: tab.id) }
        let otherGroups = model.displayedGroups(in: windowID).filter { $0.id != tab.groupID }
        if !otherGroups.isEmpty {
            Menu("Add Tab to Group") {
                ForEach(otherGroups) { g in
                    Button(g.name.isEmpty ? "Unnamed \(g.color.displayName) Group" : g.name) {
                        model.addTab(tab.id, toGroup: g.id)
                    }
                }
            }
        }
        if tab.groupID != nil {
            Button("Remove from Group") { model.removeFromGroup(tab.id) }
        }
        if let ref = ClaudeSessionReference(tab: tab, agent: model.agents[tab.id]) {
            Divider()
            Button("Copy Claude Session ID") { ref.copy(ref.sessionID) }
            Button("Copy Claude Session Reference") { ref.copy(ref.prompt) }
                .help("Title, session ID and transcript path, to paste into another session's prompt")
        }
        Divider()
        Button("Move Tab to New Window") { model.moveTabToNewWindow(tab.id) }
            .disabled((window?.tabs.count ?? 0) < 2)
        Divider()
        if let session = model.attachedSession(tab.id) {
            // Closing the tab only detaches: the session goes on, listed as not open.
            Button("Disconnect") { model.closeTab(tab.id) }
                .help("Close this tab and leave “\(session)” running on \(HostSessions.host)")
            Button("Close tmux Session…", role: .destructive) { model.requestKillSession(session) }
            Divider()
        }
        Button("Close Tab") { model.requestCloseTab(tab.id) }
        Button("Close Other Tabs") { model.closeOtherTabs(keeping: tab.id) }
            .disabled((window?.tabs.count ?? 0) < 2)
    }
}

/// The Claude session in a tab, running or saved for resume, in the forms another
/// session can use: the bare ID, or a line with the transcript path to read.
@MainActor
struct ClaudeSessionReference {
    let sessionID: String
    let title: String?
    let transcriptPath: String?

    init?(tab: TerminalTab, agent: AgentSnapshot?) {
        guard let id = agent?.sessionID ?? tab.agentSession?.sessionID else { return nil }
        sessionID = id
        title = agent?.title ?? tab.agentSession?.title
        transcriptPath = agent?.transcriptPath ?? Self.findTranscript(id)
    }

    /// A saved (not running) session: its transcript is in one of Claude's project folders.
    private static func findTranscript(_ id: String) -> String? {
        let projects = URL(fileURLWithPath: TerminalSession.homeDirectory).appendingPathComponent(".claude/projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return dirs.lazy.map { $0.appendingPathComponent("\(id).jsonl").path }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    var prompt: String {
        var line = "Claude Code session"
        if let title, !title.isEmpty { line += " “\(title)”" }
        line += " (session ID \(sessionID))"
        if let transcriptPath { line += ", transcript: \(TerminalSession.tildePath(transcriptPath))" }
        return line
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Claude Code status in a tab: a spinning sparkle while working, a still one when
/// idle, and an orange one when it finished in the background and waits for you.
struct ClaudeGlyph: View {
    let status: AgentStatus
    let waiting: Bool
    var tint: Color = claudeOrange
    static let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        let theme = StatusThemeStore.shared.theme
        if theme.usesNativeGlyph {
            nativeGlyph
        } else {
            themedGlyph(theme)
        }
    }

    /// A chosen raster theme's icon for the current state (the looping clip for "working"),
    /// falling back to the native glyph if an asset is missing.
    @ViewBuilder private func themedGlyph(_ theme: StatusIconTheme) -> some View {
        let state = StatusIconState.from(status: status, waiting: waiting)
        if state == .working, let anim = StatusThemeStore.shared.image(theme, .working, animated: true) {
            AnimatedImageView(image: anim).frame(width: 16, height: 16).help(state.help)
        } else if let img = StatusThemeStore.shared.image(theme, state) {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: 16, height: 16).help(state.help)
        } else {
            nativeGlyph
        }
    }

    @ViewBuilder private var nativeGlyph: some View {
        switch status {
        case .busy:
            TimelineView(.animation(minimumInterval: 1 / 12)) { ctx in
                Image(systemName: "asterisk")
                    .rotationEffect(.degrees(ctx.date.timeIntervalSinceReferenceDate * 180))
            }
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(tint)
            .help("Working")
        case .waiting:
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .help("Needs your answer")
        case .idle:
            Image(systemName: waiting ? "asterisk.circle.fill" : "asterisk")
                .font(.system(size: waiting ? 11 : 10, weight: .bold))
                .foregroundStyle(waiting ? tint : Color.secondary)
                .help(waiting ? "Finished — waiting for you" : "Idle")
        }
    }
}

/// A soft glow that swells and fades around a tab tile while an agent is waiting on the person.
/// Honors Reduce Motion (then it holds a steady, dimmer glow instead of animating).
struct AttentionGlow: ViewModifier {
    let active: Bool
    var color: Color = .orange
    var cornerRadius: CGFloat = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var on = false

    func body(content: Content) -> some View {
        let lit = active && (reduceMotion || on)
        content
            // Just the border pulses — a stroke on the rounded tile shape, fading in and out.
            // (A plain .shadow cast from the rectangular bounds, showing as hard corner blocks.)
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(color.opacity(lit ? 0.95 : 0.28), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: on)
            .onAppear { on = active && !reduceMotion }
            .onChange(of: active) { _, a in on = a && !reduceMotion }
    }
}

extension View {
    /// Glow-and-fade the whole tile while `active` (an agent is waiting on you); still otherwise.
    func attentionGlow(_ active: Bool, color: Color = .orange, cornerRadius: CGFloat = 7) -> some View {
        modifier(AttentionGlow(active: active, color: color, cornerRadius: cornerRadius))
    }
}
