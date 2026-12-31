import Foundation
import Testing
@testable import SmartTerminalCore

@Suite struct RenameTrackerTests {
    private func rec(_ name: String?, _ source: String? = "user", since: Double = 60_000, id: String = "s") -> ClaudeSessionRecord {
        ClaudeSessionRecord(pid: 1, sessionId: id, cwd: nil, status: "idle", name: name, nameSource: source,
                            startedAt: 1000, nameSince: since)
    }

    @Test func branchAutoNameIsNotARename() {
        var t = RenameTracker()
        _ = t.observe(["a": rec("smart-terminal")])              // the name the tab already has
        // Branching swaps in an auto "… (Branch)" name (still nameSource "user") — must be ignored,
        // or it overwrites the tab's name.
        #expect(t.observe(["a": rec("why does it keep turning off? (Branch)", since: 70_000)]).isEmpty)
    }

    @Test func aRenameIsReportedOnce() {
        var t = RenameTracker()
        #expect(t.observe(["a": rec("x-9f", "derived")]).isEmpty)
        #expect(t.observe(["a": rec("Some title", "auto")]).isEmpty)
        #expect(t.observe(["a": rec("Exec")]) == ["a": "Exec"])
        #expect(t.observe(["a": rec("Exec")]).isEmpty)
        #expect(t.observe(["a": rec("Exec 2", since: 70_000)]) == ["a": "Exec 2"])
    }

    @Test func namesAlreadyThereAreNot() {
        var t = RenameTracker()
        #expect(t.observe(["a": rec("Exec")]).isEmpty)
        // Another session picked with /resume, and one resumed in a new process.
        #expect(t.observe(["a": rec("Other", since: 70_000, id: "s2")]).isEmpty)
        #expect(t.observe(["a": rec("Other", since: 70_000, id: "s2"), "b": rec("Back", since: 1030)]).isEmpty)
        // An older name showing again (two Claudes in one tmux session).
        #expect(t.observe(["a": rec("Older", since: 65_000, id: "s2")]).isEmpty)
    }

    @Test func missingFromOneListingIsNotNew() {
        var t = RenameTracker()
        _ = t.observe(["a": rec("Exec")])
        #expect(t.observe([:]).isEmpty)
        #expect(t.observe(["a": rec("Exec")]).isEmpty)
        // Gone for long (/clear dropped the name): the next name is a rename.
        for _ in 0..<4 { _ = t.observe([:]) }
        #expect(t.observe(["a": rec("New", since: 90_000, id: "s2")]) == ["a": "New"])
    }

    /// The host only lists Claudes with a user-given name, so a first rename is a new key.
    @Test func firstRenameOnTheHost() {
        var t = RenameTracker()
        #expect(t.observe([:]).isEmpty)
        #expect(t.observe(["cto-exec": rec("Exec")]) == ["cto-exec": "Exec"])
    }

    @Test func parsesTheHostsOutput() {
        func line(_ s: String, _ name: String, _ since: Int) -> String {
            "\u{1e}\(s)\t{\"pid\":1,\"sessionId\":\"s\",\"name\":\"\(name)\",\"nameSource\":\"user\",\"nameSince\":\(since)}\n"
        }
        let out = "1794668927\t0\t/home/p\tcto-exec\n" + line("cto-exec", "New", 9) + line("cto-exec", "Old", 5)
            + "\u{1e}broken\t{\n"
        #expect(HostSessions.claudes(in: out).mapValues(\.name) == ["cto-exec": "New"])
        #expect(RemoteTmuxSession.parse(out).map(\.name) == ["cto-exec"])
    }
}
