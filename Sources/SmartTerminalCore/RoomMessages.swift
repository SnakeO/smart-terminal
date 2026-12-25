import Foundation

/// Rooms: agents in the tabs of a talk-enabled tab Group can message each other. These are
/// the pure value types and the bounded, in-memory mailbox; the app layer (AgentRooms.swift)
/// adds membership, permissions and long-poll waiters. Nothing here is persisted.

/// One message from one agent to another within a room (a group).
public struct RoomMessage: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let groupID: UUID
    public let senderTabID: UUID
    public let senderTitle: String
    public let text: String
    public let sentAt: Date

    public init(id: UUID = UUID(), groupID: UUID, senderTabID: UUID, senderTitle: String,
                text: String, sentAt: Date = Date()) {
        self.id = id
        self.groupID = groupID
        self.senderTabID = senderTabID
        self.senderTitle = senderTitle
        self.text = text
        self.sentAt = sentAt
    }
}

/// A live peer in a room, for `room_peers`. `provider` (claude/omp/codex/agy) is best-effort.
public struct RoomPeer: Equatable, Sendable {
    public let tabID: UUID
    public let title: String
    public let provider: String?
    public init(tabID: UUID, title: String, provider: String?) {
        self.tabID = tabID; self.title = title; self.provider = provider
    }
}

/// A recipient's inbox inside one room. Keyed by group as well as tab so a message never
/// follows a tab that moves into a different group.
public struct RoomInboxKey: Hashable, Sendable {
    public let groupID: UUID
    public let recipientTabID: UUID
    public init(groupID: UUID, recipientTabID: UUID) {
        self.groupID = groupID; self.recipientTabID = recipientTabID
    }
}

public enum RoomLimits {
    public static let maxMessageBytes = 16 * 1024
    public static let maxQueuedPerInbox = 100
    public static let maxPerRead = 20
    public static let maxWaitSeconds: Double = 300
}

public enum RoomSendError: Error, Equatable { case empty, tooLarge, inboxFull }

/// Bounded per-recipient inboxes. FIFO, consume-on-read. Value type; the app holds one.
public struct RoomMessageStore: Sendable {
    private var inboxes: [RoomInboxKey: [RoomMessage]] = [:]
    public init() {}

    public var isEmpty: Bool { inboxes.isEmpty }
    public var keys: [RoomInboxKey] { Array(inboxes.keys) }
    public func pending(_ key: RoomInboxKey) -> Bool { !(inboxes[key]?.isEmpty ?? true) }

    /// Queue `message` for one recipient. Throws on empty/oversize text or a full inbox.
    public mutating func enqueue(_ message: RoomMessage, to recipient: UUID) throws {
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RoomSendError.empty }
        guard message.text.utf8.count <= RoomLimits.maxMessageBytes else { throw RoomSendError.tooLarge }
        let key = RoomInboxKey(groupID: message.groupID, recipientTabID: recipient)
        var box = inboxes[key] ?? []
        guard box.count < RoomLimits.maxQueuedPerInbox else { throw RoomSendError.inboxFull }
        box.append(message)
        inboxes[key] = box
    }

    /// Returns and removes up to `limit` messages for the recipient (consume-on-read), oldest first.
    public mutating func read(_ key: RoomInboxKey, limit: Int = RoomLimits.maxPerRead) -> (messages: [RoomMessage], hasMore: Bool) {
        guard var box = inboxes[key], !box.isEmpty else { return ([], false) }
        let take = Array(box.prefix(max(0, limit)))
        box.removeFirst(take.count)
        inboxes[key] = box.isEmpty ? nil : box
        return (take, !box.isEmpty)
    }

    public mutating func removeInbox(_ key: RoomInboxKey) { inboxes[key] = nil }

    /// Drop a tab's own inbox and any still-queued messages it sent to others.
    public mutating func removeTab(_ tabID: UUID) {
        for key in Array(inboxes.keys) {
            if key.recipientTabID == tabID { inboxes[key] = nil; continue }
            if let box = inboxes[key] {
                let kept = box.filter { $0.senderTabID != tabID }
                inboxes[key] = kept.isEmpty ? nil : kept
            }
        }
    }

    public mutating func removeGroup(_ groupID: UUID) {
        for key in Array(inboxes.keys) where key.groupID == groupID { inboxes[key] = nil }
    }
}
