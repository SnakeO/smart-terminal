import AppKit
import Observation
import SmartTerminalCore

/// Opens and closes real windows on behalf of the model.
@MainActor
protocol WindowManaging: AnyObject {
    func openWindow(for windowID: UUID)
    func closeWindow(for windowID: UUID)
    func focusWindow(for windowID: UUID)
    func moveWindow(for windowID: UUID, to frame: WindowFrame)
}

enum DragPayload: Equatable {
    case tab(UUID)
    case group(UUID)
    /// A session on supermaschine no tab is showing.
    case session(String)
}

/// Inputs for a Terminal.app-style window title.
struct TitleBarInfo: Equatable {
    /// Verbatim OSC 0/2 title, e.g. "◐ Fix drag bug" (animates with Claude's spinner).
    var programTitle: String?
    var command: String?
    var cols: Int
    var rows: Int
}

struct DropHint: Equatable {
    let windowID: UUID
    let target: DropTarget
}

/// Single source of truth for the UI. Every layout mutation goes through
/// `mutate`, which also schedules a debounced save.
@MainActor
@Observable
final class AppModel {
    private(set) var layout: AppLayout

    // Transient UI state (not persisted).
    var renamingTabID: UUID?
    var editingGroupID: UUID?
    var currentDrag: DragPayload?
    /// ⌘1…⌘9 picked a group: the sidebar layout shows it in its left column (per window).
    var shownGroupRequest: [UUID: UUID] = [:]
    var dropHint: DropHint?
    /// What views draw: a hint only counts while a drag is actually in flight.
    var activeDropHint: DropHint? { currentDrag == nil ? nil : dropHint }
    /// Tabs that rang the bell while in the background.
    private(set) var attention: Set<UUID> = []
    /// Tabs that printed output while in the background.
    private(set) var activity: Set<UUID> = []
    /// Per tab: what Terminal.app would show in the title bar (not persisted).
    private(set) var titleBars: [UUID: TitleBarInfo] = [:]
    /// Claude Code sessions running in tabs.
    private(set) var agents: [UUID: AgentSnapshot] = [:]
    /// Bumped whenever the terminal profile changes, so SwiftUI chrome that derives its colors
    /// from the profile (sidebar tint, margins, blur) re-renders.
    private(set) var profileRevision = 0
    /// Per window: the tabs it showed, for Back and Forward.
    private(set) var tabHistory: [UUID: TabHistory] = [:]
    /// Tabs holding a command Claude proposed, until it runs (see ProposedCommands.swift).
    var proposedCommands: [UUID: ProposedCommand] = [:]
    @ObservationIgnored let proposals = ProposalBook()
    /// Rooms: inter-agent messages for talk-enabled groups (see AgentRooms.swift). Kept out
    /// of observation so a peer message never redraws the tab strip, sidebar or terminal.
    @ObservationIgnored let rooms = RoomBook()

    /// Per-window sidebar state; windows never toggled follow the last toggle anywhere.
    private var sidebarOpen: [UUID: Bool] = [:]
    private var sidebarDefault = UserDefaults.standard.bool(forKey: "sidebarOpen")

    @ObservationIgnored let sessions = SessionRegistry()
    @ObservationIgnored let clipboard = ClipboardHistory()
    @ObservationIgnored let git = GitStatusStore()
    @ObservationIgnored let host = HostSessionStore()
    /// The groups every device sees (see SharedGroups.swift). Changed by `mutate`,
    /// `changeShared` and `takeOn` only.
    private(set) var shared: GroupSnapshot
    @ObservationIgnored private var tracker = GroupTracker()
    @ObservationIgnored var groupSync: GroupSync?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var inbox: ShellInbox?
    @ObservationIgnored weak var windows: WindowManaging?
    @ObservationIgnored var notifier: Notifier?
    @ObservationIgnored private let store: LayoutStore
    /// Voice dictation coordinator (push-to-talk → speech → interpreter → deliver). Observed directly
    /// by the HUD, so it's ignored here.
    @ObservationIgnored lazy var voice = VoiceCoordinator(model: self)
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(store: LayoutStore = .default()) {
        self.store = store
        self.layout = store.load() ?? AppLayout()
        self.shared = (try? Data(contentsOf: store.url.deletingLastPathComponent().appendingPathComponent("groups.json")))
            .flatMap { try? JSONDecoder().decode(GroupSnapshot.self, from: $0) } ?? GroupSnapshot()
        sessions.model = self
        clipboard.localSource = { [weak self] in
            guard let self, let wid = (NSApp.keyWindow as? TerminalWindow)?.windowID else { return nil }
            return self.window(wid)?.activeTab?.displayTitle
        }
        clipboard.start()
        ShellIntegration.install() // before any tab's shell starts, and before the inbox is watched
        inbox = ShellInbox { [weak self] id, text in self?.proposalFinished(id: id, report: text) }
    }

    // MARK: - Agent tools

    /// The tab an agent tool named: its `SMART_TERMINAL_TAB`, or "-" or nothing for
    /// the tab you're in (a tool inside tmux can't know its tab).
    func agentTab(_ name: String?) -> UUID? {
        if let name, let id = UUID(uuidString: name), windowID(containingTab: id) != nil { return id }
        let key = (NSApp.keyWindow as? TerminalWindow).flatMap { window($0.windowID)?.activeTabID }
        return key ?? layout.windows.first?.activeTabID
    }

    // MARK: - Sidebar

    func isSidebarOpen(_ windowID: UUID) -> Bool { sidebarOpen[windowID] ?? sidebarDefault }

    func setSidebar(_ windowID: UUID, open: Bool) {
        sidebarOpen[windowID] = open
        sidebarDefault = open
        UserDefaults.standard.set(open, forKey: "sidebarOpen")
    }

    func toggleSidebar(_ windowID: UUID) { setSidebar(windowID, open: !isSidebarOpen(windowID)) }

    /// Types `text` into the window's active tab as a paste (bracketed when the
    /// program asked for it, so shells and Claude Code don't run it line by line).
    func paste(_ text: String, inWindow windowID: UUID) {
        guard let t = window(windowID)?.activeTabID, let s = sessions.existing(t) else { return }
        let bracketed = s.view.getTerminal().bracketedPasteMode
        if bracketed { s.view.send(txt: "\u{1b}[200~") }
        s.view.send(txt: text)
        if bracketed { s.view.send(txt: "\u{1b}[201~") }
        s.view.window?.makeFirstResponder(s.view)
    }

    // MARK: - Lookup

    func window(_ id: UUID) -> WindowLayout? { layout.window(id) }

    func windowID(containingTab tabID: UUID) -> UUID? { layout.windowID(containingTab: tabID) }

    // MARK: - Mutation plumbing

    func mutate(_ change: (inout AppLayout) -> Void) {
        let shown = Dictionary(layout.windows.map { ($0.id, $0.activeTabID) }, uniquingKeysWith: { a, _ in a })
        change(&layout)
        noteGroups()
        reconcileRooms() // revoke room access for tabs/groups that just lost it
        for w in layout.windows where w.activeTabID != shown[w.id] ?? nil {
            if let t = w.activeTabID { tabHistory[w.id, default: TabHistory()].visit(t) }
        }
        scheduleSave()
    }

    var supportDirectory: URL { store.url.deletingLastPathComponent() }

    // MARK: - Terminal profile (read from Terminal.app)

    /// Every profile Terminal.app defines, for the picker in Settings.
    var availableProfiles: [TerminalProfile] { TerminalAppImporter.allProfiles() }
    /// The active profile's name, and Terminal's default (shown as "Default").
    var activeProfileName: String { sessions.profile.name }
    var terminalDefaultProfileName: String? { TerminalAppImporter.defaultName }

    /// Pick a Terminal.app profile by name (nil = follow Terminal's default): persist it, apply
    /// it to every open terminal, and refresh the chrome. Profiles are read-only here — edits
    /// happen in Terminal → Settings → Profiles.
    func selectTerminalProfile(_ name: String?) {
        TerminalProfile.selectedName = name
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        sessions.setProfile(TerminalProfile.load(dark: dark))
        profileRevision += 1
    }

    /// Takes what just changed in the tabs into the shared groups.
    private func noteGroups() {
        var s = shared
        tracker.absorb(layout.windows, live: liveRemote, into: &s)
        if s != shared { shared = s; scheduleSync() }
    }

    /// A change to groups or sessions no tab shows.
    func changeShared(_ change: (inout GroupSnapshot) -> Void) {
        var s = shared
        change(&s)
        guard s != shared else { return }
        shared = s
        scheduleSave()
        scheduleSync()
    }

    /// After a moment, so a name being typed goes out once.
    private func scheduleSync() {
        guard groupSync != nil else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.syncGroups()
        }
    }

    /// Makes the windows and the lists match groups merged with other devices'.
    func takeOn(_ result: GroupMerge.Result) {
        guard result.snapshot != shared || !result.renamed.isEmpty else { return }
        var l = layout
        let emptied = l.apply(result, over: shared, live: liveRemote)
        if l != layout { layout = l }
        shared = result.snapshot
        tracker.settle(layout.windows, live: liveRemote)
        if let e = editingGroupID, let to = result.renamed[e] { editingGroupID = to }
        scheduleSave()
        emptied.forEach { closeIfEmptied($0) }
    }

    // MARK: - Back and Forward

    func canGoInHistory(_ direction: Int, in windowID: UUID) -> Bool {
        guard let w = window(windowID) else { return false }
        return tabHistory[windowID]?.canMove(direction) { w.tab($0) != nil } ?? false
    }

    /// Shows the tab before (-1) or after (+1) in the window's history.
    func goInHistory(_ direction: Int, in windowID: UUID) {
        guard let w = window(windowID),
              let t = tabHistory[windowID]?.move(direction, exists: { w.tab($0) != nil }) else { return }
        select(t)
    }

    func update(_ windowID: UUID, _ change: (inout WindowLayout) -> Void) {
        mutate { $0.update(windowID, change) }
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        do { try store.save(layout) } catch { NSLog("SmartTerminal: save failed: \(error)") }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(shared).write(to: supportDirectory.appendingPathComponent("groups.json"), options: .atomic)
        } catch { NSLog("SmartTerminal: saving groups failed: \(error)") }
    }

    /// Removes `claude-sessions.json`, the session index written for Mobile Agent until
    /// 0.15.1 (dropped 2026-11-10), so a stale copy doesn't linger.
    func removeOldSessionIndex() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent().appendingPathComponent("claude-sessions.json"))
    }

    /// Removes the Chromium profile the browser pane kept until 0.15.6 (its logins,
    /// cache: easily 100+ MB). The pane is gone since 0.16.0. In the background: it's big.
    func removeOldBrowserData() {
        let dir = ShellIntegration.supportDir.appendingPathComponent("Chromium", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        Task.detached(priority: .background) { try? FileManager.default.removeItem(at: dir) }
    }

    // MARK: - Windows

    /// Makes sure there is at least one window with one tab; opens all windows.
    /// With none left open at quit, the last one closed comes back.
    func restoreOrCreate() {
        if layout.windows.isEmpty, layout.closedWindows.isEmpty == false {
            mutate { _ = $0.reopenClosedWindow() }
        }
        if layout.windows.isEmpty { _ = newWindow(open: false) }
        for w in layout.windows {
            if let t = w.activeTabID { tabHistory[w.id, default: TabHistory()].visit(t) }
            windows?.openWindow(for: w.id)
        }
        removeOldSessionIndex()
        removeOldBrowserData()
        // The list of sessions taken in from Stray, until 0.20.1.
        try? FileManager.default.removeItem(at: supportDirectory.appendingPathComponent("stray-sessions.json"))
        host.onRename = { [weak self] in self?.hostSessionRenamed($0, to: $1) }
        noteGroups()
        startGroupSync()
    }

    @discardableResult
    func newWindow(cwd: String? = nil, frame: WindowFrame? = nil, open: Bool = true) -> UUID {
        var w = WindowLayout(frame: frame)
        w.addTab(TerminalTab(cwd: cwd ?? TerminalSession.homeDirectory))
        mutate { $0.windows.append(w) }
        if open { windows?.openWindow(for: w.id) }
        return w.id
    }

    /// The user closed a window: kill its sessions and keep it for Reopen Closed Window.
    func windowClosedByUser(_ windowID: UUID) {
        guard let w = window(windowID) else { return }
        w.tabs.forEach { sessions.terminate($0.id) }
        mutate { $0.closeWindow(windowID) }
    }

    var canReopenClosedWindow: Bool { !layout.closedWindows.isEmpty }

    func reopenClosedWindow() {
        var id: UUID?
        mutate { id = $0.reopenClosedWindow() }
        if let id { windows?.openWindow(for: id) }
    }

    func setFrame(_ frame: WindowFrame, for windowID: UUID) {
        guard window(windowID)?.frame != frame else { return }
        update(windowID) { $0.frame = frame }
    }

    private func closeIfEmptied(_ emptied: UUID?) {
        guard let emptied else { return }
        mutate { $0.removeWindow(emptied) }
        windows?.closeWindow(for: emptied)
    }

    // MARK: - Tabs

    func newTab(in windowID: UUID, nextToActive: Bool = true) {
        let cwd = window(windowID)?.activeTab.flatMap { sessions.currentDirectory(of: $0.id) ?? $0.cwd }
        update(windowID) { $0.addTab(TerminalTab(cwd: cwd ?? TerminalSession.homeDirectory), nextToActive: nextToActive) }
    }

    /// New tab at the end of a group, starting in the folder of the group's last tab.
    /// A group no window has a tab in opens it in `windowID`.
    func newTab(inGroup groupID: UUID, window windowID: UUID? = nil) {
        guard let wid = layout.windowID(containingGroup: groupID) else {
            guard let windowID, let group = group(groupID) else { return }
            let tab = TerminalTab(cwd: TerminalSession.homeDirectory)
            mutate {
                $0.update(windowID) { $0.addTab(tab, nextToActive: false) }
                $0.place(tab: tab.id, in: group, select: true)
            }
            return
        }
        let cwd = window(wid)?.tabs(in: groupID).last.flatMap { sessions.currentDirectory(of: $0.id) ?? $0.cwd }
        update(wid) { $0.insert(TerminalTab(cwd: cwd ?? TerminalSession.homeDirectory), at: .intoGroup(groupID)) }
    }

    func select(_ tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        update(wid) { $0.select(tabID) }
        AttentionSoundPlayer.shared.stop(for: tabID)   // clicking the tile silences its alert at once
        if attention.contains(tabID) {
            markSeenAfterDwell(tabID)   // a needs-you tile is only "seen" after a ~1s dwell
        } else {
            clearIndicators(tabID)      // activity / notifications clear on sight
        }
    }

    func closeTab(_ tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        proposalTabClosed(tabID)
        sessions.terminate(tabID)
        clearIndicators(tabID)
        agents[tabID] = nil
        liveTmux[tabID] = nil
        tmuxAlive[tabID] = nil
        titleBars[tabID] = nil
        update(wid) { $0.removeTab(tabID) }
        if window(wid)?.isEmpty == true { closeIfEmptied(wid) }
    }

    /// User-initiated close: asks first when a command (vim, ssh…) is running.
    func requestCloseTab(_ tabID: UUID) {
        let busy = sessions.runningCommand(of: tabID).map { [$0] } ?? []
        guard Confirm.close(what: "this tab", runningCommands: busy, in: NSApp.keyWindow) else { return }
        closeTab(tabID)
    }

    func closeOtherTabs(keeping tabID: UUID) {
        guard let wid = windowID(containingTab: tabID), let w = window(wid) else { return }
        let others = w.tabs.filter { $0.id != tabID }
        let busy = others.compactMap { sessions.runningCommand(of: $0.id) }
        guard Confirm.close(what: "the other tabs", runningCommands: busy, in: NSApp.keyWindow) else { return }
        others.forEach { closeTab($0.id) }
    }

    func rename(tab tabID: UUID, to title: String?) {
        guard let wid = windowID(containingTab: tabID) else { return }
        update(wid) { $0.rename(tab: tabID, to: title) }
        saveNow()   // a deliberate rename is persisted at once, never lost to the 400ms save debounce
    }

    func setTabColor(_ tabID: UUID, to color: GroupColor?) {
        guard let wid = windowID(containingTab: tabID) else { return }
        update(wid) { $0.setTabColor(tabID, to: color) }
    }

    /// `/rename` in a Claude on supermaschine names the tabs showing its tmux session.
    func hostSessionRenamed(_ session: String, to name: String) {
        for tab in layout.windows.flatMap(\.tabs)
        where HostSessions.sessions(of: tab, live: liveRemote).first == session {
            rename(tab: tab.id, to: name)
        }
    }

    /// Called by sessions when the shell reports a title or cwd.
    func sessionUpdated(tabID: UUID, autoTitle: String?, cwd: String?) {
        guard let wid = windowID(containingTab: tabID), let t = window(wid)?.tab(tabID) else { return }
        let newTitle = autoTitle ?? t.autoTitle
        let newCwd = cwd ?? t.cwd
        guard newTitle != t.autoTitle || newCwd != t.cwd else { return }
        update(wid) { $0.updateTab(tabID) { $0.autoTitle = newTitle; $0.cwd = newCwd } }
    }

    func moveTabToNewWindow(_ tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        if window(wid)?.tabs.count == 1 { return }
        var result: (newWindow: UUID, emptied: UUID?)?
        let frame = cascadedFrame(from: wid) // read before mutate: no access to layout while it is inout
        mutate { result = $0.detachTab(tabID, frame: frame) }
        if let result { windows?.openWindow(for: result.newWindow); closeIfEmptied(result.emptied) }
    }

    // MARK: - Groups

    func createGroup(with tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        var group: TabGroup?
        update(wid) { group = $0.createGroup(with: tabID) }
        editingGroupID = group?.id // open the editor so it can be named right away
    }

    func addTab(_ tabID: UUID, toGroup groupID: UUID) {
        guard let group = group(groupID) else { return }
        closeIfEmptied(mutateReturning { $0.place(tab: tabID, in: group, select: true) })
    }

    func removeFromGroup(_ tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        update(wid) { $0.removeFromGroup(tab: tabID) }
    }

    func updateGroup(_ groupID: UUID, _ change: (inout TabGroup) -> Void) {
        guard let wid = layout.windowID(containingGroup: groupID) else {
            guard var g = group(groupID) else { return }
            change(&g)
            changeShared { $0.set(g) }
            return
        }
        update(wid) { $0.updateGroup(groupID, change) }
    }

    func toggleCollapsed(_ groupID: UUID) {
        guard let wid = layout.windowID(containingGroup: groupID) else { return }
        update(wid) { $0.toggleCollapsed(groupID) }
    }

    /// Removes a group, here and on the other devices; what was in it is ungrouped.
    func ungroup(_ groupID: UUID) {
        if let wid = layout.windowID(containingGroup: groupID) { update(wid) { $0.ungroup(groupID) } }
        changeShared { $0.removeGroup(groupID) }
    }

    func closeGroup(_ groupID: UUID) {
        guard let wid = layout.windowID(containingGroup: groupID), let w = window(wid) else {
            return ungroup(groupID)
        }
        let members = w.tabs(in: groupID)
        let busy = members.compactMap { sessions.runningCommand(of: $0.id) }
        guard Confirm.close(what: "this group", runningCommands: busy, in: NSApp.keyWindow) else { return }
        members.forEach { closeTab($0.id) }
        // Sessions still running on supermaschine keep the group; with none, it goes too.
        let left = host.unreachable ? !shared.sessions.values.allSatisfy { $0 != groupID }
                                    : host.sessions.contains { shared.group(of: $0.name) == groupID }
        if !left { ungroup(groupID) }
    }

    func moveGroupToNewWindow(_ groupID: UUID) {
        guard let wid = layout.windowID(containingGroup: groupID), let w = window(wid) else { return }
        if w.tabs.allSatisfy({ $0.groupID == groupID }) { return } // already alone
        var result: (newWindow: UUID, emptied: UUID?)?
        let frame = cascadedFrame(from: wid)
        mutate { result = $0.detachGroup(groupID, frame: frame) }
        if let result { windows?.openWindow(for: result.newWindow); closeIfEmptied(result.emptied) }
    }

    // MARK: - Drag and drop

    @ObservationIgnored private var dragWatcher: Timer?

    /// Called from onDrag. SwiftUI has no drag-ended callback, so we watch the
    /// mouse button: released with no accepted drop means cancelled, or, when
    /// the pointer is outside every window of ours, a tear-off.
    func beginDrag(_ payload: DragPayload) {
        currentDrag = payload
        dragWatcher?.invalidate()
        dragWatcher = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self?.dragWatcher?.invalidate()
                self?.dragWatcher = nil
                // Give performDrop (which clears currentDrag) a moment to run first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.dragEnded(at: NSEvent.mouseLocation) }
            }
        }
    }

    private func dragEnded(at point: NSPoint) {
        dropHint = nil
        guard let payload = currentDrag else { return } // a drop target handled it
        currentDrag = nil
        let overOurWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(point) }
        guard !overOurWindow else { return }
        tearOff(payload, at: point)
    }

    /// Chrome-style: the dragged tab/group becomes a new window under the pointer.
    /// Dragging a window's only content just moves that window.
    func tearOff(_ payload: DragPayload, at point: NSPoint) {
        let sourceID: UUID?
        switch payload {
        case .tab(let id): sourceID = windowID(containingTab: id)
        case .group(let id): sourceID = layout.windowID(containingGroup: id)
        case .session: sourceID = nil
        }
        guard let sourceID, let source = window(sourceID) else { return }
        let size = source.frame.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 820, height: 520)
        let frame = WindowFrame(x: point.x - 80, y: point.y - size.height + 30, width: size.width, height: size.height)

        let movesEverything: Bool
        switch payload {
        case .tab: movesEverything = source.tabs.count == 1
        case .group(let g): movesEverything = source.tabs.allSatisfy { $0.groupID == g }
        case .session: return
        }
        if movesEverything {
            update(sourceID) { $0.frame = frame }
            windows?.moveWindow(for: sourceID, to: frame)
            return
        }
        var result: (newWindow: UUID, emptied: UUID?)?
        switch payload {
        case .tab(let id): mutate { result = $0.detachTab(id, frame: frame) }
        case .group(let id): mutate { result = $0.detachGroup(id, frame: frame) }
        case .session: return
        }
        if let result { windows?.openWindow(for: result.newWindow); closeIfEmptied(result.emptied) }
    }

    func performDrop(_ payload: DragPayload, into windowID: UUID, at target: DropTarget) {
        dropHint = nil
        currentDrag = nil
        switch payload {
        case .tab(let id):
            if let s = target.session {
                let group = shared.group(of: s).flatMap(group)
                closeIfEmptied(mutateReturning { $0.place(tab: id, in: group, window: windowID, select: true) })
            } else if case .intoGroup(let g) = target, layout.windowID(containingGroup: g) == nil {
                guard let group = group(g) else { return }
                closeIfEmptied(mutateReturning { $0.place(tab: id, in: group, window: windowID, select: true) })
            } else {
                closeIfEmptied(mutateReturning { $0.moveTab(id, toWindow: windowID, at: target) })
            }
        case .group(let id):
            let (other, before): (UUID?, Bool) = switch target {
            case .beforeGroup(let g): (g, true)
            case .afterGroup(let g): (g, false)
            default: (nil, false)
            }
            // A group without tabs has no place in the strip, only in the list.
            if let other, layout.windowID(containingGroup: id) == nil || layout.windowID(containingGroup: other) == nil {
                changeShared { $0.moveGroup(id, before: before, other) }
            } else {
                closeIfEmptied(mutateReturning { $0.moveGroup(id, toWindow: windowID, at: target) })
            }
        case .session(let name):
            let group: UUID? = switch target {
            case .intoGroup(let g): g
            case .beforeTab(let t), .afterTab(let t): window(windowID)?.tab(t)?.groupID
            case .beforeSession(let s), .afterSession(let s): shared.group(of: s)
            case .beforeGroup, .afterGroup, .end: nil
            }
            moveSession(name, to: group)
        }
        placeRow(of: payload, at: target)
        windows?.focusWindow(for: windowID)
    }

    private func mutateReturning<T>(_ change: (inout AppLayout) -> T) -> T {
        var result: T?
        mutate { result = change(&$0) }
        return result!
    }

    // MARK: - Indicators

    func titleBarChanged(tabID: UUID, info: TitleBarInfo) {
        if titleBars[tabID] != info { titleBars[tabID] = info }
    }

    func agentUpdated(tabID: UUID, agent: AgentSnapshot?, ref: AgentSessionRef?,
                      agentStillRunning: Bool = false, tmux: TmuxSessionRef? = nil,
                      remote: RemoteSessionRef? = nil) {
        let previous = agents[tabID]
        if previous != agent {
            if previous?.status != agent?.status {
                DebugLog.write("agent \(tabID.uuidString.prefix(4)) \(previous?.status.rawValue ?? "nil") -> \(agent?.status.rawValue ?? "nil") visible=\(isVisibleToUser(tabID)) active=\(NSApp.isActive)")
            }
            agents[tabID] = agent
            if let agent, previous?.status != agent.status { agentStatusChanged(tabID, from: previous?.status, to: agent) }
        }
        let previousTmux = liveTmux[tabID]
        if previousTmux != tmux { liveTmux[tabID] = tmux }
        if liveRemote[tabID] != remote { liveRemote[tabID] = remote }
        // What a resume started is running: if it ends later, the tab may offer again.
        // Only when it's there: this runs on every title frame of a working Claude, and
        // any write to an observed set redraws every window that reads it (0.15.3-0.15.5
        // re-laid out windows non-stop until AppKit gave up).
        if resumeLaunched.contains(tabID), agent != nil || tmux != nil || remote != nil { resumeLaunched.remove(tabID) }
        guard let wid = windowID(containingTab: tabID), let tab = window(wid)?.tab(tabID) else { return }
        var agentSession = tab.agentSession
        var tmuxSession = tab.tmuxSession
        var remoteSession = tab.remoteSession
        // ssh ending keeps the reference: a dropped connection (sleep, Wi-Fi, the host
        // restarting) looks the same from here as logging out, and the tab then offers
        // Reconnect at once. Dismiss on its bar forgets it.
        if let remote { remoteSession = remote }
        if let tmux {
            tmuxSession = tmux
        } else if previousTmux != nil {
            // Detached, or tmux exited, while we watched. A Claude inside lives on in
            // the tmux server (or is gone with it): either way not this tab's to resume.
            tmuxSession = nil
            agentSession = nil
        }
        if let ref {
            agentSession = ref
        } else if agent == nil, previous != nil, !agentStillRunning {
            // Claude exited while we watched (/exit, ^C): nothing left to resume.
            // A quit or crash never gets here, so the reference survives for the next launch.
            agentSession = nil
        }
        if agentSession != tab.agentSession || tmuxSession != tab.tmuxSession || remoteSession != tab.remoteSession {
            update(wid) { $0.updateTab(tabID) {
                $0.agentSession = agentSession; $0.tmuxSession = tmuxSession; $0.remoteSession = remoteSession
            } }
        }
    }

    /// Claude finished a turn, or hit a permission prompt/question, while you could not see it.
    private func agentStatusChanged(_ tabID: UUID, from old: AgentStatus?, to agent: AgentSnapshot) {
        let finished = old == .busy && agent.status == .idle
        let needsInput = agent.status == .waiting
        guard finished || needsInput, !isVisibleToUser(tabID),
              let wid = windowID(containingTab: tabID), let w = window(wid), let tab = w.tab(tabID) else { return }
        markAttention(tabID, force: true)
        let group = tab.groupID.flatMap { w.group($0)?.name }
        let providerName = AgentProviderCatalog.provider(for: agent.providerID)?.shortName ?? "Agent"
        notifier?.post(needsInput ? .needsInput : .finished, tabID: tabID, providerName: providerName,
                       title: tab.displayTitle, group: group,
                       detail: needsInput ? (agent.waitingFor.map { "Waiting: \($0)" } ?? agent.lastPrompt) : agent.lastPrompt)
    }

    /// The tab is on screen in front of you: app active, its window key, and it is the active tab.
    func isVisibleToUser(_ tabID: UUID) -> Bool {
        guard NSApp.isActive, let wid = windowID(containingTab: tabID),
              window(wid)?.activeTabID == tabID else { return false }
        return (NSApp.keyWindow as? TerminalWindow)?.windowID == wid
    }

    /// Brings a tab to the front (notification click).
    func reveal(tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        DebugLog.write("notification click \(tabID.uuidString.prefix(4))")
        select(tabID)
        windows?.focusWindow(for: wid)
        NSApp.activate()
    }

    // MARK: - Resume

    /// Tabs where a resume was just typed; hides the offer until Claude shows up.
    private(set) var resumeLaunched: Set<UUID> = []
    /// Per tab, the tmux session its client is showing right now.
    private(set) var liveTmux: [UUID: TmuxSessionRef] = [:]
    /// Per tab, the ssh-to-tmux client in front right now.
    private(set) var liveRemote: [UUID: RemoteSessionRef] = [:]
    /// `tmux has-session`, asked once per tab while its offer is up (views read it while drawing).
    @ObservationIgnored private var tmuxAlive: [UUID: Bool] = [:]

    /// What this tab was running before the app restarted: a Claude session to resume,
    /// or a tmux session to re-attach (or recreate, with Claude resumed inside).
    func recovery(_ tabID: UUID) -> TabRecovery? {
        guard agents[tabID] == nil, liveTmux[tabID] == nil, liveRemote[tabID] == nil, !resumeLaunched.contains(tabID),
              let wid = windowID(containingTab: tabID), let tab = window(wid)?.tab(tabID) else { return nil }
        return TabRecovery.make(agent: tab.agentSession, tmux: tab.tmuxSession, remote: tab.remoteSession) { ref in
            if let known = tmuxAlive[tabID] { return known }
            let alive = TmuxProbe.hasSession(ref)
            tmuxAlive[tabID] = alive
            return alive
        }
    }

    func resumeAgent(_ tabID: UUID) {
        guard let recovery = recovery(tabID), let wid = windowID(containingTab: tabID),
              let tab = window(wid)?.tab(tabID) else { return }
        resumeLaunched.insert(tabID)
        tmuxAlive[tabID] = nil
        let session = sessions.session(for: tabID, cwd: tab.cwd)
        session.view.send(txt: recovery.command(cwd: tab.cwd, tabID: tabID) + "\r") // the shell buffers it until its prompt is up
    }

    /// Every tab, in every window, that offers to resume or reattach.
    var recoverableTabs: [UUID] { layout.windows.flatMap(\.tabs).map(\.id).filter { recovery($0) != nil } }

    func resumeAll() { recoverableTabs.forEach(resumeAgent) }

    /// Resume saved sessions a few at a time, so a big restore doesn't start every shell and
    /// re-attach every agent in one burst. Each batch waits for its agents to come up before the
    /// next starts, capped at `maxWait` so one slow session can't stall the rest. resumeAgent is a
    /// no-op for a tab already resumed, so working from one snapshot is fine.
    func resumeAllBatched(batchSize: Int = 3, maxWait: TimeInterval = 8) {
        resumeNextBatch(recoverableTabs, batchSize: batchSize, maxWait: maxWait)
    }

    private func resumeNextBatch(_ tabs: [UUID], batchSize: Int, maxWait: TimeInterval) {
        guard !tabs.isEmpty else { return }
        let batch = Array(tabs.prefix(batchSize))
        batch.forEach(resumeAgent)
        let rest = Array(tabs.dropFirst(batchSize))
        guard !rest.isEmpty else { return }
        awaitBatch(batch, rest: rest, batchSize: batchSize, maxWait: maxWait,
                   deadline: Date().addingTimeInterval(maxWait))
    }

    /// Continues to the next batch once every agent in this one has registered, or the deadline
    /// passes. Tabs with no saved agent (plain shell / tmux) come up at once and don't gate.
    private func awaitBatch(_ batch: [UUID], rest: [UUID], batchSize: Int,
                            maxWait: TimeInterval, deadline: Date) {
        let ready = batch.allSatisfy { id in
            guard let wid = windowID(containingTab: id), window(wid)?.tab(id)?.agentSession != nil else { return true }
            return agents[id] != nil
        }
        if ready || Date() >= deadline {
            resumeNextBatch(rest, batchSize: batchSize, maxWait: maxWait)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.awaitBatch(batch, rest: rest, batchSize: batchSize, maxWait: maxWait, deadline: deadline)
        }
    }

    /// Shell ▸ Unload Idle tmux Tabs (on by default): see IdleUnload.
    static var unloadsIdleTabs: Bool {
        get { UserDefaults.standard.object(forKey: "unloadIdleTabs") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "unloadIdleTabs") }
    }
    static let unloadAfter: TimeInterval = 2 * 3600

    /// Run every few minutes: unloads tabs hidden for `unloadAfter` whose work lives in
    /// tmux. The tab keeps its saved tmux (or ssh) reference and reattaches when opened.
    func unloadIdleTabs(now: Date = Date()) {
        guard Self.unloadsIdleTabs else { return }
        for tabID in layout.windows.flatMap(\.tabs).map(\.id) {
            guard let since = sessions.existing(tabID)?.hiddenSince,
                  IdleUnload.shouldUnload(hiddenFor: now.timeIntervalSince(since), after: Self.unloadAfter,
                                          inTmux: liveTmux[tabID] != nil || liveRemote[tabID] != nil,
                                          agent: agents[tabID]?.status, wantsAttention: attention.contains(tabID))
            else { continue }
            DebugLog.write("unload idle \(tabID.uuidString.prefix(4))")
            sessions.terminate(tabID) // callbacks go first, so the saved references stay
            agents[tabID] = nil
            liveTmux[tabID] = nil
            liveRemote[tabID] = nil
            tmuxAlive[tabID] = nil
            titleBars[tabID] = nil
            resumeLaunched.remove(tabID)
        }
    }

    /// Shell ▸ Resume Sessions When Opened (on by default): a tab with a saved session
    /// resumes when you first look at it. Off, it waits for its Resume bar.
    static var resumesOnOpen: Bool {
        get { UserDefaults.standard.object(forKey: "resumeOnOpen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "resumeOnOpen") }
    }

    /// Resume every saved session at launch, not just the ones you open. Off by default, since
    /// it starts every shell and re-attaches every agent up front.
    static var resumesAllOnLaunch: Bool {
        get { UserDefaults.standard.bool(forKey: "resumeAllOnLaunch") }
        set { UserDefaults.standard.set(newValue, forKey: "resumeAllOnLaunch") }
    }

    func dismissResume(_ tabID: UUID) {
        guard let wid = windowID(containingTab: tabID) else { return }
        update(wid) { $0.updateTab(tabID) { $0.agentSession = nil; $0.tmuxSession = nil; $0.remoteSession = nil } }
    }

    func markAttention(_ tabID: UUID, force: Bool = false) {
        guard force || !isFrontmost(tabID), !attention.contains(tabID) else { return }
        attention.insert(tabID)
        updateBadge()
        NSApp.requestUserAttention(.informationalRequest)
        AttentionSoundPlayer.shared.start(for: tabID)
    }

    func markActivity(_ tabID: UUID) {
        // Claude's spinner redraws constantly; its status glyph already says "working".
        guard agents[tabID] == nil, !isFrontmost(tabID), !activity.contains(tabID) else { return }
        activity.insert(tabID)
    }

    @ObservationIgnored private var attentionDwell: [UUID: DispatchWorkItem] = [:]

    /// Mark a needs-you tile as seen only after the user dwells on it ~1s, so a quick click-through
    /// doesn't clear it. Selecting the tab again restarts the clock; if the user has moved off the
    /// tab by the time it fires, nothing is cleared.
    func markSeenAfterDwell(_ tabID: UUID) {
        attentionDwell[tabID]?.cancel()
        guard attention.contains(tabID) || activity.contains(tabID) else { attentionDwell[tabID] = nil; return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.attentionDwell[tabID] = nil
            guard self.isFrontmost(tabID) else { return }   // still being looked at?
            self.clearIndicators(tabID, reason: "dwell 1s")
        }
        attentionDwell[tabID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func clearIndicators(_ tabID: UUID, reason: String = "select") {
        attentionDwell[tabID]?.cancel(); attentionDwell[tabID] = nil
        AttentionSoundPlayer.shared.stop(for: tabID)
        if attention.contains(tabID) {
            attention.remove(tabID); updateBadge()
            DebugLog.write("clear attention \(tabID.uuidString.prefix(4)) (\(reason))")
        }
        if activity.contains(tabID) { activity.remove(tabID) }
        notifier?.clear(tabID: tabID)
    }

    /// Dock badge: how many tabs are waiting for you.
    private func updateBadge() {
        notifier?.setBadge(attention.count)
    }

    /// The tab is the active tab of its window (what the user is looking at).
    private func isFrontmost(_ tabID: UUID) -> Bool {
        guard let wid = windowID(containingTab: tabID) else { return false }
        return window(wid)?.activeTabID == tabID
    }

    // MARK: - Helpers

    private func cascadedFrame(from windowID: UUID) -> WindowFrame? {
        guard var f = window(windowID)?.frame else { return nil }
        f.x += 28; f.y -= 28
        return f
    }
}

/// Appends to $SMART_TERMINAL_SUPPORT_DIR/debug.log when SMART_TERMINAL_DEBUG=1.
enum DebugLog {
    static func write(_ line: String) {
        let env = ProcessInfo.processInfo.environment
        guard env["SMART_TERMINAL_DEBUG"] == "1", let dir = env["SMART_TERMINAL_SUPPORT_DIR"] else { return }
        let path = dir + "/debug.log"
        let stamp = String(format: "%.2f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        let data = Data("\(stamp) \(line)\n".utf8)
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { FileManager.default.createFile(atPath: path, contents: data) }
    }
}
