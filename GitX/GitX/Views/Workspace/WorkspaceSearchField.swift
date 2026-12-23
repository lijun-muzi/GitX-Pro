import SwiftUI

struct WorkspaceSearchField: View {
    @Binding var text: String
    let prompt: String
    let hint: String
    var loading = false
    @Environment(\.appLanguage) private var lang
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if loading {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityLabel(hint)
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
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
        .frame(height: 29)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.78), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: focused ? 2 : 0.5)
                .allowsHitTesting(false)
        }
        .help(hint)
    }
}
