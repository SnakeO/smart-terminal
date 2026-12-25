import Foundation
import SmartTerminalCore

/// Picks the agent provider for a tab's foreground process group and routes to that
/// provider's watcher. Claude is tried first through the existing `ClaudeWatcher` with
/// its original arguments, so Claude behavior is unchanged; other providers are additive.
@MainActor
final class AgentWatcherCoordinator {
    private let claude = ClaudeWatcher()
    private let omp = OmpWatcher()

    /// The process and provider behind the last non-nil snapshot (for persistence/resume).
    private(set) var pid: pid_t = 0
    private(set) var arguments: [String] = []
    private(set) var providerID: AgentProviderID = .claude

    var onRename: ((String) -> Void)? {
        didSet { claude.onRename = onRename; omp.onRename = onRename }
    }

    func update(foregroundPGID: pid_t?, terminalTitle: String?, titleNeedsRecord: Bool, tty: String?) -> AgentSnapshot? {
        // Claude first — unchanged path.
        if let snap = claude.update(foregroundPGID: foregroundPGID, terminalTitle: terminalTitle,
                                    titleNeedsRecord: titleNeedsRecord) {
            pid = claude.pid; arguments = claude.arguments; providerID = .claude
            return snap
        }
        // oh-my-pi: find its process in the group by argv, then observe it.
        if let pgid = foregroundPGID, let found = Self.find(OhMyPiProvider(), inGroup: pgid) {
            if let snap = omp.update(pid: found.pid, info: found.info, terminalTitle: terminalTitle, tty: tty) {
                pid = found.pid; arguments = found.info.arguments; providerID = .omp
                return snap
            }
        } else {
            omp.reset()
        }
        pid = 0; arguments = []; providerID = .claude
        return nil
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
