import Foundation

/// How Smart Terminal registers its shared `smart-terminal-mcp` server with each agent so
/// the agent can use the command hand-off (propose_command). The gate itself is
/// agent-agnostic; only the per-agent config differs. Config shapes and env-forwarding
/// mechanisms are verified against each installed CLI (see docs/plans M0 recon):
/// - Claude: `claude mcp add` (CLI).
/// - Codex: a `[mcp_servers.smart-terminal]` block in `~/.codex/config.toml` with
///   `env_vars` (Codex strips env from MCP children unless named there).
/// - oh-my-pi: a stdio entry in `~/.omp/agent/mcp.json` with `${VAR}` env expansion.
/// - Antigravity: a stdio entry in `~/.gemini/config/mcp_config.json`.
public enum AgentMCPSetup {
    public static let serverName = "smart-terminal"

    /// The per-tab env the agent must forward to the MCP child so it reaches the right tab.
    public static let forwardedEnv = ["SMART_TERMINAL_GATE", "SMART_TERMINAL_TAB", "SMART_TERMINAL_ROOM_TOKEN"]

    /// How to apply registration for a provider.
    public enum Method: Equatable, Sendable {
        /// Run a CLI command.
        case cli(program: String, args: [String])
        /// Merge a stdio server entry (with `${VAR}` env) into a JSON file's `mcpServers`.
        case jsonMerge(path: String)
        /// Ensure a `[mcp_servers.smart-terminal]` block is present in a TOML file.
        case codexToml(path: String)
        /// This build has no provider for the id.
        case unsupported
    }

    public static func method(for id: AgentProviderID, mcpBinaryPath: String, home: String) -> Method {
        switch id {
        case .claude:
            return .cli(program: "claude",
                        args: ["mcp", "add", "-s", "user", serverName, "--", mcpBinaryPath])
        case .codex:
            return .codexToml(path: home + "/.codex/config.toml")
        case .omp:
            return .jsonMerge(path: home + "/.omp/agent/mcp.json")
        case .agy:
            return .jsonMerge(path: home + "/.gemini/config/mcp_config.json")
        default:
            return .unsupported
        }
    }

    /// Merges a stdio `smart-terminal` entry into a JSON config's `mcpServers`, preserving
    /// every other server and top-level key. `${VAR}` placeholders are expanded by the
    /// agent at launch. Idempotent. Returns pretty, stable-key JSON.
    public static func mergeMcpServersJSON(existing: Data?, mcpBinaryPath: String) throws -> Data {
        var root = (existing.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = [
            "type": "stdio",
            "command": mcpBinaryPath,
            "env": Dictionary(uniqueKeysWithValues: forwardedEnv.map { ($0, "${\($0)}") }),
        ]
        root["mcpServers"] = servers
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// The `[mcp_servers.smart-terminal]` block for `~/.codex/config.toml`. `env_vars`
    /// forwards the per-tab env (Codex drops it otherwise); the generous tool timeout
    /// matches propose_command's long wait.
    public static func codexConfigBlock(mcpBinaryPath: String) -> String {
        let envList = (forwardedEnv + ["TMUX"]).map { "\"\($0)\"" }.joined(separator: ", ")
        return """
        [mcp_servers.\(serverName)]
        command = "\(mcpBinaryPath)"
        env_vars = [\(envList)]
        tool_timeout_sec = 1830
        """
    }

    /// Whether a codex config already registers our server (so we don't append twice).
    public static func codexConfigHasEntry(_ toml: String) -> Bool {
        toml.contains("[mcp_servers.\(serverName)]")
    }

    /// The codex config with our block appended, if not already present.
    public static func codexConfigEnsuring(_ toml: String, mcpBinaryPath: String) -> String {
        guard !codexConfigHasEntry(toml) else { return toml }
        let sep = toml.isEmpty || toml.hasSuffix("\n") ? "\n" : "\n\n"
        return toml + sep + codexConfigBlock(mcpBinaryPath: mcpBinaryPath) + "\n"
    }

    /// The outcome of `apply`.
    public enum ApplyResult: Equatable, Sendable {
        /// A file was written (a `.bak` of any prior contents was kept beside it).
        case wrote(path: String)
        /// Already registered; nothing changed.
        case alreadyPresent(path: String)
        /// The caller should run this CLI command (e.g. `claude mcp add`).
        case runCommand(program: String, args: [String])
        case unsupported
    }

    /// Applies the file-based registrations (omp/agy JSON, codex TOML) idempotently,
    /// backing up any prior file to `<path>.bak`. Returns `.runCommand` for CLI-based
    /// providers (Claude) so the app can run them, and never overwrites unrelated config.
    public static func apply(for id: AgentProviderID, mcpBinaryPath: String, home: String,
                             fileManager fm: FileManager = .default) throws -> ApplyResult {
        switch method(for: id, mcpBinaryPath: mcpBinaryPath, home: home) {
        case .cli(let program, let args):
            return .runCommand(program: program, args: args)
        case .jsonMerge(let path):
            let existing = fm.contents(atPath: path)
            let merged = try mergeMcpServersJSON(existing: existing, mcpBinaryPath: mcpBinaryPath)
            if existing == merged { return .alreadyPresent(path: path) }
            try writeBackingUp(merged, to: path, previous: existing, fm: fm)
            return .wrote(path: path)
        case .codexToml(let path):
            let existing = (fm.contents(atPath: path)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            guard !codexConfigHasEntry(existing) else { return .alreadyPresent(path: path) }
            let ensured = codexConfigEnsuring(existing, mcpBinaryPath: mcpBinaryPath)
            try writeBackingUp(Data(ensured.utf8), to: path, previous: fm.contents(atPath: path), fm: fm)
            return .wrote(path: path)
        case .unsupported:
            return .unsupported
        }
    }

    public static func agySettingsPath(home: String) -> String {
        home + "/.gemini/antigravity-cli/settings.json"
    }

    /// The statusLine command Antigravity runs; our helper mode of the MCP binary.
    public static func agyStatusLineCommand(mcpBinaryPath: String) -> String {
        "\"\(mcpBinaryPath)\" --agy-status"
    }

    /// Registers the Antigravity statusLine command (real-time, per-tab observation) in
    /// `~/.gemini/antigravity-cli/settings.json`, preserving other settings and backing up.
    /// When `replaceExisting` is true (manual setup) an existing statusLine is replaced and kept in
    /// the `.bak`; when false (automatic setup) a statusLine that isn't ours is left untouched, so
    /// we never clobber one the user set themselves.
    public static func applyAgyStatusLine(mcpBinaryPath: String, home: String, replaceExisting: Bool = true,
                                          fileManager fm: FileManager = .default) throws -> ApplyResult {
        let path = agySettingsPath(home: home)
        let existing = fm.contents(atPath: path)
        var root = (existing.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        let command = agyStatusLineCommand(mcpBinaryPath: mcpBinaryPath)
        if let sl = root["statusLine"] as? [String: Any] {
            if sl["command"] as? String == command { return .alreadyPresent(path: path) }
            if !replaceExisting { return .alreadyPresent(path: path) }  // leave a user's own statusLine alone
        }
        root["statusLine"] = ["type": "command", "command": command]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try writeBackingUp(data, to: path, previous: existing, fm: fm)
        return .wrote(path: path)
    }

    public static func codexHooksPath(home: String) -> String { home + "/.codex/hooks.json" }

    public static func codexHookCommand(mcpBinaryPath: String) -> String {
        "\"\(mcpBinaryPath)\" --codex-hook"
    }

    /// Registers a Codex SessionStart hook (exact per-tab rollout binding) in
    /// `~/.codex/hooks.json`, preserving other hooks and backing up. Idempotent. Note:
    /// Codex requires the user to trust a new hook (`/hooks` in the TUI) before it runs.
    public static func applyCodexHook(mcpBinaryPath: String, home: String,
                                      fileManager fm: FileManager = .default) throws -> ApplyResult {
        let path = codexHooksPath(home: home)
        let existing = fm.contents(atPath: path)
        var root = (existing.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        var sessionStart = hooks["SessionStart"] as? [[String: Any]] ?? []
        let command = codexHookCommand(mcpBinaryPath: mcpBinaryPath)
        let present = sessionStart.contains { group in
            (group["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String) == command } ?? false
        }
        if present { return .alreadyPresent(path: path) }
        sessionStart.append(["hooks": [["type": "command", "command": command, "timeout": 10]]])
        hooks["SessionStart"] = sessionStart
        root["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try writeBackingUp(data, to: path, previous: existing, fm: fm)
        return .wrote(path: path)
    }

    private static func writeBackingUp(_ data: Data, to path: String, previous: Data?, fm: FileManager) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let previous { try? previous.write(to: URL(fileURLWithPath: path + ".bak")) }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
