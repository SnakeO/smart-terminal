import Foundation
import Testing
@testable import SmartTerminalCore

private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

private func snap(_ groups: [(Int, String)], _ sessions: [String: Int] = [:]) -> GroupSnapshot {
    GroupSnapshot(groups: Dictionary(uniqueKeysWithValues: groups.map { (id($0.0), .init(name: $0.1, color: .blue)) }),
                  order: groups.map { id($0.0) }, sessions: sessions.mapValues(id))
}

@Suite struct GroupMergeTests {
    @Test func changesFromBothSidesCombine() {
        let base = snap([(1, "Work"), (2, "Home")], ["a": 1, "b": 1])
        let local = snap([(1, "Work"), (2, "House")], ["a": 2, "b": 1])
        let remote = snap([(1, "Office"), (2, "Home"), (3, "New")], ["a": 1, "c": 3])
        let m = GroupMerge.merge(base: base, local: local, remote: remote, preferLocal: false).snapshot
        #expect(m == snap([(1, "Office"), (2, "House"), (3, "New")], ["a": 2, "c": 3]))
    }

    @Test func deletionsTravelAndEditsBeatThem() {
        let base = snap([(1, "Work"), (2, "Home")], ["a": 1])
        #expect(GroupMerge.merge(base: base, local: base, remote: snap([(2, "Home")]), preferLocal: true).snapshot == snap([(2, "Home")]))
        let edited = snap([(1, "Renamed"), (2, "Home")], ["a": 1])
        let m = GroupMerge.merge(base: base, local: edited, remote: snap([(2, "Home")]), preferLocal: true).snapshot
        #expect(m.groups[id(1)]?.name == "Renamed")
    }

    @Test func firstSyncDeletesNothingAndJoinsSameNames() {
        let mac = snap([(5, "Work"), (6, "Side")], ["a": 5, "x": 6])
        let pad = snap([(1, "work "), (2, "Pad only")], ["a": 2, "b": 1])
        let m = GroupMerge.merge(base: nil, local: pad, remote: mac, preferLocal: false)
        #expect(m.renamed == [id(5): id(1)])
        #expect(m.snapshot.orderedGroups.map(\.name) == ["Work", "Side", "Pad only"])
        #expect(m.snapshot.sessions == ["a": id(1), "b": id(1), "x": id(6)])
        // Whichever side does the joining, both keep the same id.
        let other = GroupMerge.merge(base: mac, local: mac, remote: pad, preferLocal: true)
        #expect(other.renamed == [id(5): id(1)])
    }

    @Test func twoUnnamedGroupsStayApart() {
        let m = GroupMerge.merge(base: nil, local: snap([(1, "")]), remote: snap([(2, "")]), preferLocal: true)
        #expect(m.renamed.isEmpty && m.snapshot.groups.count == 2)
    }

    @Test func orderFollowsWhoeverChangedIt() {
        let base = snap([(1, "A"), (2, "B"), (3, "C")])
        let moved = snap([(3, "C"), (1, "A"), (2, "B")])
        #expect(GroupMerge.merge(base: base, local: base, remote: moved, preferLocal: true).snapshot.order == moved.order)
        #expect(GroupMerge.merge(base: base, local: moved, remote: base, preferLocal: false).snapshot.order == moved.order)
    }

    @Test func snapshotOrderAndMembership() {
        var s = snap([(1, "A"), (2, "B"), (3, "C")], ["a": 1, "gone": 9])
        #expect(s.group(of: "a") == id(1))
        #expect(s.group(of: "gone") == nil) // its group hasn't arrived
        s.reorder([id(3), id(1)])
        #expect(s.order == [id(3), id(2), id(1)])
        s.moveGroup(id(1), before: true, id(3))
        #expect(s.order == [id(1), id(3), id(2)])
        s.moveGroup(id(1), before: false, id(2))
        #expect(s.order == [id(3), id(2), id(1)])
        s.removeGroup(id(1))
        #expect(s.sessions == ["gone": id(9)] && s.order == [id(3), id(2)])
    }
}

/// iCloud, with everyone on the same store and told of changes when `deliver` runs.
@MainActor private final class FakeCloud: KeyValueCloud {
    var values: [String: String] = [:]
    var onChange: (() -> Void)?
    var writes = 0
    func set(_ value: String, forKey key: String) { values[key] = value; writes += 1 }
    func remove(_ key: String) { values[key] = nil; writes += 1 }
    func synchronize() {}
}

@MainActor @Suite struct GroupSyncTests {
    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("base.json")
    }

    @Test func recordsRoundTrip() {
        let long = String(repeating: "x", count: 70)
        var s = snap([(2, "Wörk, \"quoted\""), (1, "")], ["plain": 1, long: 2, "émile": 1])
        s.groups[id(1)]?.color = .orange
        let records = GroupRecords.encode(s)
        #expect(records.keys.allSatisfy { $0.utf8.count <= 64 })
        #expect(GroupRecords.decode(records) == s)
        #expect(GroupRecords.decode(["other": "x"]) == nil)
    }

    @Test func twoDevicesConverge() {
        let cloud = FakeCloud()
        let mac = GroupSync(cloud: cloud, baseURL: file(), preferLocal: true) {}
        let phone = GroupSync(cloud: cloud, baseURL: file(), preferLocal: false) {}
        var m = mac.sync(snap([(1, "Work"), (2, "Side")], ["a": 1])).snapshot
        var p = phone.sync(GroupSnapshot()).snapshot
        #expect(m == p)
        // Each changes something before hearing of the other.
        m.sessions["b"] = id(2)
        p.sessions["a"] = nil
        p.set(TabGroup(id: id(3), name: "From phone", color: .red))
        m = mac.sync(m).snapshot
        p = phone.sync(p).snapshot
        m = mac.sync(m).snapshot
        #expect(m == p)
        #expect(m.sessions == ["b": id(2)] && m.groups.count == 3)
        // Nothing new: nothing is written, or two devices would answer each other forever.
        cloud.writes = 0
        _ = mac.sync(m); _ = phone.sync(p)
        #expect(cloud.writes == 0)
    }

    /// Signed out of iCloud, another account, or not downloaded yet.
    @Test func anEmptyStoreNeverDeletes() {
        let cloud = FakeCloud()
        let url = file()
        let s = snap([(1, "Work")], ["a": 1])
        _ = GroupSync(cloud: cloud, baseURL: url, preferLocal: false) {}.sync(s)
        cloud.values = [:]
        // A new launch, with what was last agreed on read back from disk.
        #expect(GroupSync(cloud: cloud, baseURL: url, preferLocal: false) {}.sync(s).snapshot == s)
        #expect(GroupRecords.decode(cloud.values) == s)
    }

    @Test func deletingTheLastGroupTravels() {
        let cloud = FakeCloud()
        let a = GroupSync(cloud: cloud, baseURL: file(), preferLocal: true) {}
        let b = GroupSync(cloud: cloud, baseURL: file(), preferLocal: false) {}
        let s = a.sync(snap([(1, "Work")], ["a": 1])).snapshot
        _ = b.sync(GroupSnapshot())
        _ = a.sync(GroupSnapshot())
        #expect(b.sync(s).snapshot == GroupSnapshot())
    }
}

@Suite struct GroupTrackerTests {
    private func tab(_ n: Int, _ session: String?, group: Int? = nil) -> TerminalTab {
        var t = TerminalTab(id: id(100 + n), groupID: group.map(id))
        t.remoteSession = session.map(HostSessions.attachRef)
        return t
    }
    private func layout(_ tabs: [TerminalTab], _ groups: [(Int, String)]) -> AppLayout {
        AppLayout(windows: [WindowLayout(tabs: tabs, groups: groups.map { TabGroup(id: id($0.0), name: $0.1, color: .blue) })])
    }

    @Test func tabsFillTheSnapshot() {
        let l = layout([tab(1, "a", group: 1), tab(2, nil, group: 1), tab(3, "b")], [(1, "Work")])
        var t = GroupTracker(), s = GroupSnapshot()
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s == snap([(1, "Work")], ["a": 1]))
    }

    @Test func movesCountButOpeningAndClosingDont() {
        var l = layout([tab(1, "a", group: 1), tab(2, nil)], [(1, "Work")])
        var t = GroupTracker(), s = snap([(1, "Work"), (2, "Empty")], ["b": 1])
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s.sessions == ["a": id(1), "b": id(1)])
        // A new ungrouped tab on b leaves b in its group.
        l.windows[0].addTab(tab(3, "b"), nextToActive: false)
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s.sessions["b"] == id(1))
        // Closing a's tab leaves a, and the now tabless group, where they are.
        l.windows[0].removeTab(id(101))
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s == snap([(1, "Work"), (2, "Empty")], ["a": 1, "b": 1]))
        // Dragging a tab does move its session.
        l.place(tab: id(103), in: TabGroup(id: id(2), name: "Empty", color: .blue), select: false)
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s.sessions["b"] == id(2))
        l.windows[0].removeFromGroup(tab: id(103))
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s.sessions == ["a": id(1)])
    }

    @Test func applyMovesTabsAndKeepsTheOneInFront() {
        var l = layout([tab(1, "a", group: 1), tab(2, nil, group: 1), tab(3, "b"), tab(4, "c")], [(1, "Work")])
        l.windows[0].select(id(102))
        let old = snap([(1, "Work")], ["a": 1])
        let new = snap([(1, "Office"), (2, "Phone")], ["b": 2, "c": 1])
        let emptied = l.apply(.init(snapshot: new, renamed: [:]), over: old, live: [:])
        let w = l.windows[0]
        #expect(emptied.isEmpty && w.violations().isEmpty)
        #expect(w.activeTabID == id(102))
        #expect(w.tab(id(101))?.groupID == nil)
        #expect(w.tab(id(103))?.groupID == id(2))
        #expect(w.tab(id(104))?.groupID == id(1))
        #expect(w.group(id(1))?.name == "Office")
        // What was applied is not taken for a change made here.
        var t = GroupTracker(), s = new
        t.settle(l.windows, live: [:])
        t.absorb(l.windows, live: [:], into: &s)
        #expect(s == new)
    }

    @Test func applyDeletesAndRenamesGroups() {
        var l = layout([tab(1, nil, group: 1), tab(2, "a", group: 2)], [(1, "Gone"), (2, "Work")])
        let old = snap([(1, "Gone"), (2, "Work")], ["a": 2])
        let new = snap([(3, "Work")], ["a": 3])
        _ = l.apply(.init(snapshot: new, renamed: [id(2): id(3)]), over: old, live: [:])
        #expect(l.windows[0].orderedGroups.map(\.id) == [id(3)])
        #expect(l.windows[0].tab(id(101))?.groupID == nil)
        #expect(l.windows[0].tab(id(102))?.groupID == id(3))
        #expect(l.windows[0].violations().isEmpty)
    }

    @Test func placeAcrossWindows() {
        var l = layout([tab(1, "a", group: 1)], [(1, "Work")])
        l.windows.append(WindowLayout(tabs: [tab(2, "b")]))
        let from = l.windows[1].id
        let emptied = l.place(tab: id(102), in: TabGroup(id: id(1), name: "Work", color: .blue), select: true)
        #expect(emptied == from)
        #expect(l.windows[0].tabs(in: id(1)).count == 2)
        #expect(l.windows[0].activeTabID == id(102))
    }
}
