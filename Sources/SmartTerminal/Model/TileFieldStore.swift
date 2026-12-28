import Foundation
import Observation
import SmartTerminalCore

/// Which fields every sidebar tile shows, globally. Persisted; read during a SwiftUI body so the
/// list rebuilds live as the user toggles.
@MainActor @Observable final class TileFieldStore {
    static let shared = TileFieldStore()

    var enabled: Set<TileField> {
        didSet { UserDefaults.standard.set(enabled.map(\.rawValue), forKey: TileField.defaultsKey) }
    }

    private init() {
        if let raw = UserDefaults.standard.array(forKey: TileField.defaultsKey) as? [String] {
            enabled = Set(raw.compactMap(TileField.init))
        } else {
            enabled = Set(TileField.defaults)
        }
    }

    func isOn(_ f: TileField) -> Bool { enabled.contains(f) }
    func set(_ f: TileField, _ on: Bool) { if on { enabled.insert(f) } else { enabled.remove(f) } }
    func setAll(_ fields: [TileField]) { enabled = Set(fields) }
}
