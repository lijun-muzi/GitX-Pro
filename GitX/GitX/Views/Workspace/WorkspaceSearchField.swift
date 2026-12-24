import SwiftUI

struct WorkspaceSearchField<Leading: View>: View {
    @Environment(\.isGlassUI) private var glass
    @Environment(\.colorScheme) private var scheme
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
                .buttonStyle(.plain)
                .accessibilityLabel(lang.t("清除搜索", "Clear search"))
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9)
        .frame(height: glass ? 31 : 29)
        .background(glass ? GlassPalette(scheme: scheme).control.opacity(0.78) : Color(nsColor: .textBackgroundColor).opacity(0.78), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: focused ? 2 : 0.5)
                .allowsHitTesting(false)
        }
    }
}
