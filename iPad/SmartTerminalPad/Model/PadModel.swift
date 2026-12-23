import Foundation
import SwiftUI
import UIKit
import Observation
import SmartTerminalCore

/// What the left column has selected; the middle column lists its sessions.
enum TabCategory: Hashable {
    case all, ungrouped, group(UUID)
}

/// The iPad's own state around the host's tmux sessions: groups, names you gave
/// them, and which one is in front. Saved on the device; the groups are shared with
/// your other devices over iCloud.
@MainActor @Observable
final class PadModel {
    let host = Host(address: "supermaschine", user: "pluginslab")
    /// The MacBook's own tmux sessions, over its Remote Login; there while it's awake.
    /// Nil until the Mac app has shared its address over iCloud.
    private(set) var mac: Host?
    var hosts: [Host] { [host, mac].compactMap { $0 } }

    /// The host a session lives on, from its name's prefix.
    func host(of session: String) -> Host { session.hasPrefix(HostSessions.macPrefix) ? mac ?? host : host }

    /// Shown in an alert: a session that couldn't be made, and why.
    var problem: String?

    func refresh() async {
        for h in hosts where h.state == .connected { await h.refresh() }
    }

    func connect() {
        for h in hosts { h.connect() }
        startPaneSweeper()
        // The MacBook comes and goes: look for it again now and then while on screen.
        guard macWatcher == nil else { return }
        macWatcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self else { return }
                if UIApplication.shared.applicationState == .active, let mac = self.mac, mac.state != .connected { mac.connect() }
            }
        }
    }
    private var macWatcher: Task<Void, Never>?

    /// Lets go of panes not shown for half an hour (see IdlePanes); they reattach when picked.
    private func startPaneSweeper() {
        guard paneSweeper == nil else { return }
        paneSweeper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.releaseIdlePanes()
            }
        }
    }
    private var paneSweeper: Task<Void, Never>?
    private var paneLastShown: [String: Date] = [:]

    func releaseIdlePanes(now: Date = Date()) {
        for name in IdlePanes.sweep(open: Set(panes.keys), lastShown: &paneLastShown, selected: selected, now: now) {
            panes[name]?.detach()
            panes[name] = nil
        }
    }

    private(set) var groups: [TabGroup] = []
    /// tmux session name -> group
    private(set) var membership: [String: UUID] = [:]
    private(set) var customTitles: [String: String] = [:]
    /// The rows' order, shared with the Mac (GroupSnapshot.arranged).
    private(set) var arranged: [String] = []
    @ObservationIgnored private var groupSync: GroupSync?

    var category: TabCategory = .all
    var selected: String?
    var renaming: String?
    /// Which list columns show; RootView switches it with the orientation.
    var columns: NavigationSplitViewVisibility = .all
    var portrait = false
    /// Landscape with the lists put away, as in portrait: they come back laid over
    /// the terminal and go again when you pick a session. Pin puts them back beside it.
    var listsHidden = false
    /// iPhone (compact width): the columns are one stack, and this is the one on top.
    var compactColumn: NavigationSplitViewColumn = .sidebar
    /// Compact width (iPhone): RootView sets it from its size class.
    var compact = false

    /// Picks a category; on iPhone it also goes on to its sessions.
    func show(_ c: TabCategory) {
        category = c
        compactColumn = .content
    }

    /// Picks a session; on iPhone it also goes on to its terminal.
    func open(_ session: String) {
        selected = session
        compactColumn = .detail
    }
    /// Landscape's own choice (groups shown or not), kept while the lists are away.
    var landscapeColumns: NavigationSplitViewVisibility = .all

    /// The lists sit over the terminal rather than beside it.
    var overlaid: Bool { portrait || listsHidden }

    func hideLists() {
        if columns != .detailOnly { landscapeColumns = columns }
        listsHidden = true
        columns = .detailOnly
    }

    /// Keeps what's laid over now (sessions only, unless you opened the groups too).
    func pinLists() {
        listsHidden = false
        if columns == .detailOnly { columns = landscapeColumns } else { landscapeColumns = columns }
    }

    private var panes: [String: TerminalPane] = [:]
    let dictation = Dictation()

    init() {
        load()
        followRenames(on: host)
        startGroupSync()
    }

    // MARK: - Sessions

    var sessions: [RemoteSession] { hosts.flatMap { $0.state == .connected ? $0.sessions : [] } }

    /// In the order every device shows them; All Sessions goes by group.
    func sessions(in c: TabCategory) -> [RemoteSession] {
        let list = sessions.filter { s in
            switch c {
            case .all: true
            case .ungrouped: group(of: s) == nil
            case .group(let g): membership[s.name] == g
            }
        }
        return snapshot.sorted(list, key: \.name, group: c == .all ? { self.membership[$0.name] } : nil)
    }

    /// This device's groups in the shared form.
    private var snapshot: GroupSnapshot {
        GroupSnapshot(groups: Dictionary(groups.map { ($0.id, .init(name: $0.name, color: $0.color)) }, uniquingKeysWith: { a, _ in a }),
                      order: groups.map(\.id), sessions: membership, arranged: arranged)
    }

    func group(of s: RemoteSession) -> TabGroup? {
        membership[s.name].flatMap { id in groups.first { $0.id == id } }
    }

    func title(of s: RemoteSession) -> String {
        if let t = customTitles[s.name], !t.isEmpty { return t }
        if let n = s.agentName { return n }
        if s.agent != nil, !s.title.isEmpty { return s.title }
        return host(of: s.name).tmuxName(s.name)
    }

    func pane(for session: String) -> TerminalPane {
        if let p = panes[session] { return p }
        let p = TerminalPane(session: session, tmuxName: host(of: session).tmuxName(session))
        panes[session] = p
        return p
    }

    /// Dictate into a session: see `Dictation`.
    /// A plain shell (no Claude in the pane): the mic makes commands, not words.
    func voiceCommands(in session: String) -> Bool {
        sessions.first { $0.name == session }
            .map { $0.agent == nil && ["zsh", "bash", "sh", "ash", "fish"].contains($0.command) } ?? false
    }

    func dictate(_ session: String) {
        let path = sessions.first { $0.name == session }?.path
        // The configs are on supermaschine; the folder's context is on the pane's own host.
        dictation.toggle(host: host, contextHost: host(of: session), pane: pane(for: session),
                         commandIn: voiceCommands(in: session) ? path : nil)
    }

    /// Re-attach every pane after a dropped connection (the app came back to the front).
    func resume() {
        groupSync?.refresh()
        for h in hosts { h.reconnectIfNeeded() }
        for p in panes.values where p.state == .ended { p.detach() }
    }

    /// A new session on supermaschine, or on the MacBook (`on: mac`).
    func newSession(on target: Host? = nil) {
        let h = target ?? host
        let taken = Set(sessions.map(\.name))
        let base = UIDevice.current.userInterfaceIdiom == .phone ? "iphone" : "ipad"
        var n = 1
        while taken.contains(h.prefix + "\(base)-\(n)") { n += 1 }
        let name = h.prefix + "\(base)-\(n)"
        // An earlier session by this name may have left its group behind.
        if case .group(let g) = category { membership[name] = g } else { membership[name] = nil }
        save()
        Task {
            if let error = await h.newSession(named: name) {
                problem = "Couldn't start a session on \(h.displayName): \(error)"
            } else {
                open(name)
            }
        }
    }

    func close(_ session: String) {
        // The one in front closes: the row above it takes its place (the one below
        // for the first row), as tabs do.
        if selected == session {
            let list = sessions(in: category).map(\.name)
            if let i = list.firstIndex(of: session) {
                let rest = list.filter { $0 != session }
                selected = rest.isEmpty ? nil : rest[max(0, min(i - 1, rest.count - 1))]
            } else {
                selected = nil
            }
        }
        panes[session]?.detach()
        panes[session] = nil
        // It keeps its group: a tab on the Mac may reconnect to it, and cc-super starts
        // sessions under the same names again.
        customTitles[session] = nil
        save()
        let h = host(of: session)
        Task { await h.kill(session) }
    }

    /// `/rename` in Claude names its session here too, over a name given before.
    private func followRenames(on h: Host) {
        h.onRename = { [weak self] session, name in self?.rename(session, to: name) }
    }

    func rename(_ session: String, to title: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        customTitles[session] = t.isEmpty ? nil : t
        save()
    }

    // MARK: - Groups

    func newGroup(with session: String? = nil) {
        let used = Set(groups.map(\.color))
        let color = GroupColor.allCases.first { !used.contains($0) } ?? .blue
        let g = TabGroup(name: "", color: color)
        groups.append(g)
        if let session { membership[session] = g.id }
        category = .group(g.id)
        save()
    }

    func move(_ session: String, to group: UUID?) {
        membership[session] = group
        save()
    }

    /// Drops a session of the list on screen before row `offset`. In All Sessions one
    /// dropped among another group's rows joins that group.
    func drop(_ name: String, at offset: Int) {
        let list = sessions(in: category)
        let above = offset > 0 ? list[min(offset, list.count) - 1] : nil
        let below = offset < list.count ? list[offset] : nil
        guard above?.name != name, below?.name != name else { return }
        // Between two groups: its own, if it is one of them.
        let useAbove = below == nil || (above.map { membership[$0.name] == membership[name] } ?? false)
        guard let other = useAbove ? above : below else { return }
        place(name, before: !useAbove, other.name)
    }

    /// Up (-1) or down (+1) one row in the list on screen, within its group.
    func nudge(_ name: String, by step: Int) {
        guard let other = neighbour(of: name, step) else { return }
        place(name, before: step < 0, other)
    }

    func neighbour(of name: String, _ step: Int) -> String? {
        let list = sessions(in: category).map(\.name)
        guard let i = list.firstIndex(of: name), list.indices.contains(i + step),
              membership[list[i + step]] == membership[name] else { return nil }
        return list[i + step]
    }

    /// Puts a session right before or after another, in that one's group.
    private func place(_ name: String, before: Bool, _ other: String) {
        var s = snapshot
        s.place(name, before: before, other, among: sessions.map(\.name))
        arranged = s.arranged
        membership[name] = membership[other]
        save()
    }

    /// Puts a group where another is: after it when it comes from above, else before it.
    /// `offset` as List's onMove gives it: the gap the row was dropped in, counted before it moves.
    func moveGroup(at i: Int, to offset: Int) {
        guard groups.indices.contains(i), offset != i, offset != i + 1 else { return }
        let g = groups.remove(at: i)
        groups.insert(g, at: min(offset > i ? offset - 1 : offset, groups.count))
        save()
    }

    func nudgeGroup(_ id: UUID, by step: Int) {
        guard let i = groups.firstIndex(where: { $0.id == id }), groups.indices.contains(i + step) else { return }
        moveGroup(at: i, to: step > 0 ? i + 2 : i - 1)
    }

    /// Sessions dropped on a group's row; `nil` is Ungrouped. False when none of them is a session.
    func drop(_ names: [String], into group: UUID?) -> Bool {
        let known = names.filter { n in sessions.contains { $0.name == n } }
        known.forEach { move($0, to: group) }
        return !known.isEmpty
    }

    func updateGroup(_ id: UUID, name: String? = nil, color: GroupColor? = nil) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        if let name { groups[i].name = name }
        if let color { groups[i].color = color }
        save()
    }

    func deleteGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        membership = membership.filter { $0.value != id }
        if category == .group(id) { category = .all }
        save()
    }

    func groupTitle(_ g: TabGroup) -> String {
        g.name.isEmpty ? "Unnamed \(g.color.displayName) Group" : g.name
    }

    // MARK: - Persistence

    private struct Saved: Codable {
        var groups: [TabGroup]
        var membership: [String: UUID]
        var customTitles: [String: String]
        var arranged: [String]?
    }

    private static let key = "padLayout"

    private func save() {
        store()
        syncGroups()
    }

    private func store() {
        let s = Saved(groups: groups, membership: membership, customTitles: customTitles, arranged: arranged)
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.key)
    }

    private func load() {
        guard let d = UserDefaults.standard.data(forKey: Self.key),
              let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        groups = s.groups
        // Up to 0.7.0 iSH+'s sessions were here too, as "ish-debian:name".
        func kept(_ session: String) -> Bool { !(session.hasPrefix("ish-") && session.contains(":")) }
        arranged = s.arranged ?? []
        membership = s.membership.filter { kept($0.key) }
        customTitles = s.customTitles.filter { kept($0.key) }
    }

    // MARK: - iCloud

    private func startGroupSync() {
        #if DEBUG
        let cloud: KeyValueCloud = FileKeyValues.fromEnvironment() ?? ICloudKeyValues()
        #else
        let cloud: KeyValueCloud = ICloudKeyValues()
        #endif
        let base = URL.applicationSupportDirectory.appendingPathComponent("groups-synced.json")
        // On this device's first sync the groups already in iCloud (the Mac's) win.
        groupSync = GroupSync(cloud: cloud, baseURL: base, preferLocal: false) { [weak self] in self?.syncGroups() }
        syncGroups()
    }

    /// Takes on the address the Mac shared, and connects to it once the app has started.
    private func findMac() {
        guard let a = groupSync?.macAddress, mac?.address != a.host || mac?.user != a.user else { return }
        mac?.disconnect()
        mac = Host(address: a.host, user: a.user, name: "MacBook", prefix: HostSessions.macPrefix, sleeps: true)
        mac.map(followRenames)
        if macWatcher != nil { mac?.connect() }
    }

    private func syncGroups() {
        guard let groupSync else { return }
        findMac()
        let mine = snapshot
        let result = groupSync.sync(mine)
        guard result.snapshot != mine || !result.renamed.isEmpty else { return }
        groups = result.snapshot.orderedGroups
        membership = result.snapshot.sessions
        arranged = result.snapshot.arranged
        if case .group(let g) = category {
            let now = result.renamed[g] ?? g
            if !groups.contains(where: { $0.id == now }) { category = .all }
            else if now != g { category = .group(now) }
        }
        store()
    }
}
