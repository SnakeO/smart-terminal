import AppKit
import SwiftUI
import SmartTerminalCore

// MARK: - Selected: the lift transform (the fill/border/glow lives in TabSelectionBackground)

extension View {
    /// The "Lift" selection style raises the whole tile; every other style is drawn in the
    /// background, so this is a no-op for them.
    @ViewBuilder func selectionLift(_ style: SelectionStyle, _ active: Bool) -> some View {
        if active, style == .lift {
            scaleEffect(1.02).shadow(color: .black.opacity(0.5), radius: 11, y: 5)
        } else {
            self
        }
    }
}

// MARK: - Needs attention

struct AttentionIndicator: ViewModifier {
    let style: AttentionStyle
    let active: Bool
    var color: Color = .orange
    var cornerRadius: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var on = false      // autoreversing pulse
    @State private var sweep = false   // one-way shimmer

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let lit = active && (reduce || on)
        switch style {
        case .pulsingBorder:
            pulsed(content.overlay { if active {
                shape.strokeBorder(color.opacity(lit ? 0.95 : 0.28), lineWidth: 2).allowsHitTesting(false) } })
        case .breathingFill:
            pulsed(content.overlay { if active {
                shape.fill(color).opacity(lit ? 0.17 : 0).allowsHitTesting(false) } })
        case .pulsingDot:
            pulsed(content.overlay(alignment: .topTrailing) { if active {
                dot.scaleEffect(lit ? 1.5 : 1).opacity(lit ? 0.6 : 1).padding(7).allowsHitTesting(false) } })
        case .edgeStripe:
            pulsed(content.overlay(alignment: .leading) { if active {
                Capsule().fill(color).frame(width: 4).opacity(lit ? 1 : 0.3).padding(.vertical, 6).allowsHitTesting(false) } })
        case .staticBadge:
            content.overlay(alignment: .topTrailing) { if active { badge.padding(6).allowsHitTesting(false) } }
        case .wiggle:
            // Continuous (no-trigger) phaseAnimator: loops while active, and animates in the
            // Settings preview where `active` is a constant (a trigger would never fire there).
            // Four quick shakes, then a calm settle at 0, forever.
            content.phaseAnimator(active && !reduce ? [0.0, -2.5, 2.5, -2.5, 2.5] : [0.0]) {
                $0.offset(x: $1) } animation: { $0 == 0 ? .easeOut(duration: 1.2) : .easeInOut(duration: 0.09) }
        case .bounce:
            content.phaseAnimator(active && !reduce ? [0.0, -4.0] : [0.0]) {
                $0.offset(y: $1) } animation: { $0 == 0 ? .easeIn(duration: 0.9) : .interpolatingSpring(stiffness: 240, damping: 9) }
        case .shimmer:
            content.overlay { if active {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.14), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.5)
                        .offset(x: sweep ? geo.size.width : -geo.size.width * 0.5)
                }
                .mask(shape).allowsHitTesting(false)
            } }
            .onAppear { startSweep() }
            .onChange(of: active) { _, _ in sweep = false; startSweep() }
        }
    }

    private func pulsed(_ v: some View) -> some View {
        v.animation(reduce ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: on)
            .onAppear { on = active && !reduce }
            .onChange(of: active) { _, a in on = a && !reduce }
    }

    private func startSweep() {
        guard active, !reduce else { return }
        withAnimation(.linear(duration: 1.7).repeatForever(autoreverses: false)) { sweep = true }
    }

    private var dot: some View {
        Circle().fill(color).frame(width: 9, height: 9).overlay(Circle().strokeBorder(.black.opacity(0.3), lineWidth: 1.5))
    }
    private var badge: some View {
        Text("!").font(.system(size: 11, weight: .heavy)).foregroundStyle(.black)
            .frame(width: 16, height: 16).background(Circle().fill(color))
    }
}

extension View {
    func attention(_ style: AttentionStyle, color: Color = .orange, active: Bool, cornerRadius: CGFloat = 8) -> some View {
        modifier(AttentionIndicator(style: style, active: active, color: color, cornerRadius: cornerRadius))
    }
}

// MARK: - Live preview tile (settings)

extension SelectionStyle {
    /// Styles that fill the whole surface with the full-strength tint, so the text must contrast
    /// with that tint (via onColor) rather than the window — otherwise a light tile colour leaves
    /// light text unreadable on a light fill. The partial-fill styles keep the normal text colour,
    /// since the dull list shows through and the window's light/dark still governs legibility.
    var flipsText: Bool {
        switch self {
        case .whiteBorder, .accentFill, .lift, .recessed: return true
        case .leftBar, .glowRing, .brighter, .cornerDot: return false
        }
    }
}

/// A miniature session row used for the Settings previews. Pass `selection` to show it as the
/// selected tile in that style, `attention` to show it alerting in that style, or neither for the
/// normal (idle) look.
struct MiniTile: View {
    let color: Color
    var selection: SelectionStyle? = nil
    var attention: AttentionStyle? = nil
    private var isSelected: Bool { selection != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "staroflife.fill").font(.system(size: 11)).foregroundStyle(color)
                Text("Thinking Hats").font(.system(size: 13, weight: .bold)).lineLimit(1)
            }
            Text("equip-ai · caffeinate…").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Text("yes to both, turn off the jake address…").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(width: 190, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .foregroundStyle(isSelected && selection!.flipsText ? onColor(for: color) : Color.primary)
        .background {
            TabSelectionBackground(tint: color, isActive: isSelected, hovering: false,
                                   selection: selection ?? .accentFill, cornerRadius: 10)
        }
        .selectionLift(selection ?? .accentFill, isSelected)
        .attention(attention ?? .staticBadge, color: color, active: attention != nil, cornerRadius: 10)
    }

    private func onColor(for c: Color) -> Color {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? NSColor(c)
        let l = 0.2126 * ns.redComponent + 0.7152 * ns.greenComponent + 0.0722 * ns.blueComponent
        return l > 0.6 ? Color(nsColor: NSColor(hex: 0x202124)) : .white
    }
}
