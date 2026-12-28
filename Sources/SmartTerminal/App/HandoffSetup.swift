import AppKit
import Foundation
import SmartTerminalCore

/// Registers the shared `smart-terminal-mcp` server with each installed agent so it can
/// use command hand-off (propose_command). File-based registrations (omp/agy/codex) are
/// done through `AgentMCPSetup.apply` (backup-guarded, idempotent); Claude is registered
/// via its CLI, run through a login shell so it inherits the user's PATH.
@MainActor
enum HandoffSetup {
    static var mcpBinaryPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/smart-terminal-mcp").path
    }
    static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    static let providers: [AgentProviderID] = [.claude, .codex, .omp, .agy]

    /// Registers every provider, returning a human-readable result per provider.
    static func installAll() -> [(provider: AgentProviderID, result: String)] {
        providers.map { ($0, install($0)) }
    }

    /// Silently registers agy's hand-off (MCP server + statusLine) at launch, so the real-time
    /// per-tab status helper runs without the user opening the menu. Idempotent and
    /// non-destructive: the MCP merge only adds our server, and the statusLine is set only when
    /// absent or already ours (a statusLine the user set is left alone). Errors are ignored — the
    /// manual "Set Up Agent Command Hand-Off…" stays the explicit, user-facing path.
    nonisolated static func autoInstallAgy() {
        let mcp = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/smart-terminal-mcp").path
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        _ = try? AgentMCPSetup.apply(for: .agy, mcpBinaryPath: mcp, home: h)
        _ = try? AgentMCPSetup.applyAgyStatusLine(mcpBinaryPath: mcp, home: h, replaceExisting: false)
    }

    static func install(_ id: AgentProviderID) -> String {
        let name = AgentProviderCatalog.provider(for: id)?.displayName ?? id.rawValue
        var result: String
        do {
            switch try AgentMCPSetup.apply(for: id, mcpBinaryPath: mcpBinaryPath, home: home) {
            case .wrote(let path):
                result = "\(name): hand-off registered → \((path as NSString).abbreviatingWithTildeInPath)"
            case .alreadyPresent(let path):
                result = "\(name): hand-off already set up (\((path as NSString).abbreviatingWithTildeInPath))"
            case .runCommand(let program, let args):
                result = "\(name): " + runCLI(program, args)
            case .unsupported:
                result = "\(name): not supported"
            }
        } catch {
            result = "\(name): hand-off failed — \(error.localizedDescription)"
        }
        // Codex also gets a SessionStart hook for exact per-tab session binding.
        if id == .codex {
            do {
                switch try AgentMCPSetup.applyCodexHook(mcpBinaryPath: mcpBinaryPath, home: home) {
                case .wrote: result += "; session hook added (run /hooks in Codex to trust it)"
                case .alreadyPresent: result += "; session hook already added"
                default: break
                }
            } catch {
                result += "; session hook failed — \(error.localizedDescription)"
            }
        }
        // Antigravity also gets the statusLine observation command (real-time status).
        if id == .agy {
            do {
                switch try AgentMCPSetup.applyAgyStatusLine(mcpBinaryPath: mcpBinaryPath, home: home) {
                case .wrote: result += "; status line enabled"
                case .alreadyPresent: result += "; status line already enabled"
                default: break
                }
            } catch {
                result += "; status line failed — \(error.localizedDescription)"
            }
        }
        return result
    }

    /// Runs a registration CLI through a login shell so GUI-launched Smart Terminal still
    /// finds `claude` on the user's PATH. Returns a short status.
    private static func runCLI(_ program: String, _ args: [String]) -> String {
        let line = ([program] + args).map(AgentSessionRef.shellQuote).joined(separator: " ")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", line]
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        do {
            try p.run(); p.waitUntilExit()
        } catch {
            return "couldn't run `\(program)` — \(error.localizedDescription)"
        }
        if p.terminationStatus == 0 { return "registered via `\(program) mcp add`" }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? "exit \(p.terminationStatus)"
        return "`\(program)` not set up (\(firstLine)) — is it installed and logged in?"
    }
}
