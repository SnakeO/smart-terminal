import Foundation

// Provider specs for the three non-Claude agents. Detection (`claims`) and omp's title
// parsing are validated against real captures (see docs/plans M0 recon). Observation
// (reading each agent's session files) is added in later milestones; these specs give
// identification, omp status glyphs, and resume forms.

// MARK: - OpenAI Codex (`codex`)

public struct CodexProvider: AgentProviderSpec {
    public init() {}
    public let id = AgentProviderID.codex
    public let displayName = "Codex"
    public let shortName = "Codex"
    // No reliable status glyph in the TUI (verified live): status comes from rollout files.
    public let capabilities: AgentCapabilities = [.tokenUsage, .contextWindow, .resume, .commandHandoff]

    /// Administrative / non-interactive subcommands that are not a chat session.
    /// `codex app-server` daemons run constantly (ChatGPT app) and must never match.
    static let excludedSubcommands: Set<String> = [
        "app-server", "exec", "e", "review", "mcp", "login", "logout",
        "doctor", "sandbox", "update", "debug", "remote-control", "completion",
    ]

    public func claims(_ process: AgentProcessInfo) -> Bool {
        guard let program = process.program, program == "codex" || program.hasSuffix("codex") else { return false }
        // The first non-flag token after argv[0] is the subcommand (bare `codex`,
        // `codex resume`, `codex "prompt"` are interactive; the admin ones are not).
        if let sub = process.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }),
           Self.excludedSubcommands.contains(sub) { return false }
        if process.arguments.dropFirst().contains(where: { $0 == "-p" || $0 == "--print" }) { return false }
        return true
    }

    public func parseTitle(_ raw: String) -> (status: AgentStatus, title: String)? { nil }

    public func resumeCommand(for ref: AgentSessionRef) -> String? {
        "codex resume " + AgentSessionRef.shellQuote(ref.sessionID)
    }
}

// MARK: - oh-my-pi (`omp`)

public struct OhMyPiProvider: AgentProviderSpec {
    public init() {}
    public let id = AgentProviderID.omp
    public let displayName = "oh-my-pi"
    public let shortName = "omp"
    public let capabilities: AgentCapabilities = [
        .titleGlyphs, .waitingState, .tokenUsage, .subagents, .resume, .commandHandoff,
    ]

    /// Non-interactive / admin subcommands.
    static let excludedSubcommands: Set<String> = [
        "acp", "bash", "auth", "bench", "export", "plugin", "render-system", "say", "search", "mcp",
    ]

    public func claims(_ process: AgentProcessInfo) -> Bool {
        guard let program = process.program else { return false }
        // Installed as `omp`/`omp-<profile>`, or launched as `bun`/`node` running the omp
        // entrypoint (verified live: fg was `bun` running .../omp-sidebar).
        let isOmp = program == "omp" || program.hasPrefix("omp-")
        let isLauncher = (program == "bun" || program == "node")
            && process.arguments.dropFirst().contains { $0.contains("oh-my-pi") || $0.contains("/omp") || $0.hasSuffix("omp") }
        guard isOmp || isLauncher else { return false }
        if let sub = process.arguments.dropFirst().first(where: { !$0.hasPrefix("-") && $0 != "omp" && !$0.contains("/") }),
           Self.excludedSubcommands.contains(sub) { return false }
        if process.arguments.dropFirst().contains(where: {
            $0 == "-p" || $0 == "--print" || $0 == "--mode=rpc" || $0 == "--mode=acp" || $0 == "--mode=json"
        }) { return false }
        return true
    }

    /// omp sets an OSC title `[emoji] π <glyph> <label>`: `>` idle, `!` waiting,
    /// a braille/other spinner glyph (⠙ …) or `:` busy. Verified live.
    public func parseTitle(_ raw: String) -> (status: AgentStatus, title: String)? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let pi = t.range(of: "π") else { return nil }
        let after = t[pi.upperBound...].drop { $0 == " " }
        guard let glyph = after.first else { return nil }
        let status: AgentStatus = switch glyph {
        case ">": .idle
        case "!": .waiting
        default: .busy   // ⠙⠹⠸… spinner, ":", "·"
        }
        return (status, after.dropFirst().trimmingCharacters(in: .whitespaces))
    }

    public func resumeCommand(for ref: AgentSessionRef) -> String? {
        // Refined to `omp --restore <session-file>` once observation persists the file path.
        "omp --resume " + AgentSessionRef.shellQuote(ref.sessionID)
    }
}

// MARK: - Google Antigravity (`agy`)

public struct AntigravityProvider: AgentProviderSpec {
    public init() {}
    public let id = AgentProviderID.agy
    public let displayName = "Antigravity"
    public let shortName = "Antigravity"
    // Rich state comes from its title-callback / summaries DB, not status glyphs.
    public let capabilities: AgentCapabilities = [
        .waitingState, .tokenUsage, .contextWindow, .subagents, .resume, .commandHandoff,
    ]

    static let excludedSubcommands: Set<String> = [
        "acp", "server", "mcp", "plugin", "plugins", "login", "logout", "update",
        "conversations", "models", "agent", "agents", "usage", "help", "agentview", "changelog",
    ]

    public func claims(_ process: AgentProcessInfo) -> Bool {
        guard let program = process.program, program == "agy" || program.hasSuffix("/agy") else { return false }
        if let sub = process.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }),
           Self.excludedSubcommands.contains(sub) { return false }
        if process.arguments.dropFirst().contains(where: { $0 == "-p" || $0 == "--print" || $0 == "--hub" }) { return false }
        return true
    }

    public func parseTitle(_ raw: String) -> (status: AgentStatus, title: String)? { nil }

    public func resumeCommand(for ref: AgentSessionRef) -> String? {
        var args = ref.arguments
        let program = args.isEmpty ? "agy" : args.removeFirst()
        // Keep the user's original flags (e.g. --dangerously-skip-permissions); only drop the
        // conversation selector, which we re-add with the session's id.
        var kept: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--conversation" {
                if i + 1 < args.count, !args[i + 1].hasPrefix("-") { i += 1 } // also skip its value
            } else if !a.hasPrefix("--conversation=") {
                kept.append(a)
            }
            i += 1
        }
        let pieces = [program] + kept + ["--conversation", ref.sessionID]
        return pieces.map(AgentSessionRef.shellQuote).joined(separator: " ")
    }
}
