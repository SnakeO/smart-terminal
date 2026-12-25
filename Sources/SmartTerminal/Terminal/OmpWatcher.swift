import Foundation
import SmartTerminalCore

/// Observes an oh-my-pi (`omp`) session running in a tab. Binds the tab to its session
/// via omp's per-terminal pointer (`~/.omp/agent/terminal-sessions/<tty>`, keyed by the
/// pty's tty), reads status from the OSC title, and reads model/usage/last-prompt/title
/// from the session `.jsonl`. First cut: status + context fill are accurate; token
/// totals are from the tail window (a lower bound). omp-inside-tmux binding is TODO.
@MainActor
final class OmpWatcher {
    var onRename: ((String) -> Void)?
    private(set) var pid: pid_t = 0
    private(set) var arguments: [String] = []
    private var sessionFile: String?
    private var lastTitle: String?
    private let provider = OhMyPiProvider()

    private static var agentDir: URL {
        if let d = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: d, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".omp/agent", isDirectory: true)
    }

    func reset() { pid = 0; arguments = []; sessionFile = nil; lastTitle = nil }

    func update(pid: pid_t, info: AgentProcessInfo, terminalTitle: String?, tty: String?) -> AgentSnapshot? {
        if pid != self.pid { self.pid = pid; arguments = info.arguments; sessionFile = nil }
        let parsed = terminalTitle.flatMap { provider.parseTitle($0) }
        let pointer = tty.flatMap { Self.readPointer(tty: $0) }
        guard parsed != nil || pointer != nil else { return nil }

        var state = OmpSessionState()
        if let file = pointer?.sessionFile, FileManager.default.fileExists(atPath: file) {
            sessionFile = file
            Self.scan(path: file, into: &state)
        }

        let title = state.title ?? parsed?.title
        if let t = title, t != lastTitle { lastTitle = t; onRename?(t) }

        var snap = AgentSnapshot(status: parsed?.status ?? .idle, title: title, lastPrompt: state.lastPrompt,
                                 sessionID: sessionFile.flatMap(Self.sessionID(fromFile:)))
        snap.providerID = .omp
        snap.cwd = pointer?.cwd ?? state.cwd ?? info.cwd
        snap.transcriptPath = sessionFile
        var usage = ClaudeUsage()
        usage.model = state.model
        usage.inputTokens = state.inputTokens
        usage.outputTokens = state.outputTokens
        usage.cacheReadTokens = state.cacheReadTokens
        usage.cacheCreationTokens = state.cacheWriteTokens
        if let ctx = state.contextTokens { usage.contextTokens = ctx; usage.peakContextTokens = ctx }
        snap.usage = usage
        return snap
    }

    // MARK: - Pointer

    static func readPointer(tty: String) -> OmpSessionPointer? {
        // tty is "/dev/ttys024"; the pointer is keyed by its basename.
        let key = (tty as NSString).lastPathComponent
        let url = agentDir.appendingPathComponent("terminal-sessions/\(key)")
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return OmpSessionPointer.parse(contents)
    }

    static func sessionID(fromFile path: String) -> String? {
        // "<ts>_<uuid>.jsonl" -> "<uuid>"
        let name = (path as NSString).lastPathComponent
        let base = name.hasSuffix(".jsonl") ? String(name.dropLast(6)) : name
        return base.split(separator: "_").last.map(String.init) ?? base
    }

    // MARK: - Session file

    /// Reads the title (line 1) plus the tail window, ingesting into `state`. The whole
    /// file is read when small; large files read only line 1 (title) + the last 512 KB.
    static func scan(path: String, into state: inout OmpSessionState) {
        guard let h = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let window: UInt64 = 512 * 1024
        if size <= window {
            try? h.seek(toOffset: 0)
            ingest((try? h.readToEnd()) ?? Data(), into: &state, dropFirstPartial: false)
            return
        }
        // Line 1 holds the title record (no token fields) — read just enough for it.
        try? h.seek(toOffset: 0)
        if let head = try? h.read(upToCount: 16 * 1024), let nl = head.firstIndex(of: 0x0a),
           let s = String(data: head[..<nl], encoding: .utf8) {
            state.ingest(line: s)
        }
        try? h.seek(toOffset: size - window)
        ingest((try? h.readToEnd()) ?? Data(), into: &state, dropFirstPartial: true)
    }

    private static func ingest(_ data: Data, into state: inout OmpSessionState, dropFirstPartial: Bool) {
        var lines = data.split(separator: 0x0a, omittingEmptySubsequences: true)
        if dropFirstPartial, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            if let s = String(data: line, encoding: .utf8) { state.ingest(line: s) }
        }
    }
}
