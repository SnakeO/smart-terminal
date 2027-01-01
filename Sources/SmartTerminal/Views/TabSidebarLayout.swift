import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SmartTerminalCore

/// How a window lays out its tabs: the Chrome-style strip on top, or Mail-style
/// columns (groups, then sessions, then the terminal).
enum TabLayout: String {
    case strip, sidebar
    static let defaultsKey = "tabLayout"

    static var current: TabLayout {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(TabLayout.init) ?? .sidebar
    }
}

/// What the left column has selected; the middle column lists its tabs, and
/// supermaschine's sessions that belong there but aren't open in a tab.
enum TabCategory: Hashable {
    case all, ungrouped, group(UUID)

    func contains(_ tab: TerminalTab) -> Bool {
        switch self {
        case .all: true
        case .ungrouped: tab.groupID == nil
        case .group(let g): tab.groupID == g
        }
    }
}

/// The three-column layout: groups | sessions | terminal (and the trailing panel).
struct TabSidebarLayout<Detail: View>: View {
    let windowID: UUID
    let model: AppModel
    @ViewBuilder let detail: () -> Detail
    @State private var category: TabCategory = .all
    /// Whether the groups column is showing. The sessions header only needs to indent to clear
    /// the traffic lights when it's hidden (the sessions column then sits at the window's left).
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// The tab last shown in each category, so going back to one shows it again.
    @State private var lastTab: [TabCategory: UUID] = [:]
    @Environment(\.colorScheme) private var colorScheme
    /// Panels in the terminal's colours when it is dark (see PanelPalette).
    private var palette: PanelPalette? { PanelPalette.derived(from: model.sessions.profile.background) }

    var body: some View {
        let window = model.window(windowID)
        NavigationSplitView(columnVisibility: $columnVisibility) {
            CategoryList(windowID: windowID, model: model, selection: $category)
                .navigationSplitViewColumnWidth(min: 140, ideal: 170, max: 260)
        } content: {
            SessionList(windowID: windowID, model: model, category: resolved(category),
                        sidebarCollapsed: columnVisibility != .all)
                .navigationSplitViewColumnWidth(min: 220, ideal: 300, max: 440)
        } detail: {
            // The terminal wins over the lists when the window is narrow.
            VStack(spacing: 0) {
                DetailHeader(windowID: windowID, tab: window?.activeTab, model: model)
                detail()
            }
            .ignoresSafeArea(.container, edges: .top)
            .frame(minWidth: 360)
        }
        .navigationSplitViewStyle(.balanced)
        // Translucent profiles clear the window background; without this the session
        // column and the margin around the floating sidebar showed the desktop.
        .background(palette.map { AnyShapeStyle($0.list) } ?? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)))
        .environment(\.panelPalette, palette)
        .environment(\.colorScheme, palette != nil ? .dark : colorScheme)
        // A tab chosen elsewhere (⌘], a notification, a drop) brings its category along.
        .onChange(of: window?.activeTabID, initial: true) { _, _ in
            guard let tab = model.window(windowID)?.activeTab else { return }
            if !resolved(category).contains(tab) {
                category = tab.groupID.map { .group($0) } ?? .ungrouped
            }
            remember(tab)
        }
        // ⌘1…⌘9: the group itself, not just its tab inside All Sessions.
        .onChange(of: model.shownGroupRequest[windowID]) { _, new in
            guard let new else { return }
            category = .group(new)
            model.shownGroupRequest[windowID] = nil
        }
        #if DEBUG
        .onChange(of: DebugUI.shared.category) { _, new in
            if let new { category = new; DebugUI.shared.category = nil }
        }
        #endif
        // Git state for the rows, only while this layout is on screen.
        .task(id: windowID) {
            while !Task.isCancelled {
                let tabs = model.window(windowID)?.tabs ?? []
                model.git.refresh(Set(tabs.compactMap { SessionRow.folder(of: $0, model: model) }))
                try? await Task.sleep(for: .seconds(4))
            }
        }
        // supermaschine's tmux sessions, also only while on screen.
        .task(id: windowID) {
            while !Task.isCancelled {
                model.host.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        // Picking a category shows one of its sessions, so the terminal matches the list.
        // Picking a category shows the session last shown in it (else its first), so
        // the terminal matches the list.
        .onChange(of: category) { _, new in
            guard let w = model.window(windowID), let active = w.activeTab, !new.contains(active) else { return }
            let last = lastTab[new].flatMap { w.tab($0) }.flatMap { new.contains($0) ? $0 : nil }
            guard let pick = last ?? w.tabs.first(where: new.contains) else { return }
            model.select(pick.id)
        }
    }

    /// Notes `tab` as the one last shown in the category on screen, in its own
    /// group (or Ungrouped), and in All Sessions.
    private func remember(_ tab: TerminalTab) {
        lastTab[category] = tab.id
        lastTab[tab.groupID.map { .group($0) } ?? .ungrouped] = tab.id
        lastTab[.all] = tab.id
    }

    /// A group that no longer exists falls back to everything.
    private func resolved(_ c: TabCategory) -> TabCategory {
        if case .group(let g) = c, !model.displayedGroups(in: windowID).contains(where: { $0.id == g }) { return .all }
        return c
    }
}

enum TabSidebarMetrics {
    /// The columns' top band, level with the traffic lights (Mail's toolbar height).
    static let headerHeight: CGFloat = 60
}

/// Mail's grouped toolbar buttons: icons sharing one glass capsule.
private struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 2, content: content)
            .padding(.horizontal, 4)
            .frame(height: 34)
            .glassEffect(.regular, in: .capsule)
    }
}

/// One icon in a header's glass capsule.
private struct HeaderButton: View {
    let symbol: String
    let help: String
    var highlighted = false
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(highlighted ? Color.accentColor : enabled ? Color.primary : Color.primary.opacity(0.3))
                .frame(width: 32, height: 28)
                .background(Capsule().fill(Color.primary.opacity(hovering && enabled ? 0.1 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Groups column

private struct CategoryList: View {
    let windowID: UUID
    let model: AppModel
    @Binding var selection: TabCategory
    @Environment(\.panelPalette) private var palette

    var body: some View {
        let window = model.window(windowID)
        let tabs = window?.tabs ?? []
        let ungrouped = tabs.filter { $0.groupID == nil }
        let unopened = model.unopenedSessions(in: .ungrouped, window: windowID).count
        // Plain rows, not a selection List: the group rows' double-click and drag
        // handlers swallowed List's single click, so groups couldn't be picked.
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                CategoryRow(title: "All Sessions", icon: .symbol("rectangle.stack"), tabs: tabs,
                            unopened: model.unopenedSessions(in: .all, window: windowID).count, model: model,
                            selected: selection == .all) { selection = .all }
                Text("Groups")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 2)
                ForEach(model.displayedGroups(in: windowID)) { group in
                    GroupCategoryRow(windowID: windowID, group: group,
                                     tabs: window?.tabs(in: group.id) ?? [],
                                     unopened: model.unopenedSessions(in: .group(group.id), window: windowID).count, model: model,
                                     selected: selection == .group(group.id)) { selection = .group(group.id) }
                }
                if !ungrouped.isEmpty || unopened > 0 || model.currentDrag != nil || selection == .ungrouped {
                    CategoryRow(title: "Ungrouped", icon: .symbol("terminal"), tabs: ungrouped, unopened: unopened, model: model,
                                selected: selection == .ungrouped) { selection = .ungrouped }
                        .onDrop(of: [.smartTerminalTab, .smartTerminalGroup],
                                delegate: StripDropDelegate(windowID: windowID, model: model) { _ in .end })
                }
            }
            // Straight under the traffic lights, as Mail's sidebar starts. (Only the
            // session list needs the gap below its header.)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button { newGroup() } label: { Label("New Group", systemImage: "plus") }
                    .buttonStyle(.borderless)
                    .help("New tab in a new group")
                Spacer()
            }
            .labelStyle(.titleAndIcon)
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background { if let palette { palette.side.ignoresSafeArea() } }
    }

    private func newGroup() {
        model.newTab(in: windowID, nextToActive: false)
        guard let tab = model.window(windowID)?.activeTabID else { return }
        model.createGroup(with: tab)
        if let g = model.window(windowID)?.tab(tab)?.groupID {
            selection = .group(g)
            model.editingGroupID = g
        }
    }
}

private enum CategoryIcon {
    case symbol(String), color(Color)
}

private struct CategoryRow: View {
    let title: String
    let icon: CategoryIcon
    let tabs: [TerminalTab]
    /// Sessions on supermaschine that belong here and no tab shows; counted with the tabs.
    var unopened = 0
    let model: AppModel
    let selected: Bool
    var dimmed = false
    let select: () -> Void
    var doubleClick: (() -> Void)?
    var showDragHandle = false

    @State private var hovering = false
    @Environment(\.panelPalette) private var palette

    var body: some View {
        HStack(spacing: 6) {
            if showDragHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .frame(width: 7).opacity(hovering ? 0.8 : 0)
                    .help("Drag to reorder")
            }
            switch icon {
            case .symbol(let s): Image(systemName: s).foregroundStyle(.secondary).frame(width: 16)
            case .color(let c): Circle().fill(c).frame(width: 10, height: 10).frame(width: 16)
            }
            Text(title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(dimmed ? .secondary : .primary)
            Spacer(minLength: 4)
            if tabs.contains(where: { model.attention.contains($0.id) }) {
                Circle().fill(ClaudeGlyph.claudeOrange).frame(width: 7, height: 7)
                    .help("A session here needs you")
            }
            Text("\(tabs.count + unopened)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? (palette.map { AnyShapeStyle($0.selectionSoft) } ?? AnyShapeStyle(.selection))
                               : AnyShapeStyle(Color.primary.opacity(hovering ? 0.06 : 0)))
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { hovering = $0 }
        .onChange(of: model.currentDrag) { _, _ in hovering = false }
        // Same gesture pair as the strip's tabs: select on the first click, edit on a double.
        .onTapGesture(count: 2) { doubleClick?() }
        .simultaneousGesture(TapGesture().onEnded(select))
    }
}

/// A group in the source list: double-click (or the context menu) edits it,
/// tabs dropped on it join it, and it can be dragged to reorder groups.
private struct GroupCategoryRow: View {
    let windowID: UUID
    let group: TabGroup
    let tabs: [TerminalTab]
    let unopened: Int
    let model: AppModel
    let selected: Bool
    let select: () -> Void

    private var hinted: Bool {
        model.activeDropHint == DropHint(windowID: windowID, target: .intoGroup(group.id))
    }

    var body: some View {
        let isHidden = HiddenGroupsStore.shared.isHidden(group.id)
        HStack(spacing: 3) {
            Button { HiddenGroupsStore.shared.toggle(group.id) } label: {
                Image(systemName: isHidden ? "square" : "checkmark.square.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(isHidden ? AnyShapeStyle(.tertiary) : AnyShapeStyle(group.color.color))
                    .frame(width: 18)
            }
            .buttonStyle(.plain)
            .help(isHidden ? "Show in All Sessions" : "Hide from All Sessions")

            CategoryRow(title: group.name.isEmpty ? "Unnamed \(group.color.displayName) Group" : group.name,
                    icon: .color(group.color.color), tabs: tabs, unopened: unopened, model: model,
                    selected: selected, dimmed: group.name.isEmpty || isHidden, select: select,
                    doubleClick: { model.editingGroupID = group.id }, showDragHandle: true)
            .overlay {
                if hinted {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(group.color.color, lineWidth: 2)
                }
            }
            .popover(isPresented: Binding(
                get: { model.editingGroupID == group.id },
                set: { if !$0, model.editingGroupID == group.id { model.editingGroupID = nil } }
            ), arrowEdge: .trailing) {
                GroupEditor(group: group, windowID: windowID, model: model)
            }
            .contextMenu { GroupContextMenu(group: group, windowID: windowID, model: model) }
            .onDrag {
                model.beginDrag(.group(group.id))
                return NSItemProvider(item: group.id.uuidString as NSString,
                                      typeIdentifier: UTType.smartTerminalGroup.identifier)
            }
            .onDrop(of: [.smartTerminalTab, .smartTerminalGroup],
                    delegate: StripDropDelegate(windowID: windowID, model: model) { point in
                        switch model.currentDrag {
                        case .tab, .session: .intoGroup(group.id)
                        case .group(let dragged): dragged == group.id ? nil
                            : point.y < 15 ? .beforeGroup(group.id) : .afterGroup(group.id)
                        case nil: nil
                        }
                    })
        }
    }
}

/// The band above the terminal, level with the session header: what this terminal
/// is on the left, the trailing panel's toggle at the far right (above that panel).
private struct DetailHeader: View {
    let windowID: UUID
    let tab: TerminalTab?
    let model: AppModel
    @Environment(\.panelPalette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            GlassGroup {
                HeaderButton(symbol: "chevron.left", help: "Back (⌃⌘←)",
                             enabled: model.canGoInHistory(-1, in: windowID)) { model.goInHistory(-1, in: windowID) }
                HeaderButton(symbol: "chevron.right", help: "Forward (⌃⌘→)",
                             enabled: model.canGoInHistory(1, in: windowID)) { model.goInHistory(1, in: windowID) }
            }
            VStack(alignment: .leading, spacing: 1) {
                if let tab {
                    Text(tab.displayTitle).font(.title3.weight(.bold)).lineLimit(1).truncationMode(.middle)
                    if let cwd = tab.cwd.map(TerminalSession.tildePath),
                       cwd != tab.displayTitle {
                        Text(cwd)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                }
            }
            Spacer(minLength: 8)
            let open = model.isSidebarOpen(windowID)
            GlassGroup {
                if AppLock.shared.enabled {
                    HeaderButton(symbol: "lock", help: "Lock Smart Terminal (⇧⌘L)") { AppLock.shared.lock() }
                }
                HeaderButton(symbol: "sidebar.right", help: open ? "Hide Sidebar (⌃⌘S)" : "Show Sidebar (⌃⌘S)",
                             highlighted: open) { model.toggleSidebar(windowID) }
            }
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .padding(.top, 10)
        .frame(maxWidth: .infinity)
        .frame(height: TabSidebarMetrics.headerHeight, alignment: .top)
        .background { if let palette { palette.head.ignoresSafeArea() } }
        .overlay(alignment: .bottom) { Divider().overlay(palette?.line ?? .clear) }
    }
}

/// A row's git line: folder, branch chip, ahead/behind, then the uncommitted diff
/// as +12 −4 on the right (or a check when clean).
private struct GitLine: View {
    @Environment(\.panelPalette) private var paletteForAccent
    /// Text on the selected row: white on the system accent, dark on Claude amber.
    private var onAccentColor: Color { paletteForAccent?.onSelection ?? .white }
    let status: GitStatus
    let folder: String?
    /// On the selected row's accent fill, where green and red don't read.
    let onAccent: Bool
    var showBranch = true
    var showCounts = true

    private var secondary: AnyShapeStyle {
        onAccent ? AnyShapeStyle(onAccentColor.opacity(0.85)) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let folder {
                Text(folder).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
            }
            if showBranch {
                branchChip
                if status.ahead > 0 || status.behind > 0 {
                    HStack(spacing: 3) {
                        if status.ahead > 0 { Text("↑\(status.ahead)") }
                        if status.behind > 0 { Text("↓\(status.behind)") }
                    }
                    .monospacedDigit()
                    .help("\(status.ahead) ahead, \(status.behind) behind upstream")
                }
            }
            Spacer(minLength: 4)
            if showCounts { diff }
        }
        .font(.callout)
        .foregroundStyle(secondary)
        .lineLimit(1)
    }

    private var branchChip: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .semibold))
            Text(status.branch ?? status.commit ?? "no commits")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .background(Capsule().fill(onAccent ? onAccentColor.opacity(0.2) : Color.primary.opacity(0.08)))
        .help(status.branch.map { "Branch \($0)" } ?? "Detached HEAD")
    }

    @ViewBuilder private var diff: some View {
        if status.isClean {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .help("No uncommitted changes")
        } else {
            HStack(spacing: 4) {
                if status.insertions > 0 || status.deletions > 0 {
                    Text("+\(status.insertions)")
                        .foregroundStyle(onAccent ? AnyShapeStyle(onAccentColor) : AnyShapeStyle(Color.green))
                    Text("−\(status.deletions)")
                        .foregroundStyle(onAccent ? AnyShapeStyle(onAccentColor) : AnyShapeStyle(Color.red))
                }
                if status.untrackedFiles > 0 {
                    Text("?\(status.untrackedFiles)")
                        .help(status.untrackedFiles == 1 ? "1 untracked file" : "\(status.untrackedFiles) untracked files")
                }
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .help("\(status.changedFiles) changed, \(status.untrackedFiles) untracked · +\(status.insertions) −\(status.deletions) lines")
        }
    }
}

// MARK: - Sessions column

private struct SessionList: View {
    let windowID: UUID
    let model: AppModel
    let category: TabCategory
    /// True when the groups column is hidden and this column sits at the window's left edge,
    /// under the traffic lights and sidebar toggle — then the header indents to clear them.
    /// Driven by the split view's columnVisibility binding in the parent.
    let sidebarCollapsed: Bool
    @Environment(\.panelPalette) private var palette

    var body: some View {
        let window = model.window(windowID)
        let rows = model.rows(in: category, window: windowID)
        let marker = GroupMarkerStore.shared.style
        // A plain stack, not a List: List's own click handling fought the rows'
        // drag and hover handlers, so a click only selected when it landed just right.
        VStack(spacing: 0) {
            header(count: rows.count)
            ScrollViewReader { proxy in
              ScrollView {
                // A little space between the card-style rows, so no hairline is needed.
                LazyVStack(spacing: 5) {
                    if category == .all, marker.groupsRows {
                        ForEach(groupSections()) { sec in
                            groupSection(sec, boxed: marker == .box)
                        }
                    } else {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { _, row in
                            rowView(row, showBar: category == .all && marker == .bar)
                        }
                    }
                    if category == .ungrouped, model.host.unreachable {
                        Text("\(HostSessions.host) can’t be reached, so its sessions aren’t listed.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 10).padding(.bottom, 8)
              }
              // Scroll-wheel over the list switches session instead of scrolling it.
              .overlay(ScrollToSwitch { dir in
                  let ids = rows.compactMap(\.tabID)
                  guard !ids.isEmpty else { return }
                  let i = window?.activeTabID.flatMap { ids.firstIndex(of: $0) } ?? (dir > 0 ? -1 : 0)
                  // Clamp at the ends — scrolling past the first/last session stays put, no wrap.
                  model.select(ids[min(ids.count - 1, max(0, i + dir))])
              })
              .onChange(of: window?.activeTabID) { _, id in
                  if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id.uuidString, anchor: .center) } }
              }
            }
        }
        .background { if let palette { palette.list.ignoresSafeArea() } }
        // Up under the transparent title bar, so the header sits level with the traffic lights.
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: - Grouped layout (Group headers / Bordered group markers)

    private struct GroupSection: Identifiable {
        let id: String
        let group: TabGroup?
        let title: String
        let rows: [AppModel.SessionListRow]
    }

    /// Splits the All Sessions list into one section per group (plus Ungrouped), in the sidebar's
    /// order, dropping empty ones.
    private func groupSections() -> [GroupSection] {
        var out: [GroupSection] = []
        let hidden = HiddenGroupsStore.shared.hidden
        for g in model.displayedGroups(in: windowID) where !hidden.contains(g.id) {
            let rows = model.rows(in: .group(g.id), window: windowID)
            if !rows.isEmpty { out.append(GroupSection(id: g.id.uuidString, group: g, title: g.name, rows: rows)) }
        }
        let ungrouped = model.rows(in: .ungrouped, window: windowID)
        if !ungrouped.isEmpty { out.append(GroupSection(id: "ungrouped", group: nil, title: "Ungrouped", rows: ungrouped)) }
        return out
    }

    @ViewBuilder private func rowView(_ row: AppModel.SessionListRow, showBar: Bool) -> some View {
        let window = model.window(windowID)
        switch row {
        case .tab(let tab):
            SessionRow(windowID: windowID, tab: tab,
                       group: tab.groupID.flatMap { window?.group($0) },
                       showsGroupBar: showBar,
                       isActive: window?.activeTabID == tab.id, model: model)
        case .unopened(let session):
            UnopenedRow(windowID: windowID, session: session,
                        group: category == .all ? model.shared.group(of: session.name).flatMap(model.group) : nil,
                        model: model)
        }
    }

    private func sectionHeader(_ sec: GroupSection) -> some View {
        HStack(spacing: 8) {
            Circle().fill(sec.group?.color.color ?? Color.gray).frame(width: 9, height: 9)
            Text(sec.title.uppercased()).font(.system(size: 11, weight: .bold)).tracking(0.5).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text("\(sec.rows.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 2)
    }

    @ViewBuilder private func groupSection(_ sec: GroupSection, boxed: Bool) -> some View {
        let tint = sec.group?.color.color ?? Color.gray
        VStack(alignment: .leading, spacing: 5) {
            sectionHeader(sec)
            ForEach(sec.rows) { rowView($0, showBar: false) }
        }
        .padding(boxed ? 7 : 0)
        // Bordered group: just the colored border, no tinted fill.
        .overlay { if boxed { RoundedRectangle(cornerRadius: 13).strokeBorder(tint.opacity(0.45), lineWidth: 1) } }
        .padding(.bottom, boxed ? 6 : 10)
    }

    /// Mail's list header: big title, a count below it, and grouped glass buttons.
    private func header(count: Int) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title3.weight(.bold)).lineLimit(1)
                Text(count == 1 ? "1 session" : "\(count) sessions")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            GlassGroup {
                HeaderButton(symbol: "plus", help: "New Tab Here (⌘T)", action: newTab)
            }
        }
        // Collapsed sidebar: the traffic lights and the toggle sit where the title would.
        .padding(.leading, sidebarCollapsed ? 150 : 20).padding(.trailing, 10)
        .animation(.snappy(duration: 0.25), value: sidebarCollapsed)
        .padding(.top, 10)
        .frame(height: TabSidebarMetrics.headerHeight, alignment: .top)
    }

    private var title: String {
        switch category {
        case .all: "All Sessions"
        case .ungrouped: "Ungrouped"
        case .group(let g):
            model.group(g).map { $0.name.isEmpty ? "Unnamed \($0.color.displayName) Group" : $0.name } ?? ""
        }
    }

    private func newTab() {
        switch category {
        case .group(let g): model.newTab(inGroup: g, window: windowID)
        case .all, .ungrouped: model.newTab(in: windowID, nextToActive: false)
        }
    }
}

/// A Mail-style row: title, then folder and running command, then Claude's last prompt as the preview.
/// Turns scroll-wheel over the session list into next/previous session, instead of scrolling the
/// list. Click-through — it only consumes scroll (via a local monitor), so taps and drags on the
/// rows are untouched. `step(+1)` is the next session, `step(-1)` the previous.
private struct ScrollToSwitch: NSViewRepresentable {
    let step: (Int) -> Void
    func makeNSView(context: Context) -> Catcher { Catcher(step: step) }
    func updateNSView(_ view: Catcher, context: Context) { view.step = step }

    final class Catcher: NSView {
        var step: (Int) -> Void
        private var monitor: Any?
        private var accum: CGFloat = 0
        init(step: @escaping (Int) -> Void) { self.step = step; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        // Only the scroll is wanted; clicks and drags fall through to the rows.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Pull out Sendable values; NSEvent/NSWindow can't cross onto the main actor.
                let deltaY = event.scrollingDeltaY, precise = event.hasPreciseScrollingDeltas
                let isMomentum = event.momentumPhase != [], loc = event.locationInWindow
                let winNum = event.windowNumber, modsRaw = event.modifierFlags.rawValue
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.window?.windowNumber == winNum else { return false }
                    guard self.convert(self.bounds, to: nil).contains(loc) else { return false }
                    // Switch only with the configured modifier held (default ⌥); otherwise return the
                    // event so the list scrolls normally.
                    let mods = NSEvent.ModifierFlags(rawValue: modsRaw)
                    switch ScrollSwitchKey(rawValue: UserDefaults.standard.string(forKey: ScrollSwitchKey.defaultsKey) ?? "") ?? .option {
                    case .off: return false
                    case .any: break
                    case .option:  guard mods.contains(.option)  else { return false }
                    case .command: guard mods.contains(.command) else { return false }
                    case .control: guard mods.contains(.control) else { return false }
                    case .shift:   guard mods.contains(.shift)   else { return false }
                    }
                    if isMomentum { return true } // swallow a trackpad fling; don't race through tabs
                    if precise {
                        self.accum += deltaY
                        let notch: CGFloat = 24
                        while abs(self.accum) >= notch {
                            self.step(self.accum < 0 ? 1 : -1)
                            self.accum -= self.accum < 0 ? -notch : notch
                        }
                    } else if deltaY != 0 {
                        self.step(deltaY < 0 ? 1 : -1) // one step per wheel notch (down = next)
                    }
                    return true
                }
                return handled ? nil : event
            }
        }
        // The monitor is torn down above when the view leaves its window, so no deinit is needed
        // (and a @MainActor view's deinit can't touch the non-Sendable monitor under Swift 6).
    }
}

private struct SessionRow: View {
    @Environment(\.panelPalette) private var paletteForAccent
    /// Text on the selected row: white on the system accent, dark on Claude amber.
    private var onAccentColor: Color { paletteForAccent?.onSelection ?? .white }
    let windowID: UUID
    let tab: TerminalTab
    /// The tab's group — always passed, so the tab's color can inherit it even in a
    /// single-group view; `showsGroupBar` decides whether the membership bar is drawn.
    let group: TabGroup?
    let showsGroupBar: Bool
    let isActive: Bool
    let model: AppModel

    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private var isRenaming: Bool { model.renamingTabID == tab.id }
    private var agent: AgentSnapshot? { model.agents[tab.id] }
    private var effectiveColor: GroupColor? { tab.effectiveColor(in: group) }
    /// The active row's fill is a solid, light color, so its text switches to the color's
    /// dark on-color for contrast; inactive rows keep the normal light text.
    private var contentColor: Color { isActive && IndicatorStore.shared.selection.flipsText ? (effectiveColor?.onColor ?? .primary) : .primary }
    private var secondaryStyle: AnyShapeStyle { isActive ? AnyShapeStyle(contentColor.opacity(0.72)) : AnyShapeStyle(.secondary) }
    private var tertiaryStyle: AnyShapeStyle { isActive ? AnyShapeStyle(contentColor.opacity(0.55)) : AnyShapeStyle(.tertiary) }
    /// An agent on this tab is waiting on the person (needs an answer, or finished and unseen).
    private var needsAttention: Bool {
        if let agent { return agent.status == .waiting || model.attention.contains(tab.id) }
        return model.attention.contains(tab.id)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if showsGroupBar, let group {
                Capsule().fill(group.color.color).frame(width: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if fields.isOn(.icon) { indicator }
                    if fields.isOn(.name) || isRenaming { titleView }
                    Spacer(minLength: 4)
                    if let tmux = tmuxPill { TmuxPill(label: tmux.label, help: tmux.help, onAccent: isActive) }
                    closeButton.opacity(hovering || isActive ? 1 : 0)
                }
                if let sub = subtitleLine {
                    Text(sub).font(.callout).foregroundStyle(secondaryStyle).lineLimit(1).truncationMode(.middle)
                }
                if fields.isOn(.branch) || fields.isOn(.counts),
                   let git = model.git.status(for: Self.folder(of: tab, model: model)) {
                    GitLine(status: git, folder: nil, onAccent: isActive,
                            showBranch: fields.isOn(.branch), showCounts: fields.isOn(.counts))
                }
                if fields.isOn(.prompt), let prompt = agent?.lastPrompt {
                    Text(prompt).font(.callout).foregroundStyle(tertiaryStyle).lineLimit(2)
                }
                if fields.isOn(.status), let st = statusLine {
                    Text(st).font(.callout).foregroundStyle(tertiaryStyle).lineLimit(1)
                }
                if fields.isOn(.tokens), let tok = tokensLine {
                    Text(tok).font(.callout).foregroundStyle(tertiaryStyle).lineLimit(1).monospacedDigit()
                }
                if fields.isOn(.sessionID), let sid = agent?.sessionID, !sid.isEmpty {
                    Text("…" + sid.suffix(12)).font(.callout).foregroundStyle(tertiaryStyle).lineLimit(1).monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background {
            TabSelectionBackground(tint: effectiveColor?.color ?? .gray, isActive: isActive, hovering: hovering,
                                   isIdle: agent?.status == .idle, selection: IndicatorStore.shared.selection, cornerRadius: 8)
        }
        .attention(IndicatorStore.shared.attention, color: effectiveColor?.color ?? .orange,
                   active: needsAttention && !isActive, cornerRadius: 8)
        .selectionLift(IndicatorStore.shared.selection, isActive)
        .foregroundStyle(contentColor)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
        .onChange(of: model.currentDrag) { _, _ in hovering = false }
        // Same gesture pair as the strip's tabs: select on the first click, rename on a double.
        .onTapGesture(count: 2) { model.renamingTabID = tab.id }
        .simultaneousGesture(TapGesture().onEnded { model.select(tab.id) })
        .contextMenu { TabContextMenu(tab: tab, windowID: windowID, model: model) }
        .overlay(alignment: .top) { if hint == .beforeTab(tab.id) { dropLine.offset(y: -2) } }
        .overlay(alignment: .bottom) { if hint == .afterTab(tab.id) { dropLine.offset(y: 2) } }
        .onDrag {
            model.beginDrag(.tab(tab.id))
            return NSItemProvider(item: tab.id.uuidString as NSString,
                                  typeIdentifier: UTType.smartTerminalTab.identifier)
        } preview: {
            Text(tab.displayTitle).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
        }
        .onDrop(of: [.smartTerminalTab, .smartTerminalGroup],
                delegate: StripDropDelegate(windowID: windowID, model: model) { point in
                    point.y < 24 ? .beforeTab(tab.id) : .afterTab(tab.id)
                })
    }

    /// tmux in this tab: live while a client is in front, else what a restart would bring back.
    private var tmuxPill: (label: String, help: String)? {
        if let r = model.liveRemote[tab.id] ?? tab.remoteSession {
            let host = r.host.map { String($0.split(separator: ".").first ?? Substring($0)) }
            return (host.map { "tmux · \($0)" } ?? "tmux",
                    "tmux \(r.session.map { "“\($0)” " } ?? "")on \(r.host ?? "a remote host"), over ssh")
        }
        if let t = model.liveTmux[tab.id] ?? tab.tmuxSession {
            return ("tmux", "tmux session “\(t.session)”")
        }
        return nil
    }

    private var hint: DropTarget? {
        model.activeDropHint?.windowID == windowID ? model.activeDropHint?.target : nil
    }

    private var dropLine: some View {
        Capsule().fill(group?.color.color ?? .accentColor).frame(height: 3)
    }

    @ViewBuilder private var titleView: some View {
        if isRenaming {
            TextField("Tab name", text: $draft)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onSubmit(commitRename)
                .onExitCommand { model.renamingTabID = nil }
                .onChange(of: fieldFocused) { _, focused in if !focused { commitRename() } }
                .onAppear {
                    draft = tab.customTitle ?? tab.displayTitle
                    DispatchQueue.main.async { fieldFocused = true }
                }
        } else {
            Text(tab.displayTitle)
                .font(.body.weight(.semibold))
                .lineLimit(1).truncationMode(.middle)
        }
    }

    /// Folder, and what runs in it when that isn't already the title.
    /// The folder git runs in: the shell's live one, else the last one saved.
    static func folder(of tab: TerminalTab, model: AppModel) -> String? {
        model.sessions.currentDirectory(of: tab.id) ?? tab.cwd
    }

    /// The folder's name, when the title doesn't already say it.
    private var folderLabel: String? {
        guard let cwd = Self.folder(of: tab, model: model) else { return nil }
        let folder = TerminalSession.prettyFolder(cwd)
        return folder == tab.displayTitle ? nil : folder
    }

    private var detail: String? {
        var parts: [String] = []
        if let cwd = agent?.cwd ?? tab.cwd {
            let folder = TerminalSession.prettyFolder(cwd)
            if folder != tab.displayTitle { parts.append(folder) }
        }
        if let cmd = model.titleBars[tab.id]?.command, !tab.displayTitle.contains(cmd) { parts.append(cmd) }
        if let n = agent?.prNumber { parts.append("PR #\(n)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var fields: TileFieldStore { TileFieldStore.shared }

    /// Folder · agent kind — the fields that share the subtitle line.
    private var subtitleLine: String? {
        var parts: [String] = []
        if fields.isOn(.folder), let cwd = Self.folder(of: tab, model: model) {
            parts.append(TerminalSession.prettyFolder(cwd))
        }
        if fields.isOn(.agentKind), let kind = agent?.providerID.rawValue { parts.append(kind) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var statusLine: String? {
        guard let agent else { return nil }
        switch agent.status {
        case .busy:    return "Working"
        case .waiting: return agent.waitingFor ?? "Waiting for you"
        case .idle:    return "Idle"
        }
    }

    private var tokensLine: String? {
        guard let n = agent?.usage?.contextTokens, n > 0 else { return nil }
        return Self.compactCount(n) + " context"
    }

    private static func compactCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(n / 1000)k" }
        return "\(n)"
    }

    @ViewBuilder private var indicator: some View {
        if let agent {
            ClaudeGlyph(status: agent.status, waiting: model.attention.contains(tab.id))
        } else if model.attention.contains(tab.id) {
            Image(systemName: "bell.fill").font(.system(size: 9)).foregroundStyle(.orange)
        } else if model.activity.contains(tab.id) {
            Circle().fill(group?.color.color ?? .accentColor).frame(width: 6, height: 6)
        }
    }

    private var closeButton: some View {
        Button { model.requestCloseTab(tab.id) } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        // Track the title's colour (dimmed) so the × stays visible on dark/black cards, where a
        // plain .secondary grey washed out.
        .foregroundStyle(isActive ? AnyShapeStyle(onAccentColor.opacity(0.85)) : AnyShapeStyle(contentColor.opacity(0.75)))
        .help("Close Tab (⌘W)")
    }

    private func commitRename() {
        guard isRenaming else { return }
        model.rename(tab: tab.id, to: draft == tab.autoTitle ? nil : draft)
        model.renamingTabID = nil
    }
}

/// A session on supermaschine no tab here shows: its name, then folder, last activity,
/// and whether a client elsewhere (the iPad, another terminal) is attached. A click
/// opens it in a new tab; dragged, it joins a group without opening.
private struct UnopenedRow: View {
    let windowID: UUID
    let session: RemoteTmuxSession
    /// Shown as a color bar in "All Sessions", as on the tabs' rows.
    let group: TabGroup?
    let model: AppModel
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let group {
                Capsule().fill(group.color.color).frame(width: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(session.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if session.attached > 0 {
                        TmuxPill(label: "attached elsewhere",
                                 help: session.attached == 1 ? "1 client attached" : "\(session.attached) clients attached",
                                 onAccent: false)
                    }
                }
                HStack(spacing: 4) {
                    Text(session.displayPath).lineLimit(1).truncationMode(.head).layoutPriority(-1)
                    Text("·")
                    Text(session.activity, format: .relative(presentation: .named))
                }
                .font(.callout).lineLimit(1)
            }
            .foregroundStyle(.secondary) // dimmer than a tab: nothing is open here yet
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0))
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
        .onChange(of: model.currentDrag) { _, _ in hovering = false }
        .onTapGesture { model.openSession(session.name, in: windowID) }
        .help("Open “\(session.name)” on \(HostSessions.host) in a new tab")
        .contextMenu {
            Button("Open in New Tab") { model.openSession(session.name, in: windowID) }
            Divider()
            let current = model.shared.group(of: session.name)
            Button("Add to New Group") { model.createGroup(withSession: session.name) }
            let others = model.displayedGroups(in: windowID).filter { $0.id != current }
            if !others.isEmpty {
                Menu("Add to Group") {
                    ForEach(others) { g in
                        Button(g.name.isEmpty ? "Unnamed \(g.color.displayName) Group" : g.name) {
                            model.moveSession(session.name, to: g.id)
                        }
                    }
                }
            }
            if current != nil { Button("Remove from Group") { model.moveSession(session.name, to: nil) } }
            Divider()
            Button("Close tmux Session…", role: .destructive) { model.requestKillSession(session.name) }
        }
        .overlay(alignment: .top) { if hint == .beforeSession(session.name) { dropLine.offset(y: -2) } }
        .overlay(alignment: .bottom) { if hint == .afterSession(session.name) { dropLine.offset(y: 2) } }
        .onDrag {
            model.beginDrag(.session(session.name))
            return NSItemProvider(item: session.name as NSString, typeIdentifier: UTType.smartTerminalTab.identifier)
        } preview: {
            Text(session.name).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
        }
        .onDrop(of: [.smartTerminalTab],
                delegate: StripDropDelegate(windowID: windowID, model: model) { point in
                    point.y < 24 ? .beforeSession(session.name) : .afterSession(session.name)
                })
    }

    private var hint: DropTarget? {
        model.activeDropHint?.windowID == windowID ? model.activeDropHint?.target : nil
    }

    private var dropLine: some View {
        Capsule().fill(group?.color.color ?? .accentColor).frame(height: 3)
    }
}

/// "tmux" at the top right of a session row: the session lives in tmux (locally or over ssh).
private struct TmuxPill: View {
    @Environment(\.panelPalette) private var paletteForAccent
    /// Text on the selected row: white on the system accent, dark on Claude amber.
    private var onAccentColor: Color { paletteForAccent?.onSelection ?? .white }
    let label: String
    let help: String
    let onAccent: Bool

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .foregroundStyle(onAccent ? AnyShapeStyle(onAccentColor) : AnyShapeStyle(.secondary))
            .background(Capsule().fill(onAccent ? onAccentColor.opacity(0.18) : Color.primary.opacity(0.07)))
            .overlay(Capsule().strokeBorder(onAccent ? onAccentColor.opacity(0.35) : Color.primary.opacity(0.15), lineWidth: 0.5))
            .fixedSize()
            .help(help)
    }
}
