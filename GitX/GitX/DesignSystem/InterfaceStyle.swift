import AppKit
import SwiftUI

private enum NavigationTransparencyKey: EnvironmentKey {
    static let defaultValue = 0.0
}

private enum GlassUIKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var navigationTransparency: Double {
        get { self[NavigationTransparencyKey.self] }
        set { self[NavigationTransparencyKey.self] = newValue }
    }

    var isGlassUI: Bool {
        get { self[GlassUIKey.self] }
        set { self[GlassUIKey.self] = newValue }
    }
}

extension View {
    func interfaceStyle(_ style: InterfaceStyle, transparency: Int = GlassTransparency.standard) -> some View {
        modifier(InterfaceStyleModifier(style: style, transparency: transparency))
    }

    func actionPointer(_ style: PointerStyle = .link) -> some View {
        modifier(ActionPointer(style: style))
    }
}

private struct InterfaceStyleModifier: ViewModifier {
    let style: InterfaceStyle
    let transparency: Int
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let amount = GlassTransparency.fraction(transparency, style: style, reduceTransparency: reduceTransparency)
        content
            .environment(\.isGlassUI, style == .glass)
            .environment(\.navigationTransparency, amount)
            .containerBackground(amount > 0 ? Color.clear : Color(nsColor: .windowBackgroundColor), for: .window)
            .transaction { transaction in
                if style == .glass && reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

private struct ActionPointer: ViewModifier {
    let style: PointerStyle
    @Environment(\.isGlassUI) private var glass
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content.pointerStyle(glass && enabled ? style : nil)
    }
}

struct GlassPalette {
    let scheme: ColorScheme

    var canvas: Color { scheme == .dark ? Color(hex: 0x181A1F) : .white }
    var surface: Color { scheme == .dark ? Color(hex: 0x1E2128) : .white }
    var sidebar: Color { Color(hex: scheme == .dark ? 0x1E2128 : 0xF6F8FB) }
    var secondary: Color { Color(hex: scheme == .dark ? 0xBDC4D1 : 0x4B5463) }
    var accent: Color { Color(hex: scheme == .dark ? 0x83BDFF : 0x0755BB) }
    var selection: Color { Color(hex: scheme == .dark ? 0x213E61 : 0xE1EEFF) }
    var border: Color { Color(hex: scheme == .dark ? 0x383B41 : 0xE7E9ED) }
    var control: Color { Color(hex: scheme == .dark ? 0x303136 : 0xEFF1F4) }
    static let primaryButton = Color(hex: 0x065DC5)
}

/// A single, noninteractive backdrop per window. Using a behind-window material
/// keeps desktop content blurred even at the highest transparency setting.
private struct WindowMaterial: NSViewRepresentable {
    final class Backdrop: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Backdrop {
        let view = Backdrop()
        view.blendingMode = .behindWindow
        view.material = .sidebar
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: Backdrop, context: Context) {}
}

struct GlassWindowBackground: View {
    let accentIndex: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navigationTransparency) private var amount

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let tint = GitXTheme.accentColor(for: accentIndex)
        ZStack {
            if amount > 0 {
                WindowMaterial()
                // Keep most of the system material visible. The active folder
                // lends its color to the sidebar and the sync controls.
                reflection(.cyan, at: .topLeading, radius: 290, strength: 0.36)
                reflection(tint, at: UnitPoint(x: 0.04, y: 0.37), radius: 320, strength: 0.52)
                reflection(.pink, at: UnitPoint(x: 0.14, y: 0.88), radius: 310, strength: 0.28)
                reflection(tint, at: UnitPoint(x: 0.58, y: 0), radius: 330, strength: 0.34)
                reflection(.indigo, at: UnitPoint(x: 0.86, y: 0.16), radius: 250, strength: 0.29)
            }
            palette.canvas.opacity(1 - amount)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func reflection(_ color: Color, at center: UnitPoint, radius: CGFloat, strength: Double) -> some View {
        RadialGradient(colors: [color.opacity(strength), .clear], center: center,
                       startRadius: 0, endRadius: radius)
    }
}

// The reading panes use the opaque canvas. Only navigation receives this material.
struct NavigationGlass<S: InsettableShape>: View {
    enum Role { case toolbar, selection, sidebar }
    let shape: S
    var role: Role = .toolbar
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let dark = scheme == .dark
        let base = role == .sidebar ? palette.sidebar : role == .selection ? palette.selection : palette.surface
        let rim = Color.white.opacity(dark ? 0.39 : 0.96)
        let edge = Color.black.opacity(dark ? 0.36 : 0.14)
        ZStack {
            if amount > 0 && role == .toolbar { toolbarMaterial }
            // The sidebar sits directly on the window blur. Avoid a second
            // material there, which would wash out all the incoming color.
            shape.fill(base.opacity(role == .sidebar && amount > 0 ? 0.24 : 1 - amount))
            if amount > 0 {
                shape.fill(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(dark ? 0.14 : 0.50), location: 0),
                        .init(color: .clear, location: 0.39),
                        .init(color: .clear, location: 0.82),
                        .init(color: edge.opacity(0.21), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                ))
            }
            shape.strokeBorder(
                LinearGradient(colors: [rim, rim.opacity(0.16), edge], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
            shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.52 : 0.10), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(dark ? 0.24 : 0.10), radius: role == .selection ? 2 : 6, y: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var toolbarMaterial: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.clear, in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
        }
        #else
        shape.fill(.ultraThinMaterial)
        #endif
    }
}
