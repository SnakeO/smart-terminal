import Foundation
import SmartTerminalCore

/// Picks the agent provider for a tab's foreground process group and routes to that
/// provider's watcher. Claude is tried first through the existing `ClaudeWatcher` with
/// its original arguments, so Claude behavior is unchanged; other providers are additive.
@MainActor
final class AgentWatcherCoordinator {
    private let claude = ClaudeWatcher()
    private let omp = OmpWatcher()
    private let codex = CodexWatcher()
    private let agy = AgyWatcher()

    /// The process and provider behind the last non-nil snapshot (for persistence/resume).
    private(set) var pid: pid_t = 0
    private(set) var arguments: [String] = []
    private(set) var providerID: AgentProviderID = .claude

    var onRename: ((String) -> Void)? {
        didSet { claude.onRename = onRename; omp.onRename = onRename; codex.onRename = onRename; agy.onRename = onRename }
    }

    func update(foregroundPGID: pid_t?, terminalTitle: String?, titleNeedsRecord: Bool, tty: String?, tabID: UUID) -> AgentSnapshot? {
        // Claude first — unchanged path.
        if let snap = claude.update(foregroundPGID: foregroundPGID, terminalTitle: terminalTitle,
                                    titleNeedsRecord: titleNeedsRecord) {
            pid = claude.pid; arguments = claude.arguments; providerID = .claude
            omp.reset(); codex.reset(); agy.reset()
            return snap
        }
        // Exactly one non-Claude provider runs in a tab. Route to the one whose process is
        // present; reset only the others, so a watcher still binding (agy reads async) is
        // not wiped between polls.
        if let pgid = foregroundPGID {
            if let found = Self.find(OhMyPiProvider(), inGroup: pgid) {
                codex.reset(); agy.reset()
                return route(.omp, found) { omp.update(pid: found.pid, info: found.info, terminalTitle: terminalTitle, tty: tty) }
            }
            if let found = Self.find(CodexProvider(), inGroup: pgid) {
                omp.reset(); agy.reset()
                return route(.codex, found) { codex.update(pid: found.pid, info: found.info, tabID: tabID) }
            }
            if let found = Self.find(AntigravityProvider(), inGroup: pgid) {
                omp.reset(); codex.reset()
                return route(.agy, found) { agy.update(pid: found.pid, info: found.info, tabID: tabID) }
            }
        }
        omp.reset(); codex.reset(); agy.reset()
        pid = 0; arguments = []; providerID = .claude
        return nil
    }

    private func route(_ id: AgentProviderID, _ found: (pid: pid_t, info: AgentProcessInfo),
                       _ observe: () -> AgentSnapshot?) -> AgentSnapshot? {
        let snap = observe()
        // The agent is present even when its watcher is still binding (snap == nil).
        pid = found.pid; arguments = found.info.arguments; providerID = id
        return snap
    }

    /// The first process in the group (leader or a same-group child) that `provider` claims.
    static func find(_ provider: some AgentProviderSpec, inGroup pgid: pid_t) -> (pid: pid_t, info: AgentProcessInfo)? {
        for p in [pgid] + ProcessInspector.children(of: pgid) {
            let info = AgentProcessInfo(pid: p, comm: ProcessInspector.name(of: p),
                                        arguments: ProcessInspector.arguments(of: p) ?? [],
                                        cwd: ProcessInspector.cwd(of: p))
            if provider.claims(info) { return (p, info) }
        }
        return nil
    }
}
