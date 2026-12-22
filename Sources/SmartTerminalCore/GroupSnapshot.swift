import Foundation

/// The groups every device shares: their names, colours and order, and which of
/// supermaschine's tmux sessions is in which. A session belongs to its group whether
/// or not a tab is open on it; one in no group is Ungrouped. Tabs that aren't on
/// supermaschine (a Mac's local shells) are not in here.
public struct GroupSnapshot: Codable, Equatable, Sendable {
    public struct Group: Codable, Equatable, Sendable {
        public var name: String
        public var color: GroupColor
        public init(name: String, color: GroupColor) { self.name = name; self.color = color }
    }

    public var groups: [UUID: Group]
    /// Every group once, in the order the lists show them.
    public var order: [UUID]
    /// tmux session name -> group. May name a group that isn't here (yet): iCloud can
    /// deliver the two apart. Read it through `group(of:)`.
    public var sessions: [String: UUID]

    /// The lists' rows in the order you put them: session names, and "tab:<id>" for a
    /// Mac's local tabs, so those keep their place between them. One order for all
    /// groups; each list shows its part of it. Rows never placed aren't in here.
    public var arranged: [String]

    public init(groups: [UUID: Group] = [:], order: [UUID] = [], sessions: [String: UUID] = [:], arranged: [String] = []) {
        self.groups = groups; self.order = order; self.sessions = sessions; self.arranged = arranged
        tidyOrder()
    }

    /// Files from before 0.21.1 have no `arranged`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decode([UUID: Group].self, forKey: .groups)
        order = try c.decode([UUID].self, forKey: .order)
        sessions = try c.decode([String: UUID].self, forKey: .sessions)
        arranged = try c.decodeIfPresent([String].self, forKey: .arranged) ?? []
    }

    // MARK: - Rows

    /// The rows as every device lists them: placed ones first, then the rest by name.
    /// `group` (All Sessions): by group, in the groups' order, the ungrouped last.
    public func sorted<Row>(_ rows: [Row], key: (Row) -> String, group: ((Row) -> UUID?)? = nil) -> [Row] {
        let rank = Dictionary(arranged.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let groupRank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return rows.map { row in
            let k = key(row)
            return (row: row, g: group?(row).flatMap { groupRank[$0] } ?? .max, r: rank[k] ?? .max, k: k)
        }
        .sorted { ($0.g, $0.r, $0.k) < ($1.g, $1.r, $1.k) }
        .map(\.row)
    }

    /// Puts a row right before or after another. `rows`: every row there is now, so the
    /// ones never placed keep where they are seen.
    public mutating func place(_ row: String, before: Bool, _ other: String, among rows: [String]) {
        guard row != other else { return }
        let placed = Set(arranged)
        var all = arranged + sorted(rows.filter { !placed.contains($0) }, key: { $0 })
        all.removeAll { $0 == row }
        guard let i = all.firstIndex(of: other) else { return }
        all.insert(row, at: before ? i : i + 1)
        arranged = all
    }

    /// The group a session is in; nil is Ungrouped.
    public func group(of session: String) -> UUID? {
        sessions[session].flatMap { groups[$0] == nil ? nil : $0 }
    }

    public var orderedGroups: [TabGroup] {
        order.compactMap { id in groups[id].map { TabGroup(id: id, name: $0.name, color: $0.color) } }
    }

    public mutating func set(_ group: TabGroup) {
        let g = Group(name: group.name, color: group.color)
        if groups[group.id] != g { groups[group.id] = g }
        if !order.contains(group.id) { order.append(group.id) }
    }

    /// Its sessions go to Ungrouped.
    public mutating func removeGroup(_ id: UUID) {
        groups[id] = nil
        order.removeAll { $0 == id }
        sessions = sessions.filter { $0.value != id }
    }

    /// Puts a group right before or after another.
    public mutating func moveGroup(_ id: UUID, before: Bool, _ other: UUID) {
        guard id != other, order.contains(id), order.contains(other) else { return }
        order.removeAll { $0 == id }
        guard let i = order.firstIndex(of: other) else { return }
        order.insert(id, at: before ? i : i + 1)
    }

    /// Puts the groups in `some` in that order, in the places they hold among all of them.
    public mutating func reorder(_ some: [UUID]) {
        let known = some.filter { order.contains($0) }
        let set = Set(known)
        var next = known.makeIterator()
        order = order.map { set.contains($0) ? next.next() ?? $0 : $0 }
    }

    /// Exactly the groups there are, each once; ones missing from the order go last,
    /// sorted, so every device puts them in the same place.
    fileprivate mutating func tidyOrder() {
        var seen = Set<UUID>()
        order = order.filter { groups[$0] != nil && seen.insert($0).inserted }
        order += groups.keys.filter { !seen.contains($0) }.sorted { $0.uuidString < $1.uuidString }
    }
}

/// Brings two devices' groups together.
public enum GroupMerge {
    public struct Result: Equatable, Sendable {
        public var snapshot: GroupSnapshot
        /// Groups that turned out to be one another device also has: old id -> the one kept.
        public var renamed: [UUID: UUID]
    }

    /// A three-way merge. `base` is what this device and the cloud last agreed on: what
    /// differs from it here is this device's change, what differs in `remote` is another's.
    /// Both changed the same thing: this device's change stands, and an edit beats a
    /// deletion. With no base (this device's first sync) nothing is deleted; where the
    /// two disagree, `preferLocal` decides.
    ///
    /// A group new from the cloud with the name of one here is the same group: devices
    /// that each had a "Work" before syncing end up with one. Both keep the smaller id.
    public static func merge(base: GroupSnapshot?, local: GroupSnapshot, remote: GroupSnapshot,
                             preferLocal: Bool) -> Result {
        let (local, remote, base, renamed) = unify(base: base, local: local, remote: remote)
        var out = GroupSnapshot()
        out.groups = three(base?.groups, local.groups, remote.groups, preferLocal)
        out.sessions = three(base?.sessions, local.sessions, remote.sessions, preferLocal)
        let first: GroupSnapshot, second: GroupSnapshot
        if let base {
            (first, second) = local.order == base.order ? (remote, local) : (local, remote)
        } else {
            (first, second) = preferLocal ? (local, remote) : (remote, local)
        }
        out.order = first.order + second.order
        out.tidyOrder()
        out.arranged = rows(base?.arranged, local.arranged, remote.arranged, preferLocal)
        return Result(snapshot: out, renamed: renamed)
    }

    /// The order that changed, less what either side took out, then the other's new rows.
    /// An empty one says nothing: it comes from a version that doesn't know it.
    private static func rows(_ base: [String]?, _ local: [String], _ remote: [String], _ preferLocal: Bool) -> [String] {
        if remote.isEmpty || local == remote { return local }
        if local.isEmpty { return remote }
        let localFirst = base.map { $0 != local } ?? preferLocal
        let (first, second) = localFirst ? (local, remote) : (remote, local)
        let known = Set(base ?? []), inFirst = Set(first), inSecond = Set(second)
        return first.filter { !known.contains($0) || inSecond.contains($0) }
            + second.filter { !known.contains($0) && !inFirst.contains($0) }
    }

    private static func three<K: Hashable, V: Equatable>(_ base: [K: V]?, _ local: [K: V], _ remote: [K: V],
                                                         _ preferLocal: Bool) -> [K: V] {
        var out: [K: V] = [:]
        for k in Set(local.keys).union(remote.keys) {
            let l = local[k], r = remote[k]
            if let base {
                let b = base[k]
                out[k] = l == b ? r : r == b ? l : l ?? r
            } else {
                out[k] = preferLocal ? l ?? r : r ?? l
            }
        }
        return out
    }

    private static func unify(base: GroupSnapshot?, local: GroupSnapshot, remote: GroupSnapshot)
        -> (GroupSnapshot, GroupSnapshot, GroupSnapshot?, [UUID: UUID]) {
        func key(_ g: GroupSnapshot.Group?) -> String? {
            let k = g?.name.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            return k.isEmpty ? nil : k
        }
        var mine: [String: UUID] = [:]
        for id in local.order { if let k = key(local.groups[id]), mine[k] == nil { mine[k] = id } }
        var ids: [UUID: UUID] = [:]
        for id in remote.order where local.groups[id] == nil && base?.groups[id] == nil {
            guard let k = key(remote.groups[id]), let m = mine.removeValue(forKey: k) else { continue }
            let (keep, drop) = m.uuidString < id.uuidString ? (m, id) : (id, m)
            ids[drop] = keep
        }
        guard !ids.isEmpty else { return (local, remote, base, [:]) }
        func renaming(_ s: GroupSnapshot) -> GroupSnapshot {
            var groups: [UUID: GroupSnapshot.Group] = [:]
            for (id, g) in s.groups where ids[id] == nil { groups[id] = g }
            for (id, g) in s.groups { if let to = ids[id], groups[to] == nil { groups[to] = g } }
            return GroupSnapshot(groups: groups, order: s.order.map { ids[$0] ?? $0 },
                                 sessions: s.sessions.mapValues { ids[$0] ?? $0 }, arranged: s.arranged)
        }
        return (renaming(local), renaming(remote), base.map(renaming), ids)
    }
}
