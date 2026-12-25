import AppKit
import SwiftUI

struct InlineErrorBanner: View {
    let message: String
    let dismiss: () -> Void
    @Environment(\.appLanguage) private var lang
    @State private var copiedMessage: String?

    private var messageText: some View {
        Text(verbatim: message)
            .font(.system(size: 12))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            .textSelection(.enabled)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(hex: 0xEF4444))
                .frame(height: 20)
                .accessibilityLabel(lang.t("错误", "Error"))

            ViewThatFits(in: .vertical) {
                messageText
                SlimScrollView {
                    messageText.padding(.trailing, 10)
                }
                .scrollIndicatorsFlash(onAppear: true)
                .id(message)
            }
            .frame(maxHeight: 120)
            .fixedSize(horizontal: false, vertical: true)

            let copied = copiedMessage == message
            let copyLabel = copied ? lang.t("已复制", "Copied") : lang.t("复制完整错误信息", "Copy full error message")
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                if pasteboard.setString(message, forType: .string) { copiedMessage = message }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .help(copyLabel)
            .accessibilityLabel(copyLabel)
            .task(id: copiedMessage) {
                guard copiedMessage != nil else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copiedMessage = nil }
            }

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .help(lang.t("关闭错误提示", "Dismiss error"))
            .accessibilityLabel(lang.t("关闭错误提示", "Dismiss error"))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(hex: 0xEF4444).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
