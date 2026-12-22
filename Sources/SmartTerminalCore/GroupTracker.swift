import Foundation

/// Carries what happens to a Mac's tabs over to the shared groups. The windows hold the
/// tabs and their groups; the snapshot also holds what no tab shows: groups without one,
/// and the group of a session that isn't open.
///
/// Only changes count. A tab that starts showing a session doesn't move it, and closing
/// a tab leaves its session (and its group) where they are.
public struct GroupTracker: Sendable {
    private struct Place: Equatable, Sendable { var session: String; var group: UUID? }
    private var places: [UUID: Place] = [:]
    private var order: [UUID] = []
    private var rows: [UUID: String] = [:]

    public init() {}

    /// Notes changes made in the windows since the last call.
    public mutating func absorb(_ windows: [WindowLayout], live: [UUID: RemoteSessionRef], into s: inout GroupSnapshot) {
        for g in windows.flatMap(\.orderedGroups) { s.set(g) }
        let now = Self.order(windows)
        if now != order { s.reorder(now) }
        for tab in windows.flatMap(\.tabs) {
            guard let name = HostSessions.sessions(of: tab, live: live).first else { continue }
            let known = places[tab.id]
            if known?.session == name {
                if known?.group != tab.groupID, s.sessions[name] != tab.groupID { s.sessions[name] = tab.groupID }
            } else if let g = tab.groupID, s.group(of: name) == nil {
                s.sessions[name] = g
            }
        }
        arrange(windows, live: live, into: &s)
        settle(windows, live: live)
    }

    /// The windows as they are now are not news (they were just made to match the snapshot).
    public mutating func settle(_ windows: [WindowLayout], live: [UUID: RemoteSessionRef]) {
        order = Self.order(windows)
        places = [:]
        rows = Dictionary(windows.flatMap(\.tabs).map { ($0.id, HostSessions.rowKey(of: $0, live: live)) }, uniquingKeysWith: { a, _ in a })
        for tab in windows.flatMap(\.tabs) {
            guard let name = HostSessions.sessions(of: tab, live: live).first else { continue }
            places[tab.id] = Place(session: name, group: tab.groupID)
        }
    }

    /// Gives each new tab a row after the one before it in its group. A session that has
    /// a place keeps it when a tab opens on it.
    private func arrange(_ windows: [WindowLayout], live: [UUID: RemoteSessionRef], into s: inout GroupSnapshot) {
        var list = s.arranged
        var placed = Set(list)
        var there = Set<String>()
        for w in windows {
            var previous: [UUID?: String] = [:]
            for tab in w.tabs {
                let key = HostSessions.rowKey(of: tab, live: live)
                there.insert(key)
                if !placed.contains(key) {
                    if let old = rows[tab.id], old != key, let i = list.firstIndex(of: old) {
                        list.insert(key, at: i) // the tab went into tmux: same place
                    } else if let p = previous[tab.groupID], let i = list.firstIndex(of: p) {
                        list.insert(key, at: i + 1)
                    } else {
                        list.append(key)
                    }
                    placed.insert(key)
                }
                previous[tab.groupID] = key
            }
        }
        // A local tab that closed, or went into tmux, is no row any more.
        let gone = Set(rows.values.filter { $0.hasPrefix("tab:") && !there.contains($0) })
        if !gone.isEmpty { list.removeAll { gone.contains($0) } }
        if list != s.arranged { s.arranged = list }
    }

    private static func order(_ windows: [WindowLayout]) -> [UUID] {
        var seen = Set<UUID>()
        return windows.flatMap(\.orderedGroups).map(\.id).filter { seen.insert($0).inserted }
    }
}

extension AppLayout {
    /// Puts a tab in a group that may not be in any window yet, or (nil) in none.
    /// It goes to the window that has the group, else to `window`, else stays in its own.
    /// Returns the source window when that emptied it (the caller should close it).
    @discardableResult
    public mutating func place(tab tabID: UUID, in group: TabGroup?, window: UUID? = nil, select: Bool) -> UUID? {
        guard let src = windowID(containingTab: tabID) else { return nil }
        let dest = group.flatMap { windowID(containingGroup: $0.id) } ?? window ?? src
        guard let si = windowIndex(src), let di = windowIndex(dest) else { return nil }
        if src != dest {
            guard let tab = windows[si].removeTab(tabID) else { return nil }
            windows[di].insert(tab, at: .end, select: false)
        }
        windows[di].place(tab: tabID, in: group)
        if select { windows[di].select(tabID) }
        return windows[si].isEmpty ? src : nil
    }

    /// Puts each group's tabs in the lists' order, so stepping through the tabs follows it.
    public mutating func arrangeTabs(by s: GroupSnapshot, live: [UUID: RemoteSessionRef]) {
        guard !s.arranged.isEmpty else { return }
        for i in windows.indices {
            windows[i].arrange { s.sorted($0) { HostSessions.rowKey(of: $0, live: live) } }
        }
    }

    /// Makes the windows match groups that changed on another device, without changing
    /// which tab is in front. Returns windows this emptied.
    public mutating func apply(_ result: GroupMerge.Result, over old: GroupSnapshot,
                               live: [UUID: RemoteSessionRef]) -> [UUID] {
        let new = result.snapshot
        func update(_ w: inout WindowLayout) {
            for (from, to) in result.renamed where w.group(from) != nil { w.renameGroup(from, to: to) }
            for g in w.orderedGroups {
                guard let n = new.groups[g.id] else { w.ungroup(g.id); continue }
                if g.name != n.name || g.color != n.color { w.updateGroup(g.id) { $0.name = n.name; $0.color = n.color } }
            }
        }
        for i in windows.indices { update(&windows[i]) }
        for i in closedWindows.indices { update(&closedWindows[i]) }

        var emptied: [UUID] = []
        for name in Set(old.sessions.keys).union(new.sessions.keys) {
            let was = old.sessions[name].map { result.renamed[$0] ?? $0 }
            let target = new.group(of: name)
            guard was != new.sessions[name] else { continue }
            let tabs = windows.flatMap(\.tabs).filter { HostSessions.sessions(of: $0, live: live).first == name }
            for tab in tabs where tab.groupID != target {
                let group = target.flatMap { id in new.groups[id].map { TabGroup(id: id, name: $0.name, color: $0.color) } }
                if let e = place(tab: tab.id, in: group, select: false) { emptied.append(e) }
            }
        }
        arrangeTabs(by: new, live: live)
        return emptied
    }
}
