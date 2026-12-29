import AppKit

/// An optional alert sound played when an agent needs you (see AppModel.markAttention). Off by
/// default; turned on, and its sound chosen, in Settings ▸ Agents.
enum AttentionSound {
    static let enabledKey = "agentSoundEnabled"
    static let nameKey = "agentSoundName"
    static let defaultName = "Submarine"

    static let repeatKey = "agentSoundRepeat"

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? false }
    static var name: String { UserDefaults.standard.string(forKey: nameKey) ?? defaultName }
    /// Times to play per alert; 0 means loop until the tile is opened.
    static var repeatCount: Int { UserDefaults.standard.object(forKey: repeatKey) as? Int ?? 1 }

    /// macOS's built-in alert sounds (/System/Library/Sounds).
    static let choices = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
                          "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    /// Plays the chosen sound once, whatever `enabled` says — for the Settings preview.
    static func preview(_ soundName: String? = nil) { NSSound(named: soundName ?? name)?.play() }

}

/// Plays the attention sound when an agent needs you, repeating it per AttentionSound.repeatCount,
/// and silencing a tab's loop as soon as the user opens that tile (or when its count runs out).
@MainActor final class AttentionSoundPlayer {
    static let shared = AttentionSoundPlayer()
    private var timers: [UUID: Timer] = [:]
    private var left: [UUID: Int] = [:]
    private let interval: TimeInterval = 2.0

    func start(for tabID: UUID) {
        guard AttentionSound.enabled else { return }
        stop(for: tabID)
        AttentionSound.preview()                     // the first play, now
        let count = AttentionSound.repeatCount        // 0 => loop until the tile is opened
        let remaining = count <= 0 ? Int.max : count - 1
        guard remaining > 0 else { return }
        left[tabID] = remaining
        timers[tabID] = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.timers[tabID] != nil else { return }  // stop() invalidated it
                AttentionSound.preview()
                let r = (self.left[tabID] ?? 1) - 1
                if r <= 0 { self.stop(for: tabID) } else { self.left[tabID] = r }
            }
        }
    }

    /// Clicking/opening the tile, or clearing its indicators, silences its alert at once.
    func stop(for tabID: UUID) {
        timers[tabID]?.invalidate(); timers[tabID] = nil; left[tabID] = nil
    }
}
