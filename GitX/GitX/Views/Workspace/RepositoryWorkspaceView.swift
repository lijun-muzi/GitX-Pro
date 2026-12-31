import AppKit
import SwiftUI

private enum WorkspaceActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var workspaceIsActive: Bool {
        get { self[WorkspaceActiveKey.self] }
        set { self[WorkspaceActiveKey.self] = newValue }
    }
}

// Changing isEnabled above the entire workspace forces every history row,
// toolbar button and branch to restyle on each switch. The stack already gates
// pointer and accessibility events. Separately gate editors and key equivalents.
private struct WorkspaceInput: ViewModifier {
    @Environment(\.workspaceIsActive) private var active
    @FocusState private var containsFocus: Bool

    func body(content: Content) -> some View {
        content
            .focused($containsFocus)
            .disabled(!active)
            .onChange(of: !active && containsFocus) { _, shouldResign in
                // TextEditor can report its focus just after the pane becomes inactive.
                if shouldResign { containsFocus = false }
            }
    }
}

extension View {
    func workspaceInput() -> some View {
        modifier(WorkspaceInput())
    }
}

extension NSView {
    // SwiftUI opacity and hit testing leave AppKit's responder chain intact.
    // Only resign a responder owned by this document view, never a sibling editor.
    func setWorkspaceInputActive(_ active: Bool) {
        let hidden = !active
        guard isHidden != hidden else { return }
        if hidden, let window, let responder = window.firstResponder as? NSView,
           responder.isDescendant(of: self) {
            window.makeFirstResponder(nil)
        }
        isHidden = hidden
    }
}

private struct WorkspaceActivation<Sheets: View>: View {
    let model: RepositoryWorkspaceModel
    @ViewBuilder let sheets: () -> Sheets
    @Environment(\.workspaceIsActive) private var active

    var body: some View {
        if active {
            sheets().task { await model.loadInitialIfNeeded() }
        }
    }
}

// Read each region's observable properties inside its own SwiftUI body.
// A tab change shouldn't rebuild the toolbar and the entire branch menu.
private struct WorkspaceRegion<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

// Mount pages lazily, once per visit to this repository. Parking a
// repository releases every secondary pane, including charts and diffs.
// The bookkeeping itself must not request another layout pass.
final class WorkspacePaneHistory {
    private var visited: Set<WorkspaceTab> = []

    func mounted(_ selected: WorkspaceTab, active: Bool) -> Set<WorkspaceTab> {
        active ? visited.union([selected]) : [selected]
    }

    func record(_ selected: WorkspaceTab, active: Bool) {
        visited = mounted(selected, active: active)
    }
}

extension View {
    func workspacePane(visible: Bool) -> some View {
        self.transformEnvironment(\.workspaceIsActive) { $0 = $0 && visible }
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .opacity(visible ? 1 : 0)
            .animation(nil, value: visible)
            .zIndex(visible ? 1 : 0)
            .transition(.identity)
    }
}

struct RepositoryWorkspaceView: View, Equatable {
    let model: RepositoryWorkspaceModel

    // Observation invalidates the parts that read model properties; merely
    // changing the order of the tabs leaves this workspace's identity intact.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.model === rhs.model }
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.workspaceIsActive) private var active
    @State private var visits = WorkspacePaneHistory()
    @State private var showGitFlow = false
    @State private var mergeReview: MergeReviewSession?
    @State private var inlineEdits: Set<WorkspaceTab> = []
    @AppStorage("workspace.refDrawerWidth") private var preferredDrawerWidth = 0.0
    @State private var drawerTranslation: CGFloat = 0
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

                WorkspaceRegion {
                    workspaceBody(workspaceWidth: workspaceWidth)
                }
                .padding(.top, 10)
            }
            .frame(width: workspaceWidth, height: max(1, workspaceGeo.size.height), alignment: .topLeading)
        }
        .background {
            // A parked workspace must never present a sheet for a shared model.
            WorkspaceActivation(model: model) { presentations }
        }
    }

    private var presentations: some View {
        @Bindable var model = model
        let pendingPush = model.pendingPush
        return Color.clear
            .allowsHitTesting(false)
            .sheet(isPresented: $showGitFlow) {
                GitFlowSheet(model: model)
            }
            .sheet(item: $mergeReview) { session in
                MergeReviewSheet(model: model, session: session)
                    .id(session.id)
            }
            .sheet(isPresented: $model.showCreateBranchSheet) {
                CreateBranchSheet(model: model)
            }
            .sheet(item: $model.pendingBranchRename) { branch in
                BranchRenameSheet(model: model, branch: branch)
                    .id(branch.id)
            }
            .sheet(item: $model.pendingBranchDeletion) { plan in
                BranchDeletionSheet(model: model, plan: plan)
                    .id(plan.id)
            }
            .sheet(item: Binding(get: { model.pendingPush }, set: { value in
                if value == nil, let pendingPush { model.cancelPush(pendingPush) }
            })) { request in
                BranchPushSheet(model: model, request: request)
                    .id(request.id)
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
    }

    private func workspaceBody(workspaceWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            if model.hasActiveOperationOrConflicts {
                operationBanner(width: workspaceWidth)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if let error = model.errorMessage {
                InlineErrorBanner(message: error) { model.errorMessage = nil }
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
                .glassCard(padding: 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                workspacePanes(workspaceWidth: workspaceWidth)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
        }
    }

    private func workspacePanes(workspaceWidth: CGFloat) -> some View {
        let selected = model.selectedTab
        let mounted = visits.mounted(selected, active: active)
        let showsDrawerPane = selected == .changes || selected == .history
        return ZStack {
            if mounted.contains(.changes) || mounted.contains(.history) {
                HStack(spacing: 0) {
                    if store.showRepoRefDrawer {
                        resizableDrawer(workspaceWidth: workspaceWidth)
                            .padding(.leading, WorkspaceLayoutMetrics.refDrawerLeadingPadding)
                            .padding(.bottom, 14)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    ZStack {
                        if mounted.contains(.changes) {
                            ChangesView(model: model, reopenConflict: reopenAction)
                                .workspacePane(visible: selected == .changes)
                        }
                        if mounted.contains(.history) {
                            HistoryView(model: model, reopenConflict: reopenAction)
                                .workspacePane(visible: selected == .history)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
                .workspacePane(visible: showsDrawerPane)
            }
            if mounted.contains(.branches) {
                BranchesStashesView(model: model)
                    .workspacePane(visible: selected == .branches)
            }
            if mounted.contains(.stats) {
                StatsDashboardView(
                    mode: .singleRepo(repository),
                    externalStats: model.repoStats,
                    externalLoading: model.isLoadingStats,
                    onRefresh: { await model.loadStats(force: true) }
                )
                .task(id: selected == .stats ? model.statsRevision : nil) {
                    if selected == .stats { await model.loadStats() }
                }
                .workspacePane(visible: selected == .stats)
            }
        }
        .onChange(of: mounted, initial: true) { _, _ in
            visits.record(selected, active: active)
        }
        .onPreferenceChange(InlineConflictEdits.self) { inlineEdits = $0 }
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

    private func workspaceHeader(density: WorkspaceHeaderDensity) -> some View {
        let isCompact = density != .regular
        let iconOnlySecondaryActions = density == .minimal

        let accent = GlassPalette(scheme: scheme).accent
        return VStack(spacing: 10) {
            // Keep the project and branch on one line, even when the toolbar moves below them.
            RepositoryHeaderLayout(spacing: isCompact ? 8 : 12) {
                HStack(spacing: isCompact ? 8 : 10) {
                    RepoAvatarBadge(size: 24, cornerRadius: 11, imagePath: store.iconPath(for: repository))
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
                                    .font(.system(size: isCompact ? 17 : 20, weight: .semibold))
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
                                    let worktrees = model.worktreeByBranch
                                    ForEach(model.localBranches) { branch in
                                        let occupied = branch.isCurrent ? nil : worktrees[branch.shortName]
                                        Button {
                                            if let occupied {
                                                Task { _ = await store.openWorktree(occupied, from: repository, inNewWindow: false) }
                                            } else if !branch.isCurrent {
                                                Task { await model.checkoutBranch(branch) }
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
                                        .foregroundStyle(accent)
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
                            .foregroundStyle(GlassPalette(scheme: scheme).secondary)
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

            WorkspaceRegion {
                workspaceTabBar(density: density)
            }
        }
    }

    private func workspaceTabBar(density: WorkspaceHeaderDensity) -> some View {
        @Bindable var model = model
        let isCompact = density != .regular
        let iconOnlySecondaryActions = density == .minimal
        return HStack(spacing: isCompact ? 7 : 10) {
            GlassPillSegmentedControl(
                options: WorkspaceTab.allCases,
                selection: $model.selectedTab,
                label: { tab in
                    if tab == .changes && model.statusSummary.totalDirtyCount > 0 {
                        return "\(tab.title(in: lang)) (\(model.statusSummary.totalDirtyCount))"
                    }
                    return tab.title(in: lang)
                },
                compact: isCompact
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
                                        tint: Color(hex: scheme == .dark ? 0x66E8BB : 0x076348))
                    }
                }
            }
        }
    }

    private func workspaceActions(density: WorkspaceHeaderDensity) -> some View {
        let isCompact = density != .regular
        return HStack(spacing: isCompact ? 1 : 2) {
            syncActions(density: density)
            branchActions(isCompact: isCompact)
            Divider().frame(height: 16).padding(.horizontal, 3)
            repositoryActions(isCompact: isCompact)
        }
        .padding(.horizontal, 5)
        .frame(minHeight: 36)
        .navigationGlass(in: Capsule(), role: .button)
        .modifier(ToolbarReflection())
    }

    @ViewBuilder private func repositoryActions(isCompact: Bool) -> some View {
        WorkspaceIconPillButton(symbol: "folder", compact: isCompact, help: lang.t("在 Finder 中显示", "Reveal in Finder")) {
            store.openInFinder(repository)
        }
        WorkspaceIconPillButton(symbol: "terminal", compact: isCompact, help: lang.t("在终端中打开", "Open in Terminal")) {
            store.openInTerminal(repository)
        }
        WorkspaceIconPillButton(symbol: "globe", compact: isCompact, help: lang.t("在浏览器中打开远程仓库", "Open Remote in Browser")) {
            store.openRemoteInBrowser(repository)
        }
        WorkspaceIconPillButton(symbol: "gearshape", compact: isCompact, help: lang.t("仓库设置", "Repository Settings")) {
            model.showRepoSettingsSheet = true
        }
        WorkspaceIconPillButton(symbol: "arrow.clockwise", compact: isCompact, help: lang.t("刷新仓库状态", "Refresh Repository Status")) {
            Task { await model.refreshAll() }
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
            iconOnly: iconOnlySecondaryActions,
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
            iconOnly: iconOnlySecondaryActions,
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

        Divider()
            .frame(height: 16)
            .padding(.horizontal, isCompact ? 2.5 : 4)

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

    @ViewBuilder private func branchActions(isCompact: Bool) -> some View {
        WorkspaceToolbarPillButton(
            title: lang.t("贮藏", "Stash"),
            icon: "archivebox",
            compact: isCompact,
            iconOnly: isCompact,
            disabled: model.isBusy
        ) {
            model.showSaveStashSheet = true
        }

        WorkspaceToolbarPillButton(
            title: lang.t("分支", "Branch"),
            icon: "plus.circle",
            compact: isCompact,
            iconOnly: isCompact,
            disabled: model.isBusy
        ) {
            model.branchStartPoint = nil
            model.showCreateBranchSheet = true
        }

        WorkspaceToolbarPillButton(
            title: "Git Flow",
            icon: "point.3.connected.trianglepath.dotted",
            compact: isCompact,
            iconOnly: isCompact,
            disabled: model.isBusy || model.statusSummary.isMissing
        ) {
            showGitFlow = true
        }
    }

    private func operationBanner(width: CGFloat) -> some View {
        let op = model.operationInProgress
        let hasConflicts = model.hasConflicts
        let tint: Color = hasConflicts ? Color(hex: 0xEF4444) : Color(hex: 0x10B981)
        let stacked = model.hasReviewableConflicts && width < (lang.isEnglish ? 910 : 760)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                             : AnyLayout(HStackLayout(spacing: 10))

        return layout {
            operationSummary(op, hasConflicts: hasConflicts, tint: tint)
            HStack(spacing: 10) {
                if stacked { Spacer(minLength: 0) }
                operationActions(op, hasConflicts: hasConflicts)
            }
            .fixedSize(horizontal: !stacked, vertical: true)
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

    private func operationSummary(_ op: GitOperationInProgress?, hasConflicts: Bool, tint: Color) -> some View {
        HStack(spacing: 10) {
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
                        ? lang.t("可就地解决冲突，或打开冲突详情逐处合并。", "Resolve conflicts inline or open Conflict Details for a three-way merge.")
                        : op?.kind == .merge && model.hasReviewableConflicts
                            ? lang.t("合并尚未完成，可在「冲突详情」中重新编辑。", "Merge in progress. Revisit staged results in Conflict Details.")
                            : lang.t("所有冲突文件已解决并暂存，可点击右侧按钮完成操作。", "All conflicts are staged. Click the button on the right to finish.")
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)
        }
    }

    private func reopenAction(for file: GitFileChange) -> GlassMenuAction? {
        guard file.isStaged, !file.isConflicted else { return nil }
        let state = model.mergeReviewState
        guard state.canReopen(file.path) else { return nil }
        let scope = state.scope
        return GlassMenuAction(title: lang.t("重新解决冲突…", "Re-resolve Conflict…"),
                               icon: "arrow.triangle.merge", tint: .accentColor, isDisabled: model.isBusy) {
            guard scope == model.mergeReviewState.scope else { return }
            openReview(reopening: file.path)
        }
    }

    private func openReview(reopening path: String? = nil) {
        guard active, mergeReview == nil, !model.isBusy, !model.statusSummary.isMissing else { return }
        if let path, !model.mergeReviewState.canReopen(path) {
            store.showToast(MergeReviewIssue.fileChanged.localizedDescription, isError: true)
            return
        }
        if let editingTab = inlineEdits.first {
            if !inlineEdits.contains(model.selectedTab) { model.selectedTab = editingTab }
            store.showToast(lang.t("请先在微调中点击「应用修改」或「取消」，再打开冲突详情。",
                                   "Choose Apply Edit or Cancel in the inline editor before opening Conflict Details."))
            return
        }
        mergeReview = MergeReviewSession(model: model, reopening: path)
    }

    @ViewBuilder
    private func operationActions(_ op: GitOperationInProgress?, hasConflicts: Bool) -> some View {
        if hasConflicts && model.selectedTab != .changes {
            Button(lang.t("前往解决", "Resolve")) {
                model.selectedTab = .changes
                model.selectFirstConflictedFile()
            }
            .buttonStyle(GlassSecondaryButtonStyle(tint: Color(hex: 0xEF4444), size: .compact))
        }
        if model.hasReviewableConflicts {
            Button(lang.t("冲突详情", "Conflict Details")) { openReview() }
                .buttonStyle(GlassSecondaryButtonStyle(tint: .accentColor, size: .compact))
                .disabled(model.isBusy || model.statusSummary.isMissing)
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
            .buttonStyle(GlassPrimaryButtonStyle(size: .compact))
            .disabled(hasConflicts || model.isBusy)
        }
    }
}

// MARK: - Unified Workspace Toolbar Components

/// The toolbar shares one glass surface. Only the pressed label moves, leaving
/// the hit area (including the adjoining menu trigger) in its original place.
private struct WorkspaceToolbarButtonStyle<S: Shape>: ButtonStyle {
    let shape: S
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.navigationTransparency) private var amount
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let pressed = isEnabled && configuration.isPressed
        let animate = amount > 0 && !reduceMotion && contrast != .increased
        return configuration.label
            .scaleEffect(pressed && animate ? 1.055 : 1)
            .animation(pressed || !animate ? nil : .spring(response: 0.2, dampingFraction: 0.72), value: pressed)
            .opacity(pressed && !animate ? 0.72 : 1)
            .contentShape(shape)
    }
}

private struct WorkspaceToolbarPillButton: View {
    let title: String
    let icon: String
    var compact: Bool = false
    var iconOnly: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                if !iconOnly {
                    Text(title)
                        .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isHovered && !disabled ? Color.primary : Color.primary.opacity(0.84))
            .padding(.horizontal, iconOnly ? 8 : (compact ? 8.5 : 11))
            .frame(height: 34)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(shape: Capsule()))
        .opacity(disabled ? 0.5 : 1)
        .accessibilityLabel(title)
        .help(title)
        .actionPointer()
        .disabled(disabled)
        .onHover { isHovered = $0 }
    }
}

private struct WorkspaceSplitActionButton<MenuContent: View>: View {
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
        let accent = GlassPalette(scheme: scheme).accent
        let hovering = isHovered && !disabled
        HStack(spacing: 0) {
            Button(action: primaryAction) {
                HStack(spacing: compact ? 4 : 5) {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .medium))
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
                .frame(height: 34)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(shape: Rectangle()))
            .help(title)
            .accessibilityLabel(title)
            .accessibilityValue(badge > 0 ? "\(badge)" : "")

            Menu {
                menuContent
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isHighlighted ? accent : (hovering ? Color.primary : Color.secondary))
                    .frame(width: compact ? 16 : 19, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel(lang.t("\(title)选项", "\(title) options"))
            .fixedSize()
        }
        .foregroundStyle(isHighlighted ? accent : Color.primary.opacity(hovering ? 1 : 0.88))
        .background {
            if isHighlighted {
                Capsule().fill(Color(hex: 0x3B82F6).opacity(hovering ? 0.2 : 0.14))
            }
        }
        .opacity(disabled ? 0.5 : 1)
        .actionPointer()
        .disabled(disabled)
        .onHover { isHovered = $0 }
    }
}

private struct WorkspaceIconPillButton: View {
    let symbol: String
    var compact: Bool = false
    let help: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isHovered ? Color.primary : GlassPalette(scheme: scheme).secondary)
                .frame(width: compact ? 28 : 31, height: 34)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(shape: Circle()))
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
