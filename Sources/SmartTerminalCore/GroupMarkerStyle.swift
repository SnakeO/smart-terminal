import Foundation

/// How a session tile shows which group it belongs to, in the All Sessions list.
public enum GroupMarkerStyle: String, CaseIterable, Sendable {
    /// A colored line down each tile's left edge (the original look).
    case bar
    /// No group line at all — each tile keeps only its own color.
    case none
    /// Tiles are gathered into labeled sections, one header per group.
    case headers
    /// Each group's tiles sit inside a bordered, lightly tinted box.
    case box

    public var title: String {
        switch self {
        case .bar: return "Left bar"
        case .none: return "No line"
        case .headers: return "Group headers"
        case .box: return "Bordered group"
        }
    }

    public var blurb: String {
        switch self {
        case .bar: return "A colored line on each tile (current)"
        case .none: return "No group line; tiles keep their own color"
        case .headers: return "Gather each group under a labeled header"
        case .box: return "A bordered, tinted box around each group"
        }
    }

    /// True when the All Sessions list is split into per-group sections.
    public var groupsRows: Bool { self == .headers || self == .box }

    public static let defaultsKey = "groupMarkerStyle"
}
