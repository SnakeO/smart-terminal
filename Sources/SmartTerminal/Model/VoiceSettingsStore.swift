import Foundation
import Observation
import SmartTerminalCore

/// Persists the voice-dictation settings (local to this Mac), following the ShortcutStore pattern:
/// a versioned UserDefaults key holding the encoded struct. Tolerant decoding falls back to defaults.
@MainActor @Observable final class VoiceSettingsStore {
    static let shared = VoiceSettingsStore()
    private static let key = "voiceDictation.v1"

    private(set) var settings: VoiceSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(VoiceSettings.self, from: data) {
            settings = decoded
        } else {
            settings = VoiceSettings()
        }
    }

    func update(_ change: (inout VoiceSettings) -> Void) {
        var copy = settings
        change(&copy)
        settings = copy
    }
}
