#if os(macOS)
import Darwin
import Foundation

/// Ends everything a tab started when the tab goes away.
///
/// SIGTERM to the login shell is not enough: an interactive zsh ignores it, so the
/// shell, and whatever runs in it (Claude, ssh, tmux clients), lived on with no tab,
/// and the pty stayed open with them. Instead the whole process tree under the
/// shell gets SIGHUP, as a closing Terminal.app window does, and SIGKILL after a
/// grace period for anything that ignores the hangup.
///
/// Daemons a tab started (a tmux server, Claude's background daemon) have been
/// reparented to launchd and are not in the tree, so they survive, as they should.
public enum ProcessReaper {
    /// A process, pinned by its start time so a recycled pid is never signalled.
    public struct Target: Hashable, Sendable {
        public let pid: pid_t
        public let start: UInt64
    }

    /// `root` and all its descendants, parents first.
    public static func tree(of root: pid_t) -> [Target] {
        guard root > 1 else { return [] }
        var result: [Target] = []
        var queue = [root]
        var seen = Set<pid_t>()
        while let pid = queue.first {
            queue.removeFirst()
            guard seen.insert(pid).inserted, let start = startTime(of: pid) else { continue }
            result.append(Target(pid: pid, start: start))
            queue += children(of: pid)
        }
        return result
    }

    /// Still the same process (not exited, pid not reused).
    public static func isAlive(_ t: Target) -> Bool {
        guard let start = startTime(of: t.pid), start == t.start else { return false }
        // An exited child nobody reaped yet is a zombie: gone for our purposes.
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(t.pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_status != UInt32(SZOMB)
    }

    /// SIGHUP (plus SIGCONT, so stopped jobs see it) to every target, then SIGKILL to
    /// any still alive after `grace`. With `wait`, blocks until done (app quit);
    /// otherwise the SIGKILL pass runs later on a background queue.
    public static func hangUp(_ targets: [Target], grace: TimeInterval, wait: Bool) {
        let live = targets.filter(isAlive)
        guard !live.isEmpty else { return }
        for t in live {
            kill(t.pid, SIGHUP)
            kill(t.pid, SIGCONT)
        }
        let finish = { @Sendable in
            for t in live where isAlive(t) { kill(t.pid, SIGKILL) }
        }
        if wait {
            let deadline = Date().addingTimeInterval(grace)
            while Date() < deadline, live.contains(where: isAlive) { usleep(50_000) }
            finish()
        } else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace, execute: finish)
        }
    }

    static func startTime(of pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    static func children(of pid: pid_t) -> [pid_t] {
        let count = proc_listchildpids(pid, nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 16)
        let n = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        return Array(pids.prefix(Int(n))).filter { $0 > 0 }
    }
}
#endif
