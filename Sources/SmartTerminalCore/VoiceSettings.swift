import Foundation

/// Which CLI interprets the dictated transcript. The executable + arguments are configuration; the
/// transcript and context never touch the command line — they go in on stdin.
public enum InterpreterPreset: String, Codable, CaseIterable, Sendable {
    case claude, codex, omp, agy, custom

    public var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "OpenAI Codex"
        case .omp: return "oh-my-pi"
        case .agy: return "Antigravity"
        case .custom: return "Custom"
        }
    }

    public var defaultExecutable: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .omp: return "omp"
        case .agy: return "agy"
        case .custom: return ""
        }
    }

    /// Starting non-interactive flags. These are editable in Settings; the prompt goes in on stdin.
    public var defaultArguments: [String] {
        switch self {
        case .claude: return ["-p"]
        case .codex: return ["exec", "-"]
        case .omp: return ["-p"]
        case .agy: return ["-p"]
        case .custom: return []
        }
    }
}

public struct VoiceSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var preset: InterpreterPreset = .claude
    public var executable = InterpreterPreset.claude.defaultExecutable
    public var arguments: [String] = InterpreterPreset.claude.defaultArguments
    public var localeID: String? = nil
    public var onDeviceOnly = true
    public var includeRecentContext = true
    public var timeoutSeconds = 30

    public init() {}

    /// Applies a preset's defaults (executable + arguments), keeping the rest.
    public mutating func applyPreset(_ preset: InterpreterPreset) {
        self.preset = preset
        if preset != .custom {
            executable = preset.defaultExecutable
            arguments = preset.defaultArguments
        }
    }
}
