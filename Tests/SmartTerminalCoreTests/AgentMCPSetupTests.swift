import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct AgentMCPSetupTests {
    let mcp = "/Applications/SmartTerminal.app/Contents/MacOS/smart-terminal-mcp"

    @Test func methodPerProvider() {
        let home = "/Users/me"
        #expect(AgentMCPSetup.method(for: .claude, mcpBinaryPath: mcp, home: home)
                == .cli(program: "claude", args: ["mcp", "add", "-s", "user", "smart-terminal", "--", mcp]))
        #expect(AgentMCPSetup.method(for: .codex, mcpBinaryPath: mcp, home: home)
                == .codexToml(path: "/Users/me/.codex/config.toml"))
        #expect(AgentMCPSetup.method(for: .omp, mcpBinaryPath: mcp, home: home)
                == .jsonMerge(path: "/Users/me/.omp/agent/mcp.json"))
        #expect(AgentMCPSetup.method(for: .agy, mcpBinaryPath: mcp, home: home)
                == .jsonMerge(path: "/Users/me/.gemini/config/mcp_config.json"))
        #expect(AgentMCPSetup.method(for: AgentProviderID("x"), mcpBinaryPath: mcp, home: home) == .unsupported)
    }

    private func servers(_ data: Data) -> [String: Any] {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return root?["mcpServers"] as? [String: Any] ?? [:]
    }

    @Test func mergeIntoEmpty() throws {
        let out = try AgentMCPSetup.mergeMcpServersJSON(existing: nil, mcpBinaryPath: mcp)
        let s = servers(out)
        let entry = s["smart-terminal"] as? [String: Any]
        #expect(entry?["type"] as? String == "stdio")
        #expect(entry?["command"] as? String == mcp)
        let env = entry?["env"] as? [String: String]
        #expect(env?["SMART_TERMINAL_GATE"] == "${SMART_TERMINAL_GATE}")
        #expect(env?["SMART_TERMINAL_TAB"] == "${SMART_TERMINAL_TAB}")
        #expect(env?["SMART_TERMINAL_ROOM_TOKEN"] == "${SMART_TERMINAL_ROOM_TOKEN}")
    }

    @Test func mergePreservesOtherServers() throws {
        let existing = #"{"mcpServers":{"other":{"type":"stdio","command":"x"}},"enabledServers":["a"]}"#
        let out = try AgentMCPSetup.mergeMcpServersJSON(existing: Data(existing.utf8), mcpBinaryPath: mcp)
        let s = servers(out)
        #expect(s["other"] != nil && s["smart-terminal"] != nil)
        // Top-level keys preserved.
        let root = (try JSONSerialization.jsonObject(with: out)) as? [String: Any]
        #expect(root?["enabledServers"] as? [String] == ["a"])
    }

    @Test func mergeIsIdempotent() throws {
        let once = try AgentMCPSetup.mergeMcpServersJSON(existing: nil, mcpBinaryPath: mcp)
        let twice = try AgentMCPSetup.mergeMcpServersJSON(existing: once, mcpBinaryPath: mcp)
        #expect(once == twice)
    }

    @Test func codexBlockAndEnsure() {
        let block = AgentMCPSetup.codexConfigBlock(mcpBinaryPath: mcp)
        #expect(block.contains("[mcp_servers.smart-terminal]"))
        #expect(block.contains("env_vars = [\"SMART_TERMINAL_GATE\", \"SMART_TERMINAL_TAB\", \"SMART_TERMINAL_ROOM_TOKEN\", \"TMUX\"]"))
        #expect(block.contains(mcp))

        let existing = "[mcp_servers.other]\ncommand = \"y\"\n"
        let ensured = AgentMCPSetup.codexConfigEnsuring(existing, mcpBinaryPath: mcp)
        #expect(ensured.contains("[mcp_servers.other]") && ensured.contains("[mcp_servers.smart-terminal]"))
        // Idempotent: a second ensure does not append again.
        #expect(AgentMCPSetup.codexConfigEnsuring(ensured, mcpBinaryPath: mcp) == ensured)
    }

    @Test func applyWritesAndIsIdempotent() throws {
        let fm = FileManager.default
        let home = NSTemporaryDirectory() + "sthome-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: home) }

        // omp JSON: first apply writes, second is a no-op.
        let first = try AgentMCPSetup.apply(for: .omp, mcpBinaryPath: mcp, home: home)
        #expect(first == .wrote(path: home + "/.omp/agent/mcp.json"))
        #expect(fm.fileExists(atPath: home + "/.omp/agent/mcp.json"))
        let second = try AgentMCPSetup.apply(for: .omp, mcpBinaryPath: mcp, home: home)
        #expect(second == .alreadyPresent(path: home + "/.omp/agent/mcp.json"))

        // Pre-existing omp config is preserved and backed up.
        let agentDir = home + "/.omp2/agent"
        try fm.createDirectory(atPath: agentDir, withIntermediateDirectories: true)
        // (use the real path the method expects)
        let ompPath = home + "/.omp/agent/mcp.json"
        try #"{"mcpServers":{"keep":{"type":"stdio","command":"z"}}}"#.data(using: .utf8)!.write(to: URL(fileURLWithPath: ompPath))
        _ = try AgentMCPSetup.apply(for: .omp, mcpBinaryPath: mcp, home: home)
        #expect(fm.fileExists(atPath: ompPath + ".bak"))
        let root = (try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: ompPath)))) as? [String: Any]
        let servers = root?["mcpServers"] as? [String: Any]
        #expect(servers?["keep"] != nil && servers?["smart-terminal"] != nil)

        // codex TOML: writes a block, then no-op.
        let cx = try AgentMCPSetup.apply(for: .codex, mcpBinaryPath: mcp, home: home)
        #expect(cx == .wrote(path: home + "/.codex/config.toml"))
        let toml = try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8)
        #expect(toml.contains("[mcp_servers.smart-terminal]"))
        #expect(try AgentMCPSetup.apply(for: .codex, mcpBinaryPath: mcp, home: home)
                == .alreadyPresent(path: home + "/.codex/config.toml"))

        // Claude is CLI-based.
        if case .runCommand(let program, _) = try AgentMCPSetup.apply(for: .claude, mcpBinaryPath: mcp, home: home) {
            #expect(program == "claude")
        } else { Issue.record("expected runCommand for claude") }
    }

    @Test func codexHookRegistration() throws {
        let fm = FileManager.default
        let home = NSTemporaryDirectory() + "cxhome-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: home) }
        let path = home + "/.codex/hooks.json"
        try fm.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
        // Pre-existing unrelated hook must be preserved.
        try #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"x"}]}]}}"#.data(using: .utf8)!
            .write(to: URL(fileURLWithPath: path))

        let r = try AgentMCPSetup.applyCodexHook(mcpBinaryPath: mcp, home: home)
        #expect(r == .wrote(path: path))
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
        let hooks = root["hooks"] as! [String: Any]
        #expect(hooks["Stop"] != nil) // preserved
        let ss = hooks["SessionStart"] as! [[String: Any]]
        let cmd = ((ss.first?["hooks"] as? [[String: Any]])?.first?["command"]) as? String
        #expect(cmd?.contains("--codex-hook") == true)
        #expect(fm.fileExists(atPath: path + ".bak"))
        // Idempotent.
        #expect(try AgentMCPSetup.applyCodexHook(mcpBinaryPath: mcp, home: home) == .alreadyPresent(path: path))
    }
}
