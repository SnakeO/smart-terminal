import AppKit
import SwiftUI
import SmartTerminalCore

extension GroupColor {
    /// Resolved through the active color set (ColorSetStore). Read during a SwiftUI body so the
    /// chrome recolors when the set or a custom color changes.
    @MainActor var nsColor: NSColor { ColorSetStore.shared.nsColor(self) }

    @MainActor var color: Color { ColorSetStore.shared.color(self) }

    /// Text drawn on top of the chip fill.
    var onColor: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(hex: 0x202124) : .white
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}
