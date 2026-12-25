import Foundation

/// Which coding agent a tab is running. Extensible (string-backed) so a persisted
/// layout naming an agent this build doesn't know still decodes, and so new providers
/// can be added without a migration. The four built-in providers are below.
public struct AgentProviderID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    /// Anthropic Claude Code (`claude`). The reference provider.
    public static let claude = AgentProviderID("claude")
    /// OpenAI Codex (`codex`).
    public static let codex = AgentProviderID("codex")
    /// oh-my-pi (`omp`).
    public static let omp = AgentProviderID("omp")
    /// Google Antigravity (`agy`).
    public static let agy = AgentProviderID("agy")
}

/// What a provider can observe or do, so the UI can honestly hide a card or gauge it
/// has no data for (a token meter, a context ring, a subagent list) instead of
/// showing an empty or fabricated value. A capability says the provider *can* supply
/// the data in general; a given session may still have less (see the optionals on
/// `AgentSnapshot`).
public struct AgentCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Parses its own terminal-title status glyphs (busy/idle/waiting).
    public static let titleGlyphs = AgentCapabilities(rawValue: 1 << 0)
    /// Can report a distinct "waiting for you" state, not just busy/idle.
    public static let waitingState = AgentCapabilities(rawValue: 1 << 1)
    /// Reports token usage.
    public static let tokenUsage = AgentCapabilities(rawValue: 1 << 2)
    /// Reports a context-window size, so a fill ratio can be shown.
    public static let contextWindow = AgentCapabilities(rawValue: 1 << 3)
    /// Reports its subagents.
    public static let subagents = AgentCapabilities(rawValue: 1 << 4)
    /// Can show a subagent's activity transcript.
    public static let subagentTranscripts = AgentCapabilities(rawValue: 1 << 5)
    /// Supports resuming a saved session.
    public static let resume = AgentCapabilities(rawValue: 1 << 6)
    /// Supports the command hand-off gate (propose_command) via its MCP config.
    public static let commandHandoff = AgentCapabilities(rawValue: 1 << 7)
}
