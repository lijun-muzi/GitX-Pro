import SwiftUI

struct GitFlowSheet: View {
    private enum Page { case start, finish, settings }

    @Bindable var model: RepositoryWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang
    @State private var saved: GitFlowConfiguration?
    @State private var config = GitFlowConfiguration()
    @State private var page = Page.settings
    @State private var loaded = false
    @State private var error: String?
    @State private var kind = GitFlowKind.feature
    @State private var suffix = ""
    @State private var selection = ""
    @State private var annotate = true
    @State private var message = ""
    @State private var deleteBranch = true
    @State private var push = false
    @State private var remote = ""
    @State private var confirming = false

    private var defaults: GitFlowConfiguration { .defaults(for: model.branches) }
    private var accent: Int { model.repository.accentIndex }
    private var path: String { model.repository.path }
    private var branches: [GitFlowBranch] {
        guard let saved else { return [] }
        return model.localBranches.compactMap { GitFlowBranch($0.name, config: saved) }
    }
    private var selected: GitFlowBranch? { branches.first { $0.name == selection } }
    private var newName: String {
        let prefix = kind.prefix(in: saved ?? config)
        let input = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        return input.hasPrefix(prefix) ? input : prefix + input
    }
    private var actionTitle: String {
        switch page {
        case .settings: saved == nil ? lang.t("初始化", "Initialize") : lang.t("保存设置", "Save Settings")
        case .start: lang.t("创建并切换", "Create & Switch")
        case .finish: lang.t("完成分支", "Finish Branch")
        }
    }
    private var canSubmit: Bool {
        guard loaded, !model.isBusy else { return false }
        switch page {
        case .settings: return true
        case .start:
            return GitFlowBranch(newName, config: saved ?? config)?.kind == kind &&
                !model.localBranches.contains { $0.name == newName }
        case .finish: return selected != nil && (!push || model.remotes.contains { $0.name == remote })
        }
    }

    var body: some View {
        GlassSheetContainer(accentIndex: accent) {
            HStack(spacing: 12) {
                GlassSheetBadgeIcon(symbol: "point.3.connected.trianglepath.dotted", accentIndex: accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(loaded && saved == nil ? lang.t("初始化 Git Flow", "Initialize Git Flow") : "Git Flow")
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
            VStack(alignment: .leading, spacing: 14) {
                if let saved {
                    Picker("Git Flow", selection: $page) {
                        Text(lang.t("新建分支", "Start")).tag(Page.start)
                        Text(lang.t("完成分支", "Finish")).tag(Page.finish)
                        Text(lang.t("设置", "Settings")).tag(Page.settings)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)
                    .onChange(of: page) { error = nil }
                    switch page {
                    case .start: startForm(saved)
                    case .finish: finishForm
                    case .settings: settingsForm
                    }
                } else if loaded {
                    settingsForm
                }
                if let error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .lineLimit(4)
                        .textSelection(.enabled)
                        .help(error)
                }
            }
            .disabled(model.isBusy)
        } footer: {
            HStack(spacing: 10) {
                if loaded && page == .settings {
                    Button(lang.t("使用默认设置", "Use Defaults")) {
                        let support = config.support
                        config = defaults
                        config.support = support
                        error = nil
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                }
                Spacer()
                Button(lang.t("取消", "Cancel")) { dismiss() }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)
                if loaded {
                    Button(actionTitle) {
                        if page == .finish { confirming = true }
                        else { Task { await submit() } }
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(accentIndex: accent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
                }
            }
            .disabled(model.isBusy)
        }
        .frame(width: 540)
        .interactiveDismissDisabled(model.isBusy)
        .task { await load() }
        .alert(lang.t("完成分支 \(selection)？", "Finish \(selection)?"), isPresented: $confirming) {
            Button(lang.t("取消", "Cancel"), role: .cancel) {}
            Button(actionTitle) { Task { await submit() } }.disabled(!canSubmit)
        } message: {
            if let selected { Text(summary(selected)) }
        }
    }

    private func startForm(_ saved: GitFlowConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 12) {
                GlassFieldRow(label: lang.t("分支类型", "Type"), labelWidth: 90) {
                    Picker("Type", selection: $kind) {
                        Text(lang.t("功能", "Feature")).tag(GitFlowKind.feature)
                        Text(lang.t("发布", "Release")).tag(GitFlowKind.release)
                        Text(lang.t("补丁", "Hotfix")).tag(GitFlowKind.hotfix)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                field(lang.t("分支名称", "Name"), $suffix, placeholder: kind == .feature
                      ? lang.t("例如 login", "e.g. login") : lang.t("例如 1.0.0", "e.g. 1.0.0"), width: 90)
                GlassHairlineDivider()
                previewRow("arrow.triangle.branch", kind.base(in: saved), newName)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .glassCard(cornerRadius: 16, padding: 14)
            if model.localBranches.contains(where: { $0.name == newName }) {
                Text(lang.t("该本地分支已存在。", "This local branch already exists.")).foregroundStyle(.orange)
            } else {
                Text(lang.t("自动添加配置的前缀。创建后会切换到新分支。", "The configured prefix is added automatically. You’ll switch to the new branch."))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .onChange(of: suffix) { error = nil }
        .onChange(of: kind) { error = nil }
    }

    private var finishLabelWidth: CGFloat { lang.isEnglish ? 90 : 60 }

    @ViewBuilder private var finishForm: some View {
        if branches.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").font(.title2).foregroundStyle(.secondary)
                Text(lang.t("暂无可完成的本地分支", "No local branches to finish")).font(.headline)
                Text(lang.t("请先新建或检出功能、发布或补丁分支。", "Start or check out a feature, release or hotfix first."))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
        } else {
            VStack(alignment: .leading, spacing: 11) {
                branchPicker
                    .onChange(of: selection) {
                        error = nil
                        message = ""
                        push = false
                        annotate = true
                    }
                if let selected {
                    GlassHairlineDivider()
                    if let tag = selected.versionTag {
                        Toggle(lang.t("创建标签 \(tag)", "Create tag \(tag)"), isOn: $annotate)
                            .lineLimit(1).help(tag)
                        if annotate {
                            field(lang.t("标签说明", "Message"), $message, placeholder: "Finish \(selection)", width: finishLabelWidth)
                        }
                    }
                    Toggle(lang.t("完成后删除本地源分支", "Delete local source branch after finishing"), isOn: $deleteBranch)
                    HStack {
                        Toggle(selected.versionTag != nil && annotate
                               ? lang.t("推送合并结果和新标签到", "Push merges and tag to")
                               : lang.t("推送合并结果到", "Push merges to"), isOn: $push)
                            .disabled(model.remotes.isEmpty)
                        if model.remotes.isEmpty {
                            Text(lang.t("无远程仓库", "No remote")).foregroundStyle(.secondary)
                        } else {
                            Picker(lang.t("远程仓库", "Remote"), selection: $remote) {
                                ForEach(model.remotes) { Text($0.name).tag($0.name) }
                            }
                            .labelsHidden()
                            .disabled(!push)
                            .frame(maxWidth: 145)
                        }
                    }
                }
            }
            .toggleStyle(.checkbox)
            .glassCard(cornerRadius: 16, padding: 14)

            if let selected {
                VStack(alignment: .leading, spacing: 9) {
                    Text(lang.t("合并预览", "Merge preview")).font(.headline)
                    ForEach(selected.targets, id: \.self) { target in
                        previewRow("arrow.triangle.merge", selected.name, target)
                    }
                    Text(lang.t("完成后停留在 \(selected.targets.last ?? "")，保留远程源分支。", "Ends on \(selected.targets.last ?? ""). The remote source branch is kept."))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var branchPicker: some View {
        let label = lang.t("本地分支", "Local branch")
        let prompt = lang.t("选择分支…", "Choose a branch…")
        let title = selected?.name ?? prompt
        return GlassFieldRow(label: label, labelWidth: finishLabelWidth) {
            Menu {
                Picker(label, selection: $selection) {
                    Text(prompt).tag("")
                    ForEach(branches, id: \.name) { branch in
                        Text(verbatim: branch.name).tag(branch.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .glassInputField(minHeight: 31)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(title)
            .help(Text(verbatim: title))
        }
    }

    private func previewRow(_ icon: String, _ source: String, _ destination: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(GitXTheme.accentColor(for: accent))
            Text(verbatim: source).help(source)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Text(verbatim: destination).fontWeight(.semibold).help(destination)
        }
        .font(.system(size: 12, design: .monospaced))
        .lineLimit(1)
        .truncationMode(.middle)
    }

    private func summary(_ branch: GitFlowBranch) -> String {
        let targets = branch.targets.joined(separator: ", ")
        var lines = [lang.t("合并到 \(targets)", "Merge into \(targets)")]
        if annotate, let tag = branch.versionTag { lines.append(lang.t("创建标签 \(tag)", "Create tag \(tag)")) }
        if push { lines.append(lang.t("推送到 \(remote)", "Push to \(remote)")) }
        if deleteBranch { lines.append(lang.t("删除本地分支 \(branch.name)", "Delete local branch \(branch.name)")) }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder private var settingsForm: some View {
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

        Text(lang.t(
            "仅保存到本仓库，不切换分支。缺少的分支优先从同名 origin 分支创建，否则生产分支基于当前提交，开发分支基于生产分支。",
            "Saves locally without switching branches. Missing branches start at the matching origin ref when available. Otherwise production starts at HEAD and development at production."
        ))
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ label: String, _ text: Binding<String>, placeholder: String = "", width: CGFloat = 135) -> some View {
        GlassFieldRow(label: label, labelWidth: width) {
            TextField(placeholder, text: text)
                .accessibilityLabel(label)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .glassInputField(minHeight: 31)
        }
    }

    private func showActions(_ settings: GitFlowConfiguration) {
        saved = settings
        remote = model.remotes.first(where: { $0.name == "origin" })?.name ?? model.remotes.first?.name ?? ""
        selection = model.localBranches.first(where: { $0.isCurrent && GitFlowBranch($0.name, config: settings) != nil })?.name ?? ""
        page = selection.isEmpty ? .start : .finish
        push = false
        annotate = true
        message = ""
    }

    private func load() async {
        do {
            let state = try await GitService.gitFlowState(at: path, defaults: defaults)
            config = state.config
            if state.initialized {
                await model.loadBranchesAndMeta(force: true)
                showActions(state.config)
            }
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func submit() async {
        guard canSubmit else { return }
        error = nil
        await model.performAction(actionTitle) {
            do {
                switch page {
                case .settings:
                    try await GitService.initializeGitFlow(at: path, config: config)
                case .start:
                    guard let saved else { return }
                    try await GitService.startGitFlow(at: path, config: saved, kind: kind, name: newName)
                case .finish:
                    guard let saved, let selected else { return }
                    try await GitService.finishGitFlow(at: path, config: saved, name: selected.name,
                                                       tagMessage: annotate ? message : nil, deleteBranch: deleteBranch,
                                                       pushTo: push ? remote : nil)
                }
            } catch {
                self.error = error.localizedDescription
                await model.loadBranchesAndMeta(force: true)
                await model.loadHistory(reset: true, preserveSelection: true)
                throw error
            }
            await model.loadBranchesAndMeta(force: true)
            await model.loadHistory(reset: true, preserveSelection: page == .settings)
            if page == .settings {
                showActions(config)
            } else {
                dismiss()
            }
        }
        if model.hasConflicts && page != .settings { dismiss() }
    }
}
