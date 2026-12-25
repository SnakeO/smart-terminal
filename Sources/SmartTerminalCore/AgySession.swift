import Foundation

/// A row from Antigravity's `~/.gemini/antigravity-cli/conversation_summaries.db`
/// (`conversation_summaries` table). The app reads the DB (read-only, immutable); this
/// type holds the pure fields and maps them to a status, so the mapping is testable.
public struct AgyConversationRow: Equatable, Sendable {
    public var conversationID: String
    public var title: String
    public var agentName: String?
    /// e.g. "CASCADE_RUN_STATUS_IDLE" / "..._RUNNING" / "..._BUSY" / "..._CANCELING".
    public var status: String
    public var hasWaitingSteps: Bool
    public var notFullyIdle: Bool
    public var workspaceURIsJSON: String

    public init(conversationID: String, title: String, agentName: String? = nil, status: String,
                hasWaitingSteps: Bool, notFullyIdle: Bool, workspaceURIsJSON: String) {
        self.conversationID = conversationID; self.title = title; self.agentName = agentName
        self.status = status; self.hasWaitingSteps = hasWaitingSteps
        self.notFullyIdle = notFullyIdle; self.workspaceURIsJSON = workspaceURIsJSON
    }

    public var agentStatus: AgentStatus {
        if hasWaitingSteps { return .waiting }
        if notFullyIdle || status.contains("RUNNING") || status.contains("BUSY") || status.contains("CANCELING") {
            return .busy
        }
        return .idle
    }

    /// A display title: the real title, else the agent name, else nil (caller falls back to cwd).
    public var displayTitle: String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        if let a = agentName?.trimmingCharacters(in: .whitespaces), !a.isEmpty { return a }
        return nil
    }

    /// Whether this conversation's workspace is `cwd` (handles macOS `/private` aliasing).
    public func matches(cwd: String) -> Bool {
        guard let uris = (try? JSONSerialization.jsonObject(with: Data(workspaceURIsJSON.utf8))) as? [String] else { return false }
        let target = AgyWorkspace.normalize(cwd)
        return uris.contains { AgyWorkspace.normalize(AgyWorkspace.path(fromFileURI: $0)) == target }
    }
}

public enum AgyWorkspace {
    /// The path from a `file://…` URI (percent-decoded), or the string unchanged.
    public static func path(fromFileURI uri: String) -> String {
        if let u = URL(string: uri), u.isFileURL { return u.path }
        if uri.hasPrefix("file://") { return String(uri.dropFirst("file://".count)).removingPercentEncoding ?? uri }
        return uri
    }

    /// Drops a leading `/private` so `/private/tmp/x` and `/tmp/x` compare equal (macOS).
    public static func normalize(_ path: String) -> String {
        var p = path
        if p.hasSuffix("/") { p.removeLast() }
        if p.hasPrefix("/private/") { p = String(p.dropFirst("/private".count)) }
        return p
    }
}
