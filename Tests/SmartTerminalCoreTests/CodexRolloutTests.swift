import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct CodexRolloutTests {
    @Test func parsesRealRolloutShapes() {
        var s = CodexRolloutState()
        s.ingest(line: #"{"type":"turn_context","payload":{"turn_id":"t","cwd":"/Users/me/equip-ai","model":"gpt-6.3-astra","approval_policy":"on-request"}}"#)
        s.ingest(line: #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"t"}}"#)
        s.ingest(line: #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>\n<cwd>/x</cwd>"},{"type":"input_text","text":"refactor the parser"}]}}"#)
        s.ingest(line: #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":20234,"cached_input_tokens":11136,"output_tokens":132,"reasoning_output_tokens":17,"total_tokens":20366},"last_token_usage":{"input_tokens":20234},"model_context_window":600000}}}"#)
        #expect(s.status == .busy)
        #expect(s.model == "gpt-6.3-astra")
        #expect(s.cwd == "/Users/me/equip-ai")
        #expect(s.lastPrompt == "refactor the parser") // skips the <environment_context> wrapper
        #expect(s.contextTokens == 20234)
        #expect(s.declaredWindow == 600000)
        #expect(s.inputTokens == 20234 && s.outputTokens == 132 && s.cachedInputTokens == 11136)
        #expect(s.reasoningTokens == 17 && s.totalTokens == 20366)
    }

    @Test func taskCompleteGoesIdle() {
        var s = CodexRolloutState()
        s.ingest(line: #"{"type":"event_msg","payload":{"type":"task_started"}}"#)
        #expect(s.status == .busy)
        s.ingest(line: #"{"type":"event_msg","payload":{"type":"task_complete","duration_ms":1000}}"#)
        #expect(s.status == .idle)
        s.ingest(line: #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#)
        #expect(s.status == .idle)
    }

    @Test func ignoresUnrelated() {
        var s = CodexRolloutState()
        s.ingest(line: #"{"type":"world_state","payload":{}}"#)
        s.ingest(line: "garbage")
        #expect(s.status == nil && s.model == nil && s.contextTokens == nil)
    }
}
