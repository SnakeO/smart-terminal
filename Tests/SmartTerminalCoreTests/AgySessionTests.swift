import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct AgySessionTests {
    private func row(status: String = "CASCADE_RUN_STATUS_IDLE", waiting: Bool = false, notIdle: Bool = false,
                     title: String = "", agent: String? = nil, ws: String = "[]") -> AgyConversationRow {
        AgyConversationRow(conversationID: "c", title: title, agentName: agent, status: status,
                           hasWaitingSteps: waiting, notFullyIdle: notIdle, workspaceURIsJSON: ws)
    }

    @Test func statusMapping() {
        #expect(row(status: "CASCADE_RUN_STATUS_IDLE").agentStatus == .idle)
        #expect(row(status: "CASCADE_RUN_STATUS_RUNNING").agentStatus == .busy)
        #expect(row(status: "CASCADE_RUN_STATUS_CANCELING").agentStatus == .busy)
        #expect(row(status: "CASCADE_RUN_STATUS_IDLE", notIdle: true).agentStatus == .busy)
        // waiting wins over everything.
        #expect(row(status: "CASCADE_RUN_STATUS_RUNNING", waiting: true).agentStatus == .waiting)
    }

    @Test func displayTitle() {
        #expect(row(title: "Fix onboarding").displayTitle == "Fix onboarding")
        #expect(row(title: "  ", agent: "planner").displayTitle == "planner")
        #expect(row(title: "").displayTitle == nil)
    }

    @Test func workspaceMatch() {
        let ws = #"["file:///Users/me/proj"]"#
        #expect(row(ws: ws).matches(cwd: "/Users/me/proj"))
        #expect(!row(ws: ws).matches(cwd: "/Users/me/other"))
        // macOS /private aliasing: tmp paths compare equal with or without /private.
        let tmp = #"["file:///private/var/folders/x/agy-abc","file:///var/folders/x/agy-abc"]"#
        #expect(row(ws: tmp).matches(cwd: "/var/folders/x/agy-abc"))
        #expect(row(ws: tmp).matches(cwd: "/private/var/folders/x/agy-abc"))
    }

    @Test func workspaceHelpers() {
        #expect(AgyWorkspace.path(fromFileURI: "file:///a/b%20c") == "/a/b c")
        #expect(AgyWorkspace.normalize("/private/tmp/x/") == "/tmp/x")
    }
}
