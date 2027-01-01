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

/// The modifier whose double-tap-and-hold starts push-to-talk. Only its key codes and labels live
/// here (Core stays AppKit-free); the monitor maps the case to an NSEvent flag.
public enum PushToTalkModifier: String, Codable, CaseIterable, Sendable {
    case control, option, command, shift

    public var title: String {
        switch self {
        case .control: return "Control"
        case .option: return "Option"
        case .command: return "Command"
        case .shift: return "Shift"
        }
    }

    public var symbol: String {
        switch self {
        case .control: return "\u{2303}"
        case .option: return "\u{2325}"
        case .command: return "\u{2318}"
        case .shift: return "\u{21E7}"
        }
    }

    /// Left- and right-hand key codes for this modifier.
    public var keyCodes: [UInt16] {
        switch self {
        case .control: return [59, 62]
        case .option: return [58, 61]
        case .command: return [55, 54]
        case .shift: return [56, 60]
        }
    }
}

public struct VoiceSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var pushToTalkModifier: PushToTalkModifier = .control
    public var preset: InterpreterPreset = .claude
    public var executable = InterpreterPreset.claude.defaultExecutable
    public var arguments: [String] = InterpreterPreset.claude.defaultArguments
    public var localeID: String? = nil
    public var onDeviceOnly = true
    public var includeRecentContext = true
    public var timeoutSeconds = 30

    public init() {}

    /// Tolerant decoding: a key missing from an older persisted blob falls back to its default, so
    /// adding a field never wipes the user's saved voice settings. (encode stays synthesized.)
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = VoiceSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decode(T.self, forKey: key)) ?? fallback }
        enabled = value(.enabled, base.enabled)
        pushToTalkModifier = value(.pushToTalkModifier, base.pushToTalkModifier)
        preset = value(.preset, base.preset)
        executable = value(.executable, base.executable)
        arguments = value(.arguments, base.arguments)
        localeID = value(.localeID, base.localeID)
        onDeviceOnly = value(.onDeviceOnly, base.onDeviceOnly)
        includeRecentContext = value(.includeRecentContext, base.includeRecentContext)
        timeoutSeconds = value(.timeoutSeconds, base.timeoutSeconds)
    }

    /// Applies a preset's defaults (executable + arguments), keeping the rest.
    public mutating func applyPreset(_ preset: InterpreterPreset) {
        self.preset = preset
        if preset != .custom {
            executable = preset.defaultExecutable
            arguments = preset.defaultArguments
        }
    }
}
