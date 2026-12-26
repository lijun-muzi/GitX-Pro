import SwiftUI

struct BranchPushSheet: View {
    let model: RepositoryWorkspaceModel
    let request: RepositoryWorkspaceModel.PendingPush
    @Environment(\.appLanguage) private var lang
    @State private var target: BranchPush.Target?

    private var choice: BranchPush { request.choice }
    private var forceUpstream: Bool { choice.forceWithLease && target == .upstream }

    var body: some View {
        GlassSheetContainer {
            HStack(spacing: 12) {
                GlassSheetBadgeIcon(symbol: "arrow.up.circle")
                VStack(alignment: .leading, spacing: 3) {
                    Text(lang.t("选择推送目标", "Choose Push Destination")).font(.headline)
                    Text(model.repository.name).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if request.afterCommit {
                        Label(lang.t("已在本地提交，取消推送会保留该提交。",
                                     "Committed locally. Cancelling the push keeps this commit."),
                              systemImage: "checkmark.circle")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lang.t("本地分支", "Local branch") + " · " + choice.tip.prefix(8))
                            .foregroundStyle(.secondary)
                        branchName(choice.local).textSelection(.enabled)
                    }
                    Text(lang.t("本地分支与上游名称不同。本次推送会保留原跟踪关系。",
                                "Local and upstream names differ. This push keeps the current tracking relationship."))
                    if choice.forceWithLease {
                        Label(lang.t("强制推送到上游可能覆盖远端提交历史（--force-with-lease）。",
                                     "Force pushing to the upstream may overwrite remote history (--force-with-lease)."),
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                    option(.upstream, title: lang.t("推送到上游", "Push to upstream"), name: choice.upstreamLabel)
                    option(.sameName, title: lang.t("新建同名远程分支（仅新建）", "Create same-name branch (new only)"),
                           name: choice.sameNameLabel)
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: request.afterCommit || choice.forceWithLease ? 318 : 274)
        } footer: {
            HStack(spacing: 10) {
                Spacer()
                Button(lang.t("取消", "Cancel"), role: .cancel) { model.cancelPush(request) }
                    .buttonStyle(GlassSecondaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Group {
                    if forceUpstream {
                        Button(lang.t("强制推送到上游", "Force Push to Upstream"), role: .destructive, action: confirm)
                            .buttonStyle(GlassDestructiveButtonStyle(filled: true))
                    } else {
                        Button(target == .sameName ? lang.t("新建并推送", "Create and Push") : lang.t("推送", "Push"),
                               action: confirm)
                            .buttonStyle(GlassPrimaryButtonStyle())
                    }
                }
                .disabled(target == nil || model.isBusy)
            }
        }
        .frame(width: 484)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand { model.cancelPush(request) }
    }

    private func branchName(_ name: String) -> some View {
        Text(verbatim: name)
            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func option(_ value: BranchPush.Target, title: String, name: String) -> some View {
        Button {
            target = value
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: target == value ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(target == value ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    branchName(name).foregroundStyle(.secondary)
                }
            }
            .glassCard(padding: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(target == value ? .isSelected : [])
    }

    private func confirm() {
        guard let target else { return }
        Task { await model.confirmPush(request, target: target) }
    }
}
