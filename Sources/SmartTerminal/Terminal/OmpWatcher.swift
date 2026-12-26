import Foundation
import SmartTerminalCore

/// Observes an oh-my-pi (`omp`) session in a tab. Status + title come live from the OSC
/// title; model/usage/last-prompt come from the session `.jsonl`, scanned whole on a
/// background task (rate-limited) so token totals are accurate and off the main thread.
/// Binds via omp's tty-keyed pointer (`~/.omp/agent/terminal-sessions/<tty>`).
/// omp-inside-tmux binding (its `apple-w0t12p0:<uuid>` key) is still TODO.
@MainActor
final class OmpWatcher {
    var onRename: ((String) -> Void)?
    private(set) var pid: pid_t = 0
    private(set) var arguments: [String] = []
    private var sessionFile: String?
    private var lastTitle: String?
    private var cached = OmpSessionState()
    private var lastScan = Date.distantPast
    private var scanning = false
    private let provider = OhMyPiProvider()

    private static var agentDir: URL {
        if let d = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: d, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".omp/agent", isDirectory: true)
    }

    func reset() {
        pid = 0; arguments = []; sessionFile = nil; lastTitle = nil
        cached = OmpSessionState(); lastScan = .distantPast; scanning = false
    }

    func update(pid: pid_t, info: AgentProcessInfo, terminalTitle: String?, tty: String?) -> AgentSnapshot? {
        if pid != self.pid { self.pid = pid; arguments = info.arguments; resetSession() }
        let parsed = terminalTitle.flatMap { provider.parseTitle($0) } // live status + title
        let pointer = tty.flatMap { Self.readPointer(tty: $0) }
        guard parsed != nil || pointer != nil else { return nil }

        if let file = pointer?.sessionFile {
            if file != sessionFile { sessionFile = file; resetSession() }
            scanSessionIfDue(file)
        }

        // The title is the tab's auto title (flows via agent.title -> autoTitle); never push it as
        // a rename, which would clobber a name the user gave the tab.
        let title = cached.title ?? parsed?.title
        var snap = AgentSnapshot(status: parsed?.status ?? .idle, title: title, lastPrompt: cached.lastPrompt,
                                 sessionID: sessionFile.flatMap(Self.sessionID(fromFile:)))
        snap.providerID = .omp
        snap.cwd = pointer?.cwd ?? cached.cwd ?? info.cwd
        snap.transcriptPath = sessionFile
        var usage = ClaudeUsage()
        usage.model = cached.model
        usage.inputTokens = cached.inputTokens
        usage.outputTokens = cached.outputTokens
        usage.cacheReadTokens = cached.cacheReadTokens
        usage.cacheCreationTokens = cached.cacheWriteTokens
        if let ctx = cached.contextTokens { usage.contextTokens = ctx; usage.peakContextTokens = ctx }
        snap.usage = usage
        return snap
    }

    private func resetSession() { cached = OmpSessionState(); lastScan = .distantPast; scanning = false; lastTitle = nil }

    /// Scans the whole session file (capped) on a background task, at most ~once a second,
    /// updating the cached accumulated state (accurate token totals).
    private func scanSessionIfDue(_ file: String) {
        guard !scanning, Date().timeIntervalSince(lastScan) > 1,
              FileManager.default.fileExists(atPath: file) else { return }
        scanning = true; lastScan = Date()
        Task.detached(priority: .utility) {
            let state = OmpWatcher.scanWhole(path: file)
            await MainActor.run {
                self.scanning = false
                if self.sessionFile == file, let state { self.cached = state }
            }
        }
    }

    // MARK: - Pointer

    static func readPointer(tty: String) -> OmpSessionPointer? {
        let url = agentDir.appendingPathComponent("terminal-sessions/\(terminalKey(tty: tty))")
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return OmpSessionPointer.parse(contents)
    }

    /// omp's terminal-id for a tty: the path under `/dev/` with `/` → `-`
    /// (`/dev/ttys030` → `ttys030`, `/dev/pts/3` → `pts-3`). Matches oh-my-pi's getTerminalId.
    static func terminalKey(tty: String) -> String {
        guard tty.hasPrefix("/dev/") else { return (tty as NSString).lastPathComponent }
        return String(tty.dropFirst(5)).replacingOccurrences(of: "/", with: "-")
    }

    static func sessionID(fromFile path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        let base = name.hasSuffix(".jsonl") ? String(name.dropLast(6)) : name
        return base.split(separator: "_").last.map(String.init) ?? base
    }

    // MARK: - Session file

    /// Accumulates the whole file (up to a size cap; above it, the last 8 MB, so totals are a
    /// lower bound only for very large transcripts). Runs off the main thread.
    nonisolated static func scanWhole(path: String) -> OmpSessionState? {
        guard let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let cap: UInt64 = 8 * 1024 * 1024
        let start = size > cap ? size - cap : 0
        var state = OmpSessionState()
        // Line 1 is the title record (no tokens); include it when we started past it.
        if start > 0 {
            try? h.seek(toOffset: 0)
            if let head = try? h.read(upToCount: 16 * 1024), let nl = head.firstIndex(of: 0x0a),
               let s = String(data: head[..<nl], encoding: .utf8) { state.ingest(line: s) }
        }
        try? h.seek(toOffset: start)
        let data = (try? h.readToEnd()) ?? Data()
        var lines = data.split(separator: 0x0a, omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            if let s = String(data: line, encoding: .utf8) { state.ingest(line: s) }
        }
        return state
    }
}
