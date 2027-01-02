import AppKit

/// An optional alert sound played when an agent needs you (see AppModel.markAttention). Off by
/// default; turned on, and its sound chosen, in Settings ▸ Agents.
enum AttentionSound {
    static let enabledKey = "agentSoundEnabled"
    static let nameKey = "agentSoundName"
    static let defaultName = "Submarine"

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false }
    static var name: String { UserDefaults.standard.string(forKey: nameKey) ?? defaultName }

    /// macOS's built-in alert sounds (/System/Library/Sounds).
    static let choices = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
                          "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    /// Plays the chosen sound once, whatever `enabled` says — for the Settings preview.
    static func preview(_ soundName: String? = nil) { NSSound(named: soundName ?? name)?.play() }

    /// Plays only when enabled — called when an agent flags that it needs you.
    @MainActor static func play() { if enabled { preview() } }
}
