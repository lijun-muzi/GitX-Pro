import SwiftUI

private enum GlassUIKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isGlassUI: Bool {
        get { self[GlassUIKey.self] }
        set { self[GlassUIKey.self] = newValue }
    }
}

extension View {
    func interfaceStyle(_ style: InterfaceStyle) -> some View {
        modifier(InterfaceStyleModifier(style: style))
    }

    func actionPointer(_ style: PointerStyle = .link) -> some View {
        modifier(ActionPointer(style: style))
    }
}

private struct InterfaceStyleModifier: ViewModifier {
    let style: InterfaceStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(\.isGlassUI, style == .glass)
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

    var canvas: Color { scheme == .dark ? Color(hex: 0x19191B) : .white }
    var surface: Color { scheme == .dark ? Color(hex: 0x232325) : .white }
    var sidebar: Color { Color(hex: scheme == .dark ? 0x242529 : 0xF1F4F8) }
    var secondary: Color { Color(hex: scheme == .dark ? 0xADB3BD : 0x606873) }
    var accent: Color { Color(hex: scheme == .dark ? 0x83BBFF : 0x065DC5) }
    var selection: Color { Color(hex: scheme == .dark ? 0x203B5D : 0xE9F2FF) }
    var border: Color { Color(hex: scheme == .dark ? 0x383B41 : 0xE7E9ED) }
    var control: Color { Color(hex: scheme == .dark ? 0x303136 : 0xEFF1F4) }
    static let primaryButton = Color(hex: 0x065DC5)
}

// Keep glass behind navigation controls only. Text, diffs and charts stay opaque.
struct NavigationGlass<S: InsettableShape>: View {
    let shape: S
    var sidebar = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let base = sidebar ? palette.sidebar : palette.surface
        Group {
            if opaque {
                shape.fill(base)
            } else if sidebar {
                shape.fill(.regularMaterial)
                    .overlay { shape.fill(base.opacity(0.74)) }
            } else {
                toolbarMaterial
            }
        }
        .overlay { shape.strokeBorder(palette.border, lineWidth: 0.75) }
        .shadow(color: .black.opacity(opaque ? 0 : 0.055), radius: 5, y: 2)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var toolbarMaterial: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
        #else
        shape.fill(.regularMaterial)
        #endif
    }
}
