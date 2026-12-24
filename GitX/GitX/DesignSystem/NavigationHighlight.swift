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
        // The tint moves behind the labels. Only the curved lip samples the
        // foreground, so the middle of the lens always leaves text readable.
        backgroundPreferenceValue(NavigationSelectionAnchor.self) { anchor in
            if let anchor {
                SelectionLayer(selection: selection, style: style, anchor: anchor, isLens: false)
            }
        }
        .overlayPreferenceValue(NavigationSelectionAnchor.self) { anchor in
            if let anchor {
                SelectionLayer(selection: selection, style: style, anchor: anchor, isLens: true)
            }
        }
    }
}

private struct SelectionLayer<Selection: Equatable>: View {
    let selection: Selection
    let style: NavigationHighlightStyle
    let anchor: Anchor<CGRect>
    let isLens: Bool
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let horizontal = style != .sidebar
        let duration = horizontal ? 0.32 : 0.28
        let spring = Animation.spring(duration: duration, bounce: horizontal ? 0.16 : 0.12)
        let motion = !reduceMotion && amount > 0
        GeometryReader { proxy in
            let rect = proxy[anchor]
            KeyframeAnimator(initialValue: CGFloat.zero, trigger: motion ? selection : nil) { phase in
                let stretch = motion ? phase : 0
                surface(phase: stretch)
                    .frame(width: rect.width * (1 + (horizontal ? 0.08 * stretch : 0)),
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

    @ViewBuilder private func surface(phase: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: style == .segment ? 8 : 10, style: .continuous)
        let palette = GlassPalette(scheme: scheme)
        let fill = switch style {
        case .tab: palette.control
        case .sidebar: palette.selection
        case .segment: palette.selectedSegment
        }
        if !isLens {
            shape.fill(fill.opacity(1 - amount * (0.32 + 0.48 * phase)))
                .shadow(color: .black.opacity(amount > 0 ? 0.07 + 0.06 * phase : 0), radius: 2 + phase * 2, y: 1)
        } else if contrast == .increased {
            shape.strokeBorder(Color.primary.opacity(0.5), lineWidth: 1)
        } else if amount > 0 {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                Color.clear
                    .glassEffect(.clear, in: shape)
                    .mask { shape.strokeBorder(.white, lineWidth: 1 + 2 * phase) }
                    .opacity(0.18 + 0.50 * phase)
            }
            #endif
            GlassEdge(shape: shape, lift: phase)
        }
    }
}
