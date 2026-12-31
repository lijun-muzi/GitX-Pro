import SwiftUI

enum MergeReviewLayout {
    static func sheetSize(for visible: CGSize?) -> CGSize {
        let target = CGSize(width: 1380, height: 820)
        guard let visible else { return target }
        return CGSize(width: min(target.width, max(1, floor(visible.width * 0.92))),
                      height: min(target.height, max(1, min(floor(visible.height * 0.92), visible.height - 80))))
    }
}

struct MergeReviewSheet: View {
    let model: RepositoryWorkspaceModel
    let session: MergeReviewSession
    var size = MergeReviewLayout.sheetSize(for: (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size)
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation: Action?

    private enum Action {
        case close
        case inline
        case reload
    }

    private var compact: Bool { size.width < 1020 }
    private var canWrite: Bool {
        !model.isBusy && !session.isSaving && !model.statusSummary.isMissing &&
        model.repository.path == session.repoPath &&
        model.conflictedFiles.contains { $0.path == session.selectedPath }
    }

    var body: some View {
        let request = session.request
        GlassSheetContainer {
            header
        } content: {
            HStack(spacing: 0) {
                if !compact {
                    MergeReviewFileList(session: session, lang: lang)
                        .frame(width: 208)
                    Divider()
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
            .workspacePanel()
            .disabled(session.isSaving)
        } footer: {
            footer
        }
        .frame(width: size.width, height: size.height)
        .presentationSizing(.fitted)
        .interactiveDismissDisabled(session.isSaving || session.hasDrafts)
        .task(id: request?.id) {
            guard let request else { return }
            await session.load(request, inline: model.activeConflictFile)
        }
        .onChange(of: model.conflictedFiles) { _, conflicts in
            if model.repository.path == session.repoPath { session.sync(conflicts) }
        }
        .alert(discardTitle, isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { action in
            Button(lang.t("取消", "Cancel"), role: .cancel) {}
            Button(lang.t("放弃更改", "Discard Changes"), role: .destructive) { perform(action) }
        } message: { action in
            if case .reload = action {
                Text(lang.t("只会放弃当前文件在此窗口中的草稿。", "Only the current file’s draft in this window will be discarded."))
            } else {
                Text(lang.t("此窗口中的未保存草稿会丢失。已暂存的文件不受影响。",
                            "Unsaved drafts in this window will be lost. Staged files will be kept."))
            }
        }
    }

    private var discardTitle: String {
        if case .reload = confirmation { return lang.t("放弃草稿并重新加载？", "Discard this draft and reload?") }
        return lang.t("放弃未保存的草稿？", "Discard unsaved drafts?")
    }

    private var header: some View {
        HStack(spacing: 12) {
            GlassSheetBadgeIcon(symbol: "rectangle.split.3x1")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(lang.t("冲突详情", "Conflict Details"))
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    if compact { fileMenu }
                }
                if let path = session.selectedPath {
                    Text(verbatim: path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let document = session.current {
                navigation(document)
                    .fixedSize()
                    .disabled(session.isSaving)
            }
        }
    }

    private var fileMenu: some View {
        Menu {
            ForEach(session.files, id: \.path) { file in
                Button {
                    session.select(file.path)
                } label: {
                    let name = (session.documents[file.path]?.draft.isDirty == true ? "● " : "") + file.path
                    if file.path == session.selectedPath {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(verbatim: name)
                    }
                }
            }
        } label: {
            Label(lang.t("\(session.files.count) 个文件", "Files (\(session.files.count))"), systemImage: "list.bullet")
        }
        .fixedSize()
        .disabled(session.isSaving)
    }

    private func navigation(_ document: MergeReviewDocument) -> some View {
        let draft = document.draft
        let count = draft.remainingCount
        let remaining = count == 0 ? lang.t("本文件已处理", "File reviewed")
                                   : lang.t("剩余 \(count) 处", "\(count) remaining")
        return HStack(spacing: 8) {
            Label(remaining, systemImage: count == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(count == 0 ? Color.green : Color.secondary)
                .monospacedDigit()
                .padding(.trailing, 4)
            ForEach([-1, 1], id: \.self) { step in
                let title = step < 0 ? lang.t("上一处冲突", "Previous Conflict") : lang.t("下一处冲突", "Next Conflict")
                Button {
                    document.draft.navigate(by: step)
                } label: {
                    Label(title, systemImage: step < 0 ? "chevron.up" : "chevron.down")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(GlassSecondaryButtonStyle())
                .help(title)
                .keyboardShortcut(step < 0 ? .upArrow : .downArrow, modifiers: [.option, .command])
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let document = session.current {
            VStack(spacing: 0) {
                MergeReviewHeadings(document: document, status: model.statusSummary,
                                    operation: model.operationInProgress, lang: lang)
                GlassHairlineDivider()
                if let error = document.saveError {
                    saveWarning(error, canReload: canWrite)
                } else if !canWrite && !session.isSaving && !model.isBusy {
                    saveWarning(lang.t("此文件的冲突已变化，请先复制需要保留的草稿。", "This conflict changed. Copy any draft text you want to keep."),
                                canReload: false)
                }
                MergeThreePaneEditor(snapshot: document.snapshot, draft: Binding(
                    get: { document.draft },
                    set: { if !session.isSaving, session.current === document { document.draft = $0 } }
                ), lang: lang)
                .id(document.draft.documentID)
            }
        } else if let error = session.loadError, let file = session.request?.file {
            VStack(spacing: 14) {
                Image(systemName: "doc.badge.ellipsis").font(.largeTitle).foregroundStyle(.secondary)
                Text(error).multilineTextAlignment(.center).frame(maxWidth: 420).textSelection(.enabled)
                if session.inlineTarget(keeping: model.activeConflictFile) != file.path {
                    Text(lang.t("就地编辑器还有另一份文件的未保存选择，请先返回处理。",
                                "Return to the inline editor to finish your unsaved choices in the other file first."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                HStack(spacing: 10) {
                    Button(lang.t("重试", "Retry")) { session.reload() }
                        .buttonStyle(GlassSecondaryButtonStyle())
                    Button(lang.t("返回就地编辑器", "Open Inline Editor")) { request(.inline) }
                        .buttonStyle(GlassSecondaryButtonStyle(tint: .accentColor))
                }
            }
            .padding()
        } else if session.request != nil {
            ProgressView(lang.t("正在读取冲突…", "Loading conflict…"))
        } else {
            Label(lang.t("没有待处理的冲突文件", "No conflicted files left"), systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func saveWarning(_ message: String, canReload: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(verbatim: message).font(.callout).textSelection(.enabled)
            Spacer(minLength: 0)
            if canReload {
                Button(lang.t("重新加载", "Reload")) { request(.reload) }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                    .fixedSize()
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.1))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if session.isSaving {
                ProgressView().controlSize(.small)
                Text(lang.t("正在保存…", "Saving…"))
            } else if session.current != nil {
                Text(lang.t("只暂存当前文件，不会自动提交。", "Only this file will be staged. No commit will be made."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button(lang.t("关闭", "Close")) { request(.close) }
                .buttonStyle(GlassSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(session.isSaving)
                .fixedSize()
            Button(lang.t("保存并暂存当前文件", "Save & Stage File")) {
                guard let document = session.current, canWrite else { return }
                Task {
                    await session.save(document) { snapshot, result in
                        try await model.saveMergeReview(snapshot, result: result, repoPath: session.repoPath)
                    }
                    if session.files.isEmpty { dismiss() }
                }
            }
            .buttonStyle(GlassPrimaryButtonStyle())
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!canWrite || session.current?.draft.remainingCount != 0)
            .fixedSize()
            .help(lang.t("处理完当前文件的所有冲突后保存并暂存，不会提交。", "Review all conflicts in this file to save and stage it without committing."))
        }
    }

    private func request(_ action: Action) {
        guard !session.isSaving else { return }
        let needsConfirmation: Bool
        if case .reload = action {
            needsConfirmation = session.current?.draft.isDirty == true
        } else {
            needsConfirmation = session.hasDrafts
        }
        if needsConfirmation { confirmation = action } else { perform(action) }
    }

    private func perform(_ action: Action) {
        guard !session.isSaving else { return }
        switch action {
        case .close:
            dismiss()
        case .reload:
            session.reload()
        case .inline:
            // Returning to an existing inline edit must not reload it, or
            // replace unsaved choices for another file just to show a fallback.
            if model.repository.path == session.repoPath {
                if let target = session.inlineTarget(keeping: model.activeConflictFile),
                   model.selectedFile?.path != target,
                   let live = model.conflictedFiles.first(where: { $0.path == target }) {
                    model.selectFile(live, staged: false)
                }
                if model.selectedTab != .history || !model.isSelectingUncommittedInHistory {
                    model.selectedTab = .changes
                }
            }
            dismiss()
        }
    }
}
