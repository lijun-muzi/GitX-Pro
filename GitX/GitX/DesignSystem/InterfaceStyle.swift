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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navigationTransparency) private var amount

    var body: some View {
        ZStack {
            if amount > 0 { WindowMaterial() }
            GlassPalette(scheme: scheme).canvas.opacity(1 - amount)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Move one highlight inside each scrollable region. The labels, drag targets and
// close buttons never participate in the animation or move with the highlight.
struct NavigationSelectionAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

extension View {
    func navigationHighlight(_ selection: NavigationDestination, axis: Axis) -> some View {
        backgroundPreferenceValue(NavigationSelectionAnchor.self) { anchor in
            if let anchor {
                GeometryReader { proxy in
                    NavigationHighlight(selection: selection, axis: axis, rect: proxy[anchor])
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct NavigationHighlight: View {
    let selection: NavigationDestination
    let axis: Axis
    let rect: CGRect
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let horizontal = axis == .horizontal
        RoundedRectangle(cornerRadius: horizontal ? 9 : 10, style: .continuous)
            .fill(horizontal ? palette.control : palette.selection)
            .frame(width: rect.width, height: rect.height)
            .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? nil : selection) { content, stretch in
                content.scaleEffect(x: horizontal ? stretch : 1, y: horizontal ? 1 : stretch)
            } keyframes: { _ in
                CubicKeyframe(1.045, duration: 0.09)
                CubicKeyframe(1.0, duration: 0.2)
            }
            .position(x: rect.midX, y: rect.midY)
            .animation(reduceMotion ? nil : .spring(response: 0.29, dampingFraction: 0.88), value: selection)
    }
}

/// Apply the preference only to the neutral backing. Text and symbols stay opaque.
/// Selection and content surfaces don't add extra glass over the navigation layer.
struct NavigationGlass<S: InsettableShape>: View {
    enum Role { case toolbar, sidebar }
    let shape: S
    var role: Role = .toolbar
    @Environment(\.colorScheme) private var scheme
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let base = role == .sidebar ? palette.sidebar : palette.grouped
        Group {
            if amount > 0 {
                material(base: base)
            } else {
                shape.fill(base)
            }
        }
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(Color.primary.opacity(0.5), lineWidth: 1)
            } else if amount == 0 {
                shape.strokeBorder(palette.border, lineWidth: 1)
            } else {
                shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.085), lineWidth: 0.75)
            }
        }
        .shadow(color: .black.opacity(amount > 0 ? 0.05 : 0), radius: 3, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func material(base: Color) -> some View {
        let backing = shape.fill(base.opacity(1 - amount))
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            backing.glassEffect(.regular, in: shape)
        } else {
            fallback(backing)
        }
        #else
        fallback(backing)
        #endif
    }

    private func fallback(_ backing: some View) -> some View {
        backing.background { shape.fill(.regularMaterial) }
    }
}
