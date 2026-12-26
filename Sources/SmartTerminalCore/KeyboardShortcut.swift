import Foundation

/// A rebindable keyboard shortcut: a key plus modifier flags. Modifier bits match
/// `NSEvent.ModifierFlags` raw values so the app can bridge without translation, but this
/// type stays AppKit-free (and testable).
public struct KeyCombo: Codable, Equatable, Sendable {
    /// The `keyEquivalent` character (lowercased letters; "\t" Tab, "\r" Return, " " Space).
    public var key: String
    /// `NSEvent.ModifierFlags` raw value, limited to the four below.
    public var modifiers: UInt

    public init(key: String, modifiers: UInt) { self.key = key; self.modifiers = modifiers }

    public static let command: UInt = 1 << 20
    public static let shift: UInt = 1 << 17
    public static let option: UInt = 1 << 19
    public static let control: UInt = 1 << 18
    /// The bits we persist and compare; everything else (caps lock, fn, numeric pad) is ignored.
    public static let mask: UInt = command | shift | option | control

    public func has(_ flag: UInt) -> Bool { modifiers & flag != 0 }
    public var isEmpty: Bool { key.isEmpty }

    /// The symbol for one key, e.g. "⇥" for Tab or "]" as itself.
    public static func keyLabel(_ key: String) -> String {
        switch key {
        case "\t": return "⇥"
        case "\r", "\n": return "↩"
        case " ": return "Space"
        case "\u{1b}": return "⎋"
        case "\u{7f}": return "⌫"
        default: return key.count == 1 ? key.uppercased() : key
        }
    }

    /// Key caps in display order, e.g. ["⌘", "⇧", "]"] — modifiers first, then the key.
    public var displayCaps: [String] {
        var caps: [String] = []
        if has(Self.control) { caps.append("⌃") }
        if has(Self.option) { caps.append("⌥") }
        if has(Self.shift) { caps.append("⇧") }
        if has(Self.command) { caps.append("⌘") }
        if !key.isEmpty { caps.append(Self.keyLabel(key)) }
        return caps
    }

    /// One string, e.g. "⌘⇧]".
    public var display: String { displayCaps.joined() }
}

/// The actions whose shortcut the user can rebind. Extend freely — the settings pane and the
/// menu both iterate these.
public enum ShortcutAction: String, CaseIterable, Codable, Sendable {
    case nextTab
    case previousTab

    public var title: String {
        switch self {
        case .nextTab: return "Next tab"
        case .previousTab: return "Previous tab"
        }
    }

    public var defaultCombo: KeyCombo {
        switch self {
        case .nextTab: return KeyCombo(key: "]", modifiers: KeyCombo.command | KeyCombo.shift)
        case .previousTab: return KeyCombo(key: "[", modifiers: KeyCombo.command | KeyCombo.shift)
        }
    }
}
