import SwiftUI

struct BranchDeletionSheet: View {
    @Bindable var model: RepositoryWorkspaceModel
    let plan: BranchDeletionPlan
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @State private var scope: BranchDeletionPlan.Scope = .local

    private var confirmTitle: String {
        if plan.isCleanup {
            return lang.t("删除 \(plan.names.count) 个本地分支", "Delete \(plan.names.count) Local Branches")
        }
        return scope == .local
            ? lang.t("删除本地分支", "Delete Local Branch")
            : lang.t("删除本地和远程分支", "Delete Local and Remote Branches")
    }

    var body: some View {
        GlassSheetContainer(accentIndex: model.repository.accentIndex) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 27))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(plan.isCleanup
                         ? lang.t("清理已合并的分支？", "Clean up merged branches?")
                         : lang.t("删除分支？", "Delete branch?"))
                        .font(.system(size: 16, weight: .bold))
                    Text(model.repository.name)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                if plan.isCleanup {
                    Text(lang.t("只删除下列本地分支，远程分支将保留。", "Only these local branches will be deleted. Remote branches will be kept."))
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(plan.names, id: \.self) { name in
                                branchLabel(name, remote: false)
                            }
                        }
                    }
                    .frame(height: min(200, CGFloat(plan.names.count * 28 + 12)))
                    .glassCard(cornerRadius: 12, padding: 12)
                } else if let name = plan.names.first {
                    VStack(alignment: .leading, spacing: 10) {
                        branchLabel(name, remote: false)
                        if let remote = plan.remoteName {
                            Divider()
                            branchLabel(remote, remote: true)
                        }
                    }
                    .glassCard(cornerRadius: 12, padding: 12)
                    if plan.remoteName != nil {
                        Picker(lang.t("删除范围", "Deletion scope"), selection: $scope) {
                            Text(lang.t("仅删除本地分支", "Delete the local branch only"))
                                .tag(BranchDeletionPlan.Scope.local)
                            Text(lang.t("同时删除本地和远程分支", "Delete both local and remote branches"))
                                .tag(BranchDeletionPlan.Scope.localAndRemote)
                        }
                        .labelsHidden()
                        .pickerStyle(.radioGroup)
                        if scope == .localAndRemote {
                            note(lang.t("远程分支会从服务器删除，影响所有协作者。两端的提交都必须已合入当前分支。",
                                        "This affects all collaborators. Both branches must be merged into the current branch."),
                                 warning: true)
                        } else {
                            note(lang.t("远程分支将保留，其他协作者不受影响。", "The remote branch will be kept for other collaborators."))
                        }
                    } else {
                        note(lang.t("无法确认关联的远程分支，只能删除本地分支。",
                                    "No remote tracking branch could be verified. Only local deletion is available."))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } footer: {
            HStack(spacing: 10) {
                Spacer()
                Button(lang.t("取消", "Cancel"), role: .cancel) { dismiss() }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle, role: .destructive) {
                    let selection = scope
                    Task { await model.confirmBranchDeletion(plan, scope: selection) }
                }
                .buttonStyle(GlassDestructiveButtonStyle(filled: true, size: .regular))
                .disabled(model.isBusy || (scope == .localAndRemote && plan.remoteName == nil))
            }
        }
        .frame(width: 468)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func branchLabel(_ name: String, remote: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(remote ? lang.t("远程", "Remote") : lang.t("本地", "Local"),
                  systemImage: remote ? "cloud" : "arrow.triangle.branch")
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(verbatim: name)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String, warning: Bool = false) -> some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle.fill" : "info.circle")
            .font(.system(size: 12))
            .foregroundStyle(warning ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 32, alignment: .topLeading)
    }
}
