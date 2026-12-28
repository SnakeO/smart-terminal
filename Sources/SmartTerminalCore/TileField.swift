import Foundation

/// A row a sidebar session tile can show. The user picks which are on (global), see TileFieldStore.
public enum TileField: String, CaseIterable, Codable, Sendable {
    case icon, name, folder, agentKind, branch, counts, prompt, status, tokens, sessionID

    public var title: String {
        switch self {
        case .icon:      return "Status icon"
        case .name:      return "Session name"
        case .folder:    return "Folder"
        case .agentKind: return "Agent kind"
        case .branch:    return "Git branch"
        case .counts:    return "Changed files"
        case .prompt:    return "Last prompt"
        case .status:    return "Status line"
        case .tokens:    return "Token usage"
        case .sessionID: return "Session id"
        }
    }

    public var blurb: String {
        switch self {
        case .icon:      return "The working / idle / needs-you indicator"
        case .name:      return "Your rename, else the agent's title"
        case .folder:    return "The working directory's name"
        case .agentKind: return "claude · omp · agy · codex"
        case .branch:    return "Current git branch"
        case .counts:    return "+added −deleted ?untracked"
        case .prompt:    return "What you last sent, or what it waits on"
        case .status:    return "Working / idle / waiting"
        case .tokens:    return "Context tokens used"
        case .sessionID: return "The agent's conversation id"
        }
    }

    /// Shown out of the box.
    public static let defaults: [TileField] = [.icon, .name, .folder, .branch, .counts, .prompt]
    public static let defaultsKey = "tileFields"
}
