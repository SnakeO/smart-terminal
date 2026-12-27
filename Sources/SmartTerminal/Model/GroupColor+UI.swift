import AppKit
import SwiftUI
import SmartTerminalCore

extension GroupColor {
    /// Resolved through the active color set (ColorSetStore). Read during a SwiftUI body so the
    /// chrome recolors when the set or a custom color changes.
    @MainActor var nsColor: NSColor { ColorSetStore.shared.nsColor(self) }

    @MainActor var color: Color { ColorSetStore.shared.color(self) }

    /// Text drawn on top of the chip fill — chosen for contrast with the *actual* fill color by
    /// its perceived brightness, not the light/dark appearance. So a dark fill gets light text and
    /// a light fill gets dark text, whatever the color set or appearance.
    @MainActor var onColor: Color {
        let c = nsColor.usingColorSpace(.sRGB) ?? nsColor
        let luminance = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return luminance > 0.6 ? Color(nsColor: NSColor(hex: 0x202124)) : .white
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
