import Foundation

/// A tmux session on the remote host, from `tmux list-sessions` there.
public struct RemoteTmuxSession: Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    /// When something last happened in it.
    public var activity: Date
    /// How many clients are attached right now (the iPad, cc-super in Terminal.app…).
    public var attached: Int
    /// The folder of its active pane, as the host spells it.
    public var path: String

    public var id: String { name }

    public init(name: String, activity: Date, attached: Int, path: String) {
        self.name = name; self.activity = activity; self.attached = attached; self.path = path
    }

    /// Fields for `list-sessions -F`, tab-separated, parsed by `parse`. The name goes
    /// last so one with a tab in it still comes through whole.
    public static let format = "#{session_activity}\t#{session_attached}\t#{pane_current_path}\t#{session_name}"

    public static func parse(_ output: String) -> [RemoteTmuxSession] {
        output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let f = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4, !f[3].isEmpty, let stamp = TimeInterval(f[0]) else { return nil }
            return RemoteTmuxSession(name: f[3], activity: Date(timeIntervalSince1970: stamp),
                                     attached: Int(f[1]) ?? 0, path: f[2])
        }
    }

    /// The folder with the home directory as `~` (`/home/pluginslab/codeable` → `~/codeable`).
    public var displayPath: String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0].isEmpty, parts[1] == "home" || parts[1] == "Users", !parts[2].isEmpty
        else { return path }
        return (["~"] + parts.dropFirst(3)).joined(separator: "/")
    }
}

/// supermaschine's tmux sessions, whoever started them: cc-super in another terminal,
/// a script, the iPad and Android apps. The ones no tab shows are listed too, in their
/// group or in Ungrouped.
public enum HostSessions {
    /// The host whose sessions are watched.
    public static let host = "supermaschine"

    /// Whether an ssh destination is that host: its tailnet name, a FQDN of it, or
    /// cc-super's `supermaschine-lan` fallback.
    public static func isHost(_ destination: String?) -> Bool {
        guard let d = destination?.split(separator: ".").first.map(String.init) else { return false }
        return d == host || d == host + "-lan"
    }

    /// How the groups shared between devices name the MacBook's own tmux sessions
    /// ("mac:notes"), apart from supermaschine's. tmux names can't hold ":".
    public static let macPrefix = "mac:"

    /// The sessions a tab refers to, by their shared names: the host's live one, then its
    /// saved one, then the tmux session on this Mac (its default server, the one the iPad
    /// lists). The host's come first as in TabRecovery: a tab can still hold a local
    /// session from before its work moved there.
    public static func sessions(of tab: TerminalTab, live: [UUID: RemoteSessionRef]) -> [String] {
        func onHost(_ ref: RemoteSessionRef?) -> String? { ref.flatMap { isHost($0.host) ? $0.session : nil } }
        let local = tab.tmuxSession.flatMap { $0.socketArgs.isEmpty ? macPrefix + $0.session : nil }
        return [onHost(live[tab.id]), onHost(tab.remoteSession), local].compactMap { $0 }
    }

    /// What a tab's row is called in the shared order: its session, else the tab itself.
    public static func rowKey(of tab: TerminalTab, live: [UUID: RemoteSessionRef]) -> String {
        sessions(of: tab, live: live).first ?? "tab:" + tab.id.uuidString
    }

    /// Arguments for `ssh` that list the host's sessions, and the Claudes in them that
    /// were given a name (see `claudes(in:)`). Never prompts (BatchMode) or
    /// hangs on a dead network (ConnectTimeout). The connection is shared and kept for
    /// a while (`controlPath`): the key is a YubiKey, which signs for one ssh at a time,
    /// so a poll that connected afresh every few seconds could collide with yours.
    public static func listArguments(controlPath: String) -> [String] {
        sshArguments(controlPath: controlPath, "tmux list-sessions -F \(AgentSessionRef.shellQuote(RemoteTmuxSession.format)) || exit; "
            + namedClaudes)
    }

    /// Arguments for `ssh` that end the session `name` and what runs in it (see TmuxKill).
    /// Succeeds only when the session is gone afterwards.
    public static func killArguments(_ name: String, controlPath: String) -> [String] {
        sshArguments(controlPath: controlPath, TmuxKill.command(session: name)
            + "; ! tmux has-session -t \(TmuxKill.quote("=" + name)) 2>/dev/null")
    }

    private static func sshArguments(controlPath: String, _ command: String) -> [String] {
        ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
         "-o", "ControlMaster=auto", "-o", "ControlPath=\(controlPath)", "-o", "ControlPersist=10m",
         host, command]
    }

    /// What a tab runs to attach to `name`: cc-super's own command (`tmux new-session -A`
    /// over `ssh -t`), so the tab is a remote tab like any cc-super one and Reconnect
    /// works after a restart. Without cc-super's port forwards: a second ssh holding
    /// the same local ports only gets warnings.
    public static func attachRef(_ name: String) -> RemoteSessionRef {
        RemoteSessionRef(arguments: [
            "ssh", host, "-t",
            "tmux new-session -A -s \(AgentSessionRef.shellQuote(name)) 'cd ~/codeable && claude --dangerously-skip-permissions'",
        ])
    }
}
