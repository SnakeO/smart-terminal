import Foundation
import SQLite3
import SmartTerminalCore

/// Observes a Google Antigravity (`agy`) session in a tab. Prefers the real-time per-tab record
/// written by the statusLine helper (`smart-terminal-mcp --agy-status`), which stamps
/// SMART_TERMINAL_TAB → conversation and carries token/context usage. Without it, falls back to
/// `conversation_summaries.db`, bound by the `--conversation` id the process was launched with
/// (not by folder, so several agy conversations in one folder don't collide). The DB is read off
/// the main thread, read-only so WAL writes are visible, with an `immutable` fallback. While the
/// process is detected the watcher never reports nil, so a running session is never shown as ended.
@MainActor
final class AgyWatcher {
    var onRename: ((String) -> Void)?
    private(set) var pid: pid_t = 0
    private(set) var arguments: [String] = []
    private var convID: String?
    private var cached: AgentSnapshot?
    private var lastWork = Date.distantPast
    private var working = false

    private static var dbPath: String {
        let base: URL
        if let d = ProcessInfo.processInfo.environment["ANTIGRAVITY_CLI_DATA_DIR"], !d.isEmpty {
            base = URL(fileURLWithPath: d, isDirectory: true)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        }
        return base.appendingPathComponent("conversation_summaries.db").path
    }

    func reset() { pid = 0; arguments = []; convID = nil; cached = nil; working = false }

    func update(pid: pid_t, info: AgentProcessInfo, tabID: UUID) -> AgentSnapshot? {
        if pid != self.pid {
            self.pid = pid; arguments = info.arguments; cached = nil
            // Bind by the exact conversation the process was launched with — cwd matching can't
            // tell apart several agy conversations open in one folder, and may miss them all.
            convID = Self.conversationID(from: info.arguments)
        }
        // Preferred: the real-time per-tab record written by the statusLine helper
        // (smart-terminal-mcp --agy-status). Exact binding, no WAL lag.
        if let snap = statusRecordSnapshot(tabID: tabID, cwd: info.cwd) { cached = snap; return snap }
        // Fallback: the summaries DB (immutable; may lag until Antigravity checkpoints).
        if !working, Date().timeIntervalSince(lastWork) > 1 {
            working = true; lastWork = Date()
            let cwd = info.cwd, id = convID, path = Self.dbPath
            Task.detached(priority: .utility) {
                let found = AgyWatcher.read(dbPath: path, cwd: cwd, convID: id)
                await MainActor.run { self.apply(found, cwd: cwd) }
            }
        }
        // This runs only because agy's process was detected, so never report nil: a nil would make
        // the tab look ended and offer to resume, spawning a duplicate of a running session. Until
        // the helper or DB gives a richer snapshot, show a minimal live one.
        return cached ?? runningFallback(info: info)
    }

    /// A minimal "the process is alive" snapshot, used when neither the helper nor the DB has told
    /// us anything yet. Status is `.idle`, not `.busy`: we know the session exists, not that it is
    /// working, and claiming work would spin a "Working" glyph forever and fire a false "finished"
    /// notification once a real idle row appears.
    private func runningFallback(info: AgentProcessInfo) -> AgentSnapshot {
        var snap = AgentSnapshot(status: .idle, title: info.cwd.map { ($0 as NSString).lastPathComponent }, sessionID: convID)
        snap.providerID = .agy
        snap.cwd = info.cwd
        return snap
    }

    private static func conversationID(from args: [String]) -> String? {
        if let i = args.firstIndex(of: "--conversation"), i + 1 < args.count { return args[i + 1] }
        if let a = args.first(where: { $0.hasPrefix("--conversation=") }) { return String(a.dropFirst("--conversation=".count)) }
        return nil
    }

    /// Builds a snapshot from the statusLine helper's per-tab record, if present.
    private func statusRecordSnapshot(tabID: UUID, cwd: String?) -> AgentSnapshot? {
        let path = ShellIntegration.supportDir.appendingPathComponent("agy-status/\(tabID.uuidString).json")
        guard let data = try? Data(contentsOf: path), let st = AgyStatus.parse(data) else { return nil }
        let title = st.title ?? cwd.map { ($0 as NSString).lastPathComponent }
        // The agy conversation title is the tab's auto title (it flows through agent.title ->
        // autoTitle). It must NOT be pushed as a rename (customTitle), or it clobbers a name the
        // user gave the tab in the app.
        var snap = AgentSnapshot(status: st.status, title: title, sessionID: st.conversationID)
        snap.providerID = .agy
        snap.cwd = st.cwd ?? cwd
        var usage = ClaudeUsage()
        usage.model = st.model
        usage.inputTokens = st.inputTokens; usage.outputTokens = st.outputTokens
        usage.cacheReadTokens = st.cacheReadTokens; usage.cacheCreationTokens = st.cacheCreationTokens
        if let ctx = st.contextTokens { usage.contextTokens = ctx; usage.peakContextTokens = ctx }
        if let w = st.contextWindow { usage.declaredWindow = w }
        snap.usage = usage
        return snap
    }

    private func apply(_ found: (convID: String, row: AgyConversationRow)?, cwd: String?) {
        working = false
        guard let found else { cached = nil; return }
        convID = found.convID
        let row = found.row
        let title = row.displayTitle ?? cwd.map { ($0 as NSString).lastPathComponent }
        var snap = AgentSnapshot(status: row.agentStatus, title: title, sessionID: found.convID)
        snap.providerID = .agy
        snap.cwd = cwd
        cached = snap
    }

    // MARK: - SQLite (off the main thread)

    /// Reads the bound conversation by id, or binds by cwd (newest matching workspace).
    nonisolated static func read(dbPath: String, cwd: String?, convID: String?) -> (convID: String, row: AgyConversationRow)? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        // A plain read-only open reads the latest committed rows from the WAL; `immutable=1`
        // ignores the WAL, which made agy status lag (show idle) until Antigravity checkpointed.
        // Fall back to immutable if the read-only open can't lock the WAL index, so we still get
        // something rather than nothing.
        func openDB(_ uri: String) -> OpaquePointer? {
            var handle: OpaquePointer?
            if sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK { return handle }
            if handle != nil { sqlite3_close(handle) }
            return nil
        }
        guard let db = openDB("file:\(dbPath)?mode=ro") ?? openDB("file:\(dbPath)?immutable=1") else { return nil }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 50)

        if let convID {
            // Bound to an explicit conversation: return its row or nothing. Never fall back to
            // folder matching, which could bind to a different conversation in the same folder.
            return queryByID(db, convID).map { (convID, $0) }
        }
        guard let cwd else { return nil }
        return scanByCwd(db, cwd: cwd)
    }

    private nonisolated static let cols = "conversation_id, title, agent_name, status, has_waiting_steps, not_fully_idle, workspace_uris"

    private nonisolated static func queryByID(_ db: OpaquePointer?, _ convID: String) -> AgyConversationRow? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT \(cols) FROM conversation_summaries WHERE conversation_id = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, convID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) // SQLITE_TRANSIENT
        return sqlite3_step(stmt) == SQLITE_ROW ? rowValue(stmt) : nil
    }

    private nonisolated static func scanByCwd(_ db: OpaquePointer?, cwd: String) -> (convID: String, row: AgyConversationRow)? {
        var stmt: OpaquePointer?
        let sql = "SELECT \(cols) FROM conversation_summaries WHERE killed = 0 AND non_top_level = 0 ORDER BY last_modified_time DESC LIMIT 200"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let row = rowValue(stmt)
            if row.matches(cwd: cwd) { return (row.conversationID, row) }
        }
        return nil
    }

    private nonisolated static func rowValue(_ stmt: OpaquePointer?) -> AgyConversationRow {
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
        return AgyConversationRow(
            conversationID: text(0), title: text(1),
            agentName: text(2).isEmpty ? nil : text(2),
            status: text(3), hasWaitingSteps: int(4) != 0, notFullyIdle: int(5) != 0,
            workspaceURIsJSON: text(6))
    }
}
