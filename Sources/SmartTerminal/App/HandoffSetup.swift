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

    static func install(_ id: AgentProviderID) -> String {
        let name = AgentProviderCatalog.provider(for: id)?.displayName ?? id.rawValue
        do {
            switch try AgentMCPSetup.apply(for: id, mcpBinaryPath: mcpBinaryPath, home: home) {
            case .wrote(let path):
                return "\(name): registered → \((path as NSString).abbreviatingWithTildeInPath)"
            case .alreadyPresent(let path):
                return "\(name): already set up (\((path as NSString).abbreviatingWithTildeInPath))"
            case .runCommand(let program, let args):
                return "\(name): " + runCLI(program, args)
            case .unsupported:
                return "\(name): not supported"
            }
        } catch {
            return "\(name): failed — \(error.localizedDescription)"
        }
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
