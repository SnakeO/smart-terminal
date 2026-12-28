import SwiftUI
import SmartTerminalCore

/// Shared selection surface for a tab in both the strip and the sidebar. INACTIVE tabs show a
/// dull version of the color; the ACTIVE tab is drawn in the user's chosen `selection` style.
/// Knows nothing of the model — the caller resolves the color (a tab's own color, else its
/// group's, else a neutral grey) and the selection style.
struct TabSelectionBackground: View {
    let tint: Color
    let isActive: Bool
    let hovering: Bool
    /// An idle agent sits in the background: dull its fill so working/waiting ones stand out.
    var isIdle: Bool = false
    /// How the selected tile is marked. Also drives the Settings previews.
    var selection: SelectionStyle = .accentFill
    var cornerRadius: CGFloat = 8
    /// Opaque surface under the tint — the terminal background in the strip, so the active
    /// tab reads as attached to the terminal below. Nil in the sidebar (it sits on the list).
    var base: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if let base { shape.fill(base) }
            if isActive {
                activeSurface(shape)
            } else {
                shape.fill(tint.opacity(hovering ? 0.55 : (isIdle ? 0.16 : 0.40)))
            }
        }
    }

    @ViewBuilder private func activeSurface(_ shape: RoundedRectangle) -> some View {
        switch selection {
        case .whiteBorder:
            shape.fill(tint)
            shape.strokeBorder(.white, lineWidth: 2)
        case .accentFill:
            shape.fill(tint)
            shape.strokeBorder(tint, lineWidth: 1.5).shadow(color: tint.opacity(0.7), radius: 7)
        case .leftBar:
            shape.fill(tint.opacity(0.42))
            RoundedRectangle(cornerRadius: 4).fill(tint).frame(width: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(.vertical, 6)
        case .glowRing:
            shape.fill(tint.opacity(0.5))
            shape.strokeBorder(tint, lineWidth: 1.5).shadow(color: tint.opacity(0.85), radius: 10)
        case .lift:
            shape.fill(tint)
            shape.strokeBorder(.white.opacity(0.14), lineWidth: 1)
        case .recessed:
            shape.fill(tint.shadow(.inner(color: .black.opacity(0.55), radius: 5, y: 2)))
            shape.strokeBorder(.white.opacity(0.06), lineWidth: 1)
        case .brighter:
            shape.fill(tint.opacity(0.6))
            shape.strokeBorder(tint, lineWidth: 1.5)
        case .cornerDot:
            shape.fill(tint.opacity(0.42))
            Circle().fill(tint).frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
        }
    }
}
