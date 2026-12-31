import SwiftUI

extension View {
    func mergeReviewButton(prominent: Bool = false, round: Bool = false) -> some View {
        modifier(MergeReviewButton(prominent: prominent, round: round))
            .actionPointer()
            .fixedSize()
    }
}

private struct MergeReviewButton: ViewModifier {
    let prominent: Bool
    let round: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Group {
                if prominent {
                    content.buttonStyle(.glassProminent).tint(GlassPalette.primaryButton)
                } else {
                    content.buttonStyle(.glass)
                }
            }
            .buttonBorderShape(round ? .circle : .capsule)
            .controlSize(.large)
            .font(.system(size: 13, weight: .semibold))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    @ViewBuilder private func fallback(_ content: Content) -> some View {
        if prominent {
            content.buttonStyle(GlassPrimaryButtonStyle())
        } else {
            content.buttonStyle(GlassSecondaryButtonStyle())
        }
    }
}

struct MergeReviewWrapButton: View {
    @Binding var wrapsLines: Bool
    let compact: Bool
    let lang: AppLanguage

    var body: some View {
        let title = lang.t("自动换行", "Wrap Lines")
        Button {
            wrapsLines.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "return.left")
                if !compact { Text(title) }
            }
        }
        .mergeReviewButton(prominent: wrapsLines, round: compact)
        .help(lang.t("同时切换三栏自动换行", "Toggle line wrapping in all three columns"))
        .accessibilityLabel(title)
        .accessibilityValue(wrapsLines ? lang.t("开", "On") : lang.t("关", "Off"))
        .accessibilityAddTraits(wrapsLines ? .isSelected : [])
    }
}

struct MergeReviewProgress: View {
    let total: Int
    let remaining: Int
    let compact: Bool
    let lang: AppLanguage
    var staged = false
    var edited = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var completed: Int { total - remaining }
    private var label: String {
        lang.t("本文件 \(completed)/\(total) 已处理", "\(completed)/\(total) reviewed in this file")
    }

    var body: some View {
        HStack(spacing: 7) {
            if remaining == 0 {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Circle()
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 2)
                    .overlay {
                        Circle()
                            .trim(from: 0, to: CGFloat(completed) / CGFloat(max(total, 1)))
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: completed)
                    }
                    .frame(width: 12, height: 12)
            }
            Text(compact ? "\(completed)/\(total)" : label)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(remaining == 0 ? Color.primary : .secondary)
                .contentTransition(reduceMotion ? .identity : .numericText(value: Double(completed)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: completed)
        }
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail)
    }

    private var detail: String {
        if staged && !edited {
            return lang.t("本文件已暂存，已载入上次合并结果。", "This file is staged. The last merge result is loaded.")
        }
        if staged && remaining == 0 {
            return lang.t("本文件已暂存，本次修改尚未保存。", "This file is staged. The new edits are unsaved.")
        }
        if remaining == 0 {
            return lang.t("本文件全部 \(total) 处冲突已处理，尚未暂存。", "All \(total) conflicts in this file were reviewed. The file is not staged yet.")
        }
        return lang.t("本文件已处理 \(completed) 处冲突，剩余 \(remaining) 处。", "Reviewed \(completed) of \(total) conflicts in this file. \(remaining) remaining.")
    }
}
