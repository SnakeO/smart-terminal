import Darwin
import Foundation

/// Runs one interpreter-CLI invocation with posix_spawn/waitpid (not Process — the repo hit
/// cooperative-pool hangs with that). Two-phase so the process can be spawned the moment listening
/// starts (hiding launch latency): `start` spawns with stdin held open, `feed` writes the request
/// and closes stdin, `result` reads stdout with a timeout that kills the child.
final class InterpreterProcess: @unchecked Sendable {
    enum Failure: Error, Equatable { case launchFailed, timedOut }

    private var pid: pid_t = -1
    private var stdinFD: Int32 = -1
    private var stdoutFD: Int32 = -1

    /// Spawn now; stdin stays open until `feed`. Returns false if it couldn't start.
    func start(executable: String, args: [String], env: [String: String]) -> Bool {
        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0]
        guard pipe(&inPipe) == 0 else { return false }
        guard pipe(&outPipe) == 0 else { close(inPipe[0]); close(inPipe[1]); return false }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addclose(&actions, inPipe[1])
        posix_spawn_file_actions_addclose(&actions, outPipe[0])
        posix_spawn_file_actions_addclose(&actions, inPipe[0])
        posix_spawn_file_actions_addclose(&actions, outPipe[1])

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + args).map { strdup($0) } + [nil]
        defer { for a in argv where a != nil { free(a) } }
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for e in envp where e != nil { free(e) } }

        var childPID: pid_t = 0
        let rc = posix_spawn(&childPID, executable, &actions, nil, argv, envp)
        close(inPipe[0]); close(outPipe[1])   // the child's ends
        guard rc == 0 else { close(inPipe[1]); close(outPipe[0]); return false }
        pid = childPID; stdinFD = inPipe[1]; stdoutFD = outPipe[0]
        return true
    }

    /// Write the request and close stdin so the CLI runs.
    func feed(_ data: Data) {
        guard stdinFD >= 0 else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var off = 0
            while off < raw.count {
                let n = write(stdinFD, base + off, raw.count - off)
                if n <= 0 { break }
                off += n
            }
        }
        close(stdinFD); stdinFD = -1
    }

    /// Await stdout, killing the child after `timeout`.
    func result(timeout: TimeInterval) async throws -> String {
        let outFD = stdoutFD, childPID = pid
        return try await withCheckedThrowingContinuation { cont in
            let lock = NSLock(); var done = false
            func finish(_ r: Result<String, Error>) {
                lock.lock(); let first = !done; done = true; lock.unlock()
                if first { cont.resume(with: r) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if childPID > 0 { kill(childPID, SIGKILL) }
                finish(.failure(Failure.timedOut))
            }
            DispatchQueue.global().async {
                var data = Data(); var buf = [UInt8](repeating: 0, count: 8192)
                while true {
                    let n = read(outFD, &buf, buf.count)
                    if n <= 0 { break }
                    data.append(contentsOf: buf[0 ..< n])
                    if data.count > 1_000_000 { break }
                }
                var status: Int32 = 0
                while waitpid(childPID, &status, 0) < 0, errno == EINTR {}
                finish(.success(String(decoding: data, as: UTF8.self)))
            }
        }
    }

    func cancel() {
        if pid > 0 { kill(pid, SIGKILL) }
        if stdinFD >= 0 { close(stdinFD); stdinFD = -1 }
        if stdoutFD >= 0 { close(stdoutFD); stdoutFD = -1 }
    }
}
