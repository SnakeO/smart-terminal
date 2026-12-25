import Foundation

/// Accumulates the observable state of an oh-my-pi session transcript
/// (`~/.omp/agent/sessions/<project>/<ts>_<id>.jsonl`). Later lines win for scalars;
/// token fields accumulate. Record shapes are from real session files:
/// - `{"type":"title","title":"…"}` and `{"type":"session","id","cwd","title"}`
/// - `{"type":"model_change","model":"openai/…"}`
/// - `{"type":"message","message":{"role":"assistant","model","usage":{input,output,
///    cacheRead,cacheWrite,totalTokens,reasoningTokens,cost:{total}}}}`
/// - `{"type":"message","message":{"role":"user","content":[{"type":"text","text"}]}}`
public struct OmpSessionState: Equatable, Sendable {
    public var title: String?
    public var cwd: String?
    public var model: String?
    public var lastPrompt: String?
    /// Context fill at the latest assistant reply: its input + cacheRead tokens.
    public var contextTokens: Int?
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadTokens = 0
    public var cacheWriteTokens = 0
    public var reasoningTokens = 0
    public var costUSD = 0.0

    public init() {}

    /// Cheap prefilter: only lines of these shapes are decoded.
    static let markers = ["\"title\"", "\"session\"", "\"model_change\"", "\"message\""]

    public mutating func ingest(line: some StringProtocol) {
        guard Self.markers.contains(where: { line.contains($0) }),
              let data = String(line).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "title":
            if let t = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { title = t }
        case "session":
            cwd = obj["cwd"] as? String ?? cwd
            if title == nil, let t = obj["title"] as? String, !t.isEmpty { title = t }
        case "title_change":
            if let t = obj["title"] as? String, !t.isEmpty { title = t }
        case "model_change":
            if let m = obj["model"] as? String, !m.isEmpty { model = m }
        case "message":
            guard let m = obj["message"] as? [String: Any], let role = m["role"] as? String else { return }
            switch role {
            case "assistant":
                if let model = m["model"] as? String, !model.isEmpty { self.model = model }
                if let u = m["usage"] as? [String: Any] {
                    func n(_ k: String) -> Int { u[k] as? Int ?? 0 }
                    inputTokens += n("input"); outputTokens += n("output")
                    cacheReadTokens += n("cacheRead"); cacheWriteTokens += n("cacheWrite")
                    reasoningTokens += n("reasoningTokens")
                    contextTokens = n("input") + n("cacheRead")
                    if let cost = u["cost"] as? [String: Any], let total = cost["total"] as? Double { costUSD += total }
                }
            case "user":
                if let text = Self.firstText(m["content"]) { lastPrompt = text }
            default:
                break
            }
        default:
            break
        }
    }

    /// The first text block of a message `content` array (or a plain string).
    static func firstText(_ content: Any?) -> String? {
        if let s = content as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        guard let blocks = content as? [[String: Any]] else { return nil }
        for b in blocks where b["type"] as? String == "text" {
            if let t = (b["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return nil
    }
}

/// An oh-my-pi per-terminal session pointer: `~/.omp/agent/terminal-sessions/<tty>`.
/// Line 1 is the cwd, line 2 the absolute session `.jsonl` path; a `fresh` line (while
/// no turn has run yet) and a `cwdstat` line may follow. Verified against real files.
public struct OmpSessionPointer: Equatable, Sendable {
    public var cwd: String
    public var sessionFile: String
    public var isFresh: Bool

    public init(cwd: String, sessionFile: String, isFresh: Bool) {
        self.cwd = cwd; self.sessionFile = sessionFile; self.isFresh = isFresh
    }

    public static func parse(_ contents: String) -> OmpSessionPointer? {
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2, !lines[0].isEmpty, !lines[1].isEmpty else { return nil }
        return OmpSessionPointer(cwd: lines[0], sessionFile: lines[1],
                                 isFresh: lines.dropFirst(2).contains("fresh"))
    }
}
