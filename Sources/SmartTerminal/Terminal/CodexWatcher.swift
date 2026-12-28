import Foundation
import SmartTerminalCore

/// Observes an OpenAI Codex (`codex`) session in a tab. Codex has no status-glyph title
/// (verified), so it binds to the session's rollout `.jsonl` by finding which rollout the
/// codex process holds open, then reads status/model/usage/context/last-prompt from it.
/// First cut: no "waiting" (approval) detection yet; totals come from the rollout's own
/// cumulative token_count. Returns nil until a rollout exists (before the first turn).
@MainActor
final class CodexWatcher {
    var onRename: ((String) -> Void)?
    private(set) var pid: pid_t = 0
    private(set) var arguments: [String] = []
    private var rolloutPath: String?
    private var lastTitle: String?
    private var lastScan = Date.distantPast

    private static var sessionsDir: String {
        let home: URL
        if let h = ProcessInfo.processInfo.environment["CODEX_HOME"], !h.isEmpty {
            home = URL(fileURLWithPath: h, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        }
        return home.appendingPathComponent("sessions").path
    }

    func reset() { pid = 0; arguments = []; rolloutPath = nil; lastTitle = nil; lastScan = .distantPast }

    func update(pid: pid_t, info: AgentProcessInfo, tabID: UUID) -> AgentSnapshot? {
        if pid != self.pid { self.pid = pid; arguments = info.arguments; rolloutPath = nil; lastTitle = nil; lastScan = .distantPast }
        // Prefer the exact rollout path from the SessionStart hook's per-tab record
        // (smart-terminal-mcp --codex-hook); fall back to the cwd heuristic. Codex appends
        // and closes the rollout (no held FD), so without the hook we can only guess by cwd.
        if let exact = Self.hookRollout(tabID: tabID), FileManager.default.fileExists(atPath: exact) {
            rolloutPath = exact
        } else if rolloutPath == nil || !FileManager.default.fileExists(atPath: rolloutPath!) {
            if Date().timeIntervalSince(lastScan) > 3 {
                lastScan = Date()
                rolloutPath = Self.findRollout(pid: pid, cwd: info.cwd)
            }
        }
        guard let path = rolloutPath, FileManager.default.fileExists(atPath: path) else { return nil }

        var state = CodexRolloutState()
        Self.scan(path: path, into: &state)

        // "Codex session" is the fallback title; its rollout has no human title, so use the
        // folder name for the tab unless the session has a real cwd-derived name.
        // The folder-derived title is the tab's auto title (via agent.title -> autoTitle); don't
        // push it as a rename, which would clobber a name the user gave the tab.
        let title = (info.cwd ?? state.cwd).map { ($0 as NSString).lastPathComponent }
        var snap = AgentSnapshot(status: state.status ?? .idle, title: title, lastPrompt: state.lastPrompt,
                                 sessionID: Self.sessionID(fromRollout: path))
        snap.providerID = .codex
        snap.cwd = state.cwd ?? info.cwd
        snap.transcriptPath = path
        var usage = ClaudeUsage()
        usage.model = state.model
        usage.inputTokens = state.inputTokens
        usage.outputTokens = state.outputTokens
        usage.cacheReadTokens = state.cachedInputTokens
        usage.declaredWindow = state.declaredWindow
        if let ctx = state.contextTokens { usage.contextTokens = ctx; usage.peakContextTokens = ctx }
        snap.usage = usage
        return snap
    }

    /// The rollout path from the SessionStart hook's per-tab record, if present.
    static func hookRollout(tabID: UUID) -> String? {
        let path = ShellIntegration.supportDir.appendingPathComponent("codex-session/\(tabID.uuidString).json")
        guard let data = try? Data(contentsOf: path),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let transcript = obj["transcript_path"] as? String, !transcript.isEmpty else { return nil }
        return transcript
    }

    /// Binds the tab to its rollout: first by an open FD (works if a codex build keeps the
    /// rollout open), else — since codex appends-and-closes — the newest rollout written in
    /// the last few minutes whose session cwd matches the tab's. The cwd match avoids
    /// grabbing another tab's codex, except two codex sessions in the same folder (a known
    /// limitation; needs a per-tab hook to resolve).
    static func findRollout(pid: pid_t, cwd: String?) -> String? {
        let dir = sessionsDir
        func isRollout(_ p: String) -> Bool {
            p.hasPrefix(dir) && p.contains("/rollout-") && p.hasSuffix(".jsonl")
        }
        for p in [pid] + ProcessInspector.children(of: pid) {
            if let f = ProcessInspector.openFiles(of: p).first(where: isRollout) { return f }
        }
        guard let cwd else { return nil }
        for path in recentRollouts(within: 300) where rolloutCwd(path) == cwd { return path }
        return nil
    }

    /// Rollout files modified within `seconds`, newest first.
    static func recentRollouts(within seconds: TimeInterval) -> [String] {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: sessionsDir)
        guard let en = fm.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey],
                                     options: [.skipsHiddenFiles]) else { return [] }
        let cutoff = Date().addingTimeInterval(-seconds)
        var hits: [(String, Date)] = []
        for case let url as URL in en {
            let name = url.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"),
                  let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  m > cutoff else { continue }
            hits.append((url.path, m))
        }
        return hits.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// The session cwd recorded near the top of a rollout (session_meta / turn_context).
    static func rolloutCwd(_ path: String) -> String? {
        guard let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 32 * 1024)) ?? Data()
        for line in head.split(separator: 0x0a).prefix(40) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any], let cwd = payload["cwd"] as? String, !cwd.isEmpty
            else { continue }
            return cwd
        }
        return nil
    }

    /// "rollout-<ts>-<uuid>.jsonl" -> "<uuid>"
    static func sessionID(fromRollout path: String) -> String? {
        // Authoritative: the session_meta on the rollout's first line carries the exact id codex
        // uses for `resume`. Needed because a *resumed* session's file is named
        // rollout-<ts>-<parentId>_<newId>.jsonl, so the filename heuristic alone would return a
        // mangled "<tail-of-parent>_<newId>" — which `codex resume` rejects as unknown.
        if let id = sessionIDFromMeta(path) { return id }
        let name = (path as NSString).lastPathComponent
        var base = name.hasSuffix(".jsonl") ? String(name.dropLast(6)) : name
        // A resumed rollout joins parent and new ids with "_"; the new id is what resume wants.
        if let us = base.lastIndex(of: "_") { base = String(base[base.index(after: us)...]) }
        // The session uuid is the trailing 5 dash-groups.
        let parts = base.split(separator: "-")
        guard parts.count >= 5 else { return base }
        return parts.suffix(5).joined(separator: "-")
    }

    /// Reads `payload.session_id` from the rollout's first line (session_meta), if the file is a
    /// plain `.jsonl` we can read. Returns nil for anything unreadable (e.g. a `.zst` archive).
    private static func sessionIDFromMeta(_ path: String) -> String? {
        guard let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 64 * 1024)) ?? Data()
        let first = data.firstIndex(of: 0x0a).map { data[..<$0] } ?? data
        guard let o = (try? JSONSerialization.jsonObject(with: first)) as? [String: Any],
              let payload = o["payload"] as? [String: Any],
              let id = (payload["session_id"] ?? payload["id"]) as? String, !id.isEmpty else { return nil }
        return id
    }

    static func scan(path: String, into state: inout CodexRolloutState) {
        guard let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let window: UInt64 = 512 * 1024
        let start = size > window ? size - window : 0
        try? h.seek(toOffset: start)
        let data = (try? h.readToEnd()) ?? Data()
        var lines = data.split(separator: 0x0a, omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() } // likely cut mid-line
        for line in lines {
            if let s = String(data: line, encoding: .utf8) { state.ingest(line: s) }
        }
    }
}
