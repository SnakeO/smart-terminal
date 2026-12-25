import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct AgentProviderTests {
    @Test func builtInProviderIDs() {
        #expect(AgentProviderID.claude.rawValue == "claude")
        #expect(AgentProviderID.codex.rawValue == "codex")
        #expect(AgentProviderID.omp.rawValue == "omp")
        #expect(AgentProviderID.agy.rawValue == "agy")
    }

    @Test func newSessionRefDefaultsToClaude() {
        let ref = AgentSessionRef(sessionID: "s", title: "T", arguments: ["claude"])
        #expect(ref.providerID == .claude)
    }

    @Test func legacySessionRefWithoutProviderIDDecodesAsClaude() throws {
        // A layout written before multi-agent support: no "providerID" key.
        let old = #"{"sessionID":"a","arguments":["claude"]}"#
        let ref = try JSONDecoder().decode(AgentSessionRef.self, from: Data(old.utf8))
        #expect(ref.providerID == .claude)
        #expect(ref.sessionID == "a" && ref.arguments == ["claude"] && ref.cwd == nil && ref.title == nil)
    }

    @Test func providerIDRoundTrips() throws {
        let ref = AgentSessionRef(sessionID: "x", title: nil, arguments: ["codex", "resume"], cwd: "/w", providerID: .codex)
        let back = try JSONDecoder().decode(AgentSessionRef.self, from: JSONEncoder().encode(ref))
        #expect(back == ref)
        #expect(back.providerID == .codex)
    }

    @Test func unknownProviderIDStillDecodes() throws {
        // Extensibility: a provider this build doesn't know must not break decoding.
        let json = #"{"providerID":"future-agent","sessionID":"a","arguments":[]}"#
        let ref = try JSONDecoder().decode(AgentSessionRef.self, from: Data(json.utf8))
        #expect(ref.providerID == AgentProviderID("future-agent"))
    }
}

@Suite struct ClaudeProviderSpecTests {
    let claude = ClaudeCodeProvider()

    @Test func claimsInteractiveClaude() {
        #expect(claude.claims(AgentProcessInfo(arguments: ["claude"])))
        #expect(claude.claims(AgentProcessInfo(arguments: ["claude", "--dangerously-skip-permissions"])))
        #expect(claude.claims(AgentProcessInfo(arguments: ["/opt/homebrew/bin/claude", "--resume", "x"])))
        // Versioned launcher (argv[0] is a version number).
        #expect(claude.claims(AgentProcessInfo(arguments: ["2.1.358"])))
    }

    @Test func rejectsNonInteractiveAndAdmin() {
        #expect(!claude.claims(AgentProcessInfo(arguments: ["claude", "-p", "do a thing"])))
        #expect(!claude.claims(AgentProcessInfo(arguments: ["claude", "--print"])))
        #expect(!claude.claims(AgentProcessInfo(arguments: ["claude", "mcp", "add", "x"])))
        #expect(!claude.claims(AgentProcessInfo(arguments: ["claude", "update"])))
        #expect(!claude.claims(AgentProcessInfo(arguments: ["claude", "doctor"])))
    }

    @Test func rejectsOtherPrograms() {
        #expect(!claude.claims(AgentProcessInfo(arguments: ["vim", "claude.md"])))
        #expect(!claude.claims(AgentProcessInfo(arguments: ["codex"])))
        #expect(!claude.claims(AgentProcessInfo(arguments: [])))
    }

    @Test func parsesTitleThroughCatalog() {
        let r = AgentProviderCatalog.parseAnyTitle("✳ Fix the bug")
        #expect(r?.id == .claude && r?.status == .idle && r?.title == "Fix the bug")
        let busy = AgentProviderCatalog.parseAnyTitle("◐ Working")
        #expect(busy?.status == .busy)
        #expect(AgentProviderCatalog.parseAnyTitle("plain shell title") == nil)
    }

    @Test func resumeCommandDispatchesToClaudeUnchanged() {
        let ref = AgentSessionRef(sessionID: "9b4e-1", title: nil,
                                  arguments: ["claude", "--dangerously-skip-permissions"])
        // The public resumeCommand now dispatches via the catalog; for Claude it must
        // equal the original Claude-style resume string.
        #expect(ref.resumeCommand == ref.claudeResumeCommand)
        #expect(ref.resumeCommand == "claude --dangerously-skip-permissions --resume 9b4e-1")
    }

    @Test func catalogLooksUpBuiltInProvider() {
        #expect(AgentProviderCatalog.provider(for: .claude) != nil)
        #expect(AgentProviderCatalog.claiming(AgentProcessInfo(arguments: ["claude"]))?.id == .claude)
        #expect(AgentProviderCatalog.provider(for: .codex) == nil) // not shipped yet
    }
}
