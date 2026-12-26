import AppKit
import Observation
import SmartTerminalCore

/// User overrides for rebindable keyboard shortcuts, persisted in UserDefaults. The menu reads
/// combos from here; the settings recorder writes them. A change posts `didChange` so the menu
/// can be rebuilt.
@MainActor @Observable final class ShortcutStore {
    static let shared = ShortcutStore()
    static let didChange = Notification.Name("ShortcutStoreDidChange")

    private var overrides: [ShortcutAction: KeyCombo] = [:]
    private let defaultsKey = "keyboardShortcutOverrides"

    private init() { load() }

    func combo(_ action: ShortcutAction) -> KeyCombo { overrides[action] ?? action.defaultCombo }
    func isCustom(_ action: ShortcutAction) -> Bool { overrides[action] != nil }

    /// `NSEvent.ModifierFlags` for a combo (bridging the raw bits).
    func modifierFlags(_ action: ShortcutAction) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: combo(action).modifiers)
    }

    func set(_ combo: KeyCombo, for action: ShortcutAction) {
        // Storing the default as an override is pointless; drop it so "custom" reads false.
        if combo == action.defaultCombo { overrides[action] = nil } else { overrides[action] = combo }
        save()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func reset(_ action: ShortcutAction) {
        guard overrides[action] != nil else { return }
        overrides[action] = nil
        save()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let dict = try? JSONDecoder().decode([String: KeyCombo].self, from: data) else { return }
        for (k, v) in dict where ShortcutAction(rawValue: k) != nil { overrides[ShortcutAction(rawValue: k)!] = v }
    }

    private func save() {
        let dict = Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(dict) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }
}
