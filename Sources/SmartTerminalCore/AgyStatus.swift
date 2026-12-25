import Foundation

/// Parsed from Antigravity's statusLine payload (JSON on stdin), which the bundled helper
/// (`smart-terminal-mcp --agy-status`) writes per-tab. This is the real-time, per-tab
/// observation path for agy — exact binding (the helper runs in the tab's process with
/// SMART_TERMINAL_TAB set) and no WAL/checkpoint lag, unlike the summaries DB.
///
/// Payload fields (verified live): cwd, conversation_id, conversation_title, model.{id,
/// display_name}, agent_state (idle|working|tool_use|reviewing|authenticating|
/// initializing|error), tool_confirmation_pending, context_window.{total_input_tokens,
/// total_output_tokens, context_window_size, current_usage.{input_tokens, output_tokens,
/// cache_creation_input_tokens, cache_read_input_tokens}}, cost.{total_usd}, subagents[].
public struct AgyStatus: Equatable, Sendable {
    public var conversationID: String?
    public var title: String?
    public var model: String?
    public var status: AgentStatus
    public var cwd: String?
    public var contextTokens: Int?
    public var contextWindow: Int?
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadTokens = 0
    public var cacheCreationTokens = 0
    public var costUSD: Double?
    public var subagentCount = 0

    public init(status: AgentStatus) { self.status = status }

    public static func parse(_ data: Data) -> AgyStatus? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }

        var s = AgyStatus(status: Self.status(agentState: o["agent_state"] as? String,
                                              waiting: o["tool_confirmation_pending"] as? Bool == true))
        s.cwd = (o["cwd"] as? String) ?? ((o["workspace"] as? [String: Any])?["current_dir"] as? String)
        if let c = o["conversation_id"] as? String, !c.isEmpty { s.conversationID = c }
        if let t = o["conversation_title"] as? String, !t.isEmpty { s.title = t }
        if let m = o["model"] as? [String: Any] {
            s.model = (m["display_name"] as? String) ?? (m["id"] as? String)
        }
        if let cw = o["context_window"] as? [String: Any] {
            if let size = cw["context_window_size"] as? Int, size > 0 { s.contextWindow = size }
            if let u = cw["current_usage"] as? [String: Any] {
                func n(_ k: String) -> Int { u[k] as? Int ?? 0 }
                s.inputTokens = n("input_tokens"); s.outputTokens = n("output_tokens")
                s.cacheReadTokens = n("cache_read_input_tokens"); s.cacheCreationTokens = n("cache_creation_input_tokens")
                s.contextTokens = n("input_tokens") + n("cache_read_input_tokens")
            } else if let total = cw["total_input_tokens"] as? Int, total > 0 {
                s.contextTokens = total
            }
        }
        if let cost = o["cost"] as? [String: Any], let total = cost["total_usd"] as? Double { s.costUSD = total }
        if let subs = o["subagents"] as? [[String: Any]] { s.subagentCount = subs.count }
        return s
    }

    static func status(agentState: String?, waiting: Bool) -> AgentStatus {
        if waiting { return .waiting }
        switch agentState {
        case "working", "tool_use", "initializing", "reviewing": return .busy
        case "error", "idle", "authenticating", .none: return .idle
        default: return .idle
        }
    }
}
