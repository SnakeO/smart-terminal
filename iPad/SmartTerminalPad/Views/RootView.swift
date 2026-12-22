import SwiftUI
import SmartTerminalCore

/// The Mac's Mail-style columns: groups | sessions | terminal.
///
/// Landscape shows the columns side by side. Portrait gives the terminal the whole
/// screen, as Mail does with a message: the lists slide in over it (swipe from the
/// left edge, or the button in the terminal header) and go away when you pick a
/// session. Laid over, not beside, so tmux doesn't reflow each time they appear.
struct RootView: View {
    @Bindable var model: PadModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columns, preferredCompactColumn: $model.compactColumn) {
            CategoryList(model: model)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                .toolbar(.hidden, for: .navigationBar)
        } content: {
            SessionList(model: model, columns: $model.columns)
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 440)
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            DetailColumn(model: model)
                .toolbar(.hidden, for: .navigationBar)
        }
        .modifier(SplitStyle(overlay: model.overlaid))
        .background(Theme.list.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.selection)
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { portrait in
            guard portrait != model.portrait else { return }
            if portrait, !model.listsHidden, model.columns != .detailOnly { model.landscapeColumns = model.columns }
            model.portrait = portrait
            model.columns = portrait || model.listsHidden ? .detailOnly : model.landscapeColumns
        }
        .onChange(of: sizeClass, initial: true) { _, new in model.compact = new == .compact }
        // iPhone: the setup card (the key to add, the error) lives in the terminal
        // screen, which needs a session to reach; show it while the host isn't there.
        .onChange(of: connected, initial: true) { _, ok in
            guard model.compact else { return }
            if !ok { model.compactColumn = .detail }
            // Back from the card once connected, unless a session is open there.
            else if model.compactColumn == .detail, model.selected == nil { model.compactColumn = .sidebar }
        }
        .onChange(of: model.selected) { _, _ in
            // Picking a session puts laid-over lists away, as Mail does in portrait.
            if model.overlaid, model.columns != .detailOnly {
                withAnimation(.snappy) { model.columns = .detailOnly }
            }
        }
        .sheet(isPresented: $model.ishSetup) { IshSetupView(model: model) }
        .alert("New Session", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.problem ?? "") }
        .onChange(of: model.category) { _, new in
            // Picking a category shows one of its sessions, so the terminal matches the list.
            let list = model.sessions(in: new)
            if !list.contains(where: { $0.name == model.selected }) { model.selected = list.first?.name }
        }
    }
}

extension RootView {
    private var connected: Bool {
        if case .connected = model.host.state { return true }
        return false
    }
}

/// Side by side in landscape, laid over the terminal in portrait.
private struct SplitStyle: ViewModifier {
    let overlay: Bool
    func body(content: Content) -> some View {
        if overlay { content.navigationSplitViewStyle(.prominentDetail) }
        else { content.navigationSplitViewStyle(.balanced) }
    }
}

// MARK: - Groups column

private struct CategoryList: View {
    @Bindable var model: PadModel

    var body: some View {
        let all = model.sessions(in: .all)
        let ungrouped = model.sessions(in: .ungrouped)
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                HostBadge(host: model.host)
                    .padding(.horizontal, 8).padding(.bottom, model.ishInstalled ? 4 : 10)
                if model.ishInstalled {
                    // iSH+'s Linux on this device: tap for its setup and state.
                    Button { model.ishSetup = true } label: {
                        HostBadge(host: model.ish, configured: model.ishConfigured)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
                CategoryRow(title: "All Sessions", icon: .symbol("rectangle.stack"), sessions: all,
                            selected: model.category == .all) { model.show(.all) }
                Text("Groups")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 2)
                ForEach(model.groups) { g in
                    CategoryRow(title: model.groupTitle(g), icon: .color(g.color.color),
                                sessions: model.sessions(in: .group(g.id)),
                                selected: model.category == .group(g.id), dimmed: g.name.isEmpty) {
                        model.show(.group(g.id))
                    }
                    .contextMenu { GroupMenu(model: model, group: g) }
                    .dropDestination(for: String.self) { names, _ in
                        names.forEach { model.move($0, to: g.id) }
                        return true
                    }
                }
                if !ungrouped.isEmpty {
                    CategoryRow(title: "Ungrouped", icon: .symbol("terminal"), sessions: ungrouped,
                                selected: model.category == .ungrouped) { model.show(.ungrouped) }
                        .dropDestination(for: String.self) { names, _ in
                            names.forEach { model.move($0, to: nil) }
                            return true
                        }
                }
            }
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 6)
        }
        .refreshable { await model.refresh() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button { model.newGroup() } label: { Label("New Group", systemImage: "plus") }
                Spacer()
            }
            .font(.callout)
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(Theme.side.ignoresSafeArea())
    }
}

/// Which host the sessions come from, and whether it's reachable.
private struct HostBadge: View {
    let host: Host
    var configured = true

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: host.isLocal ? "ipad.and.iphone" : "server.rack").foregroundStyle(.secondary)
                .frame(width: 18)
            Text(host.displayName).font(.callout.weight(.semibold)).lineLimit(1)
            Spacer()
            if !configured {
                Text("Set Up").font(.caption.weight(.semibold)).foregroundStyle(Theme.selection)
            } else {
                Circle().fill(color).frame(width: 7, height: 7)
            }
        }
    }

    private var color: Color {
        if host.isLocal, host.state != .connected { return .secondary.opacity(0.5) }
        return switch host.state {
        case .connected: .green
        case .connecting: .yellow
        case .idle, .failed: .red
        }
    }
}

private struct GroupMenu: View {
    let model: PadModel
    let group: TabGroup
    @State private var naming = false

    var body: some View {
        Menu("Color") {
            ForEach(GroupColor.allCases, id: \.self) { c in
                Button(c.displayName) { model.updateGroup(group.id, color: c) }
            }
        }
        Button("Rename…") { model.renaming = "group:" + group.id.uuidString }
        Button("Ungroup", role: .destructive) { model.deleteGroup(group.id) }
    }
}

private enum CategoryIcon {
    case symbol(String), color(Color)
}

private struct CategoryRow: View {
    let title: String
    let icon: CategoryIcon
    let sessions: [RemoteSession]
    let selected: Bool
    var dimmed = false
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                switch icon {
                case .symbol(let s): Image(systemName: s).foregroundStyle(.secondary).frame(width: 18)
                case .color(let c): Circle().fill(c).frame(width: 11, height: 11).frame(width: 18)
                }
                Text(title).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(dimmed ? .secondary : .primary)
                Spacer(minLength: 4)
                if sessions.contains(where: { $0.agent == .waiting }) {
                    Circle().fill(Theme.claudeOrange).frame(width: 7, height: 7)
                }
                Text("\(sessions.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Theme.selectionSoft : .clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
    }
}

// MARK: - Sessions column

private struct SessionList: View {
    @Bindable var model: PadModel
    @Binding var columns: NavigationSplitViewVisibility

    var body: some View {
        let list = model.sessions(in: model.category)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                // The groups column's toggle (the system one lives in the hidden nav bar).
                // iPhone: back to the groups.
                Button {
                    if compact { model.compactColumn = .sidebar; return }
                    withAnimation(.snappy) { columns = groupsShown ? .doubleColumn : .all }
                } label: {
                    Image(systemName: compact ? "chevron.left" : "sidebar.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(groupsShown ? Theme.selection : Color.primary)
                        .frame(width: 36, height: 32)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .glassEffect(.regular.interactive(), in: .capsule)
                .keyboardShortcut("s", modifiers: [.control, .command])
                .accessibilityLabel(groupsShown ? "Hide Groups" : "Show Groups")
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.title3.weight(.bold)).lineLimit(1)
                    Text(list.count == 1 ? "1 session" : "\(list.count) sessions")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if !model.portrait, !compact {
                    // Landscape: put the lists away (the terminal gets the width), or,
                    // while they're laid over it, pin them back beside it.
                    Button {
                        withAnimation(.snappy) { model.listsHidden ? model.pinLists() : model.hideLists() }
                    } label: {
                        Image(systemName: model.listsHidden ? "pin" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .medium)).frame(width: 36, height: 32)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .keyboardShortcut("f", modifiers: [.shift, .command])
                    .accessibilityLabel(model.listsHidden ? "Keep Lists Beside the Terminal" : "Hide Lists")
                }
                if model.ishInstalled {
                    // Where the new session runs: supermaschine, or iSH+'s Linux here.
                    Menu {
                        Button { model.newSession(on: model.host) } label: {
                            Label(model.host.displayName, systemImage: "server.rack")
                        }
                        if model.ish.state == .connected {
                            Button { model.newSession(on: model.ish) } label: {
                                Label(model.ish.displayName, systemImage: "ipad.and.iphone")
                            }
                        } else {
                            Button { model.ishSetup = true } label: {
                                Label(model.ishConfigured ? "iSH+ isn't running…" : "Set Up iSH+…",
                                      systemImage: "ipad.and.iphone")
                            }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 15, weight: .medium)).frame(width: 36, height: 32)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityLabel("New Session")
                    // ⌘T: supermaschine, as before; ⌥⌘T: iSH+.
                    .background {
                        Button("") { model.newSession(on: model.host) }
                            .keyboardShortcut("t", modifiers: .command).opacity(0)
                        Button("") { model.ish.state == .connected ? model.newSession(on: model.ish) : (model.ishSetup = true) }
                            .keyboardShortcut("t", modifiers: [.option, .command]).opacity(0)
                    }
                } else {
                    Button { model.newSession() } label: {
                        Image(systemName: "plus").font(.system(size: 15, weight: .medium)).frame(width: 36, height: 32)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .keyboardShortcut("t", modifiers: .command)
                }
            }
            .padding(.leading, 20).padding(.trailing, 12)
            .frame(height: 64)
            // A List, not a LazyVStack, for the swipe actions; styled to look the same.
            List {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                    let active = model.selected == s.name
                    let divider = i + 1 < list.count && !active && model.selected != list[i + 1].name
                    SessionRow(model: model, session: s, showGroup: model.category == .all, isActive: active,
                               onClose: { closing = s })
                        .overlay(alignment: .bottom) {
                            if divider { Divider().overlay(Theme.line).padding(.horizontal, 12) }
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            // No .destructive role: that drops the row before the confirmation.
                            Button { closing = s } label: { Label("Close", systemImage: "xmark") }
                                .tint(.red)
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .contentMargins(.top, 4, for: .scrollContent)
            .contentMargins(.bottom, 8, for: .scrollContent)
            .refreshable { await model.refresh() }
        }
        .background(Theme.list.ignoresSafeArea())
        .alert(closing.map { "Close \u{201C}\(model.title(of: $0))\u{201D}?" } ?? "",
               isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
               presenting: closing) { s in
            Button("Close Session", role: .destructive) { model.close(s.name) }
            Button("Cancel", role: .cancel) {}
        } message: { s in
            let h = model.host(of: s.name)
            Text("This kills the tmux session \(h.tmuxName(s.name)) on \(h.displayName). Whatever runs in it stops.")
        }
    }

    @State private var closing: RemoteSession?

    /// The root's size class (RootView sets it): a column reports compact on its own,
    /// even on an iPad in landscape.
    private var compact: Bool { model.compact }

    /// `.automatic` is what the system picks: groups shown in landscape, hidden in portrait.
    private var groupsShown: Bool { columns == .all }

    private var title: String {
        switch model.category {
        case .all: "All Sessions"
        case .ungrouped: "Ungrouped"
        case .group(let id): model.groups.first { $0.id == id }.map(model.groupTitle) ?? ""
        }
    }
}

/// A Mail-style row: title, then folder with git state, then what runs there.
private struct SessionRow: View {
    let model: PadModel
    let session: RemoteSession
    let showGroup: Bool
    let isActive: Bool
    /// Asks before closing: closing kills the tmux session.
    let onClose: () -> Void

    private var onAccent: Color { Theme.onSelection }

    var body: some View {
        let group = model.group(of: session)
        HStack(alignment: .top, spacing: 8) {
            if showGroup, let group {
                Capsule().fill(group.color.color).frame(width: 3)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let agent = session.agent { ClaudeGlyph(status: agent) }
                    Text(model.title(of: session))
                        .font(.body.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(session.lastActivity, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .font(.caption)
                        .foregroundStyle(isActive ? AnyShapeStyle(onAccent.opacity(0.75)) : AnyShapeStyle(.secondary))
                }
                if let git = model.host(of: session.name).git[session.path] {
                    GitLine(status: git, folder: folder, onAccent: isActive)
                } else {
                    Text(folder ?? " ")
                        .font(.callout)
                        .foregroundStyle(isActive ? AnyShapeStyle(onAccent.opacity(0.85)) : AnyShapeStyle(.secondary))
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(isActive ? AnyShapeStyle(onAccent.opacity(0.7)) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? Theme.selection : .clear)
        }
        .foregroundStyle(isActive ? onAccent : Color.primary)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .hoverEffect(.highlight)
        .onTapGesture { model.open(session.name) }
        .draggable(session.name)
        .contextMenu {
            Button("Rename…") { model.renaming = session.name }
            Menu("Move to Group") {
                Button("New Group") { model.newGroup(with: session.name) }
                ForEach(model.groups) { g in
                    Button(model.groupTitle(g)) { model.move(session.name, to: g.id) }
                }
                if group != nil { Button("Remove from Group") { model.move(session.name, to: nil) } }
            }
            Divider()
            Button("Close Session…", role: .destructive) { onClose() }
        }
    }

    private var folder: String? {
        let p = session.path
        guard !p.isEmpty else { return nil }
        let name = (p as NSString).lastPathComponent
        return name == model.title(of: session) ? nil : name
    }

    private var detail: String {
        let h = model.host(of: session.name)
        var parts = [(h.isLocal ? h.displayName + " · " : "") + "tmux \(h.tmuxName(session.name))"]
        if session.agent == nil, !["zsh", "bash", "sh", "ash", "fish"].contains(session.command) { parts.append(session.command) }
        if session.attachedClients > (model.selected == session.name ? 1 : 0) { parts.append("also open elsewhere") }
        return parts.joined(separator: " · ")
    }
}

struct ClaudeGlyph: View {
    let status: AgentStatus

    var body: some View {
        switch status {
        case .busy:
            TimelineView(.animation(minimumInterval: 1 / 12)) { ctx in
                Image(systemName: "asterisk")
                    .rotationEffect(.degrees(ctx.date.timeIntervalSinceReferenceDate * 180))
            }
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.claudeOrange)
        case .waiting:
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.claudeOrange)
        case .idle:
            Image(systemName: "asterisk")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
        }
    }
}

/// Folder, branch chip, ahead/behind, then the uncommitted diff (or a check when clean).
private struct GitLine: View {
    let status: GitStatus
    let folder: String?
    let onAccent: Bool

    var body: some View {
        HStack(spacing: 6) {
            if let folder { Text(folder).lineLimit(1).truncationMode(.middle).layoutPriority(-1) }
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .semibold))
                Text(status.branch ?? status.commit ?? "no commits")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Capsule().fill(onAccent ? Theme.onSelection.opacity(0.2) : Color.primary.opacity(0.08)))
            if status.ahead > 0 { Text("↑\(status.ahead)").monospacedDigit() }
            if status.behind > 0 { Text("↓\(status.behind)").monospacedDigit() }
            Spacer(minLength: 4)
            if status.isClean {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
            } else {
                HStack(spacing: 4) {
                    if status.insertions > 0 || status.deletions > 0 {
                        Text("+\(status.insertions)").foregroundStyle(onAccent ? Theme.onSelection : .green)
                        Text("−\(status.deletions)").foregroundStyle(onAccent ? Theme.onSelection : .red)
                    }
                    if status.untrackedFiles > 0 { Text("?\(status.untrackedFiles)") }
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
        }
        .font(.callout)
        .foregroundStyle(onAccent ? AnyShapeStyle(Theme.onSelection.opacity(0.85)) : AnyShapeStyle(.secondary))
        .lineLimit(1)
    }
}
