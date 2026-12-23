import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct HostSessionsTests {
    private func session(_ name: String, at t: TimeInterval = 0, attached: Int = 0) -> RemoteTmuxSession {
        RemoteTmuxSession(name: name, activity: Date(timeIntervalSince1970: t), attached: attached, path: "/home/p")
    }

    @Test func parsesListSessions() {
        let out = "1794668927\t0\t/home/pluginslab/codeable\tCandH\n"
            + "1794669151\t1\t/home/pluginslab\tipad-1\n"
            + "not-a-time\t0\t/x\tbroken\n"
            + "1794669151\t0\t/x\t\n"
            + "1794669558\t2\t/tmp\tname\twith tab\n"
        let s = RemoteTmuxSession.parse(out)
        #expect(s.map(\.name) == ["CandH", "ipad-1", "name\twith tab"])
        #expect(s[0] == RemoteTmuxSession(name: "CandH", activity: Date(timeIntervalSince1970: 1794668927),
                                          attached: 0, path: "/home/pluginslab/codeable"))
        #expect(s[1].attached == 1)
        #expect(RemoteTmuxSession.parse("").isEmpty)
    }

    @Test func displayPath() {
        #expect(session("a").displayPath == "~")
        var s = session("a")
        s.path = "/home/pluginslab/codeable/x"
        #expect(s.displayPath == "~/codeable/x")
        s.path = "/tmp/x"
        #expect(s.displayPath == "/tmp/x")
        s.path = "/home"
        #expect(s.displayPath == "/home")
    }

    @Test func host() {
        #expect(HostSessions.isHost("supermaschine"))
        #expect(HostSessions.isHost("supermaschine-lan"))
        #expect(HostSessions.isHost("supermaschine.tail1234.ts.net"))
        #expect(!HostSessions.isHost("megamaschine"))
        #expect(!HostSessions.isHost(nil))
    }

    /// The tab's command must read as a cc-super tab, so it gets Reconnect and is known as that session.
    @Test func attachCommandIsARemoteTmuxTab() {
        let ref = HostSessions.attachRef("ipad-1")
        let parsed = RemoteSessionRef.from(sshArguments: ref.arguments)
        #expect(parsed == ref)
        #expect(ref.host == "supermaschine")
        #expect(ref.session == "ipad-1")
        #expect(TabRecovery.make(agent: nil, tmux: nil, remote: ref) { _ in false } == .reconnect(ref))
        #expect(ref.command == "ssh supermaschine -t 'tmux new-session -A -s ipad-1 '\\''cd ~/codeable && claude --dangerously-skip-permissions'\\'''")
        // A name the remote shell would split is quoted.
        #expect(HostSessions.attachRef("a b").arguments.last?.hasPrefix("tmux new-session -A -s 'a b' ") == true)
    }

    /// A tab in tmux on the Mac has a shared name of its own; a host session comes first.
    @Test func localTmuxHasASharedName() {
        var tab = TerminalTab(autoTitle: "t", cwd: "/")
        tab.tmuxSession = TmuxSessionRef(session: "notes")
        #expect(HostSessions.sessions(of: tab, live: [:]) == ["mac:notes"])
        tab.remoteSession = HostSessions.attachRef("old")
        #expect(HostSessions.sessions(of: tab, live: [:]) == ["old", "mac:notes"])
        #expect(HostSessions.sessions(of: tab, live: [tab.id: HostSessions.attachRef("now")]).first == "now")
        tab.tmuxSession = TmuxSessionRef(session: "notes", socketArgs: ["-L", "work"])
        #expect(HostSessions.sessions(of: tab, live: [:]) == ["old"])
    }

    @Test func killArgumentsNameOneExactSession() {
        let args = HostSessions.killArguments("it's", controlPath: "/c/%C")
        #expect(args.contains("BatchMode=yes"))
        #expect(args.dropLast().last == "supermaschine")
        #expect(args.last == TmuxKill.command(session: "it's") + #"; ! tmux has-session -t '=it'\''s' 2>/dev/null"#)
    }

    @Test func listArguments() {
        let args = HostSessions.listArguments(controlPath: "/c/%C")
        #expect(args.contains("BatchMode=yes"))
        #expect(args.contains("ConnectTimeout=5"))
        #expect(args.contains("ControlPath=/c/%C"))
        #expect(args.suffix(2) == ["supermaschine", "tmux list-sessions -F '\(RemoteTmuxSession.format)' || exit; " + HostSessions.namedClaudes])
    }
}
