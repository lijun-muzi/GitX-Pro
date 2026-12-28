import SwiftUI

struct BranchRenameSheet: View {
    let model: RepositoryWorkspaceModel
    let branch: GitBranch
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang
    @FocusState private var nameFocused: Bool
    @State private var name: String
    @State private var selection: TextSelection?
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var recoveryMessage: String?
    @State private var remotePlan: BranchRenameRemotePlan?
    @State private var remoteUnavailableReason: String?
    @State private var syncRemote = false

    init(model: RepositoryWorkspaceModel, branch: GitBranch) {
        self.model = model
        self.branch = branch
        // Match the macOS field editor's UTF-16 offsets when selecting a non-ASCII suffix.
        _name = State(initialValue: NSString(string: branch.shortName) as String)
    }

    private var validationError: String? {
        guard name != branch.shortName else { return nil }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return lang.t("请输入新分支名。", "Enter a new branch name.")
        }
        // Catch common input mistakes here. Git validates the exact name again on submit.
        if name.hasPrefix("-") || name.hasPrefix("/") || name.hasSuffix("/") || name.hasSuffix(".")
            || name.contains("//") || name.contains("..") || name.contains("@{") || name == "HEAD"
            || name.utf8.contains(where: { $0 <= 32 || $0 == 127 })
            || name.contains(where: { "~^:?*[\\".contains($0) })
            || name.split(separator: "/").contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".lock") }) {
            return lang.t("分支名无效，请检查字符和斜杠位置。", "Invalid branch name. Check the characters and slashes.")
        }
        if model.branches.contains(where: { !$0.isRemote && $0.shortName == name }) {
            return lang.t("已有同名本地分支，请换一个名称。", "A local branch with this name already exists.")
        }
        return nil
    }

    private var remoteSpellingConflict: Bool {
        guard syncRemote, let remotePlan else { return false }
        // Swift considers canonically equivalent spellings equal. Git compares the ref bytes.
        return name == remotePlan.oldName && !name.utf8.elementsEqual(remotePlan.oldName.utf8)
    }

    private var canSubmit: Bool {
        !isSubmitting && recoveryMessage == nil && !model.isBusy && !branch.isRemote
            && name != branch.shortName && validationError == nil && !remoteSpellingConflict
            && (!syncRemote || remotePlan != nil)
    }

    private var confirmTitle: String {
        guard syncRemote, let remotePlan else { return lang.t("重命名", "Rename") }
        return name != branch.shortName && name.utf8.elementsEqual(remotePlan.oldName.utf8)
            ? lang.t("仅重命名本地分支", "Rename Local Only")
            : lang.t("重命名本地和远程", "Rename Both")
    }

    var body: some View {
        GlassSheetContainer {
            HStack(spacing: 12) {
                GlassSheetBadgeIcon(symbol: "pencil")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(lang.t("重命名分支", "Rename Branch"))
                        .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    Text(verbatim: branch.shortName)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(Text(verbatim: branch.shortName))
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                let label = lang.t("新分支名", "New Branch Name")
                GlassFieldRow(label: label) {
                    TextField(label, text: $name, selection: $selection)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .focused($nameFocused)
                        .background {
                            if nameFocused { BranchSelectionReveal().allowsHitTesting(false) }
                        }
                        .glassInputField(minHeight: 36)
                        .disabled(isSubmitting || recoveryMessage != nil)
                        .onSubmit(submit)
                        .onChange(of: name) { errorMessage = nil }
                }
                if let recoveryMessage {
                    boundedDetails {
                        warning(recoveryMessage)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                } else {
                    if let errorMessage {
                        InlineErrorBanner(message: errorMessage) { self.errorMessage = nil }
                    } else if !isSubmitting, let validationError {
                        Label(validationError, systemImage: "exclamationmark.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    remoteOptions
                }
            }
            .glassCard()
        } footer: {
            HStack(spacing: 10) {
                if isSubmitting { ProgressView().controlSize(.small) }
                Spacer()
                Button(recoveryMessage == nil ? lang.t("取消", "Cancel") : lang.t("关闭", "Close"), role: .cancel) { dismiss() }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSubmitting)
                if recoveryMessage == nil {
                    Button(confirmTitle, action: submit)
                        .buttonStyle(GlassPrimaryButtonStyle(size: .regular))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSubmit)
                }
            }
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isSubmitting)
        .onAppear { nameFocused = true }
        .task(id: branch.id) { await loadRemotePlan() }
        .onChange(of: nameFocused) {
            guard nameFocused, name == branch.shortName, let slash = name.lastIndex(of: "/") else { return }
            selection = TextSelection(range: name.index(after: slash)..<name.endIndex)
        }
    }

    private var remoteOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(lang.t("同步重命名远程分支", "Also rename the remote branch"), isOn: $syncRemote)
                .toggleStyle(.checkbox)
                .disabled(remotePlan == nil || isSubmitting)
                .onChange(of: syncRemote) { errorMessage = nil }
            VStack(alignment: .leading, spacing: 6) {
                if let plan = remotePlan, syncRemote {
                    remotePreview(plan)
                } else if remotePlan == nil {
                    Text(verbatim: remoteUnavailableReason ?? lang.t("正在检查本地跟踪配置…", "Checking local tracking settings…"))
                } else {
                    Text(lang.t("仅重命名本地分支，保留远程跟踪关系和工作树路径。",
                                "Only the local branch is renamed. Remote tracking and the worktree path stay the same."))
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func remotePreview(_ plan: BranchRenameRemotePlan) -> some View {
        let oldPath = "\(plan.remoteName)/\(plan.oldName)"
        if remoteSpellingConflict {
            boundedDetails { remotePath(oldPath) }
            warning(lang.t("新名称与原远程名看起来相同，Git 却将它们视为不同名称。请换一个名称，或取消同步以仅重命名本地分支。",
                           "Git treats these identical-looking names as different. Choose another name or uncheck remote rename to rename locally."))
        } else if name != branch.shortName && name == plan.oldName {
            boundedDetails { remotePath(oldPath) }
            Text(lang.t("远程名称已匹配。仅重命名本地分支，保留原有跟踪关系。",
                        "The remote name already matches. Only the local branch will be renamed. Tracking stays the same."))
        } else {
            if plan.oldName != branch.shortName {
                warning(lang.t("上游名称与本地分支不同，请核对原远程分支。",
                               "The upstream name differs. Check the old remote branch."))
            }
            boundedDetails {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    GridRow(alignment: .firstTextBaseline) {
                        Text(lang.t("原远程分支", "Old remote branch")).fixedSize()
                        remotePath(oldPath)
                    }
                    GridRow(alignment: .firstTextBaseline) {
                        Text(lang.t("新远程分支", "New remote branch")).fixedSize()
                        if name != branch.shortName && validationError == nil {
                            remotePath("\(plan.remoteName)/\(name)")
                        } else {
                            Text(lang.t("请输入有效的新名称", "Enter a valid new name"))
                        }
                    }
                }
            }
            Text(lang.t("移除旧远程名称，保留原远程提交。本地未推送的提交不会上传。",
                        "The old remote name will be removed. The remote commit stays the same. Unpushed local commits will not be uploaded."))
        }
    }

    private func warning(_ message: String) -> some View {
        Label {
            Text(verbatim: message).foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func boundedDetails<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ViewThatFits(in: .vertical) {
            content()
            SlimScrollView { content().padding(.trailing, 10) }
                .scrollIndicatorsFlash(onAppear: true)
        }
        .frame(maxHeight: 156, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func remotePath(_ path: String) -> some View {
        Text(verbatim: path)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .help(Text(verbatim: path))
            .textSelection(.enabled)
    }

    private func loadRemotePlan() async {
        syncRemote = false
        remotePlan = nil
        remoteUnavailableReason = nil
        do {
            let plan = try await model.branchRenameRemotePlan(for: branch)
            guard !Task.isCancelled else { return }
            remotePlan = plan
            if plan == nil {
                remoteUnavailableReason = lang.t("未设置远程上游，只能重命名本地分支。",
                                                "No remote upstream is set. Only the local branch can be renamed.")
            }
        } catch {
            guard !Task.isCancelled else { return }
            remoteUnavailableReason = error is GitError || !(error is LocalizedError)
                ? lang.t("无法核对远程上游，只能重命名本地分支。",
                         "Could not verify the upstream. Only the local branch can be renamed.")
                : error.localizedDescription
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let newName = name
        let plan = syncRemote ? remotePlan : nil
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                // The model clears pendingBranchRename on success before refreshing related workspaces.
                try await model.renameBranch(branch, to: newName, syncRemote: plan)
            } catch let error as BranchRenameRecoveryError {
                isSubmitting = false
                recoveryMessage = error.localizedDescription
            } catch {
                isSubmitting = false
                errorMessage = plan != nil && (error is GitError || !(error is LocalizedError))
                    ? lang.t("同步重命名失败，请检查远程分支和权限。", "Could not rename both branches. Check the remote branch and permissions.")
                    : error.localizedDescription
                nameFocused = true
            }
        }
    }
}

private struct BranchSelectionReveal: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let anchor = NSView()
        // SwiftUI applies the suffix selection after focus, without scrolling the field editor.
        DispatchQueue.main.async { [weak anchor] in
            guard let anchor, let editor = anchor.window?.firstResponder as? NSTextView,
                  editor.isFieldEditor, !editor.hasMarkedText(),
                  editor.convert(editor.visibleRect, to: anchor).intersects(anchor.bounds) else { return }
            let range = editor.selectedRange()
            guard range.location > 0, range.length > 0 else { return }
            editor.scrollRangeToVisible(range)
        }
        return anchor
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
