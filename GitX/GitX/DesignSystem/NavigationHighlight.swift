import SwiftUI

// The selected row reports its bounds without changing hit testing or drag handling.
struct NavigationSelectionAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

enum NavigationHighlightStyle {
    case tab, sidebar, segment
}

extension View {
    func navigationHighlight<Selection: Equatable>(_ selection: Selection, style: NavigationHighlightStyle) -> some View {
        // Move one complete lens under the labels. Foreground text, badges and
        // tab close buttons must never become part of the refracted backdrop.
        backgroundPreferenceValue(NavigationSelectionAnchor.self) { anchor in
            if let anchor {
                SelectionLayer(selection: selection, style: style, anchor: anchor)
            }
        }
    }
}

private struct SelectionLayer<Selection: Equatable>: View {
    let selection: Selection
    let style: NavigationHighlightStyle
    let anchor: Anchor<CGRect>
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let horizontal = style != .sidebar
        let duration = horizontal ? 0.32 : 0.28
        let spring = Animation.spring(duration: duration, bounce: horizontal ? 0.16 : 0.12)
        let motion = !reduceMotion && amount > 0 && contrast != .increased
        GeometryReader { proxy in
            let rect = proxy[anchor]
            KeyframeAnimator(initialValue: CGFloat.zero, trigger: motion ? selection : nil) { phase in
                let stretch = motion ? min(1, max(0, phase)) : 0
                SelectionLens(style: style, phase: stretch)
                    .frame(width: rect.width * (1 + (horizontal ? 0.06 * stretch : 0)),
                           height: rect.height * (1 + (horizontal ? 0 : 0.05 * stretch)))
            } keyframes: { _ in
                CubicKeyframe(1, duration: duration * 0.3)
                CubicKeyframe(0, duration: duration * 0.7)
            }
            .position(x: rect.midX, y: rect.midY)
            .animation(motion ? spring : nil, value: selection)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SelectionLens: View {
    let style: NavigationHighlightStyle
    let phase: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        if amount == 0 || contrast == .increased {
            let shape = RoundedRectangle(cornerRadius: style == .segment ? 8 : 10, style: .continuous)
            let fill = switch style {
            case .tab: palette.control
            case .sidebar: palette.selection
            case .segment: palette.selectedSegment
            }
            shape.fill(fill)
                .strokeBorder(contrast == .increased ? Color.primary.opacity(0.5) : .clear, lineWidth: 1)
        } else {
            let dark = scheme == .dark
            let radius: CGFloat = style == .segment ? 9 : 12
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            let tint = style == .sidebar ? Color(hex: dark ? 0x164D86 : 0xC6E2FF) : Color.white
            let opacity = style == .sidebar ? 0.8 : (dark ? 0.21 : 0.88)
            ZStack {
                // Let the native lens show through as the selection moves.
                // At rest, soften its outline and keep the tint legible.
                glass(shape).opacity(0.28 + 0.60 * phase)
                shape.fill(tint.opacity(opacity * (1 - amount * 0.72 - phase * 0.28)))
                    .shadow(color: .black.opacity(dark ? 0.25 : 0.15), radius: 2.3 + phase * 2, y: 1.4)
                GlassEdge(shape: shape, lift: phase)
            }
        }
    }

    @ViewBuilder private func glass(_ shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.clear, in: shape)
        } else {
            shape.fill(.thinMaterial)
        }
        #else
        shape.fill(.thinMaterial)
        #endif
    }
}
