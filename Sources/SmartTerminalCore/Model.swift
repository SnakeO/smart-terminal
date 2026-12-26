import Foundation

/// The nine Chrome tab-group colors.
/// A tab or group color, stored as a slot (1–12) into the active color set, or one of four
/// user "custom" slots whose hex the app keeps. The old nine named colors decode onto slots.
public enum GroupColor: String, Codable, CaseIterable, Hashable, Sendable {
    case slot1, slot2, slot3, slot4, slot5, slot6, slot7, slot8, slot9, slot10, slot11, slot12
    case custom1, custom2, custom3, custom4

    /// 1-based index into the active set's twelve colors, or nil for a custom color.
    public var slotIndex: Int? {
        switch self {
        case .slot1: return 1;  case .slot2: return 2;  case .slot3: return 3;  case .slot4: return 4
        case .slot5: return 5;  case .slot6: return 6;  case .slot7: return 7;  case .slot8: return 8
        case .slot9: return 9;  case .slot10: return 10; case .slot11: return 11; case .slot12: return 12
        case .custom1, .custom2, .custom3, .custom4: return nil
        }
    }
    public var isCustom: Bool { slotIndex == nil }

    /// The twelve base slots, in hue order; customs are offered by the store when defined.
    public static let slots: [GroupColor] = [.slot1, .slot2, .slot3, .slot4, .slot5, .slot6,
                                             .slot7, .slot8, .slot9, .slot10, .slot11, .slot12]
    public static let customs: [GroupColor] = [.custom1, .custom2, .custom3, .custom4]
    public static func slot(_ n: Int) -> GroupColor { slots[max(1, min(12, n)) - 1] }

    /// A set-independent hue name for the slot, used to name an unnamed group.
    public var displayName: String {
        switch self {
        case .slot1: return "Red";    case .slot2: return "Orange";  case .slot3: return "Yellow"
        case .slot4: return "Lime";   case .slot5: return "Green";   case .slot6: return "Teal"
        case .slot7: return "Cyan";   case .slot8: return "Blue";    case .slot9: return "Indigo"
        case .slot10: return "Violet"; case .slot11: return "Magenta"; case .slot12: return "Pink"
        case .custom1: return "Custom 1"; case .custom2: return "Custom 2"
        case .custom3: return "Custom 3"; case .custom4: return "Custom 4"
        }
    }

    public init(from decoder: Decoder) throws {
        self = GroupColor(storage: try decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(rawValue)
    }

    /// Read a stored raw value, mapping the old nine color names onto slots.
    public init(storage raw: String) {
        if let c = GroupColor(rawValue: raw) { self = c; return }
        switch raw {
        case "red": self = .slot1;    case "orange": self = .slot2; case "yellow": self = .slot3
        case "green": self = .slot5;  case "grey", "gray": self = .slot6; case "cyan": self = .slot7
        case "blue": self = .slot8;   case "purple": self = .slot10; case "pink": self = .slot12
        default: self = .slot8
        }
    }
}

public struct TabGroup: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var color: GroupColor
    public var isCollapsed: Bool
    /// Room feature: when true, the agents in this group's tabs may message each other
    /// (see RoomMessageStore). Off by default. Kept local to this Mac — not synced in
    /// GroupSnapshot — so enabling agent chat on one device never enables it on another.
    public var agentsCanTalk: Bool

    public init(id: UUID = UUID(), name: String = "", color: GroupColor, isCollapsed: Bool = false,
                agentsCanTalk: Bool = false) {
        self.id = id
        self.name = name
        self.color = color
        self.isCollapsed = isCollapsed
        self.agentsCanTalk = agentsCanTalk
    }

    private enum CodingKeys: String, CodingKey { case id, name, color, isCollapsed, agentsCanTalk }

    // Custom decode so a layout.json written before agentsCanTalk existed still loads
    // (a synthesized Decodable would throw on the missing key, and LayoutStore would move
    // the whole layout aside as .corrupt). Encoding stays synthesized.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        color = try c.decode(GroupColor.self, forKey: .color)
        isCollapsed = try c.decode(Bool.self, forKey: .isCollapsed)
        agentsCanTalk = try c.decodeIfPresent(Bool.self, forKey: .agentsCanTalk) ?? false
    }
}

public struct TerminalTab: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    /// Set by the user; wins over `autoTitle` when non-empty.
    public var customTitle: String?
    /// Fed by the shell (OSC title) or derived from cwd.
    public var autoTitle: String
    /// Last known working directory; used to respawn the shell on restore.
    public var cwd: String?
    public var groupID: UUID?
    /// Claude Code session running here when last seen; survives quit/crash so it can be resumed.
    public var agentSession: AgentSessionRef?
    /// tmux session the tab was attached to when last seen; re-attached or recreated after a restart.
    public var tmuxSession: TmuxSessionRef?
    /// ssh to tmux on another host (cc-super) when last seen; run again after a restart.
    public var remoteSession: RemoteSessionRef?
    /// Per-tab color override. Nil inherits the group's color. Optional, so layouts from
    /// before this feature decode with no override (synthesized Codable omits a nil key).
    public var color: GroupColor?

    public init(id: UUID = UUID(), customTitle: String? = nil, autoTitle: String = "Terminal",
                cwd: String? = nil, groupID: UUID? = nil, agentSession: AgentSessionRef? = nil,
                tmuxSession: TmuxSessionRef? = nil, color: GroupColor? = nil) {
        self.id = id
        self.customTitle = customTitle
        self.autoTitle = autoTitle
        self.cwd = cwd
        self.groupID = groupID
        self.agentSession = agentSession
        self.tmuxSession = tmuxSession
        self.color = color
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            return customTitle
        }
        return autoTitle
    }

    /// The color to show for this tab: its own override, else its group's color, else nil
    /// (the UI then falls back to the system accent). An explicit override stays explicit
    /// even when it equals the group color, so it survives a later group recolor.
    public func effectiveColor(in group: TabGroup?) -> GroupColor? {
        color ?? group?.color
    }
}

/// A plain rect so Core stays free of AppKit/CoreGraphics.
public struct WindowFrame: Codable, Hashable, Sendable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// Where a dragged tab or group should land in a window's strip.
public enum DropTarget: Hashable, Sendable {
    /// Immediately before this tab; joins that tab's group (or none).
    case beforeTab(UUID)
    /// Immediately after this tab; joins that tab's group (or none).
    case afterTab(UUID)
    /// Appended to the end of this group.
    case intoGroup(UUID)
    /// Ungrouped, right before this group's first tab.
    case beforeGroup(UUID)
    /// Ungrouped, right after this group's last tab.
    case afterGroup(UUID)
    /// In the columns' list, next to a session no tab shows; joins its group (or none).
    case beforeSession(String)
    case afterSession(String)
    /// Ungrouped, at the end of the strip.
    case end
}

/// One renderable element of the tab strip, in order.
public enum StripItem: Identifiable, Hashable, Sendable {
    case chip(TabGroup, tabCount: Int)
    case tab(TerminalTab)

    public var id: UUID {
        switch self {
        case .chip(let g, _): g.id
        case .tab(let t): t.id
        }
    }
}
