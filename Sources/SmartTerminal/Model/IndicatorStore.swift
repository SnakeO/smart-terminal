import Foundation
import Observation
import SmartTerminalCore

/// The user's chosen selection + needs-attention indicator styles, persisted. The tiles read it
/// during a SwiftUI body, so changing it recolors every window live.
@MainActor @Observable final class IndicatorStore {
    static let shared = IndicatorStore()

    var selection: SelectionStyle {
        didSet { UserDefaults.standard.set(selection.rawValue, forKey: Self.selKey) }
    }
    var attention: AttentionStyle {
        didSet { UserDefaults.standard.set(attention.rawValue, forKey: Self.atnKey) }
    }

    private static let selKey = "selectionStyle"
    private static let atnKey = "attentionStyle"

    private init() {
        selection = (UserDefaults.standard.string(forKey: Self.selKey).flatMap(SelectionStyle.init)) ?? .whiteBorder
        attention = (UserDefaults.standard.string(forKey: Self.atnKey).flatMap(AttentionStyle.init)) ?? .pulsingBorder
    }
}
