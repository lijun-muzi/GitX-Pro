import SwiftUI

struct MergeReviewColumns<Content: View>: View {
    let session: MergeReviewSession
    let lang: AppLanguage
    @ViewBuilder let content: (MergePaneSplit) -> Content
    @State private var preferredListWidth = MergePaneSplit.defaultListWidth
    @State private var split = MergePaneSplit()

    var body: some View {
        GeometryReader { proxy in
            let total = proxy.size.width
            let list = MergePaneSplit.listWidth(preferredListWidth, in: total)
            let detail = max(0, total - list)
            let initial = split
            let widths = initial.widths(for: detail)
            HStack(spacing: 0) {
                MergeReviewFileList(session: session, lang: lang)
                    .frame(width: list)
                content(initial)
                    .frame(width: detail)
                    .frame(maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
            .overlay(alignment: .topLeading) {
                MergeReviewDivider(lang: lang, title: lang.t("文件列表宽度", "File list width"),
                                   value: list, isFileList: true) { delta in
                    preferredListWidth = MergePaneSplit.listWidth(list + delta, in: total)
                } reset: {
                    preferredListWidth = MergePaneSplit.defaultListWidth
                }
                .offset(x: list - MergeReviewDivider.halfWidth)
            }
            .overlay(alignment: .topLeading) {
                if session.current != nil {
                    // The editor's bottom action bar spans all three columns.
                    let height = max(0, proxy.size.height - 36)
                    MergeReviewDivider(lang: lang, title: lang.t("当前版本宽度", "Current version width"),
                                       value: widths.left) { delta in
                        split = initial.moving(.left, by: delta, in: detail)
                    } reset: {
                        split = MergePaneSplit()
                    }
                    .frame(height: height)
                    .offset(x: list + widths.left - MergeReviewDivider.halfWidth)
                    MergeReviewDivider(lang: lang, title: lang.t("传入版本宽度", "Incoming version width"),
                                       value: widths.right, reversed: true) { delta in
                        split = initial.moving(.right, by: delta, in: detail)
                    } reset: {
                        split = MergePaneSplit()
                    }
                    .frame(height: height)
                    .offset(x: total - widths.right - MergeReviewDivider.halfWidth)
                }
            }
        }
    }
}

/// Keep the large target in the heading. In the editor the two 26-point
/// action gutters need room for their own pointer and click targets.
private struct MergeReviewDivider: View {
    static let halfWidth: CGFloat = 10
    let lang: AppLanguage
    let title: String
    let value: CGFloat
    var isFileList = false
    var reversed = false
    let resize: (CGFloat) -> Void
    let reset: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var dragging = false
    @FocusState private var focused: Bool

    var body: some View {
        let active = enabled && (hovered || dragging || focused)
        VStack(spacing: 0) {
            handle
                .frame(width: Self.halfWidth * 2, height: 48)
                .overlay {
                    Capsule()
                        .fill(active ? Color.accentColor : Color.secondary.opacity(0.42))
                        .frame(width: 3, height: active ? 23 : 16)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
                        .allowsHitTesting(false)
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .return]) { key in
                    guard enabled, key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else {
                        return .ignored
                    }
                    if key.key == .return { reset() }
                    else { resize(key.key == .leftArrow ? -16 : 16) }
                    return .handled
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(lang.t("\(Int(value)) 点", "\(Int(value)) points"))
                .accessibilityAdjustableAction { direction in
                    resize((direction == .increment) != reversed ? 16 : -16)
                }
                .accessibilityAction(named: Text(lang.t("复原宽度", "Reset widths")), reset)
            // The file list and result have a trailing scrollbar. Keep just
            // two points on that side, clear of the knob even in overlay mode.
            handle
                .frame(width: isFileList ? 10 : (reversed ? 6 : 8))
                .frame(maxHeight: .infinity)
                .offset(x: isFileList ? 3 : (reversed ? 1 : 0))
                .accessibilityHidden(true)
        }
        .background {
            if isFileList {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1).allowsHitTesting(false)
            }
        }
        .allowsHitTesting(enabled)
    }

    private var handle: some View {
        HorizontalResizeHandle { delta in
            dragging = true
            resize(delta)
        } onEnd: { delta in
            dragging = false
            resize(delta)
        } onReset: {
            dragging = false
            reset()
        }
        .onHover { hovered = $0 }
        .help(lang.t("拖动调整宽度，双击复原", "Drag to resize. Double-click to reset."))
    }
}

struct MergeReviewFileList: View {
    let session: MergeReviewSession
    let lang: AppLanguage

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(lang.t("冲突文件", "Conflicted Files")).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                if !session.invalidated {
                    Text(lang.t("待解 \(session.unresolvedCount)", "\(session.unresolvedCount) left"))
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            GlassHairlineDivider()
            ScrollViewReader { proxy in
                List(selection: Binding(
                    get: { session.selectedPath },
                    set: { if let path = $0 { session.select(path) } }
                )) {
                    ForEach(session.files, id: \.path) { file in
                        MergeReviewFileRow(file: file, session: session, lang: lang)
                            .listRowInsets(EdgeInsets())
                            .tag(file.path)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .onChange(of: session.selectedPath, initial: true) { _, path in
                    if let path { proxy.scrollTo(path) }
                }
            }
        }
    }
}

private struct MergeReviewFileRow: View {
    let file: GitFileChange
    let session: MergeReviewSession
    let lang: AppLanguage
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        let document = session.documents[file.path]
        let dirty = document?.hasChanges == true
        let remaining = document?.draft.remainingCount
        let detached = session.detachedPaths.contains(file.path)
        let staged = !file.isConflicted && !detached
        let selected = session.selectedPath == file.path
        let directory = file.directoryPath.isEmpty ? lang.t("根目录", "Root") : file.directoryPath
        return HStack(spacing: 7) {
            Image(systemName: dirty ? "circle.fill" : "doc")
                .font(.system(size: dirty ? 7 : 13, weight: .medium))
                .frame(width: 14)
                .accessibilityLabel(dirty ? lang.t("未保存", "Unsaved") : "")
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: file.fileName)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(verbatim: directory)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if detached {
                    Image(systemName: "exclamationmark.triangle")
                        .accessibilityLabel(lang.t("冲突已变化，仅保留草稿", "Conflict changed, draft only"))
                } else if staged {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel(lang.t("已暂存", "Staged"))
                } else if let remaining {
                    if remaining == 0 {
                        Image(systemName: "checkmark.circle")
                            .accessibilityLabel(lang.t("可暂存", "Ready to stage"))
                            .transition(reduceMotion ? .identity : .scale(scale: 0.82).combined(with: .opacity))
                    } else {
                        Text("\(remaining)").monospacedDigit()
                            .accessibilityLabel(lang.t("剩余 \(remaining) 处", "\(remaining) remaining"))
                    }
                }
            }
            .fixedSize()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: remaining == 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(enabled && hovered ? (selected ? 0.045 : 0.065) : 0))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovered)
        }
        .actionPointer()
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .contextMenu {
            if staged {
                Button(lang.t("重新解决冲突…", "Re-resolve Conflict…"), systemImage: "arrow.triangle.merge") {
                    session.reopen(file.path)
                }
                .disabled(session.isSaving)
            }
        }
        .help(Text(verbatim: file.path + (staged ? lang.t(" · 已暂存", " · Staged") : "")
                   + (dirty ? lang.t(" · 未保存", " · Unsaved") : "")))
        .accessibilityElement(children: .combine)
    }
}

struct MergeReviewHeadings: View {
    let document: MergeReviewDocument
    let status: RepositoryStatusSummary
    let operation: GitOperationInProgress?
    let lang: AppLanguage
    var split = MergePaneSplit()
    var readOnly = false

    var body: some View {
        let block = document.draft.activeAnchor?.block
        let current = status.isDetachedHead || status.currentBranch.isEmpty
            ? status.lastCommitHash.map { String($0.prefix(8)) } ?? "HEAD" : status.currentBranch
        let label = block?.theirsLabel ?? ""
        let incoming = label.isEmpty ? (operation?.sourceLabel ?? lang.t("传入版本", "Incoming version")) : label
        return GeometryReader { proxy in
            let widths = split.widths(for: proxy.size.width)
            HStack(spacing: 0) {
                heading(operation?.oursTitle(in: lang) ?? lang.t("当前 (HEAD)", "Current (HEAD)"),
                        detail: current, color: .blue)
                    .frame(width: widths.left)
                heading(lang.t("合并结果", "Merge Result"), detail: resultDetail,
                        color: .primary, editable: !readOnly)
                    .frame(width: widths.center)
                    .overlay(alignment: .leading) { rule }
                heading(operation?.theirsTitle(in: lang) ?? lang.t("传入分支", "Incoming"),
                        detail: incoming, color: .purple)
                    .frame(width: widths.right)
                    .overlay(alignment: .leading) { rule }
            }
            .frame(height: proxy.size.height)
        }
        .frame(height: 48)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var resultDetail: String {
        if readOnly { return lang.t("只读草稿", "Read-only draft") }
        guard document.isReopening else { return lang.t("可直接编辑", "Editable") }
        return document.hasChanges
            ? lang.t("本次修改未保存", "Unsaved edits")
            : lang.t("已载入上次结果", "Last result loaded")
    }

    private var rule: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1).allowsHitTesting(false)
    }

    private func heading(_ title: String, detail: String, color: Color, editable: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: editable ? "pencil" : "lock.fill")
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(verbatim: detail)
                    .font(.system(size: 11, design: editable ? .default : .monospaced))
                    .foregroundStyle(editable ? Color.secondary : color)
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .help(title + " · " + detail)
        .accessibilityElement(children: .combine)
        .accessibilityHint(editable ? "" : lang.t("只读", "Read only"))
    }
}
