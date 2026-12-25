import Foundation

/// Pure process evidence about what runs in a tab's foreground group, gathered by the
/// app (libproc/sysctl) and handed to providers so detection stays testable in Core.
public struct AgentProcessInfo: Equatable, Sendable {
    public var pid: Int32
    /// Short executable name, e.g. "claude", "bun", "codex".
    public var comm: String?
    /// Full argv with argv[0] shortened to its last path component.
    public var arguments: [String]
    public var cwd: String?

    public init(pid: Int32 = 0, comm: String? = nil, arguments: [String] = [], cwd: String? = nil) {
        self.pid = pid; self.comm = comm; self.arguments = arguments; self.cwd = cwd
    }

    /// argv[0]'s basename, or `comm`, lowercased-safe for matching.
    public var program: String? {
        if let a = arguments.first, !a.isEmpty { return (a as NSString).lastPathComponent }
        return comm
    }
}

/// A coding-agent provider. Pure and Sendable so it lives in Core and is unit-tested
/// with fixtures; the app drives it with `AgentProcessInfo` and terminal titles.
/// Each provider owns its own detection, status glyphs and resume form.
public protocol AgentProviderSpec: Sendable {
    var id: AgentProviderID { get }
    /// Full name, e.g. "Claude Code".
    var displayName: String { get }
    /// Compact name for the tab/status bar, e.g. "Claude".
    var shortName: String { get }
    var capabilities: AgentCapabilities { get }

    /// Whether this provider is the agent running in `process` (argv/comm based).
    /// Must reject non-interactive and administrative invocations (`-p`, `mcp`, …).
    func claims(_ process: AgentProcessInfo) -> Bool

    /// Parses this agent's terminal title into status + title, or nil if the title
    /// doesn't carry this agent's status markers.
    func parseTitle(_ raw: String) -> (status: AgentStatus, title: String)?

    /// A shell command line that resumes the saved session, or nil if unsupported.
    func resumeCommand(for ref: AgentSessionRef) -> String?
}

/// The compiled-in set of providers. New providers are added here; a persisted layout
/// naming an unknown one still decodes (see `AgentProviderID`) and simply has no catalog
/// entry until a build ships it.
public enum AgentProviderCatalog {
    public static let all: [any AgentProviderSpec] = [
        ClaudeCodeProvider(), CodexProvider(), OhMyPiProvider(), AntigravityProvider(),
    ]

    public static func provider(for id: AgentProviderID) -> (any AgentProviderSpec)? {
        all.first { $0.id == id }
    }

    /// The provider that claims this process, if any.
    public static func claiming(_ process: AgentProcessInfo) -> (any AgentProviderSpec)? {
        all.first { $0.claims(process) }
    }

    /// Parses a terminal title against every provider, returning the first that owns it.
    public static func parseAnyTitle(_ raw: String) -> (id: AgentProviderID, status: AgentStatus, title: String)? {
        for p in all {
            if let r = p.parseTitle(raw) { return (p.id, r.status, r.title) }
        }
        return nil
    }

    /// The resume command for a saved session, dispatched by its provider; falls back to
    /// the ref's own Claude-style resume for an unknown provider.
    public static func resumeCommand(for ref: AgentSessionRef) -> String {
        provider(for: ref.providerID)?.resumeCommand(for: ref) ?? ref.claudeResumeCommand
    }
}

/// Anthropic Claude Code. The reference provider: it wraps the existing title and resume
/// logic unchanged, so routing Claude through the catalog preserves behavior exactly.
public struct ClaudeCodeProvider: AgentProviderSpec {
    public init() {}
    public let id = AgentProviderID.claude
    public let displayName = "Claude Code"
    public let shortName = "Claude"
    public let capabilities: AgentCapabilities = [
        .titleGlyphs, .waitingState, .tokenUsage, .contextWindow,
        .subagents, .subagentTranscripts, .resume, .commandHandoff,
    ]

    /// Non-interactive / admin invocations that are not an interactive session.
    static let excludedArgs: Set<String> = ["-p", "--print", "mcp", "update", "doctor", "login", "logout"]

    public func claims(_ process: AgentProcessInfo) -> Bool {
        guard let program = process.program else { return false }
        if process.arguments.dropFirst().contains(where: { Self.excludedArgs.contains($0) }) { return false }
        // `claude`, an absolute path to it, or a versioned launcher (argv[0] starts with a digit).
        return program == "claude" || program.hasSuffix("claude") || (program.first?.isNumber ?? false)
    }

    public func parseTitle(_ raw: String) -> (status: AgentStatus, title: String)? {
        ClaudeTitle.parse(raw)
    }

    public func resumeCommand(for ref: AgentSessionRef) -> String? {
        ref.claudeResumeCommand
    }
}
