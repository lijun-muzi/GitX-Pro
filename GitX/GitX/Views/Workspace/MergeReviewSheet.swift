import SwiftUI

struct MergeReviewSheet: View {
    let model: RepositoryWorkspaceModel
    let session: MergeReviewSession
    var size = MergeReviewLayout.sheetSize(for: (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size)
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation: Action?
    @State private var wrapsLines = false
    @State private var retrying = false
    @State private var input = MergeReviewInput()
    @State private var staged: (path: String, nextRequest: UUID)?

    private enum Action {
        case close
        case inline
        case reload
    }

    private var canWrite: Bool {
        !model.isBusy && !session.isSaving && !model.statusSummary.isMissing &&
        session.canWrite(in: model.mergeReviewState)
    }

    private var invalidatedNotice: String {
        lang.t("合并状态已变化，未保存的草稿仅供复制。",
               "The merge state has changed. Unsaved drafts are available only for copying.")
    }

    var body: some View {
        let request = session.request
        GeometryReader { bounds in
            GlassSheetContainer {
                header(width: bounds.size.width)
            } content: {
                VStack(spacing: 0) {
                    if model.mergeReviewState.refreshFailed && session.matches(model.mergeReviewState) {
                        HStack {
                            Label(lang.t("已暂存的冲突列表刷新失败。", "Couldn’t refresh the list of staged conflicts."),
                                  systemImage: "exclamationmark.triangle")
                            Spacer()
                            Button(lang.t("重试", "Retry")) {
                                guard !retrying, !session.isSaving else { return }
                                retrying = true
                                Task {
                                    await model.refreshStatusAndChanges()
                                    retrying = false
                                }
                            }
                            .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                            .disabled(retrying || model.isBusy)
                        }
                        .font(.callout)
                        .padding(8)
                    }
                    MergeReviewColumns(session: session, lang: lang) { split in
                        detail(split: split)
                    }
                }
                .workspacePanel()
                .disabled(session.isSaving)
            } footer: {
                footer
            }
        }
        .mergeReviewWindow(initial: size, input: input)
        .interactiveDismissDisabled(session.isSaving || session.hasDrafts)
        .task(id: request?.id) {
            guard let request, session.matches(model.mergeReviewState) else { return }
            await session.load(request, inline: model.activeConflictFile)
        }
        .onChange(of: model.mergeReviewState, initial: true) { _, state in
            session.sync(with: state)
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

    private func header(width: CGFloat) -> some View {
        let compact = width < 830
        return HStack(spacing: compact ? 9 : 14) {
            if width >= 680 { GlassSheetBadgeIcon(symbol: "rectangle.split.3x1") }
            VStack(alignment: .leading, spacing: 4) {
                Text(lang.t("冲突详情", "Conflict Details"))
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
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

            MergeReviewWrapButton(wrapsLines: $wrapsLines, compact: compact, lang: lang)
                .disabled(session.isSaving || session.current == nil)
            if let document = session.current, !session.detachedPaths.contains(document.snapshot.parsed.path) {
                navigation(document, compact: width < 680)
                    .fixedSize()
                    .disabled(session.isSaving)
            }
        }
    }

    private func navigation(_ document: MergeReviewDocument, compact: Bool) -> some View {
        let draft = document.draft
        return HStack(spacing: 8) {
            MergeReviewProgress(total: draft.anchors.count, remaining: draft.remainingCount, compact: compact, lang: lang,
                                staged: document.isReopening, edited: document.hasChanges)
                .id(draft.documentID)
                .padding(.trailing, 4)
            ForEach([-1, 1], id: \.self) { step in
                let title = step < 0 ? lang.t("上一处冲突", "Previous Conflict") : lang.t("下一处冲突", "Next Conflict")
                Button {
                    session.navigate(by: step)
                } label: {
                    Label(title, systemImage: step < 0 ? "chevron.up" : "chevron.down")
                        .labelStyle(.iconOnly)
                }
                .mergeReviewButton(round: true)
                .help(title)
                .keyboardShortcut(step < 0 ? .upArrow : .downArrow, modifiers: [.option, .command])
            }
        }
    }

    @ViewBuilder
    private func detail(split: MergePaneSplit) -> some View {
        if let document = session.current {
            let invalidated = !session.matches(model.mergeReviewState)
            let readOnly = invalidated || session.detachedPaths.contains(document.snapshot.parsed.path)
            VStack(spacing: 0) {
                MergeReviewHeadings(document: document, status: invalidated ? .init(currentBranch: "") : model.statusSummary,
                                    operation: invalidated ? nil : model.operationInProgress, lang: lang, split: split, readOnly: readOnly)
                GlassHairlineDivider()
                if invalidated {
                    saveWarning(invalidatedNotice, canReload: false)
                } else if let error = document.saveError {
                    saveWarning(error, canReload: session.canReload(in: model.mergeReviewState))
                } else if !canWrite && !session.isSaving && !model.isBusy {
                    saveWarning(lang.t("此文件的冲突已变化，请先复制需要保留的草稿。", "This conflict changed. Copy any draft text you want to keep."),
                                canReload: session.canReload(in: model.mergeReviewState))
                } else if document.isReopening && document.draft.activeAnchor?.crossedBoundary == true {
                    saveWarning(lang.t("无法唯一定位此段，请直接编辑合并结果。",
                                       "This block cannot be located uniquely. Edit the merge result directly."), canReload: false)
                }
                MergeThreePaneEditor(snapshot: document.snapshot, draft: Binding(
                    get: { document.draft },
                    set: { if !session.isSaving, session.current === document { document.draft = $0 } }
                ), lang: lang, split: split, wrapsLines: wrapsLines)
                .disabled(readOnly || session.isSaving)
                .onChange(of: document.draft.revision) { if staged != nil { staged = nil } }
                .id(document.draft.documentID)
            }
        } else if !session.matches(model.mergeReviewState) {
            Label(invalidatedNotice, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .padding()
        } else if let error = session.loadError, let file = session.request?.file {
            VStack(spacing: 14) {
                Image(systemName: "doc.badge.ellipsis").font(.largeTitle).foregroundStyle(.secondary)
                Text(error).multilineTextAlignment(.center).frame(maxWidth: 420).textSelection(.enabled)
                if file.isConflicted, session.inlineTarget(keeping: model.activeConflictFile) != file.path {
                    Text(lang.t("就地编辑器还有另一份文件的未保存选择，请先返回处理。",
                                "Return to the inline editor to finish your unsaved choices in the other file first."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                HStack(spacing: 10) {
                    Button(lang.t("重试", "Retry")) { session.reload(from: model.mergeReviewState) }
                        .buttonStyle(GlassSecondaryButtonStyle())
                    if file.isConflicted {
                        Button(lang.t("返回就地编辑器", "Open Inline Editor")) { request(.inline) }
                            .buttonStyle(GlassSecondaryButtonStyle(tint: .accentColor))
                    }
                }
            }
            .padding()
        } else if session.request != nil {
            ProgressView(lang.t("正在读取冲突…", "Loading conflict…"))
        } else if !model.mergeReviewState.refreshFailed {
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
            } else if let staged, staged.nextRequest == session.request?.id, canWrite {
                let name = (staged.path as NSString).lastPathComponent
                let count = session.unresolvedCount
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(lang.t("已暂存 \(name)", "Staged \(name)"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(staged.path)
                    Text(lang.t("· 剩余 \(count) 个冲突文件", count == 1 ? "· 1 file remaining" : "· \(count) files remaining"))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
                .font(.callout)
            } else if let document = session.current, canWrite {
                Text(document.isReopening && !document.hasChanges
                     ? lang.t("已载入上次暂存的结果，修改后可再次保存。", "Previous staged result loaded. Edit it to save again.")
                     : lang.t("只暂存当前文件，不会自动提交。", "Only this file will be staged. No commit will be made."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button(lang.t("关闭", "Close")) { request(.close) }
                .mergeReviewButton()
                .keyboardShortcut(.cancelAction)
                .disabled(session.isSaving)
            Button(lang.t("保存并暂存当前文件", "Save & Stage File")) {
                guard let document = session.current, canWrite, document.readyToSave else { return }
                // The editor owns the live input hint. Cancelling composition need not change the draft.
                guard !input.hasMarkedText else { return }
                staged = nil
                Task {
                    guard await session.save(document, in: model) else { return }
                    if session.files.isEmpty && !model.mergeReviewState.refreshFailed && session.matches(model.mergeReviewState) {
                        dismiss()
                    } else if let next = session.request {
                        staged = (document.snapshot.parsed.path, next.id)
                    }
                }
            }
            .mergeReviewButton(prominent: true)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!canWrite || session.current?.readyToSave != true)
            .help(lang.t("处理完当前文件的所有冲突后保存并暂存，不会提交。", "Review all conflicts in this file to save and stage it without committing."))
        }
    }

    private func request(_ action: Action) {
        guard !session.isSaving else { return }
        let needsConfirmation: Bool
        if case .reload = action {
            needsConfirmation = session.current?.hasChanges == true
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
            session.reload(from: model.mergeReviewState)
        case .inline:
            // Returning to an existing inline edit must not reload it, or
            // replace unsaved choices for another file just to show a fallback.
            if session.matches(model.mergeReviewState) {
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
