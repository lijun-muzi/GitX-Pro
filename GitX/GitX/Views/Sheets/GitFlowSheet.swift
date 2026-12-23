import SwiftUI

struct GitFlowSheet: View {
    @Bindable var model: RepositoryWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang
    @State private var config = GitFlowConfiguration()
    @State private var loaded = false
    @State private var error: String?

    private var defaults: GitFlowConfiguration { .defaults(for: model.branches) }
    private var accent: Int { model.repository.accentIndex }

    var body: some View {
        GlassSheetContainer(accentIndex: accent) {
            HStack(spacing: 12) {
                GlassSheetBadgeIcon(symbol: "point.3.connected.trianglepath.dotted", accentIndex: accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(lang.t("初始化 Git Flow", "Initialize Git Flow"))
                        .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    Text(model.repository.name)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if model.isBusy || (!loaded && error == nil) {
                    ProgressView().controlSize(.small)
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 9) {
                    field(lang.t("生产环境分支", "Production branch"), $config.production)
                    field(lang.t("开发分支", "Development branch"), $config.development)
                    GlassHairlineDivider()
                    field(lang.t("功能分支前缀", "Feature prefix"), $config.feature)
                    field(lang.t("发布分支前缀", "Release prefix"), $config.release)
                    field(lang.t("补丁分支前缀", "Hotfix prefix"), $config.hotfix)
                    field(lang.t("版本标签前缀", "Version tag prefix"), $config.versionTag,
                          placeholder: lang.t("可留空", "Optional"))
                }
                .glassCard(cornerRadius: 16, padding: 14)
                .disabled(!loaded || model.isBusy)

                Text(lang.t(
                    "仅保存到本仓库，不切换分支。缺少的分支优先从同名 origin 分支创建，否则生产分支基于当前提交，开发分支基于生产分支。",
                    "Saves locally without switching branches. Missing branches start at the matching origin ref when available. Otherwise production starts at HEAD and development at production."
                ))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if let error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .lineLimit(3)
                        .help(error)
                }
            }
        } footer: {
            HStack(spacing: 10) {
                Button(lang.t("使用默认设置", "Use Defaults")) {
                    let support = config.support
                    config = defaults
                    config.support = support
                    error = nil
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                .disabled(!loaded)
                Spacer()
                Button(lang.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(lang.t("确定", "Confirm")) {
                    Task { await save() }
                }
                .buttonStyle(GlassPrimaryButtonStyle(accentIndex: accent, size: .regular))
                .keyboardShortcut(.defaultAction)
                .disabled(!loaded)
            }
            .disabled(model.isBusy)
        }
        .frame(width: 510)
        .interactiveDismissDisabled(model.isBusy)
        .task {
            do {
                config = try await GitService.gitFlowConfiguration(at: model.repository.path, defaults: defaults)
                loaded = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, placeholder: String = "") -> some View {
        GlassFieldRow(label: label, labelWidth: 135) {
            TextField(placeholder, text: text)
                .accessibilityLabel(label)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .glassInputField(minHeight: 31)
        }
    }

    private func save() async {
        guard loaded, !model.isBusy else { return }
        error = nil
        await model.performAction(lang.t("初始化 Git Flow", "Initialize Git Flow")) {
            do {
                try await GitService.initializeGitFlow(at: model.repository.path, config: config)
            } catch {
                self.error = error.localizedDescription
                throw error
            }
            await model.loadBranchesAndMeta(force: true)
            await model.loadHistory(reset: true, preserveSelection: true)
            dismiss()
        }
    }
}
