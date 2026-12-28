import AppKit
import SwiftUI

struct BranchesStashesView: View {
    private var repositoryAccent: Color {
        GlassPalette(scheme: scheme).accent
    }
    @Bindable var model: RepositoryWorkspaceModel
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appLanguage) private var lang

    private var sortedWorktrees: [GitWorktree] {
        model.worktrees.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.directoryName.localizedStandardCompare(rhs.directoryName) == .orderedAscending
        }
    }

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 760

            VStack(spacing: 12) {
                HStack(spacing: isCompact ? 6 : 10) {
                    GlassPillSegmentedControl(
                        options: BranchesSubTab.allCases,
                        selection: $model.branchesSubTab,
                        label: { tab in
                            switch tab {
                            case .branches: return "\(tab.title(in: lang)) (\(model.branches.count))"
                            case .stashes: return "\(tab.title(in: lang)) (\(model.stashes.count))"
                            case .tags: return "\(tab.title(in: lang)) (\(model.tags.count))"
                            case .worktrees: return "\(tab.title(in: lang)) (\(model.worktrees.count))"
                            case .remotes: return "\(tab.title(in: lang)) (\(model.remotes.count))"
                            }
                        },
                        compact: isCompact
                    )
                    Spacer(minLength: 4)

                    switch model.branchesSubTab {
                    case .branches:
                        Button {
                            Task { await model.requestBranchDeletion(.merged) }
                        } label: {
                            Label(lang.t("清理已合并分支…", "Clean Merged…"), systemImage: "sparkles")
                        }
                        .buttonStyle(GlassSecondaryButtonStyle(size: isCompact ? .compact : .regular))
                        .disabled(model.isBusy)

                        Button {
                            model.branchStartPoint = nil
                            model.showCreateBranchSheet = true
                        } label: {
                            Label(lang.t("新建分支", "New Branch"), systemImage: "plus")
                        }
                        .buttonStyle(GlassPrimaryButtonStyle(size: isCompact ? .compact : .regular))

                    case .stashes:
                        Button {
                            model.showSaveStashSheet = true
                        } label: {
                            Label(lang.t("新建贮藏", "New Stash"), systemImage: "archivebox.fill")
                        }
                        .buttonStyle(GlassPrimaryButtonStyle(size: isCompact ? .compact : .regular))

                    case .tags:
                        Button {
                            model.tagTargetHash = nil
                            model.showCreateTagSheet = true
                        } label: {
                            Label(lang.t("新建标签", "New Tag"), systemImage: "tag.fill")
                        }
                        .buttonStyle(GlassPrimaryButtonStyle(size: isCompact ? .compact : .regular))

                    case .worktrees:
                        Button {
                            Task { await model.pruneWorktrees() }
                        } label: {
                            let label = model.prunableWorktreesCount > 0
                                ? lang.t("清理失效 (\(model.prunableWorktreesCount))", "Prune (\(model.prunableWorktreesCount))")
                                : lang.t("清理失效", "Prune")
                            Label(label, systemImage: "trash.slash")
                        }
                        .buttonStyle(GlassSecondaryButtonStyle(size: isCompact ? .compact : .regular))

                        Button {
                            model.worktreeStartPoint = nil
                            model.worktreePresetBranch = nil
                            model.showCreateWorktreeSheet = true
                        } label: {
                            Label(lang.t("新建工作树", "New Worktree"), systemImage: "plus.rectangle.on.folder")
                        }
                        .buttonStyle(GlassPrimaryButtonStyle(size: isCompact ? .compact : .regular))

                    case .remotes:
                        Button {
                            model.showRepoSettingsSheet = true
                        } label: {
                            Label(lang.t("管理远端与设置", "Manage Remotes & Settings"), systemImage: "gearshape")
                        }
                        .buttonStyle(GlassSecondaryButtonStyle(size: isCompact ? .compact : .regular))
                    }
                }
                .padding(.horizontal, 16)

                Group {
                    switch model.branchesSubTab {
                    case .branches:
                        branchesContent
                    case .stashes:
                        stashesContent
                    case .tags:
                        tagsContent
                    case .worktrees:
                        worktreesContent
                    case .remotes:
                        remotesContent
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .frame(width: max(1, geo.size.width), height: max(1, geo.size.height), alignment: .topLeading)
        }
        .task(id: model.selectedTab == .branches) {
            guard model.selectedTab == .branches else { return }
            await model.loadBranchesAndMeta()
        }
    }

    private var branchesContent: some View {
        // Each accessor filters the full ref list. Reuse one snapshot for the
        // section headers, rows and worktree actions, including offscreen rows.
        let local = model.localBranches
        let remote = model.remoteBranches
        let worktrees = model.worktreeByBranch
        return SlimScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    Text(lang.t("本地分支 (\(local.count))", "Local Branches (\(local.count))"))
                        .font(.system(size: 13.5, weight: .semibold))
                    ForEach(local) { branch in
                        branchRow(branch, occupied: branch.isCurrent ? nil : worktrees[branch.shortName])
                    }
                }
                .glassCard(padding: 14)

                if !remote.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        Text(lang.t("远程分支 (\(remote.count))", "Remote Branches (\(remote.count))"))
                            .font(.system(size: 13.5, weight: .semibold))
                        ForEach(remote) { branch in
                            branchRow(branch)
                        }
                    }
                    .glassCard(padding: 14)
                }
            }
        }
    }

    private func branchRow(_ branch: GitBranch, occupied: GitWorktree? = nil) -> some View {
        HoverableListSurface(isHighlighted: branch.isCurrent, cornerRadius: 11) {
            HStack(spacing: 10) {
                Image(systemName: branch.isRemote ? "cloud" : (branch.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(branch.isCurrent ? Color(hex: 0x10B981) : (branch.isRemote ? Color(hex: 0x8B5CF6) : .secondary))
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(branch.shortName)
                            .font(.system(size: 13, weight: branch.isCurrent ? .bold : .medium))
                        if branch.isCurrent {
                            StatusBadgePill(text: lang.t("当前", "Current"), tint: Color(hex: 0x10B981), filled: true)
                        }
                        if let occupied {
                            StatusBadgePill(text: lang.t("工作树", "Worktree"), icon: "rectangle.stack", tint: Color(hex: 0x0EA5E9))
                                .help(occupied.abbreviatedPath)
                        }
                        if branch.ahead > 0 {
                            StatusBadgePill(text: "↑\(branch.ahead)", tint: Color(hex: 0x3B82F6))
                        }
                        if branch.behind > 0 {
                            StatusBadgePill(text: "↓\(branch.behind)", tint: Color(hex: 0x8B5CF6))
                        }
                    }
                    Text("\(branch.lastCommitHash) · \(branch.lastCommitSubject)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text(DateDisplay.relativeString(from: branch.lastCommitDate, language: lang))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)

                if !branch.isCurrent {
                    if let occupied {
                        Button(lang.t("前往工作树", "Open Worktree")) {
                            Task { _ = await store.openWorktree(occupied, from: model.repository, inNewWindow: false) }
                        }
                        .buttonStyle(GlassSecondaryButtonStyle(tint: Color(hex: 0x0EA5E9), size: .compact))
                    } else {
                        Button(lang.t("切换", "Checkout")) {
                            Task { await model.checkoutBranch(branch) }
                        }
                        .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                    }

                    Button(lang.t("合并到当前", "Merge")) {
                        Task { await model.mergeBranch(branch.name) }
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .compact))

                    GlassCircleIconButton(
                        symbol: "rectangle.stack.badge.plus",
                        size: 26,
                        iconSize: 11,
                        help: lang.t("基于此分支新建工作树", "New Worktree from Branch")
                    ) {
                        model.worktreeStartPoint = nil
                        model.worktreePresetBranch = branch
                        model.showCreateWorktreeSheet = true
                    }

                    if !branch.isRemote && occupied == nil {
                        GlassCircleIconButton(
                            symbol: "trash",
                            size: 26,
                            iconSize: 11,
                            isDestructive: true,
                            help: lang.t("删除分支…", "Delete Branch…")
                        ) {
                            Task { await model.requestBranchDeletion(.branch(branch)) }
                        }
                        .disabled(model.isBusy)
                    }
                } else {
                    GlassCircleIconButton(
                        symbol: "rectangle.stack.badge.plus",
                        size: 26,
                        iconSize: 11,
                        help: lang.t("基于此分支新建工作树", "New Worktree from Branch")
                    ) {
                        model.worktreeStartPoint = nil
                        model.worktreePresetBranch = branch
                        model.showCreateWorktreeSheet = true
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .contextMenu {
            if let occupied {
                Button(lang.t("跳转到所在工作树", "Open Worktree")) {
                    Task { _ = await store.openWorktree(occupied, from: model.repository, inNewWindow: false) }
                }
            } else if !branch.isCurrent {
                Button(lang.t("切换到此分支", "Checkout Branch")) {
                    Task { await model.checkoutBranch(branch) }
                }
            }
            Button(lang.t("基于此分支新建工作树...", "New Worktree from Branch...")) {
                model.worktreeStartPoint = nil
                model.worktreePresetBranch = branch
                model.showCreateWorktreeSheet = true
            }
            if !branch.isCurrent {
                Button(lang.t("合并到当前分支", "Merge into Current Branch")) {
                    Task { await model.mergeBranch(branch.name) }
                }
            }
            LocalBranchMenuActions(model: model, branch: branch, occupied: occupied != nil)
        }
    }

    private var stashesContent: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                if model.stashes.isEmpty {
                    Text(lang.t("当前没有保存的贮藏", "No stashes saved"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SlimScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(model.stashes) { stash in
                                let isSelected = model.selectedStash?.ref == stash.ref
                                HoverableListSurface(
                                    isHighlighted: isSelected,
                                    accentTint: repositoryAccent,
                                    cornerRadius: 12
                                ) {
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            Text(stash.ref)
                                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                                .foregroundStyle(Color(hex: 0x8B5CF6))
                                            Spacer()
                                            Text(DateDisplay.relativeString(from: stash.date, language: lang))
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Text(stash.message)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(2)
                                        HStack(spacing: 7) {
                                            Button(lang.t("应用", "Apply")) { Task { await model.applyStash(stash) } }
                                                .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                                            Button(lang.t("弹出", "Pop")) { Task { await model.popStash(stash) } }
                                                .buttonStyle(GlassPrimaryButtonStyle(size: .compact))
                                            Spacer()
                                            GlassCircleIconButton(
                                                symbol: "trash",
                                                size: 26,
                                                iconSize: 11,
                                                isDestructive: true,
                                                help: lang.t("删除贮藏", "Drop Stash")
                                            ) {
                                                Task { await model.dropStash(stash) }
                                            }
                                        }
                                    }
                                    .padding(11)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    Task { await model.selectStash(stash) }
                                }
                            }
                        }
                    }
                }
            }
            .workspacePanel(padding: 12)
            .frame(minWidth: WorkspaceLayoutMetrics.branchesLeftMinWidth, idealWidth: 310, maxWidth: 420)

            DiffView(
                files: model.selectedStashDiffFiles,
                headerTitle: model.selectedStash.map { "\($0.ref) · \($0.message)" },
                mode: .readOnly
            )
            .padding(.leading, 8)
            .frame(minWidth: WorkspaceLayoutMetrics.branchesRightMinWidth)
        }
        .onChange(of: model.selectedTab == .branches ? model.stashes : nil, initial: true) { _, visibleStashes in
            // Only read a stash patch when its preview is actually visible.
            Task {
                guard model.selectedTab == .branches, model.selectedStash == nil, let first = visibleStashes?.first else { return }
                await model.selectStash(first)
            }
        }
    }

    private var tagsContent: some View {
        SlimScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if model.tags.isEmpty {
                    Text(lang.t("暂无标签", "No tags yet"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ForEach(model.tags) { tag in
                        HoverableListSurface(isHighlighted: false, cornerRadius: 11) {
                            HStack(spacing: 10) {
                                Image(systemName: "tag.fill")
                                    .foregroundStyle(Color(hex: 0xF59E0B))
                                VStack(alignment: .leading, spacing: 2.5) {
                                    HStack(spacing: 6) {
                                        Text(tag.name)
                                            .font(.system(size: 13, weight: .bold))
                                        Text(tag.targetHash)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    if !tag.message.isEmpty {
                                        Text(tag.message)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(DateDisplay.relativeString(from: tag.date, language: lang))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                Button(lang.t("推送", "Push")) {
                                    Task { await model.pushTag(tag) }
                                }
                                .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                                GlassCircleIconButton(
                                    symbol: "trash",
                                    size: 26,
                                    iconSize: 11,
                                    isDestructive: true,
                                    help: lang.t("删除标签", "Delete Tag")
                                ) {
                                    Task { await model.deleteTag(tag) }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                    }
                }
            }
            .glassCard(padding: 14)
        }
    }

    private var worktreesContent: some View {
        SlimScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if model.worktrees.isEmpty {
                    Text(lang.t("未检测到工作树记录", "No worktrees found"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ForEach(sortedWorktrees) { worktree in
                        worktreeRow(worktree)
                    }
                }
            }
            .glassCard(padding: 14)
        }
    }

    private func worktreeRow(_ worktree: GitWorktree) -> some View {
        let iconName: String = worktree.isPrunable
            ? "exclamationmark.triangle.fill"
            : (worktree.isMain ? "house.fill" : "rectangle.stack.fill")
        let iconTint: Color = worktree.isPrunable
            ? Color(hex: 0xF59E0B)
            : (worktree.isMain ? Color(hex: 0x10B981) : Color(hex: 0x0EA5E9))

        return HoverableListSurface(
            isHighlighted: worktree.isCurrent,
            accentTint: worktree.isCurrent ? Color(hex: 0x10B981) : nil,
            cornerRadius: 12
        ) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(iconTint.opacity(scheme == .dark ? 0.20 : 0.12))
                        .frame(width: 30, height: 30)
                    Image(systemName: iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(iconTint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(worktree.displayTitle)
                            .font(.system(size: 13, weight: worktree.isCurrent ? .bold : .semibold))
                            .lineLimit(1)

                        if worktree.isMain {
                            StatusBadgePill(text: lang.t("主工作树", "Main"), tint: Color(hex: 0x10B981))
                        }
                        if worktree.isCurrent {
                            StatusBadgePill(text: lang.t("当前", "Current"), tint: Color(hex: 0x10B981), filled: true)
                        }
                        if worktree.isLocked {
                            StatusBadgePill(text: lang.t("已锁定", "Locked"), icon: "lock.fill", tint: Color(hex: 0xF59E0B))
                                .help(worktree.lockReason ?? lang.t("此工作树已锁定", "This worktree is locked"))
                        }
                        if worktree.isPrunable {
                            StatusBadgePill(text: lang.t("目录已丢失", "Missing"), tint: Color(hex: 0xEF4444))
                                .help(worktree.prunableReason ?? lang.t("本地目录不存在，可点击清理失效", "Directory missing; prune to clean up"))
                        } else if let dirty = worktree.dirtyCount {
                            if dirty > 0 {
                                StatusBadgePill(text: lang.t("\(dirty) 处改动", "\(dirty) dirty"), tint: Color(hex: 0xF06A4E))
                            } else {
                                StatusBadgePill(text: lang.t("干净", "Clean"), tint: Color(hex: 0x10B981))
                            }
                        }
                        if worktree.aheadCount > 0 {
                            StatusBadgePill(text: "↑\(worktree.aheadCount)", tint: Color(hex: 0x3B82F6))
                        }
                        if worktree.behindCount > 0 {
                            StatusBadgePill(text: "↓\(worktree.behindCount)", tint: Color(hex: 0x8B5CF6))
                        }
                    }

                    HStack(spacing: 8) {
                        Text(worktree.abbreviatedPath)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !worktree.shortHash.isEmpty {
                            Text(worktree.shortHash)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 8)

                if !worktree.isCurrent && !worktree.isPrunable && !worktree.isBare {
                    Button(lang.t("打开", "Open")) {
                        Task { _ = await store.openWorktree(worktree, from: model.repository, inNewWindow: false) }
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                }

                if worktree.existsOnDisk {
                    GlassCircleIconButton(
                        symbol: "folder",
                        size: 26,
                        iconSize: 11,
                        help: lang.t("在 Finder 中显示", "Reveal in Finder")
                    ) {
                        revealWorktreeInFinder(worktree)
                    }

                    GlassCircleIconButton(
                        symbol: "terminal",
                        size: 26,
                        iconSize: 11,
                        help: lang.t("在终端中打开", "Open in Terminal")
                    ) {
                        openWorktreeInTerminal(worktree)
                    }
                }

                GlassMenuAnchorButton(
                    alignTrailing: true,
                    helpText: lang.t("更多操作", "More Actions"),
                    content: { worktreeMenuContent(worktree) }
                ) { isHovered, isOpen in
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle((isHovered || isOpen) ? Color.primary : Color.secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            (isHovered || isOpen) ? GitXTheme.subtleFill(scheme: scheme) : Color.clear,
                            in: Circle()
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .glassContextMenu { worktreeMenuContent(worktree) }
    }

    private func worktreeMenuContent(_ worktree: GitWorktree) -> GlassContextMenuContent {
        .worktree(worktree, model: model, lang: lang) { current, action in
            worktreeMenuContent(current, lockAction: action)
        }
    }

    private func worktreeMenuContent(_ worktree: GitWorktree, lockAction: GlassMenuAction) -> GlassContextMenuContent {
        var entries: [GlassMenuEntry] = []

        if !worktree.isPrunable && !worktree.isBare {
            if !worktree.isCurrent {
                entries.append(.action(GlassMenuAction(
                    title: lang.t("在当前窗口打开", "Open in Current Window"),
                    icon: "rectangle.stack",
                    tint: Color(hex: 0x0EA5E9),
                    action: {
                        Task { _ = await store.openWorktree(worktree, from: model.repository, inNewWindow: false) }
                    }
                )))
            }
            entries.append(.action(GlassMenuAction(
                title: lang.t("在新窗口打开", "Open in New Window"),
                icon: "macwindow.badge.plus",
                tint: Color(hex: 0x3B82F6),
                action: {
                    Task {
                        if let sessionId = await store.openWorktree(worktree, from: model.repository, inNewWindow: true) {
                            openWindow(id: "workspace-window", value: sessionId)
                        }
                    }
                }
            )))
        }

        if worktree.existsOnDisk {
            entries.append(.action(GlassMenuAction(
                title: lang.t("在 Finder 中显示", "Reveal in Finder"),
                icon: "folder",
                tint: Color(hex: 0x64748B),
                action: { revealWorktreeInFinder(worktree) }
            )))
            entries.append(.action(GlassMenuAction(
                title: lang.t("在终端中打开", "Open in Terminal"),
                icon: "terminal",
                tint: Color(hex: 0x64748B),
                action: { openWorktreeInTerminal(worktree) }
            )))
        }

        entries.append(.action(GlassMenuAction(
            title: lang.t("复制路径", "Copy Path"),
            icon: "doc.on.doc",
            tint: Color(hex: 0x64748B),
            action: {
                model.copyToClipboard(worktree.path, label: lang.t("已复制工作树路径", "Copied worktree path"))
            }
        )))

        if !worktree.isMain {
            entries.append(.divider())

            entries.append(.action(lockAction))

            if !worktree.isPrunable {
                entries.append(.action(GlassMenuAction(
                    title: lang.t("移动目录...", "Move Directory..."),
                    icon: "folder.badge.gearshape",
                    tint: Color(hex: 0x8B5CF6),
                    action: {
                        promptMoveWorktree(worktree)
                    }
                )))
            }

            entries.append(.divider())

            entries.append(.action(GlassMenuAction(
                title: lang.t("移除工作树...", "Remove Worktree..."),
                icon: "trash",
                tint: Color(hex: 0xEF4444),
                isDestructive: true,
                action: {
                    model.pendingRemoveWorktree = worktree
                }
            )))
        }

        return GlassContextMenuContent(
            header: GlassMenuHeader(
                title: worktree.displayTitle,
                subtitle: worktree.abbreviatedPath,
                badgeText: worktree.isMain ? lang.t("主", "Main") : (worktree.isLocked ? lang.t("锁定", "Locked") : nil),
                badgeTint: worktree.isMain ? Color(hex: 0x10B981) : Color(hex: 0xF59E0B),
                icon: .symbol(worktree.isMain ? "house.fill" : "rectangle.stack.fill", worktree.isMain ? Color(hex: 0x10B981) : Color(hex: 0x0EA5E9))
            ),
            width: 248,
            entries: entries
        )
    }

    private func revealWorktreeInFinder(_ worktree: GitWorktree) {
        guard FileManager.default.fileExists(atPath: worktree.path) else {
            store.showToast(lang.t("本地目录不存在：\(worktree.path)", "Directory does not exist: \(worktree.path)"), isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
    }

    private func openWorktreeInTerminal(_ worktree: GitWorktree) {
        guard FileManager.default.fileExists(atPath: worktree.path) else {
            store.showToast(lang.t("本地目录不存在：\(worktree.path)", "Directory does not exist: \(worktree.path)"), isError: true)
            return
        }
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([URL(fileURLWithPath: worktree.path)], withApplicationAt: terminalURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func promptMoveWorktree(_ worktree: GitWorktree) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = lang.t("移动到此目录", "Move Here")
        panel.message = lang.t("选择存放该工作树的新父目录", "Choose a new parent folder for this worktree")
        panel.directoryURL = URL(fileURLWithPath: worktree.path).deletingLastPathComponent()

        guard panel.runModal() == .OK, let parentURL = panel.url else { return }
        let destination = parentURL.appendingPathComponent(worktree.directoryName).standardizedFileURL.path
        guard WorktreePathHelper.canonicalPath(destination) != WorktreePathHelper.canonicalPath(worktree.path) else { return }
        Task {
            await model.moveWorktree(worktree, to: destination)
        }
    }

    private var remotesContent: some View {
        SlimScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if model.remotes.isEmpty {
                    Text(lang.t("尚未配置远程仓库", "No remotes configured"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ForEach(model.remotes) { remote in
                        HoverableListSurface(isHighlighted: false, cornerRadius: 12) {
                            HStack(spacing: 12) {
                                Image(systemName: "globe")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Color(hex: 0x3B82F6))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(remote.name)
                                        .font(.system(size: 13.5, weight: .bold))
                                    Text(remote.fetchURL)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                Button(lang.t("复制地址", "Copy URL")) {
                                    model.copyToClipboard(remote.fetchURL, label: lang.t("已复制远端地址", "Copied remote URL"))
                                }
                                .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                                Button(lang.t("在浏览器打开", "Open in Browser")) {
                                    if let url = GitService.convertRemoteToWebURL(remote.fetchURL) {
                                        NSWorkspace.shared.open(url)
                                    } else {
                                        store.showToast(lang.t("无法转换为网页地址", "Cannot convert to web URL"), isError: true)
                                    }
                                }
                                .buttonStyle(GlassPrimaryButtonStyle(size: .compact))
                            }
                            .padding(13)
                        }
                    }
                }
            }
            .glassCard(padding: 14)
        }
    }
}

/// Shared by the branch list and the ref drawer, including filtered results.
struct LocalBranchMenuActions: View {
    let model: RepositoryWorkspaceModel
    let branch: GitBranch
    let occupied: Bool
    @Environment(\.appLanguage) private var lang

    var body: some View {
        if !branch.isRemote {
            Button(lang.t("重命名分支…", "Rename Branch…")) {
                model.requestBranchRename(branch)
            }
            .disabled(occupied || model.isBusy || model.pendingBranchRename != nil)

            if !branch.isCurrent && !occupied {
                Divider()
                Button(lang.t("删除分支…", "Delete Branch…"), role: .destructive) {
                    Task { await model.requestBranchDeletion(.branch(branch)) }
                }
                .disabled(model.isBusy)
            }
        }
    }
}

private struct HoverableListSurface<Content: View>: View {
    let isHighlighted: Bool
    var accentTint: Color? = nil
    var cornerRadius: CGFloat = 11
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            }
            .overlay {
                if isHovered || (isHighlighted && accentTint != nil) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            accentTint.flatMap { isHighlighted ? $0.opacity(0.32) : nil } ?? GitXTheme.cardBorder(scheme: scheme),
                            lineWidth: 1
                        )
                }
            }
            .actionPointer()
            .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if isHighlighted {
            if let accentTint {
                return accentTint.opacity(scheme == .dark ? 0.18 : 0.12)
            }
            return GitXTheme.subtleFill(scheme: scheme).opacity(0.95)
        }
        if isHovered {
            return GitXTheme.subtleFill(scheme: scheme).opacity(0.9)
        }
        return GitXTheme.subtleFill(scheme: scheme).opacity(0.45)
    }
}
