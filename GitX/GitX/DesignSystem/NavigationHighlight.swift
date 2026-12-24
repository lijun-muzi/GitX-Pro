import SwiftUI

// The selected row reports its bounds without changing hit testing or drag handling.
struct NavigationSelectionAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func sidebarHighlight<Selection: Equatable>(_ selection: Selection) -> some View {
        backgroundPreferenceValue(NavigationSelectionAnchor.self) { anchor in
            if let anchor { SidebarSelection(selection: selection, anchor: anchor) }
        }
    }
}

private struct SidebarSelection<Selection: Equatable>: View {
    let selection: Selection
    let anchor: Anchor<CGRect>
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.navigationTransparency) private var amount

    var body: some View {
        GeometryReader { proxy in
            let rect = proxy[anchor]
            let glass = amount > 0 && contrast != .increased
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            shape
                .fill(GlassPalette(scheme: scheme).selection.opacity(glass ? 1 - amount * 0.28 : 1))
                .overlay {
                    if glass {
                        GlassEdge(shape: shape).opacity(0.65)
                    } else if contrast == .increased {
                        shape.strokeBorder(Color.primary.opacity(0.5))
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .animation(reduceMotion || !glass ? nil : NavigationLens.slide, value: selection)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
