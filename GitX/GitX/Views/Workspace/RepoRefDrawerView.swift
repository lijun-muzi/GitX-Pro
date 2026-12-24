import AppKit
import SwiftUI

struct RepoRefDrawerView: View {
    @Environment(\.isGlassUI) private var glass
    @Bindable var model: RepositoryWorkspaceModel
    var width: CGFloat = WorkspaceLayoutMetrics.refDrawerRegularWidth
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appLanguage) private var lang

    @State private var localExpanded = true
    @State private var remoteExpanded = false
    @State private var localFolders: Set<String> = []
    @State private var remoteFolders: Set<String> = []
    @State private var stashesExpanded = true
    @State private var tagsExpanded = false
    @State private var worktreesExpanded = false

    @State private var query = ""
    @State private var collapsedResults = Set<String>()
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var worktreeTint: Color {
        glass ? Color(hex: scheme == .dark ? 0x8ACBC6 : 0x336E6D) : Color(hex: 0x0EA5E9)
    }

    private var stashTint: Color {
        glass ? GlassPalette(scheme: scheme).secondary : Color(hex: 0x8B5CF6)
    }

    private var remoteTint: Color {
        glass ? GlassPalette(scheme: scheme).secondary : Color(hex: 0x3B82F6)
    }

    private var tagTint: Color {
        glass ? GlassPalette(scheme: scheme).secondary : Color(hex: 0xF59E0B)
    }

    var body: some View {
        let narrow = width < WorkspaceLayoutMetrics.refDrawerRegularWidth
        let results = RefDrawerResults(query: term, branches: model.branches, worktrees: model.worktrees,
                                       stashes: model.stashes, tags: model.tags)
        VStack(spacing: 0) {
            WorkspaceSearchField(
                text: $query,
                prompt: lang.t("搜索分支、标签…", narrow ? "Search refs…" : "Search branches, tags…"),
                hint: lang.t("搜索本地和远程分支、工作树、贮藏、标签", "Search branches, remotes, worktrees, stashes and tags")
            ) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding([.horizontal, .top], 10)
            .padding(.bottom, 4)
            SlimScrollView {
                LazyVStack(alignment: .leading, spacing: glass ? 8 : 10) {
                    if !term.isEmpty && results.isEmpty {
                        Text(lang.t("没有匹配的结果", "No matches"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                    // Local Branches
                    drawerSection(
                        title: lang.t("本地分支", narrow ? "Local" : "Local Branches"),
                        icon: "arrow.triangle.branch",
                        count: results.local.count,
                        tint: glass ? GlassPalette(scheme: scheme).secondary : Color(hex: 0x10B981),
                        isExpanded: $localExpanded,
                        isFirst: true,
                        addHelp: lang.t("新建分支", "New Branch")
                    ) {
                        model.branchStartPoint = nil
                        model.showCreateBranchSheet = true
                    } content: {
                        branchTree(results.local, expanded: $localFolders)
                    }

                    // Worktrees
                    drawerSection(
                        title: lang.t("工作树", "Worktrees"),
                        icon: "rectangle.stack",
                        count: results.worktrees.count,
                        tint: worktreeTint,
                        isExpanded: $worktreesExpanded,
                        addHelp: lang.t("新建工作树", "New Worktree")
                    ) {
                        model.worktreeStartPoint = nil
                        model.worktreePresetBranch = nil
                        model.showCreateWorktreeSheet = true
                    } content: {
                        if results.worktrees.isEmpty {
                            Text(lang.t("暂无工作树", "No worktrees"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(glass ? AnyShapeStyle(GlassPalette(scheme: scheme).secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(results.worktrees) { worktree in
                                worktreeRow(worktree)
                            }
                        }
                    }

                    // Stashes
                    drawerSection(
                        title: lang.t("已贮藏", "Stashes"),
                        icon: "archivebox",
                        count: results.stashes.count,
                        tint: stashTint,
                        isExpanded: $stashesExpanded,
                        addHelp: lang.t("保存贮藏", "Save Stash")
                    ) {
                        model.showSaveStashSheet = true
                    } content: {
                        if results.stashes.isEmpty {
                            Text(lang.t("暂无贮藏", "No stashes"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(glass ? AnyShapeStyle(GlassPalette(scheme: scheme).secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(results.stashes) { stash in
                                stashRow(stash)
                            }
                        }
                    }

                    // Remote Branches
                    if !results.remote.isEmpty {
                        drawerSection(
                            title: lang.t("远程分支", narrow ? "Remotes" : "Remote Branches"),
                            icon: "cloud",
                            count: results.remote.count,
                            tint: remoteTint,
                            isExpanded: $remoteExpanded
                        ) {
                            branchTree(results.remote, expanded: $remoteFolders)
                        }
                    }

                    // Tags
                    drawerSection(
                        title: lang.t("标签", "Tags"),
                        icon: "tag",
                        count: results.tags.count,
                        tint: tagTint,
                        isExpanded: $tagsExpanded,
                        addHelp: lang.t("新建标签", "New Tag")
                    ) {
                        model.tagTargetHash = nil
                        model.showCreateTagSheet = true
                    } content: {
                        if results.tags.isEmpty {
                            Text(lang.t("暂无标签", "No tags"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(glass ? AnyShapeStyle(GlassPalette(scheme: scheme).secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(results.tags) { tag in
                                tagRow(tag)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .id(term)
            .onChange(of: term) { collapsedResults.removeAll() }
        }
        .frame(width: width)
        .background { if glass { GlassPalette(scheme: scheme).grouped.opacity(0.58) } }
        .workspacePanel()
        .onAppear {
            if model.worktrees.count > 1 {
                worktreesExpanded = true
            }
        }
        .onChange(of: model.localBranches.first(where: \.isCurrent)?.name, initial: true) { _, name in
            if let name { localFolders.formUnion(BranchTreeRow.ancestors(of: name)) }
        }
        .onChange(of: model.worktrees.count) { _, newCount in
            if newCount > 1 && !worktreesExpanded {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    worktreesExpanded = true
                }
            }
        }
    }

    @ViewBuilder
    private func drawerSection<Content: View>(
        title: String,
        icon: String,
        count: Int,
        tint: Color,
        isExpanded: Binding<Bool>,
        isFirst: Bool = false,
        addHelp: String? = nil,
        onAdd: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if term.isEmpty || count > 0 {
            let expanded = term.isEmpty ? isExpanded : Binding(
                get: { !collapsedResults.contains(icon) },
                set: { open in
                    if open { collapsedResults.remove(icon) } else { collapsedResults.insert(icon) }
                }
            )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            expanded.wrappedValue.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(glass ? AnyShapeStyle(GlassPalette(scheme: scheme).secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                                .frame(width: 10)
                            Image(systemName: icon)
                                .font(.system(size: glass ? 14 : 10.5, weight: .semibold))
                                .foregroundStyle(tint)
                                .frame(width: glass ? 18 : nil)
                            Text(title)
                                .font(.system(size: glass ? 12 : 11, weight: .semibold))
                                .foregroundStyle(glass ? Color.primary : Color.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text("\(count)")
                                .font(.system(size: glass ? 10.5 : 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(glass ? AnyShapeStyle(GlassPalette(scheme: scheme).secondary) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                                .fixedSize()
                            Spacer(minLength: 2)
                        }
                        .frame(minHeight: glass ? 32 : nil)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .actionPointer()

                    if let onAdd {
                        GlassCircleIconButton(
                            symbol: "plus",
                            size: 22,
                            iconSize: 10,
                            help: addHelp ?? lang.t("新建", "New"),
                            action: onAdd
                        )
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, glass ? 0 : 2)
                .overlay(alignment: .top) {
                    if glass && !isFirst && term.isEmpty {
                        Divider().offset(y: -4)
                    }
                }

                if expanded.wrappedValue {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        content()
                    }
                    .padding(.leading, glass ? 18 : 0)
                }
            }
        }
    }

    @ViewBuilder
    private func branchTree(_ branches: [GitBranch], expanded: Binding<Set<String>>) -> some View {
        if !term.isEmpty {
            ForEach(branches) { branch in
                branchRow(branch, title: branch.name)
            }
        } else {
            ForEach(BranchTreeRow.visibleRows(branches, expanded: expanded.wrappedValue)) { row in
                let indent = CGFloat(row.depth) * 14
                if let branch = row.branch {
                    branchRow(branch, title: row.title)
                        .padding(.leading, indent)
                } else {
                    let isOpen = expanded.wrappedValue.contains(row.path)
                    Button {
                        if isOpen {
                            expanded.wrappedValue.remove(row.path)
                        } else {
                            expanded.wrappedValue.insert(row.path)
                        }
                    } label: {
                        DrawerHoverRow(isActive: false) {
                            HStack(spacing: 5) {
                                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 10)
                                Image(systemName: isOpen ? "folder.fill" : "folder")
                                    .foregroundStyle(glass ? GlassPalette(scheme: scheme).secondary : Color.accentColor)
                                Text(row.title)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5.5)
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .help(row.path)
                    .padding(.leading, indent)
                }
            }
        }
    }

    private func branchRow(_ branch: GitBranch, title: String) -> some View {
        let occupied = (!branch.isRemote && !branch.isCurrent) ? model.worktreeByBranch[branch.shortName] : nil

        return DrawerHoverRow(isActive: branch.isCurrent) {
            HStack(spacing: 6.5) {
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : (branch.isRemote ? "cloud" : "arrow.triangle.branch"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(branch.isCurrent ? Color(hex: 0x10B981) : (branch.isRemote ? remoteTint : Color.secondary))
                    .frame(width: 13)
                Text(title)
                    .font(.system(size: 12, weight: branch.isCurrent ? .bold : .regular))
                    .foregroundStyle(branch.isCurrent ? (glass ? GlassPalette(scheme: scheme).accent : Color.primary) : Color.primary.opacity(0.84))
                    .lineLimit(term.isEmpty ? 1 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if let occupied {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(worktreeTint)
                        .help(lang.t("已在工作树检出：\(occupied.abbreviatedPath)", "Checked out at \(occupied.abbreviatedPath)"))
                }
                if branch.ahead > 0 {
                    Text("↑\(branch.ahead)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(hex: 0x3B82F6))
                }
                if branch.behind > 0 {
                    Text("↓\(branch.behind)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(hex: 0x8B5CF6))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(branch.name)
        .onTapGesture(count: 2) {
            if let occupied {
                Task { _ = await store.openWorktree(occupied, from: model.repository, inNewWindow: false) }
            } else if !branch.isCurrent {
                Task { await model.checkoutBranch(branch) }
            }
        }
        .contextMenu {
            if let occupied {
                Button(lang.t("跳转到工作树", "Open Worktree")) {
                    Task { _ = await store.openWorktree(occupied, from: model.repository, inNewWindow: false) }
                }
                Button(lang.t("基于此分支新建工作树...", "New Worktree from Branch...")) {
                    model.worktreeStartPoint = nil
                    model.worktreePresetBranch = branch
                    model.showCreateWorktreeSheet = true
                }
                Button(lang.t("合并到当前分支", "Merge into Current Branch")) {
                    Task { await model.mergeBranch(branch.name) }
                }
            } else if !branch.isCurrent {
                Button(lang.t("切换到此分支", "Checkout Branch")) {
                    Task { await model.checkoutBranch(branch) }
                }
                Button(lang.t("基于此分支新建工作树...", "New Worktree from Branch...")) {
                    model.worktreeStartPoint = nil
                    model.worktreePresetBranch = branch
                    model.showCreateWorktreeSheet = true
                }
                Button(lang.t("合并到当前分支", "Merge into Current Branch")) {
                    Task { await model.mergeBranch(branch.name) }
                }
                if !branch.isRemote {
                    Divider()
                    Button(lang.t("删除分支…", "Delete Branch…"), role: .destructive) {
                        Task { await model.requestBranchDeletion(.branch(branch)) }
                    }
                    .disabled(model.isBusy)
                }
            } else {
                Button(lang.t("基于当前新建分支...", "New Branch from Here...")) {
                    model.branchStartPoint = nil
                    model.showCreateBranchSheet = true
                }
                Button(lang.t("基于此分支新建工作树...", "New Worktree from Branch...")) {
                    model.worktreeStartPoint = nil
                    model.worktreePresetBranch = branch
                    model.showCreateWorktreeSheet = true
                }
            }
            Divider()
            Button(lang.t("复制分支名", "Copy Branch Name")) {
                model.copyToClipboard(branch.name, label: lang.t("已复制分支名", "Copied branch name"))
            }
        }
    }

    private func worktreeRow(_ worktree: GitWorktree) -> some View {
        let rowIcon: String = worktree.isPrunable
            ? "exclamationmark.triangle.fill"
            : (worktree.isMain ? "house.fill" : "rectangle.stack.fill")
        let rowTint: Color = worktree.isPrunable
            ? Color(hex: 0xF59E0B)
            : (worktree.isCurrent ? Color(hex: 0x10B981) : worktreeTint)

        return DrawerHoverRow(isActive: worktree.isCurrent) {
            HStack(spacing: 6) {
                Image(systemName: rowIcon)
                    .font(.system(size: 10))
                    .foregroundStyle(rowTint)
                    .frame(width: 13)
                Text(worktree.displayTitle)
                    .font(.system(size: 11.5, weight: worktree.isCurrent ? .bold : .regular))
                    .foregroundStyle(worktree.isPrunable ? Color(hex: 0xD97706) : (worktree.isCurrent ? Color.primary : Color.primary.opacity(0.84)))
                    .lineLimit(term.isEmpty ? 1 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if worktree.isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(Color(hex: 0xF59E0B))
                        .help(worktree.lockReason ?? lang.t("已锁定", "Locked"))
                }
                if let dirty = worktree.dirtyCount, dirty > 0 {
                    Circle()
                        .fill(Color(hex: 0xF06A4E))
                        .frame(width: 5.5, height: 5.5)
                        .help(lang.t("\(dirty) 处改动", "\(dirty) uncommitted changes"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help("\(worktree.displayTitle)\n\(worktree.abbreviatedPath)")
        .onTapGesture(count: 2) {
            if !worktree.isCurrent && !worktree.isPrunable && !worktree.isBare {
                Task { _ = await store.openWorktree(worktree, from: model.repository, inNewWindow: false) }
            }
        }
        .glassContextMenu {
            .worktree(worktree, model: model, lang: lang, build: menu)
        }

        func menu(_ worktree: GitWorktree, _ lockAction: GlassMenuAction) -> GlassContextMenuContent {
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
                    action: {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
                    }
                )))
                entries.append(.action(GlassMenuAction(
                    title: lang.t("在终端中打开", "Open in Terminal"),
                    icon: "terminal",
                    tint: Color(hex: 0x64748B),
                    action: {
                        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
                        NSWorkspace.shared.open([URL(fileURLWithPath: worktree.path)], withApplicationAt: terminalURL, configuration: NSWorkspace.OpenConfiguration())
                    }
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
                    icon: .symbol(rowIcon, rowTint)
                ),
                width: 236,
                entries: entries
            )
        }
    }

    private func stashRow(_ stash: GitStash) -> some View {
        DrawerHoverRow(isActive: false) {
            HStack(spacing: 6.5) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(stashTint)
                    .frame(width: 13)
                Text(stash.message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(term.isEmpty ? 1 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help("\(stash.ref)\n\(stash.message)")
        .onTapGesture {
            model.branchesSubTab = .stashes
            model.selectedTab = .branches
            Task { await model.selectStash(stash) }
        }
        .contextMenu {
            Button(lang.t("应用贮藏 (Apply)", "Apply Stash")) { Task { await model.applyStash(stash) } }
            Button(lang.t("弹出贮藏 (Pop)", "Pop Stash")) { Task { await model.popStash(stash) } }
            Divider()
            Button(lang.t("删除贮藏 (Drop)", "Drop Stash"), role: .destructive) { Task { await model.dropStash(stash) } }
        }
    }

    private func tagRow(_ tag: GitTag) -> some View {
        DrawerHoverRow(isActive: false) {
            HStack(spacing: 6.5) {
                Image(systemName: "tag.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(tagTint)
                    .frame(width: 13)
                Text(tag.name)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(term.isEmpty ? 1 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(tag.name)
        .contextMenu {
            Button(lang.t("推送标签", "Push Tag")) { Task { await model.pushTag(tag.name) } }
            Button(lang.t("复制标签名", "Copy Tag Name")) { model.copyToClipboard(tag.name, label: lang.t("已复制标签名", "Copied tag name")) }
            Divider()
            Button(lang.t("删除标签", "Delete Tag"), role: .destructive) { Task { await model.deleteTag(tag.name) } }
        }
    }
}

private struct DrawerHoverRow<Content: View>: View {
    @Environment(\.isGlassUI) private var glass
    let isActive: Bool
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        content
            .background(
                isActive
                    ? (glass ? GlassPalette(scheme: scheme).selection : Color(hex: 0x10B981).opacity(scheme == .dark ? 0.16 : 0.11))
                    : (isHovered ? GitXTheme.subtleFill(scheme: scheme) : Color.clear),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .actionPointer()
            .onHover { isHovered = $0 }
    }
}
