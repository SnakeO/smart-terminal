import AppKit
import Observation
import SwiftUI
import SmartTerminalCore

/// One of the selectable twelve-color palettes a tab/group slot resolves through.
enum TabColorSet: String, CaseIterable, Sendable {
    case vivid, pastel, neon, earth, jewel

    var displayName: String {
        switch self {
        case .vivid: return "Vivid"; case .pastel: return "Pastel"; case .neon: return "Neon"
        case .earth: return "Earth"; case .jewel: return "Jewel"
        }
    }
    var blurb: String {
        switch self {
        case .vivid: return "Bright & saturated"; case .pastel: return "Soft & light"
        case .neon: return "Electric on dark"; case .earth: return "Warm & muted"
        case .jewel: return "Deep & rich"
        }
    }
    /// Twelve colors, slots 1–12, in hue order (red → pink).
    var colors: [UInt32] {
        switch self {
        case .vivid:  return [0xFF5C5C,0xFF9F43,0xFFD93D,0xA0E548,0x2FD98A,0x1EC7C7,0x35C4F0,0x4C9AFF,0x6C7BFF,0xA66BFF,0xE86BE8,0xFF6FA8]
        case .pastel: return [0xF2A3A3,0xF6CBA0,0xF5E6A8,0xCDE8A6,0xA8E3C4,0xA6DFDF,0xA9D7F0,0xAEC6F2,0xBBBEF0,0xD0B6EC,0xECB6EC,0xF4B8CE]
        case .neon:   return [0xFF3B6B,0xFF7A1A,0xFFE135,0xB6FF3B,0x39FF88,0x1EFFE0,0x2EE6FF,0x3B8CFF,0x6B5BFF,0xB64DFF,0xFF4DCB,0xFF2E88]
        case .earth:  return [0xC96A5B,0xD08C4E,0xCBB06A,0x9CA86A,0x6FA37A,0x5E9B96,0x6B93A8,0x6E85B0,0x8277A6,0xA3789B,0xB5748A,0xA86F6A]
        case .jewel:  return [0xC13B45,0xC77A2E,0xCDA82B,0x7E9A34,0x1F9A64,0x1C8686,0x2E88B0,0x335FB8,0x4F44A8,0x7442A8,0xA83F90,0xB23F66]
        }
    }
}

/// Holds the chosen tab color set (persisted) plus the user's custom colors, and resolves a
/// `GroupColor` slot to an actual color. Observed by the chrome, so switching the set in
/// Settings recolors every tab and group at once.
@MainActor @Observable
final class ColorSetStore {
    static let shared = ColorSetStore()
    private static let setKey = "tabColorSet"
    private static let customKey = "tabCustomColors"

    var set: TabColorSet {
        didSet { UserDefaults.standard.set(set.rawValue, forKey: Self.setKey) }
    }
    /// Custom slot rawValue ("custom1"…) → packed RGB.
    private(set) var customHex: [String: UInt32] {
        didSet {
            UserDefaults.standard.set(customHex.mapValues { Int($0) }, forKey: Self.customKey)
        }
    }

    private init() {
        set = TabColorSet(rawValue: UserDefaults.standard.string(forKey: Self.setKey) ?? "") ?? .vivid
        let raw = UserDefaults.standard.dictionary(forKey: Self.customKey) as? [String: Int] ?? [:]
        customHex = raw.compactMapValues { $0 >= 0 ? UInt32($0) : nil }
    }

    func hex(_ c: GroupColor) -> UInt32 {
        if let i = c.slotIndex { return set.colors[i - 1] }
        return customHex[c.rawValue] ?? 0x8E8E93
    }
    func nsColor(_ c: GroupColor) -> NSColor { NSColor(hex: hex(c)) }
    func color(_ c: GroupColor) -> Color { Color(nsColor: nsColor(c)) }

    /// Slots plus the custom slots the user has defined — what the pickers show.
    var pickerColors: [GroupColor] { GroupColor.slots + GroupColor.customs.filter { customHex[$0.rawValue] != nil } }
    var nextFreeCustom: GroupColor? { GroupColor.customs.first { customHex[$0.rawValue] == nil } }

    func customColor(_ c: GroupColor) -> Color? {
        customHex[c.rawValue].map { Color(nsColor: NSColor(hex: $0)) }
    }
    func setCustom(_ c: GroupColor, to color: Color) {
        guard c.isCustom else { return }
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        let r = UInt32((ns.redComponent * 255).rounded())
        let g = UInt32((ns.greenComponent * 255).rounded())
        let b = UInt32((ns.blueComponent * 255).rounded())
        customHex[c.rawValue] = (r << 16) | (g << 8) | b
    }
    func clearCustom(_ c: GroupColor) { customHex[c.rawValue] = nil }

    /// A small filled, rounded swatch for a native menu item (non-template, so it shows in color).
    func swatchImage(_ c: GroupColor, size: CGFloat = 12) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        let path = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: size - 1, height: size - 1),
                                xRadius: 3, yRadius: 3)
        nsColor(c).setFill(); path.fill()
        NSColor(white: 1, alpha: 0.22).setStroke(); path.lineWidth = 1; path.stroke()
        img.unlockFocus()
        img.isTemplate = false
        return img
    }
}
