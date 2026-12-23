import Foundation
import Observation
import SmartTerminalCore

/// supermaschine's tmux sessions, most recently active first. Refreshed by whoever
/// shows them (the columns layout polls while on screen), off the main thread; a host
/// that can't be reached just lists nothing.
@MainActor
@Observable
final class HostSessionStore {
    private(set) var sessions: [RemoteTmuxSession] = []
    /// The last listing failed (no network, Tailscale down, the key not there).
    private(set) var unreachable = false
    /// `/rename` in a Claude on the host: its tmux session and the new name.
    @ObservationIgnored var onRename: ((_ session: String, _ name: String) -> Void)?
    @ObservationIgnored private var renames = RenameTracker()
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var lastAsked = Date.distantPast

    /// Lists the host's sessions again. Every window's columns poll, so calls closer
    /// together than 8 seconds are dropped unless `force`d.
    func refresh(force: Bool = false) {
        guard !inFlight, force || Date().timeIntervalSince(lastAsked) > 8, let ssh = Shell.which("ssh") else { return }
        inFlight = true
        lastAsked = Date()
        let args = HostSessions.listArguments(controlPath: Self.controlPath())
        Shell.queue.async {
            let output = Shell.run(ssh, args, timeout: 10)
            let listed = output.map(RemoteTmuxSession.parse)
            let claudes = output.map(HostSessions.claudes)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.received(listed)
                    guard let claudes else { return }
                    for (session, name) in self.renames.observe(claudes) { self.onRename?(session, name) }
                }
            }
        }
    }

    /// Ends a session on the host and whatever runs in it; false when it's still there
    /// or the host didn't answer.
    func kill(_ name: String, done: @escaping @MainActor (Bool) -> Void) {
        guard let ssh = Shell.which("ssh") else { return done(false) }
        let args = HostSessions.killArguments(name, controlPath: Self.controlPath())
        Shell.queue.async {
            let ok = Shell.run(ssh, args, timeout: 15) != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if ok { self.sessions.removeAll { $0.name == name } }
                    self.refresh(force: true)
                    done(ok)
                }
            }
        }
    }

    private func received(_ listed: [RemoteTmuxSession]?) {
        inFlight = false
        let now = (listed ?? []).sorted { $0.activity > $1.activity }
        if now != sessions { sessions = now }
        if unreachable != (listed == nil) { unreachable = listed == nil }
    }

    /// The shared connection's socket. Under 104 bytes (the limit for a socket's
    /// path), and its folder must exist before ssh can create it.
    private nonisolated static func controlPath() -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/cm").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir + "/smartterminal-%C"
    }
}
