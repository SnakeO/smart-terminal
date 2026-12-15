#if os(macOS)
import Foundation
import Testing
@testable import SmartTerminalCore

@Suite(.serialized) struct ProcessReaperTests {
    /// A shell with a child, like a tab running Claude. `ignore` makes both ignore
    /// SIGHUP and SIGTERM, like the interactive zsh and the Claude processes that
    /// outlived their closed tabs.
    private func spawnTree(ignore: Bool) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        let traps = ignore ? "trap '' HUP TERM; " : ""
        p.arguments = ["-c", "\(traps)/bin/sleep 60 & wait"]
        try p.run()
        // Wait for the child to appear.
        for _ in 0..<100 where ProcessReaper.tree(of: p.processIdentifier).count < 2 { usleep(20_000) }
        return p
    }

    @Test func treeHasShellAndChild() throws {
        let p = try spawnTree(ignore: false)
        defer { p.terminate() }
        let tree = ProcessReaper.tree(of: p.processIdentifier)
        #expect(tree.count == 2)
        #expect(tree.first?.pid == p.processIdentifier) // parents first
        #expect(tree.allSatisfy(ProcessReaper.isAlive))
    }

    @Test func hangupEndsAnOrdinaryTree() throws {
        let p = try spawnTree(ignore: false)
        let tree = ProcessReaper.tree(of: p.processIdentifier)
        let started = Date()
        ProcessReaper.hangUp(tree, grace: 5, wait: true)
        #expect(!tree.contains(where: ProcessReaper.isAlive))
        #expect(Date().timeIntervalSince(started) < 4) // left on SIGHUP, no SIGKILL wait
    }

    /// The bug: SIGTERM to the shell left everything running.
    @Test func treeIgnoringHangupIsKilledAfterGrace() throws {
        let p = try spawnTree(ignore: true)
        let tree = ProcessReaper.tree(of: p.processIdentifier)
        #expect(tree.count == 2)
        for t in tree { kill(t.pid, SIGTERM) }
        usleep(200_000)
        #expect(tree.allSatisfy(ProcessReaper.isAlive)) // SIGTERM alone does nothing
        ProcessReaper.hangUp(tree, grace: 0.3, wait: true)
        #expect(!tree.contains(where: ProcessReaper.isAlive))
    }

    @Test func recycledPidIsNotSignalled() {
        let me = ProcessReaper.tree(of: getpid()).first!
        let stale = ProcessReaper.Target(pid: me.pid, start: me.start &+ 1)
        #expect(!ProcessReaper.isAlive(stale))
        ProcessReaper.hangUp([stale], grace: 0, wait: true) // must not touch this process
        #expect(ProcessReaper.isAlive(me))
    }
    /// A shell on its own pty (via script(1)) carrying the marker, like a tab's.
    private func spawnMarked(_ value: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        p.arguments = ["-q", "/dev/null", "/bin/sh", "-c", "/bin/sleep 60; true"]
        p.environment = ["ST_TEST_MARK": value, "PATH": "/usr/bin:/bin"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        for _ in 0..<100 where ProcessReaper.tree(of: p.processIdentifier).count < 3 { usleep(20_000) }
        return p
    }

    @Test func findsLeftoversByMarkerAndSparesLiveTabs() throws {
        let mark = UUID().uuidString
        let p = try spawnMarked(mark)
        defer { ProcessReaper.hangUp(ProcessReaper.tree(of: p.processIdentifier), grace: 0.2, wait: true) }
        let tree = ProcessReaper.tree(of: p.processIdentifier)
        let shell = try #require(tree.dropFirst().first).pid // script(1)'s child (macOS /bin/sh runs as bash)
        // script(1) itself has no tty, so the shell is the leftover's root.
        let found = ProcessReaper.leftovers(marker: ("ST_TEST_MARK", mark), liveShells: [])
        #expect(found.first?.pid == shell)
        #expect(Set(found.map(\.pid)) == Set(ProcessReaper.tree(of: shell).map(\.pid)))
        // The shell of an open tab and what runs in it are not leftovers.
        #expect(ProcessReaper.leftovers(marker: ("ST_TEST_MARK", mark), liveShells: [shell]).isEmpty)
        // Another instance's marker doesn't match.
        #expect(ProcessReaper.leftovers(marker: ("ST_TEST_MARK", "other"), liveShells: []).isEmpty)
    }
}
#endif
