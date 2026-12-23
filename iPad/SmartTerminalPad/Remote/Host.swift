import Foundation
import UIKit
import Observation
import Citadel
import NIOCore
import SmartTerminalCore

/// A tmux session on the host: one tab in the iPad app.
struct RemoteSession: Identifiable, Hashable {
    var id: String { name }
    var name: String
    /// The active pane's folder, command and title.
    var path: String
    var command: String
    var title: String
    var panePID: Int32
    var lastActivity: Date
    var attachedClients: Int
    /// Claude in this pane, from its title and ~/.claude/sessions.
    var agent: AgentStatus?
    var agentName: String?
}

/// One SSH connection to a host and what its tmux has, refreshed every few seconds.
@MainActor @Observable
final class Host {
    enum State: Equatable { case idle, connecting, connected, failed(String) }

    let address: String
    let user: String
    /// Shown for it; the address when not given.
    let displayName: String
    /// Put before tmux's session names, so sessions from two hosts never share one (tmux
    /// names can't hold ":"). The Mac app names its own sessions the same way in the
    /// shared groups.
    let prefix: String
    /// The MacBook: often asleep or away. It is looked for again quietly, and a command
    /// it doesn't answer counts as gone (a sleeping Mac neither answers nor hangs up).
    let sleeps: Bool
    /// The sessions have been listed at least once since connecting.
    private(set) var loaded = false
    private(set) var state: State = .idle
    private(set) var sessions: [RemoteSession] = []
    private(set) var git: [String: GitStatus] = [:]
    private(set) var client: SSHClient?
    private var poller: Task<Void, Never>?
    private var gitTick = 0

    init(address: String, user: String, name: String? = nil, prefix: String = "", sleeps: Bool = false) {
        self.address = address
        self.user = user
        self.displayName = name ?? String(address.split(separator: ".").first ?? Substring(address))
        self.prefix = prefix
        self.sleeps = sleeps
    }

    /// The tmux name of one of this host's sessions (the app's name less the prefix).
    func tmuxName(_ name: String) -> String {
        name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }

    /// A path with the home folder as `~`.
    func pretty(_ path: String) -> String {
        for home in ["/home/\(user)", "/Users/\(user)"] where path == home || path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    func connect() {
        guard state != .connecting else { return }
        if let client, client.isConnected { return }
        state = .connecting
        Task {
            do {
                let c = try await SSHClient.connect(
                    host: address, port: 22,
                    authenticationMethod: .ed25519(username: user, privateKey: DeviceKey.privateKey),
                    hostKeyValidator: .custom(PinnedHostKey(host: address)),
                    reconnect: .never,
                    connectTimeout: .seconds(10))
                c.onDisconnect { [weak self] in
                    Task { @MainActor in self?.dropped() }
                }
                client = c
                state = .connected
                startPolling()
            } catch {
                state = .failed(Self.describe(error))
            }
        }
    }

    /// iPadOS cuts the socket soon after the app leaves the screen; come back with a new one.
    func reconnectIfNeeded() {
        if client?.isConnected != true { client = nil; connect() }
    }

    /// Lets go for good: another address takes this host's place.
    func disconnect() {
        let c = client
        client = nil
        poller?.cancel()
        state = .idle
        Task { try? await c?.close() }
    }

    private func dropped() {
        client = nil
        poller?.cancel()
        if state == .connected { state = .idle }
    }

    private func startPolling() {
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: - Commands

    /// Output of a command, or nil when it failed.
    func run(_ command: String) async -> String? {
        guard let client else { return nil }
        let watchdog = sleeps ? Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { self?.gone(client) }
        } : nil
        defer { watchdog?.cancel() }
        guard let buf = try? await client.executeCommand(Self.setup + command, mergeStreams: false) else { return nil }
        return String(buffer: buf)
    }

    /// What macOS leaves out for a command run over ssh: Homebrew's folder (tmux), and a
    /// UTF-8 locale, without which tmux prints "_" for tabs and anything not ASCII.
    static let setup = "export PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\" LANG=\"${LANG:-en_US.UTF-8}\"; "

    /// Closing the connection also ends the command (and the panes) waiting on it.
    private func gone(_ c: SSHClient) {
        guard client === c else { return }
        client = nil
        poller?.cancel()
        state = .failed("\(displayName) doesn't answer. It may be asleep.")
        Task { try? await c.close() }
    }

    /// Nil when made; otherwise what went wrong (tmux missing, the server refusing…).
    @discardableResult
    func newSession(named name: String, in folder: String? = nil) async -> String? {
        let dir = folder.map { " -c \(Self.quote($0))" } ?? ""
        let cmd = "tmux new-session -d -s \(Self.quote(tmuxName(name)))\(dir) 2>&1; echo \"@@rc=$?\""
        let out = await run("sh -c " + Self.quote(cmd))
        await refresh()
        guard let out else { return "No connection to \(displayName)." }
        if out.contains("@@rc=0") { return nil }
        let msg = out.replacingOccurrences(of: #"@@rc=\d+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? "tmux failed on \(displayName)." : msg
    }

    func kill(_ session: String) async {
        // Also ends pane processes that ignore the hangup (TmuxKill).
        _ = await run(TmuxKill.command(session: tmuxName(session)))
        await refresh()
    }

    func rename(_ session: String, to name: String) async {
        _ = await run("tmux rename-session -t \(Self.quote("=" + tmuxName(session))) \(Self.quote(tmuxName(name)))")
        await refresh()
    }

    // MARK: - Status

    private static let sep = "@@ST@@"

    /// One round trip: the front pane of every session, the process tree (to find
    /// Claude under a pane's shell) and Claude's session files.
    private static let statusScript = """
    tmux list-panes -a -F '#{session_name}\t#{window_active}\t#{pane_active}\t#{pane_current_path}\t#{pane_current_command}\t#{pane_pid}\t#{session_activity}\t#{session_attached}\t#{pane_title}' 2>/dev/null
    echo '\(sep)'
    ps -eo pid=,ppid=
    echo '\(sep)'
    for f in "$HOME"/.claude/sessions/*.json; do [ -f "$f" ] && cat "$f" && echo; done
    true
    """

    /// `/rename` in a Claude here: the session and its new name.
    @ObservationIgnored var onRename: ((_ session: String, _ name: String) -> Void)?
    @ObservationIgnored private var renames = RenameTracker()

    func refresh() async {
        guard let out = await run("sh -c " + Self.quote(Self.statusScript)) else { return }
        let parts = out.components(separatedBy: Self.sep + "\n")
        guard parts.count == 3 else { return }
        let parents = Self.parseParents(parts[1])
        let claude = parts[2].split(separator: "\n").compactMap {
            try? JSONDecoder().decode(ClaudeSessionRecord.self, from: Data($0.utf8))
        }
        var list: [RemoteSession] = []
        var records: [String: ClaudeSessionRecord] = [:]
        for line in parts[0].split(separator: "\n") {
            let f = line.split(separator: "\t", maxSplits: 8, omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 8, f[1] == "1", f[2] == "1", let pid = Int32(f[5]) else { continue }
            let title = f.count > 8 ? f[8] : ""
            var s = RemoteSession(name: prefix + f[0], path: f[3], command: f[4], title: title, panePID: pid,
                                  lastActivity: Date(timeIntervalSince1970: Double(f[6]) ?? 0),
                                  attachedClients: Int(f[7]) ?? 0)
            let record = claude.first { Self.isDescendant($0.pid, of: pid, parents: parents) }
            records[s.name] = record
            if let parsed = ClaudeTitle.parse(title) {
                s.agent = parsed.status
                s.title = parsed.title
            }
            if let record, !record.isStale(now: .now), let st = record.agentStatus {
                // The file alone knows when a dialog is waiting for an answer.
                s.agent = st == .waiting || s.agent == nil ? st : s.agent
                s.agentName = record.meaningfulName
            }
            list.append(s)
        }
        sessions = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        loaded = true
        // No sessions at all may be tmux not answering: not a first look to compare with.
        if !list.isEmpty { for (session, name) in renames.observe(records) { onRename?(session, name) } }
        gitTick += 1
        if gitTick % 3 == 1 { await refreshGit() }
    }

    private func refreshGit() async {
        let paths = Set(sessions.map(\.path)).sorted()
        guard !paths.isEmpty else { return }
        let script = "export GIT_OPTIONAL_LOCKS=0\n" + paths.map { p in
            let q = Self.quote(p)
            return """
            echo '\(Self.sep)'; echo \(q)
            if git -C \(q) status --porcelain=v2 --branch 2>/dev/null; then echo '@@STAT@@'; git -C \(q) diff --shortstat HEAD 2>/dev/null; fi
            """
        }.joined(separator: "\n") + "\ntrue"
        guard let out = await run("sh -c " + Self.quote(script)) else { return }
        var result: [String: GitStatus] = [:]
        for chunk in out.components(separatedBy: Self.sep + "\n").dropFirst() {
            let lines = chunk.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard lines.count == 2, chunk.contains("@@STAT@@") else { continue }
            let body = lines[1].components(separatedBy: "@@STAT@@\n")
            var status = GitStatus.parse(porcelainV2: body[0])
            if body.count > 1 { (status.insertions, status.deletions) = GitStatus.parse(shortstat: body[1]) }
            result[String(lines[0])] = status
        }
        git = result
    }

    private static func parseParents(_ ps: String) -> [Int32: Int32] {
        var map: [Int32: Int32] = [:]
        for line in ps.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count == 2, let p = Int32(f[0]), let pp = Int32(f[1]) { map[p] = pp }
        }
        return map
    }

    private static func isDescendant(_ pid: Int32, of root: Int32, parents: [Int32: Int32]) -> Bool {
        var p = pid
        for _ in 0..<12 {
            if p == root { return true }
            guard let next = parents[p], next > 1 else { return false }
            p = next
        }
        return false
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func describe(_ error: Error) -> String {
        if let e = error as? LocalizedError, let d = e.errorDescription { return d }
        let text = String(describing: error)
        if text.contains("allAuthenticationOptionsFailed") || text.contains("authentication") {
            return "The host refused this \(UIDevice.current.model)'s key. Add it to ~/.ssh/authorized_keys."
        }
        return text
    }
}
