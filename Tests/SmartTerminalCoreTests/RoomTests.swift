import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct RoomMessageStoreTests {
    private func msg(_ group: UUID, _ sender: UUID, _ text: String) -> RoomMessage {
        RoomMessage(groupID: group, senderTabID: sender, senderTitle: "s", text: text)
    }

    @Test func enqueueAndReadFIFOThenConsumed() throws {
        var store = RoomMessageStore()
        let g = UUID(), sender = UUID(), me = UUID()
        try store.enqueue(msg(g, sender, "one"), to: me)
        try store.enqueue(msg(g, sender, "two"), to: me)
        let key = RoomInboxKey(groupID: g, recipientTabID: me)
        let first = store.read(key)
        #expect(first.messages.map(\.text) == ["one", "two"])
        #expect(first.hasMore == false)
        // Consumed: a second read is empty.
        #expect(store.read(key).messages.isEmpty)
    }

    @Test func readLimitReportsHasMore() throws {
        var store = RoomMessageStore()
        let g = UUID(), me = UUID()
        for i in 0..<25 { try store.enqueue(msg(g, UUID(), "m\(i)"), to: me) }
        let key = RoomInboxKey(groupID: g, recipientTabID: me)
        let batch = store.read(key, limit: 20)
        #expect(batch.messages.count == 20)
        #expect(batch.hasMore == true)
        #expect(store.read(key, limit: 20).messages.count == 5)
    }

    @Test func rejectsEmptyWhitespaceAndOversize() {
        var store = RoomMessageStore()
        let g = UUID(), me = UUID()
        #expect(throws: RoomSendError.empty) { try store.enqueue(msg(g, UUID(), "   \n"), to: me) }
        let big = String(repeating: "x", count: RoomLimits.maxMessageBytes + 1)
        #expect(throws: RoomSendError.tooLarge) { try store.enqueue(msg(g, UUID(), big), to: me) }
    }

    @Test func rejectsWhenInboxFull() throws {
        var store = RoomMessageStore()
        let g = UUID(), me = UUID()
        for _ in 0..<RoomLimits.maxQueuedPerInbox { try store.enqueue(msg(g, UUID(), "x"), to: me) }
        #expect(throws: RoomSendError.inboxFull) { try store.enqueue(msg(g, UUID(), "x"), to: me) }
    }

    @Test func inboxKeyedByGroupSoMovedTabDoesNotCarryMessages() throws {
        var store = RoomMessageStore()
        let groupA = UUID(), groupB = UUID(), me = UUID()
        try store.enqueue(msg(groupA, UUID(), "to A"), to: me)
        // Reading the same tab under a different group's inbox sees nothing.
        #expect(store.read(RoomInboxKey(groupID: groupB, recipientTabID: me)).messages.isEmpty)
        #expect(store.read(RoomInboxKey(groupID: groupA, recipientTabID: me)).messages.count == 1)
    }

    @Test func removeTabDropsInboxAndSentMessages() throws {
        var store = RoomMessageStore()
        let g = UUID(), alice = UUID(), bob = UUID()
        try store.enqueue(msg(g, alice, "hi bob"), to: bob)   // alice → bob
        try store.enqueue(msg(g, bob, "hi alice"), to: alice) // bob → alice
        store.removeTab(bob) // bob closes: his inbox gone, and his message to alice withdrawn
        #expect(store.read(RoomInboxKey(groupID: g, recipientTabID: bob)).messages.isEmpty)
        #expect(store.read(RoomInboxKey(groupID: g, recipientTabID: alice)).messages.isEmpty)
    }

    @Test func removeGroupClearsRoom() throws {
        var store = RoomMessageStore()
        let g = UUID(), me = UUID()
        try store.enqueue(msg(g, UUID(), "x"), to: me)
        store.removeGroup(g)
        #expect(store.isEmpty)
    }
}

@Suite struct RoomMembershipTests {
    @Test func roommatesOnlyWithinEnabledGroup() {
        var (layout, tabs, groups) = make("[Alpha: a b] [Beta: c d] e")
        layout.updateGroup(groups["Alpha"]!) { $0.agentsCanTalk = true } // Beta stays off
        let a = tabs["a"]!, b = tabs["b"]!, c = tabs["c"]!, e = tabs["e"]!
        #expect(layout.talkingRoommates(of: a)?.map(\.id) == [b])
        #expect(layout.talkingRoommates(of: b)?.map(\.id) == [a])
        #expect(layout.talkingGroup(of: a)?.id == groups["Alpha"])
        #expect(layout.talkingRoommates(of: c) == nil) // group off
        #expect(layout.talkingRoommates(of: e) == nil) // ungrouped
        // Enabling Beta too never makes a and c roommates (different groups).
        layout.updateGroup(groups["Beta"]!) { $0.agentsCanTalk = true }
        #expect(layout.talkingRoommates(of: a)?.contains { $0.id == c } == false)
        #expect(layout.talkingRoommates(of: c)?.map(\.id) == [tabs["d"]!])
    }

    @Test func disablingRevokesMembership() {
        var (layout, tabs, groups) = make("[Alpha: a b]")
        layout.updateGroup(groups["Alpha"]!) { $0.agentsCanTalk = true }
        #expect(layout.talkingRoommates(of: tabs["a"]!)?.count == 1)
        layout.updateGroup(groups["Alpha"]!) { $0.agentsCanTalk = false }
        #expect(layout.talkingRoommates(of: tabs["a"]!) == nil)
        #expect(layout.talkingGroup(of: tabs["a"]!) == nil)
    }
}

@Suite struct TabGroupPersistenceTests {
    @Test func legacyGroupWithoutFlagDecodesToFalse() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"API","color":"blue","isCollapsed":false}"#
        let g = try JSONDecoder().decode(TabGroup.self, from: Data(json.utf8))
        #expect(g.agentsCanTalk == false)
    }

    @Test func roundTripsBothValues() throws {
        for value in [true, false] {
            let g = TabGroup(name: "API", color: .green, agentsCanTalk: value)
            let data = try JSONEncoder().encode(g)
            let back = try JSONDecoder().decode(TabGroup.self, from: data)
            #expect(back.agentsCanTalk == value)
            #expect(back == g)
        }
    }

    @Test func legacyWindowLayoutDecodesWithoutThrowing() throws {
        // A groups map whose group predates agentsCanTalk must still load (no .corrupt).
        let gid = UUID().uuidString
        let tid = UUID().uuidString
        let json = """
        {"id":"\(UUID().uuidString)",
         "tabs":[{"id":"\(tid)","autoTitle":"t","groupID":"\(gid)"}],
         "groups":[{"id":"\(gid)","name":"API","color":"blue","isCollapsed":false}],
         "activeTabID":"\(tid)"}
        """
        let layout = try JSONDecoder().decode(WindowLayout.self, from: Data(json.utf8))
        #expect(layout.group(UUID(uuidString: gid)!)?.agentsCanTalk == false)
    }
}
