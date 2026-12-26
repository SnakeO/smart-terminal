/// A selectable visual theme for the per-agent status indicator shown on each tab.
/// `claudeStar` (the default) is Smart Terminal's own drawn glyph; the others are raster
/// icon sets shipped under `Resources/StatusThemes/<assetFolder>/`.
public enum StatusIconTheme: String, CaseIterable, Sendable {
    case claudeStar, emoji, weather, signal, neon, brain

    public var displayName: String {
        switch self {
        case .claudeStar: return "Claude Star"
        case .emoji: return "Emoji"
        case .weather: return "Weather"
        case .signal: return "Signal"
        case .neon: return "Neon"
        case .brain: return "Brain"
        }
    }

    /// One-line description under the name in the picker.
    public var blurb: String {
        switch self {
        case .claudeStar: return "The original spinning star"
        case .emoji: return "Expressive faces"
        case .weather: return "Sky & weather"
        case .signal: return "Dashboard lamps"
        case .neon: return "Glowing outlines"
        case .brain: return "Neural network"
        }
    }

    /// Folder under `Resources/StatusThemes/`, or nil for the native drawn glyph.
    public var assetFolder: String? {
        switch self {
        case .claudeStar: return nil
        case .emoji: return "emoji"
        case .weather: return "weather"
        case .signal: return "signal"
        case .neon: return "neon"
        case .brain: return "brain"
        }
    }

    public var usesNativeGlyph: Bool { assetFolder == nil }
}

/// The handful of visual states the tab indicator actually shows — each one a file name
/// under a theme's folder (`working.png`, `idle.png`, `needs-you.png`, `done.png`, plus
/// `working-anim.png` for the animated working clip).
public enum StatusIconState: String, Sendable, CaseIterable {
    case working, idle
    case needsYou = "needs-you"
    case done

    /// Maps the agent's status (and the attention flag) to an icon state — the same mapping
    /// ClaudeGlyph uses, so themed sets line up one-for-one with the native glyph.
    public static func from(status: AgentStatus, waiting: Bool) -> StatusIconState {
        switch status {
        case .busy: return .working
        case .waiting: return .needsYou
        case .idle: return waiting ? .done : .idle
        }
    }

    public var help: String {
        switch self {
        case .working: return "Working"
        case .idle: return "Idle"
        case .needsYou: return "Needs your answer"
        case .done: return "Finished — waiting for you"
        }
    }
}
