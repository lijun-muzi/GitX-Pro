import SwiftUI

struct WorkspaceSearchField<Leading: View>: View {
    @Binding var text: String
    let prompt: String
    let hint: String
    var loading = false
    @ViewBuilder var leading: () -> Leading
    @Environment(\.appLanguage) private var lang
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            leading()
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityLabel(hint)
                .help(hint)
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
            if loading { ProgressView().controlSize(.mini) }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(SearchActionStyle())
                .accessibilityLabel(lang.t("清除搜索", "Clear search"))
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9)
        .frame(height: 31)
        .background { SearchFieldSurface(focused: focused) }
        .workspaceInput()
    }
}

// Only the surface reacts to focus. The editor, caret and hit targets stay fixed.
private struct SearchFieldSurface: View {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = GlassPalette(scheme: scheme)
        let glass = amount > 0 && contrast != .increased
        let motion = glass && !reduceMotion
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let outline = contrast == .increased ? Color.primary : Color(nsColor: .separatorColor)
        shape
            .fill(palette.control.opacity(glass ? 1 - amount * 0.55 : 1))
            .overlay {
                if glass { GlassEdge(shape: shape).opacity(focused ? 0.95 : 0.5) }
            }
            .overlay {
                shape.strokeBorder(focused ? Color.accentColor : outline,
                                   lineWidth: focused ? 2 : (contrast == .increased ? 1 : 0.5))
            }
            .shadow(color: Color.accentColor.opacity(glass && focused ? 0.15 : 0), radius: 3)
            .padding(motion && focused ? -0.75 : 0)
            .animation(motion ? .spring(duration: focused ? 0.25 : 0.2, bounce: 0.12) : nil, value: focused)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct SearchActionStyle: ButtonStyle {
    var active = false
    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let glass = amount > 0 && contrast != .increased
        let motion = glass && !reduceMotion
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return configuration.label.background {
            shape.fill(Color.accentColor.opacity(pressed ? 0.19 : (active ? 0.10 : 0)))
                .overlay {
                    if glass {
                        GlassEdge(shape: shape).opacity(pressed || active ? 0.8 : 0)
                    } else if pressed || active {
                        shape.strokeBorder(Color.primary, lineWidth: 1)
                    }
                }
                .padding(.horizontal, -4)
                .scaleEffect(motion && pressed ? 0.94 : 1)
                .animation(motion ? .spring(duration: 0.2, bounce: 0.18) : nil, value: pressed)
                .animation(motion ? .spring(duration: 0.2, bounce: 0.12) : nil, value: active)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
