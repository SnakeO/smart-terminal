import SwiftUI

/// Shared selection surface for a tab in both the strip and the sidebar. The ACTIVE tab
/// fills brighter in its color with a soft colored glow around its edge; INACTIVE tabs show
/// a dull version of the color with no glow. Knows nothing of the model — the caller resolves
/// the color (a tab's own color, else its group's, else a neutral grey).
struct TabSelectionBackground: View {
    let tint: Color
    let isActive: Bool
    let hovering: Bool
    /// An idle agent sits in the background: dull its fill so working/waiting ones stand out.
    var isIdle: Bool = false
    var cornerRadius: CGFloat = 8
    /// Opaque surface under the tint — the terminal background in the strip, so the active
    /// tab reads as attached to the terminal below. Nil in the sidebar (it sits on the list).
    var base: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if let base { shape.fill(base) }
            if isActive {
                shape.fill(tint) // solid, full-strength color
                shape.strokeBorder(tint, lineWidth: 1.5)
                    .shadow(color: tint.opacity(0.7), radius: 7) // the glow — active only
            } else {
                shape.fill(tint.opacity(hovering ? 0.55 : (isIdle ? 0.16 : 0.40)))
            }
        }
    }
}
