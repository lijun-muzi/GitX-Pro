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

    var canvas: Color { scheme == .dark ? Color(hex: 0x1C1C1E) : .white }
    var surface: Color { scheme == .dark ? Color(hex: 0x232325) : .white }
    var sidebar: Color { Color(hex: scheme == .dark ? 0x242426 : 0xEFF0F3) }
    var grouped: Color { Color(hex: scheme == .dark ? 0x29292C : 0xF2F3F6) }
    var secondary: Color { Color(hex: scheme == .dark ? 0xBFC2C8 : 0x545B65) }
    var accent: Color { Color(hex: scheme == .dark ? 0x8DC4FF : 0x0755BB) }
    var selection: Color { Color(hex: scheme == .dark ? 0x203B58 : 0xE8F2FF) }
    var border: Color { Color(hex: scheme == .dark ? 0x404043 : 0xE7E9ED) }
    var control: Color { Color(hex: scheme == .dark ? 0x363638 : 0xEFF1F4) }
    var selectedSegment: Color { scheme == .dark ? Color(hex: 0x58585B) : .white }
    var restingPill: Color { scheme == .dark ? Color(hex: 0x404040) : .white }
    var segmentTrack: Color { scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.05) }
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

struct AppWindowBackground: View {
    let style: AppBackgroundStyle
    let accentIndex: Int
    @Environment(\.isGlassUI) private var glass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount

    var body: some View {
        ZStack {
            if !glass && style == .standard {
                AmbientCanvasBackground(accentIndex: accentIndex)
            } else {
                let canvas = GlassPalette(scheme: scheme).canvas
                if glass && amount > 0 { WindowMaterial() }
                // Fade the window material continuously through the header and
                // margins. Individual data and code panels own their solid fills.
                LinearGradient(
                    colors: [canvas.opacity(1 - amount), canvas],
                    startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.55)
                )
                if style == .softGradient {
                    // Keep the tint independent of the glass transparency slider.
                    wash(Color(hex: scheme == .dark ? 0x3A5F90 : 0x9DCBFF), from: .topLeading)
                    wash(Color(hex: scheme == .dark ? 0x714269 : 0xF9B0D4), from: .topTrailing)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func wash(_ tint: Color, from corner: UnitPoint) -> some View {
        let strength = contrast == .increased ? 0.20 : 0.40
        return EllipticalGradient(
            colors: [tint.opacity(strength), tint.opacity(strength * 0.42), tint.opacity(0)],
            center: corner, startRadiusFraction: 0.04, endRadiusFraction: 0.9
        )
    }
}

/// Follow the same continuous path as the material. A single reflection
/// tapers away from the lit corners, leaving the centre and labels untouched.
struct GlassEdge<S: InsettableShape>: View {
    let shape: S
    var lift: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let glint = Color.white.opacity((scheme == .dark ? 0.32 : 0.92) + lift * 0.08)
        shape.strokeBorder(
            LinearGradient(colors: [
                glint, glint.opacity(0.18 + lift * 0.15), .clear,
                glint.opacity(0.12 + lift * 0.16), glint.opacity(0.82)
            ], startPoint: .topTrailing, endPoint: .bottomLeading),
            lineWidth: 1.1 + lift * 0.28
        )
        .blur(radius: 0.47)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum GlassRole { case toolbar, sidebar, floating, button }

extension View {
    func navigationGlass<S: InsettableShape>(in shape: S, role: GlassRole = .toolbar) -> some View {
        modifier(NavigationSurface(shape: shape, role: role))
    }
}

/// Passive backgrounds don't take mouse events away from their controls.
struct NavigationGlass<S: InsettableShape>: View {
    let shape: S
    var role: GlassRole = .floating

    var body: some View {
        Color.clear
            .navigationGlass(in: shape, role: role)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct NavigationSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let role: GlassRole
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isGlassUI) private var glass

    func body(content: Content) -> some View {
        let palette = GlassPalette(scheme: scheme)
        let base = role == .sidebar ? palette.sidebar : palette.grouped
        if glass {
            material(content, base: base)
                .overlay {
                    if contrast == .increased || amount == 0 {
                        shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.5) : palette.border,
                                           lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }

    @ViewBuilder private func material(_ content: Content, base: Color) -> some View {
        // Navigation already has a single adjustable window backdrop. Only
        // detached surfaces (e.g. a menu above a list) need their own backing.
        let opacity = role == .floating ? 1 - amount : 0
        if amount == 0 {
            content.background(base, in: shape)
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular.interactive(role == .button && !reduceMotion), in: shape)
                    .background(base.opacity(opacity), in: shape)
            } else {
                fallback(content, base: base, opacity: opacity)
            }
            #else
            fallback(content, base: base, opacity: opacity)
            #endif
        }
    }

    private func fallback(_ content: Content, base: Color, opacity: Double) -> some View {
        content.background {
            shape.fill(.thinMaterial)
                .background(base.opacity(opacity), in: shape)
                .shadow(color: .black.opacity(0.08), radius: 4, y: 1.5)
        }
        .overlay {
            // Native glass already has a rim. Only the material fallback needs one.
            if role != .floating && contrast != .increased {
                GlassEdge(shape: shape).opacity(role == .sidebar ? 0.55 : 1)
            }
        }
    }
}

/// Local pointer light on the rim of the grouped toolbar only. The gradient
/// never fills the toolbar or affects the icons, their menus or their frames.
struct ToolbarReflection: ViewModifier {
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var pointer: CGPoint?

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if amount > 0, !reduceMotion, contrast != .increased { pointer = point }
                case .ended: pointer = nil
                }
            }
            .overlay {
                if let pointer, amount > 0, !reduceMotion, contrast != .increased {
                    GeometryReader { proxy in
                        let light = UnitPoint(x: pointer.x / max(1, proxy.size.width),
                                              y: pointer.y / max(1, proxy.size.height))
                        Capsule().strokeBorder(
                            RadialGradient(colors: [.white.opacity(0.95), .clear], center: light,
                                           startRadius: 4, endRadius: 76), lineWidth: 1.25
                        )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
