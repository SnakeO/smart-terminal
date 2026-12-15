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
            // SIGKILL lands asynchronously: give the kernel a moment so the caller
            // (app quit) really leaves nothing behind.
            let killDeadline = Date().addingTimeInterval(0.5)
            while Date() < killDeadline, live.contains(where: isAlive) { usleep(10_000) }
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
    // MARK: - Leftovers

    /// Processes that came from a tab that is gone: they carry `marker` in their
    /// environment (each shell the app starts gets the instance's gate path), still
    /// have a controlling terminal, are not in a live tab's session and not under tmux.
    /// Daemons a tab started (tmux server, ssh ControlMaster, Claude's daemon) have
    /// no terminal and are left out, as is everything inside tmux. Returns whole
    /// trees, parents first.
    public static func leftovers(marker: (key: String, value: String), liveShells: Set<pid_t>) -> [Target] {
        let me = getpid()
        var found = Set<pid_t>()
        // A tab's shell leads its own session (the pty), so everything from that tab
        // shares its session id, even helpers that detached from their parent (a zsh
        // theme's gitstatusd). Matching on session, not ancestry, keeps those.
        func underTmux(_ pid: pid_t) -> Bool {
            var p = pid, hops = 0
            while p > 1, hops < 64 {
                if name(of: p) == "tmux" { return true }
                p = info(of: p)?.ppid ?? 0
                hops += 1
            }
            return false
        }
        for pid in allPids() where pid != me && pid > 1 {
            let sid = getsid(pid)
            guard !liveShells.contains(sid > 0 ? sid : pid), !liveShells.contains(pid),
                  let i = info(of: pid), i.hasTTY, i.status != UInt32(SZOMB),
                  environment(of: pid)?[marker.key] == marker.value,
                  !underTmux(pid), !(sid > 0 && underTmux(sid)) else { continue }
            found.insert(pid)
        }
        let roots = found.filter { info(of: $0).map { !found.contains($0.ppid) } ?? false }
        var seen = Set<pid_t>()
        return roots.sorted().flatMap(tree).filter { seen.insert($0.pid).inserted }
    }

    static func allPids() -> [pid_t] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return got > 0 ? Array(pids.prefix(Int(got))).filter { $0 > 0 } : []
    }

    struct Info { let ppid: pid_t; let hasTTY: Bool; let status: UInt32 }

    static func info(of pid: pid_t) -> Info? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
        return Info(ppid: pid_t(bsd.pbi_ppid), hasTTY: bsd.e_tdev != UInt32(bitPattern: -1) && bsd.e_tdev != 0,
                    status: bsd.pbi_status)
    }

    public static func name(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// A process's environment, from KERN_PROCARGS2 (same user only).
    static func environment(of pid: pid_t) -> [String: String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }  // exec path
        while i < size, buf[i] == 0 { i += 1 }  // padding
        var skipped: Int32 = 0
        while skipped < argc, i < size {        // argv
            while i < size, buf[i] != 0 { i += 1 }
            i += 1; skipped += 1
        }
        var env: [String: String] = [:]
        while i < size, buf[i] != 0 {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            let pair = String(decoding: buf[start..<i], as: UTF8.self)
            if let eq = pair.firstIndex(of: "=") { env[String(pair[..<eq])] = String(pair[pair.index(after: eq)...]) }
            i += 1
        }
        return env
    }
}
#endif
