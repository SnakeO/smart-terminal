import Foundation

/// Accumulates observable state from a Codex rollout transcript
/// (`$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`). Codex sets no status glyph in its
/// TUI (verified live), so status comes from these events. Record shapes are from real
/// rollouts:
/// - `{"type":"turn_context","payload":{"cwd","model",...}}`
/// - `{"type":"event_msg","payload":{"type":"task_started"|"task_complete"|"turn_aborted"}}`
/// - `{"type":"event_msg","payload":{"type":"token_count","info":{
///     "total_token_usage":{input_tokens,cached_input_tokens,output_tokens,reasoning_output_tokens,total_tokens},
///     "last_token_usage":{input_tokens,...},"model_context_window":600000}}}`
/// - `{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text"}]}}`
public struct CodexRolloutState: Equatable, Sendable {
    public var cwd: String?
    public var model: String?
    /// From the latest task_started / task_complete / turn_aborted.
    public var status: AgentStatus?
    /// Context fill at the latest reply: last_token_usage.input_tokens.
    public var contextTokens: Int?
    public var declaredWindow: Int?
    public var inputTokens = 0
    public var outputTokens = 0
    public var cachedInputTokens = 0
    public var reasoningTokens = 0
    public var totalTokens = 0
    public var lastPrompt: String?

    public init() {}

    static let markers = ["turn_context", "task_started", "task_complete", "turn_aborted", "token_count", "input_text"]

    public mutating func ingest(line: some StringProtocol) {
        guard Self.markers.contains(where: { line.contains($0) }),
              let data = String(line).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "turn_context":
            let p = obj["payload"] as? [String: Any] ?? [:]
            if let m = p["model"] as? String, !m.isEmpty { model = m }
            if let c = p["cwd"] as? String, !c.isEmpty { cwd = c }
        case "event_msg":
            let p = obj["payload"] as? [String: Any] ?? [:]
            switch p["type"] as? String {
            case "task_started": status = .busy
            case "task_complete", "turn_aborted": status = .idle
            case "token_count":
                let info = p["info"] as? [String: Any] ?? [:]
                if let total = info["total_token_usage"] as? [String: Any] {
                    func n(_ k: String) -> Int { total[k] as? Int ?? 0 }
                    inputTokens = n("input_tokens"); outputTokens = n("output_tokens")
                    cachedInputTokens = n("cached_input_tokens"); reasoningTokens = n("reasoning_output_tokens")
                    totalTokens = n("total_tokens")
                }
                if let last = info["last_token_usage"] as? [String: Any], let fill = last["input_tokens"] as? Int {
                    contextTokens = fill
                }
                if let w = info["model_context_window"] as? Int, w > 0 { declaredWindow = w }
            default:
                break
            }
        case "response_item":
            let p = obj["payload"] as? [String: Any] ?? [:]
            guard p["type"] as? String == "message", p["role"] as? String == "user" else { return }
            if let text = Self.userText(p["content"]) { lastPrompt = text }
        default:
            break
        }
    }

    /// The first real user text (skipping Codex's `<environment_context>` / tag wrappers).
    static func userText(_ content: Any?) -> String? {
        guard let blocks = content as? [[String: Any]] else { return nil }
        for b in blocks where (b["type"] as? String) == "input_text" {
            guard let t = (b["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !t.isEmpty, !t.hasPrefix("<") else { continue }
            return t
        }
        return nil
    }
}
