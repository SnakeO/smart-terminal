import Foundation
import Observation
import SmartTerminalCore

/// The user's chosen group-marker style for the All Sessions list, persisted. Read during a
/// SwiftUI body so changing it re-lays every window's list live.
@MainActor @Observable final class GroupMarkerStore {
    static let shared = GroupMarkerStore()

    var style: GroupMarkerStyle {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: GroupMarkerStyle.defaultsKey) }
    }

    private init() {
        style = (UserDefaults.standard.string(forKey: GroupMarkerStyle.defaultsKey).flatMap(GroupMarkerStyle.init)) ?? .bar
    }
}
