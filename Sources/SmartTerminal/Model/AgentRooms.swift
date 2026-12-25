import AppKit
import SmartTerminalCore

/// The app side of Rooms: holds the message store and the long-poll readers, and answers
/// the gate's room endpoints. Mirrors ProposedCommands.swift. Membership and permission are
/// read live from the layout every call, so a tab that moves group, or a group whose
/// "Agents can talk freely" is turned off, loses access at once (see AppModel.reconcileRooms).
@MainActor
final class RoomBook {
    private var store = RoomMessageStore()

    private struct Waiter {
        let timeout: DispatchWorkItem
        let reply: (RoomReadResult) -> Void
    }
    private var waiters: [RoomInboxKey: Waiter] = [:]

    /// Queue a message for one recipient; if that recipient is waiting, deliver at once.
    func enqueue(_ message: RoomMessage, to recipient: UUID) throws {
        try store.enqueue(message, to: recipient)
        let key = RoomInboxKey(groupID: message.groupID, recipientTabID: recipient)
        if let w = waiters.removeValue(forKey: key) {
            w.timeout.cancel()
            let r = store.read(key)
            w.reply(RoomReadResult(messages: r.messages, hasMore: r.hasMore, timedOut: false))
        }
    }

    /// Read (and consume) the recipient's inbox, optionally waiting. Returns `.busy` if a read
    /// is already pending for this tab; otherwise nil and `reply` is called exactly once.
    func read(_ key: RoomInboxKey, wait: Double, reply: @escaping (RoomReadResult) -> Void) -> RoomError? {
        if waiters[key] != nil { return .busy }
        let first = store.read(key)
        if !first.messages.isEmpty {
            reply(RoomReadResult(messages: first.messages, hasMore: first.hasMore, timedOut: false)); return nil
        }
        if wait <= 0 {
            reply(RoomReadResult(messages: [], hasMore: false, timedOut: false)); return nil
        }
        let clamped = min(wait, RoomLimits.maxWaitSeconds)
        let timeout = DispatchWorkItem { [weak self] in
            guard let w = self?.waiters.removeValue(forKey: key) else { return }
            w.reply(RoomReadResult(messages: [], hasMore: false, timedOut: true))
        }
        waiters[key] = Waiter(timeout: timeout, reply: reply)
        DispatchQueue.main.asyncAfter(deadline: .now() + clamped, execute: timeout)
        return nil
    }

    /// After any layout change: drop inboxes/waiters whose room no longer exists or no longer
    /// allows talk, or whose tab left the group. `isValid` is evaluated against the new layout.
    func reconcile(isValid: (RoomInboxKey) -> Bool) {
        guard !store.isEmpty || !waiters.isEmpty else { return }
        for key in Array(waiters.keys) where !isValid(key) {
            if let w = waiters.removeValue(forKey: key) {
                w.timeout.cancel()
                w.reply(RoomReadResult(messages: [], hasMore: false, timedOut: true))
            }
        }
        for key in store.keys where !isValid(key) { store.removeInbox(key) }
    }
}

struct RoomReadResult {
    let messages: [RoomMessage]
    let hasMore: Bool
    let timedOut: Bool
}

enum RoomError: Error {
    case unavailable, selfSend, peerUnavailable, busy, send(RoomSendError)

    var httpStatus: Int {
        switch self {
        case .unavailable: 403
        case .peerUnavailable: 404
        case .selfSend: 400
        case .busy: 409
        case .send(let e): e == .tooLarge ? 413 : (e == .inboxFull ? 429 : 400)
        }
    }
    var code: String {
        switch self {
        case .unavailable: "room_unavailable"
        case .selfSend: "self_send"
        case .peerUnavailable: "peer_unavailable"
        case .busy: "read_pending"
        case .send(.empty): "empty_message"
        case .send(.tooLarge): "message_too_large"
        case .send(.inboxFull): "inbox_full"
        }
    }
    var message: String {
        switch self {
        case .unavailable: "This tab isn't in a room that allows agents to talk. Enable “Agents can talk freely” on its group, with the tab in that group."
        case .selfSend: "Can't send a room message to yourself."
        case .peerUnavailable: "No such agent in this room."
        case .busy: "A room_read is already waiting for this tab."
        case .send(.empty): "The message is empty."
        case .send(.tooLarge): "The message is larger than \(RoomLimits.maxMessageBytes) bytes."
        case .send(.inboxFull): "That agent's room inbox is full."
        }
    }
}

extension AppModel {
    /// The caller's group, only if the tab is open and that group allows talk. Strict:
    /// never falls back to the foreground tab (unlike agentTab), so an agent can't reach
    /// whatever room happens to be focused.
    private func talkRoom(of tabID: UUID) -> (windowID: UUID, group: TabGroup)? {
        guard let wid = windowID(containingTab: tabID), let w = window(wid), let tab = w.tab(tabID),
              let gid = tab.groupID, let g = w.group(gid), g.agentsCanTalk else { return nil }
        return (wid, g)
    }

    private func roommates(of tabID: UUID, in ctx: (windowID: UUID, group: TabGroup)) -> [TerminalTab] {
        window(ctx.windowID)?.tabs.filter { $0.groupID == ctx.group.id && $0.id != tabID } ?? []
    }

    func roomPeers(of tabID: UUID) -> (group: TabGroup, peers: [RoomPeer])? {
        guard let ctx = talkRoom(of: tabID) else { return nil }
        let peers = roommates(of: tabID, in: ctx).map {
            RoomPeer(tabID: $0.id, title: $0.displayTitle, provider: agents[$0.id]?.providerID.rawValue)
        }
        return (ctx.group, peers)
    }

    /// Send to one roommate, or to all of them when `recipient` is nil (broadcast to the room).
    func roomSend(from sender: UUID, to recipient: UUID?, text: String) -> Result<UUID, RoomError> {
        guard let ctx = talkRoom(of: sender), let senderTab = window(ctx.windowID)?.tab(sender) else {
            return .failure(.unavailable)
        }
        let mates = roommates(of: sender, in: ctx)
        let targets: [UUID]
        if let recipient {
            guard recipient != sender else { return .failure(.selfSend) }
            guard mates.contains(where: { $0.id == recipient }) else { return .failure(.peerUnavailable) }
            targets = [recipient]
        } else {
            guard !mates.isEmpty else { return .failure(.peerUnavailable) }
            targets = mates.map(\.id)
        }
        let msg = RoomMessage(groupID: ctx.group.id, senderTabID: sender,
                              senderTitle: senderTab.displayTitle, text: text)
        do { for t in targets { try rooms.enqueue(msg, to: t) } }
        catch let e as RoomSendError { return .failure(.send(e)) }
        catch { return .failure(.unavailable) }
        return .success(msg.id)
    }

    /// Returns a RoomError synchronously if the caller can't read or a read is already pending;
    /// otherwise nil and `reply` is called once (now or after the wait).
    func roomRead(for tabID: UUID, wait: Double, reply: @escaping (RoomReadResult) -> Void) -> RoomError? {
        guard let ctx = talkRoom(of: tabID) else { return .unavailable }
        return rooms.read(RoomInboxKey(groupID: ctx.group.id, recipientTabID: tabID), wait: wait, reply: reply)
    }

    /// Called after every layout change: revoke rooms/tabs that no longer qualify.
    func reconcileRooms() {
        rooms.reconcile { key in
            guard let wid = windowID(containingTab: key.recipientTabID), let w = window(wid),
                  let tab = w.tab(key.recipientTabID), tab.groupID == key.groupID,
                  let g = w.group(key.groupID), g.agentsCanTalk else { return false }
            return true
        }
    }
}
