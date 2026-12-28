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

    private var canSubmit: Bool {
        !isSubmitting && !model.isBusy && !branch.isRemote && name != branch.shortName && validationError == nil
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
                        .disabled(isSubmitting)
                        .onSubmit(submit)
                        .onChange(of: name) { errorMessage = nil }
                }
                if let errorMessage {
                    InlineErrorBanner(message: errorMessage) { self.errorMessage = nil }
                } else if !isSubmitting, let validationError {
                    Label(validationError, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(lang.t("仅重命名本地分支，保留远程跟踪关系和工作树路径。",
                            "Only the local branch is renamed. Remote tracking and the worktree path stay the same."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .glassCard()
        } footer: {
            HStack(spacing: 10) {
                if isSubmitting { ProgressView().controlSize(.small) }
                Spacer()
                Button(lang.t("取消", "Cancel"), role: .cancel) { dismiss() }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSubmitting)
                Button(lang.t("重命名", "Rename"), action: submit)
                    .buttonStyle(GlassPrimaryButtonStyle(size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isSubmitting)
        .onAppear { nameFocused = true }
        .onChange(of: nameFocused) {
            guard nameFocused, name == branch.shortName, let slash = name.lastIndex(of: "/") else { return }
            selection = TextSelection(range: name.index(after: slash)..<name.endIndex)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let newName = name
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                // The model clears pendingBranchRename on success before refreshing related workspaces.
                try await model.renameBranch(branch, to: newName)
            } catch {
                isSubmitting = false
                errorMessage = error.localizedDescription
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
