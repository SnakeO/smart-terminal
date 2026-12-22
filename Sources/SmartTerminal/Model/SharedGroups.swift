import AppKit
import Security
import SmartTerminalCore

/// The groups as every device sees them (iCloud), and supermaschine's sessions in them.
/// The windows hold the tabs and their groups; `shared` also has the groups no tab is
/// in and the group of each session that isn't open. See GroupTracker for how a change
/// to the tabs gets into it, and AppLayout.apply for the way back.
extension AppModel {
    // MARK: - What the lists show

    /// A window's groups in the left column: its own, and those no window has a tab in.
    func displayedGroups(in windowID: UUID) -> [TabGroup] {
        guard let w = window(windowID) else { return [] }
        return shared.orderedGroups.compactMap { g in
            w.group(g.id) ?? (layout.windowID(containingGroup: g.id) == nil ? g : nil)
        }
    }

    func group(_ id: UUID) -> TabGroup? {
        layout.windowID(containingGroup: id).flatMap { window($0)?.group(id) }
            ?? shared.groups[id].map { TabGroup(id: id, name: $0.name, color: $0.color) }
    }

    /// supermaschine's sessions no tab is showing, that belong in this list.
    func unopenedSessions(in category: TabCategory, window windowID: UUID) -> [RemoteTmuxSession] {
        let open = Set(layout.windows.flatMap(\.tabs).flatMap { HostSessions.sessions(of: $0, live: liveRemote) })
        let here = Set(displayedGroups(in: windowID).map(\.id))
        return host.sessions.filter { s in
            guard !open.contains(s.name) else { return false }
            let g = shared.group(of: s.name)
            return switch category {
            case .all: g.map(here.contains) ?? true
            case .ungrouped: g == nil
            case .group(let id): g == id
            }
        }
    }

    // MARK: - Sessions

    /// The tab (and its window) attached to, or reconnecting to, this session on supermaschine.
    func tab(showing name: String) -> (UUID, UUID)? {
        for w in layout.windows {
            if let t = w.tabs.first(where: { HostSessions.sessions(of: $0, live: liveRemote).contains(name) }) {
                return (w.id, t.id)
            }
        }
        return nil
    }

    /// Shows a session from supermaschine: the tab already on it, else a new tab in the
    /// session's group (or in none), through the same path as Reconnect after a restart
    /// (the tab is given the ssh reference and `resumeAgent` types it).
    func openSession(_ name: String, in windowID: UUID) {
        if let (wid, tabID) = tab(showing: name) {
            select(tabID)
            if wid != windowID { windows?.focusWindow(for: wid) }
            return
        }
        guard window(windowID) != nil else { return }
        var tab = TerminalTab(autoTitle: name, cwd: TerminalSession.homeDirectory)
        tab.remoteSession = HostSessions.attachRef(name)
        let group = shared.group(of: name).flatMap(group)
        mutate {
            $0.update(windowID) { $0.addTab(tab, nextToActive: false) }
            if let group { $0.place(tab: tab.id, in: group, select: true) }
        }
        resumeAgent(tab.id)
    }

    /// The session on supermaschine a tab is attached to right now.
    func attachedSession(_ tabID: UUID) -> String? {
        liveRemote[tabID].flatMap { HostSessions.isHost($0.host) ? $0.session : nil }
    }

    /// Asks, then ends a session on supermaschine and closes the tabs attached to it.
    /// It keeps its group, as on the iPad: cc-super starts sessions under the same names.
    func requestKillSession(_ name: String) {
        guard Confirm.killSession(name) else { return }
        killSession(name)
    }

    func killSession(_ name: String) {
        // Noted before: once the session ends, its tab is a local shell again.
        let tabs = layout.windows.flatMap(\.tabs).map(\.id).filter { attachedSession($0) == name }
        host.kill(name) { [weak self] ok in
            if ok { tabs.forEach { self?.closeTab($0) } } else { Confirm.killFailed(name) }
        }
    }

    /// Puts a session in a group, or (nil) in none, opened or not.
    func moveSession(_ name: String, to groupID: UUID?) {
        if let (_, tabID) = tab(showing: name) {
            if let groupID { addTab(tabID, toGroup: groupID) } else { removeFromGroup(tabID) }
        }
        changeShared { $0.sessions[name] = groupID }
    }

    /// A new group with a session no tab is showing; opens its editor to name it.
    func createGroup(withSession name: String) {
        let used = Set(shared.groups.values.map(\.color))
        let g = TabGroup(color: GroupColor.allCases.first { $0 != .grey && !used.contains($0) } ?? .blue)
        changeShared { $0.set(g); $0.sessions[name] = g.id }
        editingGroupID = g.id
    }

    // MARK: - iCloud

    /// Starts sharing the groups, when this build may use iCloud (a signed release with
    /// its provisioning profile; see scripts/bundle.sh). Otherwise they stay on this Mac.
    func startGroupSync() {
        guard groupSync == nil, let cloud = Self.cloud() else { return }
        let url = supportDirectory.appendingPathComponent("groups-synced.json")
        groupSync = GroupSync(cloud: cloud, baseURL: url, preferLocal: true) { [weak self] in self?.syncGroups() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.groupSync?.refresh() }
        }
        syncGroups()
    }

    private static func cloud() -> KeyValueCloud? {
        #if DEBUG
        if let file = FileKeyValues.fromEnvironment() { return file }
        #endif
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.developer.ubiquity-kvstore-identifier" as CFString, nil) != nil
        else { return nil }
        return ICloudKeyValues()
    }

    func syncGroups() {
        guard let groupSync else { return }
        takeOn(groupSync.sync(shared))
    }
}
