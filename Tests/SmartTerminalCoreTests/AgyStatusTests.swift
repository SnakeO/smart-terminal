import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct AgyStatusTests {
    @Test func parsesRealPayload() {
        let json = #"""
        {"cwd":"/w","conversation_id":"conv-1","conversation_title":"Fix tests",
         "model":{"id":"gemini-4-neon-high","display_name":"Gemini Neon (High)"},
         "agent_state":"working","workspace":{"current_dir":"/w"},
         "context_window":{"total_input_tokens":0,"context_window_size":1000000,
           "current_usage":{"input_tokens":12000,"output_tokens":300,"cache_read_input_tokens":8000,"cache_creation_input_tokens":0}},
         "cost":{"total_usd":0.12},"subagents":[{"name":"a","role":"r","status":"running"}]}
        """#
        let s = AgyStatus.parse(Data(json.utf8))!
        #expect(s.status == .busy)
        #expect(s.model == "Gemini Neon (High)")
        #expect(s.conversationID == "conv-1")
        #expect(s.title == "Fix tests")
        #expect(s.cwd == "/w")
        #expect(s.contextTokens == 20000) // input + cache_read
        #expect(s.contextWindow == 1_000_000)
        #expect(s.inputTokens == 12000 && s.outputTokens == 300 && s.cacheReadTokens == 8000)
        #expect(s.costUSD == 0.12)
        #expect(s.subagentCount == 1)
    }

    @Test func statusMapping() {
        #expect(AgyStatus.status(agentState: "idle", waiting: false) == .idle)
        #expect(AgyStatus.status(agentState: "working", waiting: false) == .busy)
        #expect(AgyStatus.status(agentState: "tool_use", waiting: false) == .busy)
        #expect(AgyStatus.status(agentState: "error", waiting: false) == .idle)
        // confirmation pending always wins.
        #expect(AgyStatus.status(agentState: "working", waiting: true) == .waiting)
        #expect(AgyStatus.parse(Data("not json".utf8)) == nil)
    }

    @Test func registersStatusLinePreservingSettings() throws {
        let fm = FileManager.default
        let home = NSTemporaryDirectory() + "agyhome-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: home) }
        let settings = home + "/.gemini/antigravity-cli/settings.json"
        try fm.createDirectory(atPath: (settings as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try #"{"theme":"dark"}"#.data(using: .utf8)!.write(to: URL(fileURLWithPath: settings))

        let mcp = "/Applications/SmartTerminal.app/Contents/MacOS/smart-terminal-mcp"
        let r = try AgentMCPSetup.applyAgyStatusLine(mcpBinaryPath: mcp, home: home)
        #expect(r == .wrote(path: settings))
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: settings))) as! [String: Any]
        #expect(root["theme"] as? String == "dark") // preserved
        let sl = root["statusLine"] as? [String: Any]
        #expect(sl?["type"] as? String == "command")
        #expect((sl?["command"] as? String)?.contains("--agy-status") == true)
        #expect(fm.fileExists(atPath: settings + ".bak"))
        // Idempotent.
        #expect(try AgentMCPSetup.applyAgyStatusLine(mcpBinaryPath: mcp, home: home) == .alreadyPresent(path: settings))
    }
}
