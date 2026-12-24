import AppKit
import SwiftUI

struct RepositoryWorkspaceView: View {
    @Environment(\.isGlassUI) private var glass
    @Environment(\.navigationTransparency) private var transparency
    @Bindable var model: RepositoryWorkspaceModel
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @State private var showGitFlow = false
    @AppStorage("workspace.refDrawerWidth") private var preferredDrawerWidth = 0.0
    @State private var drawerTranslation: CGFloat = 0
    @State private var reflectedLane: Int?
    @State private var confirmForcePush = false
    @State private var confirmAbortDialog: GlassConfirmDialogData? = nil

    private var repository: SavedRepository { model.repository }

    var body: some View {
        GeometryReader { workspaceGeo in
            let workspaceWidth = max(1, workspaceGeo.size.width)
            let headerDensity = WorkspaceLayoutMetrics.headerDensity(for: workspaceWidth)

            VStack(spacing: 0) {
                workspaceHeader(density: headerDensity)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .background {
                        if glass && transparency > 0 {
                            headerReflection
                        }
                    }
                    .overlay(alignment: .bottom) { if glass { Divider() } }

                workspaceBody(workspaceWidth: workspaceWidth)
                    .padding(.top, glass ? 10 : 0)
                    .background { if glass { GlassPalette(scheme: scheme).canvas } }
            }
            .frame(width: workspaceWidth, height: max(1, workspaceGeo.size.height), alignment: .topLeading)
        }
        .sheet(isPresented: $showGitFlow) {
            GitFlowSheet(model: model)
        }
        .sheet(isPresented: $model.showCreateBranchSheet) {
            CreateBranchSheet(model: model)
        }
        .sheet(isPresented: $model.showSaveStashSheet) {
            SaveStashSheet(model: model)
        }
        .sheet(isPresented: $model.showCreateTagSheet) {
            CreateTagSheet(model: model)
        }
        .sheet(isPresented: $model.showRepoSettingsSheet) {
            RepoSettingsSheet(model: model)
        }
        .sheet(isPresented: $model.showCreateChangeListSheet, onDismiss: {
            model.moveAfterCreatePaths = []
        }) {
            ChangeListSheet(
                model: model,
                initialPaths: model.moveAfterCreatePaths
            )
        }
        .sheet(item: $model.editingChangeList) { list in
            ChangeListSheet(model: model, editingList: list)
        }
        .sheet(isPresented: $model.showCreateWorktreeSheet, onDismiss: {
            model.worktreeStartPoint = nil
            model.worktreePresetBranch = nil
        }) {
            CreateWorktreeSheet(model: model)
        }
        .sheet(item: $model.pendingRemoveWorktree) { worktree in
            RemoveWorktreeSheet(model: model, worktree: worktree)
        }
        .sheet(item: $model.pendingLockWorktree) { worktree in
            LockWorktreeSheet(model: model, worktree: worktree)
        }
        .sheet(item: $confirmAbortDialog) { data in
            GlassConfirmSheet(data: data)
        }
        .confirmationDialog(
            lang.t("确认使用 --force-with-lease 强制推送？", "Confirm force push with --force-with-lease?"),
            isPresented: $confirmForcePush,
            titleVisibility: .visible
        ) {
            Button(lang.t("确认强制推送", "Force Push"), role: .destructive) {
                Task { await model.push(forceWithLease: true) }
            }
            Button(lang.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(lang.t("强制推送可能会覆盖远端分支上的提交历史，请确保你了解风险。", "Force pushing may overwrite remote branch history. Make sure you understand the risk."))
        }
        .task {
            await model.loadInitialIfNeeded()
        }
    }

    private func workspaceBody(workspaceWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            if model.hasActiveOperationOrConflicts {
                operationBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if let error = model.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color(hex: 0xEF4444))
                    Text(error)
                        .font(.system(size: 12))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        model.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(hex: 0xEF4444).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            if model.statusSummary.isMissing {
                VStack(spacing: 14) {
                    Image(systemName: "folder.badge.questionmark")
                        .font(.system(size: 40))
                        .foregroundStyle(Color(hex: 0xF59E0B))
                    Text(lang.t("仓库已被移动或已删除", "Repository moved or deleted"))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                    Text(repository.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Button(lang.t("从列表移除记录", "Remove from List"), role: .destructive) {
                        store.removeRepository(repository.id)
                    }
                    .buttonStyle(GlassDestructiveButtonStyle(filled: true, size: .large))
                }
                .glassCard(cornerRadius: 22, padding: 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Group {
                    switch model.selectedTab {
                    case .changes, .history:
                        HStack(spacing: 0) {
                            if store.showRepoRefDrawer {
                                resizableDrawer(workspaceWidth: workspaceWidth)
                                    .padding(.leading, WorkspaceLayoutMetrics.refDrawerLeadingPadding)
                                    .padding(.bottom, 14)
                                    .transition(.move(edge: .leading).combined(with: .opacity))
                            }
                            Group {
                                if model.selectedTab == .changes {
                                    ChangesView(model: model)
                                } else {
                                    HistoryView(model: model, reflectedLane: $reflectedLane)
                                }
                            }
                            .frame(minWidth: 0, maxWidth: .infinity)
                        }
                    case .branches:
                        BranchesStashesView(model: model)
                    case .stats:
                        StatsDashboardView(
                            mode: .singleRepo(repository),
                            externalStats: model.repoStats,
                            externalLoading: model.isLoadingStats,
                            onRefresh: { await model.loadStats(force: true) }
                        )
                        .task {
                            if model.repoStats == nil {
                                await model.loadStats()
                            }
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
        }
    }

    private func resizableDrawer(workspaceWidth: CGFloat) -> some View {
        let preferred = preferredDrawerWidth > 0
            ? preferredDrawerWidth : WorkspaceLayoutMetrics.refDrawerWidth(for: workspaceWidth)
        let base = WorkspaceLayoutMetrics.clampedRefDrawerWidth(preferred, workspaceWidth: workspaceWidth)
        let width = WorkspaceLayoutMetrics.clampedRefDrawerWidth(base + drawerTranslation, workspaceWidth: workspaceWidth)
        return RepoRefDrawerView(model: model, width: width)
            .overlay(alignment: .trailing) {
                HorizontalResizeHandle(
                    onDrag: { drawerTranslation = $0 },
                    onEnd: { delta in
                        preferredDrawerWidth = WorkspaceLayoutMetrics.clampedRefDrawerWidth(
                            base + delta, workspaceWidth: workspaceWidth
                        )
                        drawerTranslation = 0
                    },
                    onReset: { preferredDrawerWidth = 0 }
                )
                .frame(width: 10)
                .frame(maxHeight: .infinity)
                .help(lang.t("左右拖动调整分支栏宽度，双击恢复默认", "Drag to resize the branch sidebar. Double-click to reset."))
                .offset(x: 5)
            }
            .zIndex(1)
    }

    // Reflect only diffuse lane color, never the scrolling text or its hit area.
    private var headerReflection: some View {
        let canvas = GlassPalette(scheme: scheme).canvas
        return ZStack {
            LinearGradient(colors: [.clear, canvas.opacity(0.12), canvas.opacity(0.86)],
                           startPoint: .top, endPoint: .bottom)
            if let reflectedLane, model.selectedTab == .history {
                RadialGradient(colors: [GitXTheme.graphLaneColor(reflectedLane).opacity(0.43 * transparency), .clear],
                               center: UnitPoint(x: 0.31, y: 1.25), startRadius: 0, endRadius: 210)
            }
        }
        .animation(.easeOut(duration: 0.18), value: reflectedLane)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func workspaceHeader(density: WorkspaceHeaderDensity) -> some View {
        let isCompact = density != .regular
        let iconOnlySecondaryActions = density == .minimal

        let accent = glass ? GlassPalette(scheme: scheme).accent : GitXTheme.accentColor(for: repository.accentIndex)
        return VStack(spacing: 10) {
            // Keep the project and branch on one line, even when the toolbar moves below them.
            RepositoryHeaderLayout(spacing: isCompact ? 8 : 12) {
                HStack(spacing: isCompact ? 8 : 10) {
                    RepoAvatarBadge(name: repository.name, accentIndex: repository.accentIndex, size: glass ? 24 : isCompact ? 36 : 40, cornerRadius: 11, imagePath: store.iconPath(for: repository))
                        .contextMenu {
                            Button(lang.t("设置项目图标...", "Set Project Icon...")) {
                                store.chooseRepositoryIconPanel(for: repository.id)
                            }
                            if repository.iconFileName != nil {
                                Button(lang.t("恢复默认图标", "Reset to Default Icon")) {
                                    store.resetRepositoryIcon(for: repository.id)
                                }
                            }
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            HStack(spacing: 6) {
                                Text(repository.name)
                                    .font(.system(size: glass ? (isCompact ? 17 : 20) : (isCompact ? 15 : 16), weight: .bold, design: glass ? .default : .rounded))
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                if model.isLinkedWorktree {
                                    Menu {
                                        if let mainWt = model.mainWorktree {
                                            Button {
                                                Task { _ = await store.openWorktree(mainWt, from: repository, inNewWindow: false) }
                                            } label: {
                                                Label(lang.t("回到主工作树", "Go to Main Worktree"), systemImage: "house")
                                            }
                                        }
                                        Button {
                                            model.branchesSubTab = .worktrees
                                            model.selectedTab = .branches
                                        } label: {
                                            Label(lang.t("管理所有工作树", "Manage Worktrees"), systemImage: "rectangle.stack")
                                        }
                                    } label: {
                                        HStack(spacing: 3.5) {
                                            Image(systemName: "rectangle.stack")
                                                .font(.system(size: 9.5, weight: .semibold))
                                            if !iconOnlySecondaryActions {
                                                Text("Worktree")
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                    .lineLimit(1)
                                            }
                                        }
                                        .foregroundStyle(Color(hex: 0x0EA5E9))
                                        .padding(.horizontal, iconOnlySecondaryActions ? 6 : 7.5)
                                        .padding(.vertical, 3.5)
                                        .background(Color(hex: 0x0EA5E9).opacity(0.14), in: Capsule())
                                        .overlay {
                                            Capsule()
                                                .strokeBorder(Color(hex: 0x0EA5E9).opacity(0.28), lineWidth: 1)
                                        }
                                    }
                                    .menuStyle(.borderlessButton)
                                    .menuIndicator(.hidden)
                                    .fixedSize()
                                    .help(lang.t("当前为关联工作树，点击查看主工作树或管理全部工作树", "Linked worktree — click to jump to main or manage all worktrees"))
                                }
                            }

                            // Branch quick switcher menu
                            Menu {
                                Section(lang.t("本地分支", "Local Branches")) {
                                    ForEach(model.localBranches) { branch in
                                        let occupied = branch.isCurrent ? nil : model.worktreeByBranch[branch.name]
                                        Button {
                                            if let occupied {
                                                Task { _ = await store.openWorktree(occupied, from: repository, inNewWindow: false) }
                                            } else if !branch.isCurrent {
                                                Task { await model.checkoutBranch(branch.name) }
                                            }
                                        } label: {
                                            HStack {
                                                Text(branch.name)
                                                if branch.isCurrent {
                                                    Image(systemName: "checkmark")
                                                } else if occupied != nil {
                                                    Image(systemName: "rectangle.stack")
                                                }
                                            }
                                        }
                                    }
                                }
                                Divider()
                                Button {
                                    model.branchStartPoint = nil
                                    model.showCreateBranchSheet = true
                                } label: {
                                    Label(lang.t("新建分支...", "New Branch..."), systemImage: "plus")
                                }
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Image(systemName: "arrow.triangle.branch")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(verbatim: model.statusSummary.currentBranch)
                                        .foregroundStyle(glass ? accent : Color.primary)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                .foregroundStyle(accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(accent.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .menuStyle(.button)
                            .menuIndicator(.hidden)
                            .buttonStyle(.plain)
                            .actionPointer()
                            .help(Text(verbatim: model.statusSummary.currentBranch))
                        }
                        .fixedSize(horizontal: false, vertical: true)

                        Text(repository.abbreviatedPath)
                            .font(.system(size: 10.5))
                            .foregroundStyle(glass ? AnyShapeStyle(GlassPalette(scheme: scheme).secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(repository.abbreviatedPath)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                workspaceActions(density: density)
                    .fixedSize()
            }
            .fixedSize(horizontal: false, vertical: true)
            .zIndex(1)

            // Row 2: Segmented Tabs + Ref Drawer Toggle + Live Status Summary Capsule
            HStack(spacing: isCompact ? 7 : 10) {
                GlassPillSegmentedControl(
                    options: WorkspaceTab.allCases,
                    selection: $model.selectedTab,
                    label: { tab in
                        if tab == .changes && model.statusSummary.totalDirtyCount > 0 {
                            return "\(tab.title(in: lang)) (\(model.statusSummary.totalDirtyCount))"
                        }
                        return tab.title(in: lang)
                    },
                    icon: { $0.icon },
                    compact: isCompact,
                    navigation: true
                )

                if model.selectedTab == .changes || model.selectedTab == .history {
                    GlassFilterTogglePill(
                        title: lang.t("分支栏", "Refs"),
                        icon: "sidebar.squares.leading",
                        isOn: Binding(
                            get: { store.showRepoRefDrawer },
                            set: { newVal in
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                                    store.showRepoRefDrawer = newVal
                                }
                            }
                        ),
                        compact: isCompact
                    )
                    .help(lang.t("显示/隐藏分支与贮藏侧栏 (⌥⌘B)", "Show/Hide Branches & Stashes Drawer (⌥⌘B)"))
                }

                Spacer(minLength: 4)

                if model.isBusy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(model.busyMessage)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(GitXTheme.subtleFill(scheme: scheme), in: Capsule())
                } else {
                    HStack(spacing: 6) {
                        if model.statusSummary.aheadCount > 0 {
                            StatusBadgePill(text: lang.t("待推送 \(model.statusSummary.aheadCount)", "Ahead \(model.statusSummary.aheadCount)"), icon: "arrow.up", tint: Color(hex: 0x3B82F6))
                        }
                        if model.statusSummary.behindCount > 0 {
                            StatusBadgePill(text: lang.t("待拉取 \(model.statusSummary.behindCount)", "Behind \(model.statusSummary.behindCount)"), icon: "arrow.down", tint: Color(hex: 0x8B5CF6))
                        }
                        if model.statusSummary.conflictedCount > 0 {
                            StatusBadgePill(text: lang.t("冲突 \(model.statusSummary.conflictedCount)", "\(model.statusSummary.conflictedCount) conflicts"), icon: "exclamationmark.triangle.fill", tint: Color(hex: 0xEF4444), filled: true)
                        } else if model.statusSummary.totalDirtyCount > 0 {
                            StatusBadgePill(
                                text: iconOnlySecondaryActions
                                    ? lang.t("\(model.statusSummary.totalDirtyCount) 处改动", "\(model.statusSummary.totalDirtyCount) changes")
                                    : lang.t("\(model.statusSummary.totalDirtyCount) 处未提交改动", "\(model.statusSummary.totalDirtyCount) uncommitted changes"),
                                icon: "circle.fill",
                                tint: Color(hex: 0xF06A4E)
                            )
                        } else {
                            StatusBadgePill(text: lang.t("工作区干净", "Clean"), icon: "checkmark.circle.fill",
                                            tint: glass ? Color(hex: scheme == .dark ? 0x66E8BB : 0x076348) : Color(hex: 0x10B981))
                        }
                    }
                }
            }
        }
        .glassCard(cornerRadius: 18, padding: glass ? 0 : (isCompact ? 11 : 13), flat: glass)
    }

    private func workspaceActions(density: WorkspaceHeaderDensity) -> some View {
        let isCompact = density != .regular
        let spacing: CGFloat = isCompact ? 1 : 2
        let groupSpacing: CGFloat = isCompact ? 8 : 12
        return HStack(spacing: glass ? groupSpacing : isCompact ? 6 : 8) {
            if glass {
                actionGroup(spacing: spacing) { syncActions(density: density) }
                actionGroup(spacing: spacing) { branchActions(density: density) }
            } else {
                actionGroup(spacing: spacing) {
                    syncActions(density: density)
                    branchActions(density: density)
                }
            }
            actionGroup(spacing: isCompact ? 0 : 1) {
                WorkspaceIconPillButton(symbol: "folder", compact: isCompact, help: lang.t("在 Finder 中显示", "Reveal in Finder")) {
                    store.openInFinder(repository)
                }
                WorkspaceIconPillButton(symbol: "terminal", compact: isCompact, help: lang.t("在终端中打开", "Open in Terminal")) {
                    store.openInTerminal(repository)
                }
                WorkspaceIconPillButton(symbol: "globe", compact: isCompact, help: lang.t("在浏览器中打开远程仓库", "Open Remote in Browser")) {
                    store.openRemoteInBrowser(repository)
                }
                if glass { Divider().frame(height: 16).padding(.horizontal, 2) }
                WorkspaceIconPillButton(symbol: "gearshape", compact: isCompact, help: lang.t("仓库设置", "Repository Settings")) {
                    model.showRepoSettingsSheet = true
                }
                WorkspaceIconPillButton(symbol: "arrow.clockwise", compact: isCompact, help: lang.t("刷新仓库状态", "Refresh Repository Status")) {
                    Task { await model.refreshAll() }
                }
            }
        }
    }

    private func actionGroup<Content: View>(spacing: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: spacing, content: content)
            .padding(.horizontal, glass ? 5 : 3)
            .padding(.vertical, 3)
            .frame(minHeight: glass ? 40 : nil)
            .background {
                if glass {
                    NavigationGlass(shape: Capsule())
                } else {
                    toolbarGroupBackground
                }
            }
    }

    @ViewBuilder private func syncActions(density: WorkspaceHeaderDensity) -> some View {
        let isCompact = density != .regular
        let iconOnlySecondaryActions = density == .minimal
        WorkspaceSplitActionButton(
            title: lang.t("拉取", "Pull"),
            icon: "arrow.down.circle",
            badge: model.statusSummary.behindCount,
            badgeTint: Color(hex: 0x8B5CF6),
            isHighlighted: false,
            compact: isCompact,
            iconOnly: glass && iconOnlySecondaryActions,
            disabled: model.isBusy,
            primaryAction: { Task { await model.pull(rebase: false) } }
        ) {
            Button(lang.t("Pull (默认合并)", "Pull (Merge)")) { Task { await model.pull(rebase: false) } }
            Button("Pull --rebase") { Task { await model.pull(rebase: true) } }
        }

        WorkspaceSplitActionButton(
            title: lang.t("推送", "Push"),
            icon: "arrow.up.circle",
            badge: model.statusSummary.aheadCount,
            badgeTint: Color(hex: 0x3B82F6),
            isHighlighted: model.statusSummary.aheadCount > 0,
            compact: isCompact,
            iconOnly: glass && iconOnlySecondaryActions,
            disabled: model.isBusy,
            primaryAction: { Task { await model.push() } }
        ) {
            Button("Push") { Task { await model.push() } }
            Button(lang.t("Push 并推送标签 (--tags)", "Push with Tags (--tags)")) { Task { await model.push(tags: true) } }
            Divider()
            Button(lang.t("强制推送 (--force-with-lease)", "Force Push (--force-with-lease)"), role: .destructive) {
                confirmForcePush = true
            }
        }

        if !glass {
            Divider()
                .frame(height: 16)
                .padding(.horizontal, isCompact ? 2.5 : 4)
        }

        WorkspaceToolbarPillButton(
            title: lang.t("抓取", "Fetch"),
            icon: "arrow.triangle.2.circlepath",
            compact: isCompact,
            iconOnly: iconOnlySecondaryActions,
            disabled: model.isBusy
        ) {
            Task { await model.fetch() }
        }
    }

    @ViewBuilder private func branchActions(density: WorkspaceHeaderDensity) -> some View {
        let isCompact = density != .regular
        let iconOnlySecondaryActions = density == .minimal || (glass && isCompact)
        WorkspaceToolbarPillButton(
            title: lang.t("贮藏", "Stash"),
            icon: "archivebox",
            compact: isCompact,
            iconOnly: iconOnlySecondaryActions,
            disabled: model.isBusy
        ) {
            model.showSaveStashSheet = true
        }

        WorkspaceToolbarPillButton(
            title: lang.t("分支", "Branch"),
            icon: "plus.circle",
            compact: isCompact,
            iconOnly: iconOnlySecondaryActions,
            disabled: model.isBusy
        ) {
            model.branchStartPoint = nil
            model.showCreateBranchSheet = true
        }

        WorkspaceToolbarPillButton(
            title: "Git Flow",
            icon: "point.3.connected.trianglepath.dotted",
            compact: isCompact,
            iconOnly: iconOnlySecondaryActions,
            disabled: model.isBusy || model.statusSummary.isMissing
        ) {
            showGitFlow = true
        }
    }

    private var operationBanner: some View {
        let op = model.operationInProgress
        let hasConflicts = model.hasConflicts
        let tint: Color = hasConflicts ? Color(hex: 0xEF4444) : Color(hex: 0x10B981)

        return HStack(spacing: 10) {
            Image(systemName: op?.kind.icon ?? "exclamationmark.triangle.fill")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(op?.kind.title(in: lang) ?? lang.t("检测到未解决冲突", "Unresolved Conflicts"))
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)
                    if let source = op?.sourceLabel, !source.isEmpty {
                        Text(source)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                    }
                    if hasConflicts {
                        StatusBadgePill(
                            text: lang.t("剩余 \(model.conflictedFiles.count) 个冲突", "\(model.conflictedFiles.count) remaining"),
                            tint: Color(hex: 0xEF4444),
                            filled: true
                        )
                    } else {
                        StatusBadgePill(
                            text: lang.t("全部已解决", "All resolved"),
                            icon: "checkmark",
                            tint: Color(hex: 0x10B981),
                            filled: true
                        )
                    }
                }
                Text(
                    hasConflicts
                        ? lang.t("请在右侧冲突编辑器中选择保留当前/传入/双方或微调后保存。", "Resolve each conflict on the right, then save and continue.")
                        : lang.t("所有冲突文件已解决并暂存，可点击右侧按钮完成操作。", "All conflicts are staged. Click the button on the right to finish.")
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            if hasConflicts && model.selectedTab != .changes {
                Button(lang.t("前往解决", "Resolve")) {
                    model.selectedTab = .changes
                    model.selectFirstConflictedFile()
                }
                .buttonStyle(GlassSecondaryButtonStyle(tint: Color(hex: 0xEF4444), size: .compact))
            }

            if let op {
                Button(op.kind.abortTitle(in: lang)) {
                    confirmAbortDialog = GlassConfirmDialogData(
                        title: lang.t("确认\(op.kind.abortTitle(in: lang))？", "Confirm \(op.kind.abortTitle(in: lang))?"),
                        subtitle: op.sourceLabel ?? op.kind.title(in: lang),
                        message: lang.t(
                            "中止操作将回退此次操作产生的所有冲突修改与暂存状态。",
                            "Aborting will roll back all changes and conflict resolutions from this operation."
                        ),
                        confirmTitle: op.kind.abortTitle(in: lang),
                        symbol: op.kind.icon,
                        accentIndex: 0,
                        isDestructive: true
                    ) {
                        Task { await model.abortCurrentOperation() }
                    }
                }
                .buttonStyle(GlassDestructiveButtonStyle(size: .compact))
                .disabled(model.isBusy)

                Button(op.kind.continueTitle(in: lang)) {
                    Task { await model.continueCurrentOperation() }
                }
                .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 3, size: .compact))
                .disabled(hasConflicts || model.isBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            tint.opacity(scheme == .dark ? 0.16 : 0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.32), lineWidth: 1)
        }
    }

    private var toolbarGroupBackground: some View {
        Capsule(style: .continuous)
            .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.035))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
            }
    }
}

// MARK: - Unified Workspace Toolbar Components

private struct WorkspaceToolbarPillButton: View {
    @Environment(\.isGlassUI) private var glass
    let title: String
    let icon: String
    var compact: Bool = false
    var iconOnly: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: icon)
                    .font(.system(size: glass ? 14 : compact ? 11 : 11.5, weight: glass ? .medium : .semibold))
                if !iconOnly {
                    Text(title)
                        .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isHovered ? Color.primary : Color.primary.opacity(0.84))
            .padding(.horizontal, iconOnly ? 8 : (compact ? 8.5 : 11))
            .frame(height: glass ? 34 : compact ? 28 : 30)
            .background {
                if isHovered {
                    Capsule(style: .continuous)
                        .fill(scheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.95))
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.2 : 0.06), radius: 4, x: 0, y: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityLabel(title)
        .help(title)
        .actionPointer()
        .disabled(disabled)
        .onHover { isHovered = $0 && !disabled }
    }
}

private struct WorkspaceSplitActionButton<MenuContent: View>: View {
    @Environment(\.isGlassUI) private var glass
    @Environment(\.appLanguage) private var lang
    let title: String
    let icon: String
    let badge: Int
    let badgeTint: Color
    let isHighlighted: Bool
    var compact: Bool = false
    var iconOnly: Bool = false
    var disabled: Bool = false
    let primaryAction: () -> Void
    @ViewBuilder let menuContent: MenuContent

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            Button(action: primaryAction) {
                HStack(spacing: compact ? 4 : 5) {
                    Image(systemName: icon)
                        .font(.system(size: glass ? 14 : compact ? 11 : 11.5, weight: glass ? .medium : .semibold))
                    if !iconOnly {
                        Text(title)
                            .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    if badge > 0 {
                        Text("\(badge)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(badgeTint, in: Capsule())
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, compact ? 8.5 : 11)
                .padding(.trailing, compact ? 3 : 4)
                .frame(height: glass ? 34 : compact ? 28 : 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityValue(badge > 0 ? "\(badge)" : "")

            Menu {
                menuContent
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isHighlighted ? Color(hex: 0x2563EB) : Color.secondary)
                    .frame(width: compact ? 16 : 19, height: glass ? 34 : compact ? 28 : 30)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel(lang.t("\(title)选项", "\(title) options"))
            .fixedSize()
        }
        .foregroundStyle(isHighlighted ? Color(hex: 0x2563EB) : Color.primary.opacity(0.88))
        .background {
            Capsule(style: .continuous)
                .fill(
                    isHighlighted
                        ? Color(hex: 0x3B82F6).opacity(isHovered ? 0.2 : 0.14)
                        : (isHovered ? (scheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.95)) : Color.clear)
                )
                .shadow(
                    color: (isHovered && !isHighlighted) ? Color.black.opacity(scheme == .dark ? 0.2 : 0.06) : Color.clear,
                    radius: 4,
                    x: 0,
                    y: 1
                )
        }
        .opacity(disabled ? 0.5 : 1)
        .actionPointer()
        .disabled(disabled)
        .onHover { isHovered = $0 && !disabled }
    }
}

private struct WorkspaceIconPillButton: View {
    @Environment(\.isGlassUI) private var glass
    let symbol: String
    var compact: Bool = false
    let help: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glass ? 14 : compact ? 12 : 12.5, weight: .medium))
                .foregroundStyle(isHovered || glass ? Color.primary : Color.secondary)
                .frame(width: glass ? (compact ? 29 : 34) : (compact ? 27 : 30), height: glass ? 34 : compact ? 28 : 30)
                .background {
                    if isHovered {
                        Circle()
                            .fill(scheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.95))
                            .shadow(color: Color.black.opacity(scheme == .dark ? 0.2 : 0.06), radius: 4, x: 0, y: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(help)
        .actionPointer()
        .onHover { isHovered = $0 }
        .overlay(alignment: .topTrailing) {
            if isHovered {
                Text(help)
                    .font(.system(size: 11.5, weight: .medium))
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                    .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
                    .offset(y: compact ? 34 : 36)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Move the actions below the identity when the toolbar would crowd the project and branch.
private struct RepositoryHeaderLayout: Layout {
    let spacing: CGFloat

    private func frames(width: CGFloat?, subviews: Subviews) -> (identity: CGRect, actions: CGRect) {
        let actions = subviews[1].sizeThatFits(.unspecified)
        let available = width.flatMap { $0.isFinite ? $0 : nil } ?? (actions.width + spacing + 340)
        let remaining = available - actions.width - spacing
        if remaining >= 200 {
            let identity = subviews[0].sizeThatFits(.init(width: remaining, height: nil))
            return (CGRect(origin: .zero, size: identity),
                    CGRect(x: remaining + spacing, y: max(0, (identity.height - actions.height) / 2),
                           width: actions.width, height: actions.height))
        }
        let identity = subviews[0].sizeThatFits(.init(width: available, height: nil))
        return (CGRect(origin: .zero, size: identity),
                CGRect(x: 0, y: identity.height + 6, width: actions.width, height: actions.height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let parts = frames(width: proposal.width, subviews: subviews)
        return parts.identity.union(parts.actions).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let parts = frames(width: bounds.width, subviews: subviews)
        for (index, rect) in [parts.identity, parts.actions].enumerated() {
            let origin = rect.offsetBy(dx: bounds.minX, dy: bounds.minY).origin
            subviews[index].place(at: origin, proposal: ProposedViewSize(rect.size))
        }
    }
}
