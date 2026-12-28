import Foundation
import Observation

/// Groups the user has hidden from the All Sessions list (a quick per-group visibility toggle in
/// the sidebar). Local to this Mac and read during a SwiftUI body, so toggling re-filters the list
/// live. The group itself still exists — selecting it still shows its sessions.
@MainActor @Observable final class HiddenGroupsStore {
    static let shared = HiddenGroupsStore()

    var hidden: Set<UUID> {
        didSet { UserDefaults.standard.set(hidden.map(\.uuidString), forKey: Self.key) }
    }

    private static let key = "hiddenFromAllSessions"

    private init() {
        let ids = (UserDefaults.standard.array(forKey: Self.key) as? [String]) ?? []
        hidden = Set(ids.compactMap(UUID.init(uuidString:)))
    }

    func isHidden(_ id: UUID) -> Bool { hidden.contains(id) }

    func toggle(_ id: UUID) {
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
    }
}
