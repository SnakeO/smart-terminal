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
