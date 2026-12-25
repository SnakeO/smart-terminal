import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct OmpSessionTests {
    @Test func parsesPointer() {
        let p = OmpSessionPointer.parse("/Users/me/proj\n/Users/me/.omp/agent/sessions/-x/2026_abc.jsonl\nfresh\ncwdstat 1 2")
        #expect(p?.cwd == "/Users/me/proj")
        #expect(p?.sessionFile == "/Users/me/.omp/agent/sessions/-x/2026_abc.jsonl")
        #expect(p?.isFresh == true)
        // After the first turn the `fresh` line is gone.
        #expect(OmpSessionPointer.parse("/c\n/f.jsonl\ncwdstat 1 2")?.isFresh == false)
        #expect(OmpSessionPointer.parse("only one line") == nil)
    }

    @Test func ingestsRealRecordShapes() {
        var s = OmpSessionState()
        // Real shapes from ~/.omp/agent/sessions/*.jsonl
        s.ingest(line: #"{"type":"title","v":1,"title":"⏱️ TIMER: Scope commands","source":"auto"}"#)
        s.ingest(line: #"{"type":"session","version":3,"id":"abc","cwd":"/w","title":"old"}"#)
        s.ingest(line: #"{"type":"model_change","model":"openai/gpt-6.3-astra"}"#)
        s.ingest(line: #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"fix the tests"}]}}"#)
        s.ingest(line: #"{"type":"message","message":{"role":"assistant","model":"openai/gpt-6.3-astra","usage":{"input":37503,"output":338,"cacheRead":100,"cacheWrite":5,"totalTokens":37841,"reasoningTokens":150,"cost":{"total":0.42}}}}"#)
        #expect(s.title == "⏱️ TIMER: Scope commands")  // title record wins over session.title
        #expect(s.cwd == "/w")
        #expect(s.model == "openai/gpt-6.3-astra")
        #expect(s.lastPrompt == "fix the tests")
        #expect(s.contextTokens == 37603) // input + cacheRead
        #expect(s.inputTokens == 37503 && s.outputTokens == 338 && s.cacheReadTokens == 100 && s.cacheWriteTokens == 5)
        #expect(s.reasoningTokens == 150)
        #expect(abs(s.costUSD - 0.42) < 1e-9)
    }

    @Test func ignoresUnrelatedLines() {
        var s = OmpSessionState()
        s.ingest(line: #"{"type":"thinking_level_change","level":"high"}"#)
        s.ingest(line: "not json at all")
        s.ingest(line: #"{"type":"model_usage","purpose":"title-fork"}"#) // a side usage record, not the main turn
        #expect(s.model == nil && s.contextTokens == nil && s.title == nil)
    }
}
