import Foundation

/// Which modifier must be held to switch sessions by scrolling over the sidebar list. Default ⌥,
/// so a plain scroll still scrolls the list. Persisted under `defaultsKey`.
public enum ScrollSwitchKey: String, CaseIterable, Codable, Sendable {
    case option, command, control, shift, any, off

    public static let defaultsKey = "scrollSwitchKey"

    public var title: String {
        switch self {
        case .option:  return "⌥ Option + scroll"
        case .command: return "⌘ Command + scroll"
        case .control: return "⌃ Control + scroll"
        case .shift:   return "⇧ Shift + scroll"
        case .any:     return "Any scroll (no key)"
        case .off:     return "Off"
        }
    }
}

/// How the sidebar marks the SELECTED (active) session. User-chosen; see IndicatorStore.
public enum SelectionStyle: String, CaseIterable, Codable, Sendable {
    case whiteBorder, accentFill, leftBar, glowRing, lift, recessed, brighter, cornerDot

    public var title: String {
        switch self {
        case .whiteBorder: return "White border"
        case .accentFill:  return "Accent fill"
        case .leftBar:     return "Left accent bar"
        case .glowRing:    return "Glow ring"
        case .lift:        return "Lift"
        case .recessed:    return "Recessed"
        case .brighter:    return "Brighter + edge"
        case .cornerDot:   return "Corner dot"
        }
    }

    public var blurb: String {
        switch self {
        case .whiteBorder: return "Crisp white outline"
        case .accentFill:  return "Solid color, text flips"
        case .leftBar:     return "Color bar on the edge"
        case .glowRing:    return "Soft colored halo"
        case .lift:        return "Raised with a shadow"
        case .recessed:    return "Pressed into the surface"
        case .brighter:    return "Lighter fill, accent edge"
        case .cornerDot:   return "Small accent badge"
        }
    }
}

/// How a session shows it NEEDS YOU (agent waiting, or finished unseen). User-chosen.
public enum AttentionStyle: String, CaseIterable, Codable, Sendable {
    case pulsingBorder, wiggle, breathingFill, pulsingDot, bounce, edgeStripe, shimmer, staticBadge

    public var title: String {
        switch self {
        case .pulsingBorder: return "Pulsing border"
        case .wiggle:        return "Wiggle"
        case .breathingFill: return "Breathing fill"
        case .pulsingDot:    return "Pulsing dot"
        case .bounce:        return "Bounce"
        case .edgeStripe:    return "Edge stripe"
        case .shimmer:       return "Shimmer sweep"
        case .staticBadge:   return "Static badge"
        }
    }

    public var blurb: String {
        switch self {
        case .pulsingBorder: return "Outline glows in and out"
        case .wiggle:        return "Periodic shake"
        case .breathingFill: return "Color washes in and out"
        case .pulsingDot:    return "Corner badge throbs"
        case .bounce:        return "The tile hops"
        case .edgeStripe:    return "Left bar pulses"
        case .shimmer:       return "Light passes across"
        case .staticBadge:   return "No motion (Reduce-Motion safe)"
        }
    }
}
