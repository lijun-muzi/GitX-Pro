import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Built once per sidebar update. Search and selection belong to this window.
struct SidebarIndex {
    struct Worktrees {
        fileprivate var all: [SavedRepository] = []
        fileprivate var matches: [SavedRepository] = []
        fileprivate var hasSelection = false

        var count: Int { all.count }
        var visible: [SavedRepository] { matches.isEmpty ? all : matches }
        var autoExpand: Bool { hasSelection || !matches.isEmpty }
    }

    private(set) var pinned: [SavedRepository] = []
    private(set) var grouped: [UUID: [SavedRepository]] = [:]
    private(set) var ungrouped: [SavedRepository] = []
    private(set) var hasTopLevelRepositories = false
    private(set) var dirtyCount = 0
    private var children: [UUID: Worktrees] = [:]

    init(
        repositories: [SavedRepository],
        summaries: [UUID: RepositoryStatusSummary],
        search: String,
        selection: NavigationDestination
    ) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ repo: SavedRepository) -> Bool {
            repo.name.lowercased().contains(query) || repo.path.lowercased().contains(query)
        }

        // A matching child can follow its parent. Only searches need this first pass.
        if !query.isEmpty {
            for child in repositories {
                guard let parent = child.parentRepositoryId else { continue }
                if matches(child) || summaries[child.id]?.currentBranch.lowercased().contains(query) == true {
                    children[parent, default: Worktrees()].matches.append(child)
                }
            }
        }

        for repo in repositories {
            if let parent = repo.parentRepositoryId {
                children[parent, default: Worktrees()].all.append(repo)
                if selection == .repository(repo.id) {
                    children[parent]?.hasSelection = true
                }
                continue
            }

            // The overview badge and empty state are independent of the search.
            hasTopLevelRepositories = true
            if let summary = summaries[repo.id], !summary.isMissing, summary.totalDirtyCount > 0 {
                dirtyCount += 1
            }
            guard query.isEmpty || matches(repo) || children[repo.id]?.matches.isEmpty == false else { continue }
            if repo.isPinned {
                pinned.append(repo)
            } else if let group = repo.groupId {
                grouped[group, default: []].append(repo)
            } else {
                ungrouped.append(repo)
            }
        }
    }

    func worktrees(for parent: UUID) -> Worktrees {
        children[parent] ?? Worktrees()
    }
}

struct SidebarView: View {
    static let panelInset: CGFloat = 7
    let titlebarHeight: CGFloat
    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appLanguage) private var lang
    @State private var sidebarSearch = ""

    // Drag & Drop state (hover state is isolated per row view to avoid full sidebar re-renders)
    @State private var draggingRepoId: UUID?
    @State private var dropVersionByRepo: [UUID: Int] = [:]
    @State private var dropTargetGroupId: UUID?
    @State private var dropTargetUngrouped = false
    @State private var dropTargetPinned = false
    @State private var dropTargetRepoId: UUID?
    @State private var expandedWorktreeParentIds: Set<UUID> = []
    @State private var sidebarRemoveTarget: SidebarRemoveWorktreeTarget?

    var body: some View {
        let inset = Self.panelInset
        let panel = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let index = SidebarIndex(
            repositories: store.repositories,
            summaries: store.statusSummaries,
            search: sidebarSearch,
            selection: session.selectedDestination
        )
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("GitX-Pro")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if let update = store.updater.availableUpdate {
                    Button {
                        store.bringPrimaryWindowToFront()
                        store.updater.showUpdateSheet = true
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .help(lang.t("发现新版本 v\(update.version.normalizedString)，点击查看", "New version v\(update.version.normalizedString) available"))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 150 - inset)
            .frame(height: titlebarHeight - 2 * inset)
            .padding(.bottom, inset)
            .background(TitlebarDragZoomArea())

            // Repository filter with embedded ⌘K
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(lang.t("过滤仓库...", "Filter repositories..."), text: $sidebarSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !sidebarSearch.isEmpty {
                    Button {
                        sidebarSearch = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            session.showQuickSwitcher = true
                        }
                    } label: {
                        Text("⌘K")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(GitXTheme.subtleFill(scheme: scheme), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(lang.t("快速切换仓库 (⌘K)", "Quick Switch Repository (⌘K)"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GlassPalette(scheme: scheme).surface.opacity(0.9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(GlassPalette(scheme: scheme).border, lineWidth: 1)
                    }
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.16 : 0.03), radius: 5, x: 0, y: 2)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            // Pinned quick-navigation cards (always visible above scroll area)
            VStack(spacing: 2) {
                quickNavCard(
                    title: lang.t("全局总览", "Overview"),
                    icon: "square.grid.2x2.fill",
                    badge: index.dirtyCount > 0 ? "\(index.dirtyCount)" : nil,
                    isSelected: session.selectedDestination == .dashboard
                ) {
                    session.selectedDestination = .dashboard
                }

                quickNavCard(
                    title: lang.t("数据统计", "Stats"),
                    icon: "chart.bar.xaxis",
                    badge: (store.globalStats?.todayCommits ?? 0) > 0 ? "+\(store.globalStats!.todayCommits)" : nil,
                    isSelected: session.selectedDestination == .globalStats
                ) {
                    session.selectedDestination = .globalStats
                }
            }
            .sidebarHighlight(session.selectedDestination)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Rectangle()
                .fill(GitXTheme.cardBorder(scheme: scheme))
                .frame(height: 1)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)

            // Scrollable groups & repositories
            SlimScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    // Pinned repositories
                    let pinned = index.pinned
                    if !pinned.isEmpty {
                        sectionHeader(lang.t("已置顶", "Pinned"), count: pinned.count, isDropTargeted: dropTargetPinned)
                            .onDrop(
                                of: [.plainText],
                                delegate: makeDropDelegate(
                                    toGroup: nil,
                                    pin: true,
                                    onTargetChange: { targeted in dropTargetPinned = targeted }
                                )
                            )

                        ForEach(pinned) { repo in
                            repoRow(repo, worktrees: index.worktrees(for: repo.id))
                        }
                        Spacer().frame(height: 6)
                    }

                    // Grouped repositories (placed above ungrouped so folders are immediately visible)
                    ForEach(store.groups) { group in
                        let groupRepos = index.grouped[group.id] ?? []
                        let isGroupTargeted = dropTargetGroupId == group.id

                        if !groupRepos.isEmpty || sidebarSearch.isEmpty {
                            HStack(spacing: 7) {
                                Image(systemName: group.isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(isGroupTargeted ? Color(hex: 0x3B82F6) : Color.secondary.opacity(0.65))
                                    .frame(width: 10)

                                ZStack {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isGroupTargeted ? Color(hex: 0x3B82F6).opacity(0.22) : Color(hex: 0x4A8EF7).opacity(scheme == .dark ? 0.16 : 0.11))
                                        .frame(width: 20, height: 20)
                                    Image(systemName: group.isExpanded ? "folder.fill" : "folder")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(isGroupTargeted ? Color(hex: 0x3B82F6) : (scheme == .dark ? Color(hex: 0x7AB0FF) : Color(hex: 0x3B82F6)))
                                }

                                Text(group.name)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(isGroupTargeted ? Color(hex: 0x3B82F6) : .primary.opacity(0.8))

                                Spacer()

                                Text("\(groupRepos.count)")
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(isGroupTargeted ? Color(hex: 0x3B82F6) : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        isGroupTargeted ? Color(hex: 0x3B82F6).opacity(0.18) : GitXTheme.subtleFill(scheme: scheme),
                                        in: Capsule()
                                    )
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(isGroupTargeted ? Color(hex: 0x3B82F6).opacity(0.12) : Color.clear)
                                    .overlay {
                                        if isGroupTargeted {
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(Color(hex: 0x3B82F6).opacity(0.65), lineWidth: 1.5)
                                        }
                                    }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .onTapGesture {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                    store.toggleGroupExpanded(group.id)
                                }
                            }
                            .onDrop(
                                of: [.plainText],
                                delegate: makeDropDelegate(
                                    toGroup: group.id,
                                    pin: false,
                                    onTargetChange: { targeted in
                                        withAnimation(.easeInOut(duration: 0.14)) {
                                            dropTargetGroupId = targeted ? group.id : (dropTargetGroupId == group.id ? nil : dropTargetGroupId)
                                        }
                                    }
                                )
                            )
                            .contextMenu {
                                Button(lang.t("删除分组（保留仓库）", "Delete Group (Keep Repos)"), role: .destructive) {
                                    store.deleteGroup(group.id)
                                }
                            }

                            if group.isExpanded || !sidebarSearch.isEmpty {
                                if groupRepos.isEmpty && sidebarSearch.isEmpty {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.down.doc")
                                            .font(.system(size: 10.5))
                                        Text(lang.t("拖拽仓库到此分组", "Drag repositories here"))
                                            .font(.system(size: 10.5, weight: .medium))
                                    }
                                    .foregroundStyle(isGroupTargeted ? Color(hex: 0x3B82F6) : Color.secondary.opacity(0.75))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 8)
                                    .background {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(isGroupTargeted ? Color(hex: 0x3B82F6).opacity(0.10) : GitXTheme.subtleFill(scheme: scheme).opacity(0.5))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .strokeBorder(
                                                        isGroupTargeted ? Color(hex: 0x3B82F6).opacity(0.7) : Color.secondary.opacity(0.22),
                                                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                                    )
                                            }
                                    }
                                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .padding(.leading, 18)
                                    .padding(.trailing, 4)
                                    .padding(.vertical, 2)
                                    .onDrop(
                                        of: [.plainText],
                                        delegate: makeDropDelegate(
                                            toGroup: group.id,
                                            pin: false,
                                            onTargetChange: { targeted in
                                                withAnimation(.easeInOut(duration: 0.14)) {
                                                    dropTargetGroupId = targeted ? group.id : (dropTargetGroupId == group.id ? nil : dropTargetGroupId)
                                                }
                                            }
                                        )
                                    )
                                } else {
                                    ForEach(groupRepos) { repo in
                                        repoRow(repo, worktrees: index.worktrees(for: repo.id), indent: 12)
                                    }
                                }
                            }

                            Spacer().frame(height: 5)
                        }
                    }

                    // Ungrouped repositories (always show header when groups exist so users can drag out)
                    let ungrouped = index.ungrouped
                    if !ungrouped.isEmpty || !store.groups.isEmpty {
                        sectionHeader(
                            store.groups.isEmpty ? lang.t("本地仓库", "Repositories") : lang.t("未分组", "Ungrouped"),
                            count: ungrouped.count,
                            isDropTargeted: dropTargetUngrouped
                        )
                        .onDrop(
                            of: [.plainText],
                            delegate: makeDropDelegate(
                                toGroup: nil,
                                pin: false,
                                onTargetChange: { targeted in dropTargetUngrouped = targeted }
                            )
                        )

                        ForEach(ungrouped) { repo in
                            repoRow(repo, worktrees: index.worktrees(for: repo.id))
                        }
                    }

                    if !index.hasTopLevelRepositories {
                        VStack(spacing: 8) {
                            Image(systemName: "tray")
                                .font(.system(size: 22))
                                .foregroundStyle(.tertiary)
                            Text(lang.t("还没有仓库", "No Repositories"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            if SourcetreeImporter.canImport() {
                                Button(lang.t("一键导入 Sourcetree", "Import from Sourcetree")) {
                                    store.showSourcetreeImportSheet = true
                                }
                                .buttonStyle(GlassPrimaryButtonStyle(size: .regular))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                }
                .sidebarHighlight(session.selectedDestination)
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }

            Rectangle()
                .fill(GitXTheme.cardBorder(scheme: scheme))
                .frame(height: 1)

            SidebarFooter()
        }
        .background {
            NavigationGlass(shape: panel, role: .sidebar)
                .clipShape(panel)
        }
        .padding(inset)
        .sheet(item: $sidebarRemoveTarget) { target in
            RemoveWorktreeSheet(model: target.model, worktree: target.worktree)
        }
    }

    private func makeDropDelegate(
        toGroup groupId: UUID?,
        before targetRepoId: UUID? = nil,
        pin: Bool,
        onTargetChange: @escaping (Bool) -> Void
    ) -> SidebarRepoDropDelegate {
        SidebarRepoDropDelegate(
            draggingRepoId: $draggingRepoId,
            onTargetChange: onTargetChange,
            onPerformMove: { repoId in
                // Defer mutation to next main-queue turn so AppKit tears down the drag session
                // cleanly before SwiftUI moves the row into its destination group.
                dropTargetGroupId = nil
                dropTargetUngrouped = false
                dropTargetPinned = false
                dropTargetRepoId = nil
                draggingRepoId = nil

                DispatchQueue.main.async {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        store.moveRepository(repoId, toGroup: groupId, before: targetRepoId, pin: pin)
                        dropVersionByRepo[repoId, default: 0] += 1
                    }
                }
            }
        )
    }

    private func quickNavCard(
        title: String,
        icon: String,
        badge: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let palette = GlassPalette(scheme: scheme)
        return Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18)
                Text(title)
                Spacer()
                if let badge {
                    Text(badge).monospacedDigit().font(.system(size: 12, weight: .medium))
                }
            }
            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? palette.accent : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 33)
            .background {
                if isSelected {
                    Color.clear.anchorPreference(key: NavigationSelectionAnchor.self, value: .bounds) { $0 }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .actionPointer()
    }

    private func sectionHeader(_ title: String, count: Int, isDropTargeted: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isDropTargeted ? Color(hex: 0x3B82F6) : .secondary)
            Spacer()
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(isDropTargeted ? Color(hex: 0x3B82F6) : Color.secondary.opacity(0.75))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isDropTargeted ? Color(hex: 0x3B82F6).opacity(0.12) : Color.clear)
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color(hex: 0x3B82F6).opacity(0.6), lineWidth: 1.2)
                    }
                }
        }
        .contentShape(Rectangle())
    }

    private func repoRow(_ repo: SavedRepository, worktrees: SidebarIndex.Worktrees, indent: CGFloat = 0) -> some View {
        let isSelected = session.selectedDestination == .repository(repo.id)
        let summary = store.statusSummaries[repo.id]
        let isInsertTarget = dropTargetRepoId == repo.id
        let accent = GlassPalette(scheme: scheme).accent
        let isExpanded = worktrees.count > 0 && (expandedWorktreeParentIds.contains(repo.id) || worktrees.autoExpand)

        return VStack(alignment: .leading, spacing: 2) {
            SidebarHoverableRow(isSelected: isSelected) {
                HStack(spacing: 9) {
                    RepoAvatarBadge(size: 20, cornerRadius: 7, imagePath: store.iconPath(for: repo))
                        .foregroundStyle(isSelected ? accent : Color.secondary)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(repo.name)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(summary?.isMissing == true ? Color.secondary : isSelected ? accent : Color.primary)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            if let summary, !summary.isMissing {
                                Text(summary.currentBranch)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(GlassPalette(scheme: scheme).secondary)
                                    .lineLimit(1)
                                    .help(summary.currentBranch)
                            } else if summary?.isMissing == true {
                                Text(lang.t("路径失效", "Missing Path"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0xF59E0B))
                            }
                            if worktrees.count > 0 {
                                Button {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                        if expandedWorktreeParentIds.contains(repo.id) {
                                            expandedWorktreeParentIds.remove(repo.id)
                                        } else {
                                            expandedWorktreeParentIds.insert(repo.id)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 2.5) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 7.5, weight: .bold))
                                        Image(systemName: "rectangle.stack")
                                            .font(.system(size: 8.5, weight: .semibold))
                                        Text("\(worktrees.count)")
                                            .font(.system(size: 9, weight: .bold, design: .rounded))
                                    }
                                    .foregroundStyle(Color(hex: 0x0EA5E9))
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(Color(hex: 0x0EA5E9).opacity(scheme == .dark ? 0.18 : 0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help(lang.t("展开/折叠关联工作树", "Expand/Collapse Linked Worktrees"))
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    if let summary {
                        if summary.isMissing {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(hex: 0xF59E0B))
                        } else {
                            HStack(spacing: 3) {
                                if summary.aheadCount > 0 {
                                    Text("↑\(summary.aheadCount)")
                                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color(hex: 0x3B82F6))
                                }
                                if summary.totalDirtyCount > 0 {
                                    Text("\(summary.totalDirtyCount)")
                                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(GlassPalette(scheme: scheme).secondary)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.primary.opacity(0.075), in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(.leading, 8 + indent)
                .padding(.trailing, 8)
                .padding(.vertical, 6.5)
            }
            .overlay(alignment: .top) {
                if isInsertTarget {
                    Capsule()
                        .fill(Color(hex: 0x3B82F6))
                        .frame(height: 2)
                        .padding(.leading, 8 + indent)
                        .padding(.trailing, 8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onTapGesture {
                session.selectedDestination = .repository(repo.id)
            }
            .actionPointer(.grabIdle)
            .onDrag {
                draggingRepoId = repo.id
                return NSItemProvider(object: repo.id.uuidString as NSString)
            } preview: {
                HStack(spacing: 7) {
                    RepoAvatarBadge(size: 20, cornerRadius: 5, imagePath: store.iconPath(for: repo))
                    Text(repo.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(GitXTheme.cardSurface(scheme: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
                }
            }
            .onDrop(
                of: [.plainText],
                delegate: makeDropDelegate(
                    toGroup: repo.groupId,
                    before: repo.id,
                    pin: repo.isPinned,
                    onTargetChange: { targeted in
                        withAnimation(.easeInOut(duration: 0.12)) {
                            dropTargetRepoId = targeted ? repo.id : (dropTargetRepoId == repo.id ? nil : dropTargetRepoId)
                        }
                    }
                )
            )
            .contextMenu {
                Button(lang.t("在新窗口中打开", "Open in New Window")) {
                    let newId = store.openNewWindow(with: repo.id)
                    openWindow(id: "workspace-window", value: newId)
                }
                Divider()
                Button(repo.isPinned ? lang.t("取消置顶", "Unpin Repository") : lang.t("置顶仓库", "Pin Repository")) {
                    store.togglePin(repo.id)
                }
                Button(lang.t("设置项目图标...", "Set Project Icon...")) {
                    store.chooseRepositoryIconPanel(for: repo.id)
                }
                if repo.iconFileName != nil {
                    Button(lang.t("恢复默认图标", "Reset to Default Icon")) {
                        store.resetRepositoryIcon(for: repo.id)
                    }
                }
                Button(lang.t("在 Finder 中显示", "Reveal in Finder")) {
                    store.openInFinder(repo)
                }
                Button(lang.t("在终端中打开", "Open in Terminal")) {
                    store.openInTerminal(repo)
                }
                if !store.groups.isEmpty {
                    Menu(lang.t("移动到分组", "Move to Group")) {
                        Button(lang.t("未分组", "Ungrouped")) { store.moveRepository(repo.id, toGroup: nil) }
                        Divider()
                        ForEach(store.groups) { group in
                            Button(group.name) { store.moveRepository(repo.id, toGroup: group.id) }
                        }
                    }
                }
                Divider()
                Button(lang.t("抓取远端 (Fetch)", "Fetch Remote")) {
                    Task { await store.fetchSingleRepository(repo) }
                }
                Button(lang.t("从列表移除", "Remove from List"), role: .destructive) {
                    store.removeRepository(repo.id)
                }
            }

            if isExpanded {
                ForEach(worktrees.visible) { child in
                    worktreeChildRow(child, parent: repo, indent: indent + 16)
                }
            }
        }
        .id("\(repo.id.uuidString)-\(dropVersionByRepo[repo.id] ?? 0)")
    }

    private func worktreeChildRow(_ child: SavedRepository, parent: SavedRepository, indent: CGFloat) -> some View {
        let isSelected = session.selectedDestination == .repository(child.id)
        let summary = store.statusSummaries[child.id]
        let label = (summary?.isMissing == false && !(summary?.currentBranch.isEmpty ?? true))
            ? summary!.currentBranch
            : child.name

        return SidebarHoverableRow(isSelected: isSelected) {
            HStack(spacing: 7) {
                Image(systemName: summary?.isMissing == true ? "exclamationmark.triangle.fill" : "rectangle.stack")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(summary?.isMissing == true ? Color(hex: 0xF59E0B) : Color(hex: 0x0EA5E9))
                    .frame(width: 16)

                Text(label)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(summary?.isMissing == true ? Color.secondary : Color.primary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if let summary {
                    if summary.isMissing {
                        Text(lang.t("缺失", "Missing"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xF59E0B))
                    } else {
                        HStack(spacing: 3) {
                            if summary.aheadCount > 0 {
                                Text("↑\(summary.aheadCount)")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundStyle(Color(hex: 0x3B82F6))
                            }
                            if summary.totalDirtyCount > 0 {
                                Text("\(summary.totalDirtyCount)")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(GlassPalette.primaryButton, in: Capsule())
                            }
                        }
                    }
                }
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(child.abbreviatedPath)
        .onTapGesture {
            session.selectedDestination = .repository(child.id)
        }
        .contextMenu {
            Button(lang.t("在新窗口中打开", "Open in New Window")) {
                let newId = store.openNewWindow(with: child.id)
                openWindow(id: "workspace-window", value: newId)
            }
            Divider()
            Button(lang.t("在 Finder 中显示", "Reveal in Finder")) {
                store.openInFinder(child)
            }
            Button(lang.t("在终端中打开", "Open in Terminal")) {
                store.openInTerminal(child)
            }
            Divider()
            Button(lang.t("从侧边栏隐藏（不删除目录）", "Hide from Sidebar (Keep Directory)")) {
                store.removeRepository(child.id)
            }
            Button(lang.t("移除工作树...", "Remove Worktree..."), role: .destructive) {
                Task {
                    let parentModel = store.workspaceModel(for: parent)
                    if parentModel.worktrees.isEmpty {
                        await parentModel.loadWorktrees()
                    }
                    let canonicalChild = WorktreePathHelper.canonicalPath(child.path)
                    if let matched = parentModel.worktrees.first(where: { WorktreePathHelper.canonicalPath($0.path) == canonicalChild }) {
                        sidebarRemoveTarget = SidebarRemoveWorktreeTarget(model: parentModel, worktree: matched)
                    } else {
                        store.removeRepository(child.id)
                    }
                }
            }
        }
    }
}

// MARK: - Sidebar actions

private struct SidebarActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(SidebarActionGlass(pressed: configuration.isPressed))
    }
}

private struct SidebarActionGlass: ViewModifier {
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    // LeiBox GlassButton swells on two independent springs. Only the glass
    // changes shape, leaving the label, hit area and popover anchor aligned.
    // https://leibox.pantoria.cn/docs/animations/liquid-glass-button
    private static let horizontal = Animation.interpolatingSpring(stiffness: 289, damping: 14.28)
    private static let vertical = Animation.interpolatingSpring(stiffness: 144, damping: 8.16)
    private static let press = Animation.interpolatingSpring(stiffness: 256, damping: 19.2)

    func body(content: Content) -> some View {
        let over = enabled && hovering
        let down = enabled && pressed
        let swell: CGFloat = over && !reduceMotion ? 2 : 0
        let labelScale: CGFloat = reduceMotion ? 1 : down ? 1.08 : over ? 1.04 : 1
        let glassScale: CGFloat = down && !reduceMotion ? 1.04 : 1
        let horizontal = reduceMotion ? nil : Self.horizontal
        let vertical = reduceMotion ? nil : Self.vertical
        let press = reduceMotion ? nil : Self.press

        // GlassEffectContainer composites standalone glass backgrounds over
        // sibling labels. Keep the artwork inside the glass effect and cancel
        // its expansion outside so the button's hit area stays fixed.
        content
            .animation(press) { $0.scaleEffect(labelScale / glassScale) }
            .animation(horizontal) { $0.padding(.horizontal, swell) }
            .animation(vertical) { $0.padding(.vertical, swell) }
            .background(Color.accentColor.opacity(down ? 0.14 : over ? 0.06 : 0), in: Capsule())
            .navigationGlass(in: Capsule())
            .animation(press) { $0.scaleEffect(glassScale) }
            .animation(vertical) { $0.padding(.vertical, -swell) }
            .animation(horizontal) { $0.padding(.horizontal, -swell) }
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .actionPointer()
    }
}

struct SidebarFooter: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAddPopover = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                showAddPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                    Text(lang.t("添加", "Add"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .fixedSize()
                .foregroundStyle(GlassPalette(scheme: scheme).accent)
                .padding(.horizontal, 8)
                .frame(height: 32)
            }
            .buttonStyle(SidebarActionButtonStyle())
            .accessibilityLabel(lang.t("添加仓库与分组", "Add Repositories & Groups"))
            .popover(isPresented: $showAddPopover, arrowEdge: .top) {
                AddRepoPopoverContent(isPresented: $showAddPopover)
                    .environment(store)
                    .environment(\.appLanguage, lang)
            }

            Spacer(minLength: 0)

            themeSwitcher
            refreshButton
        }
        .buttonStyle(.plain)
        .glassControlGroup()
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
    }

    private var themeSwitcher: some View {
        LiveThemePicker { trackScheme in
            GlassPillSegmentedControl(
                options: [AppThemeMode.light, .dark, .system],
                selection: Binding(get: { store.settings.themeMode }, set: { store.setThemeMode($0, fromPicker: true) }),
                label: { $0.label(in: lang) },
                symbol: { mode in
                    switch mode {
                    case .light: return "sun.max.fill"
                    case .dark: return "moon.fill"
                    case .system: return "circle.lefthalf.filled"
                    }
                },
                selectedTint: themeTint(for: trackScheme),
                compact: true
            )
        }
        .navigationGlass(in: Capsule())
        .modifier(ToolbarReflection())
    }

    private func themeTint(for scheme: ColorScheme) -> Color {
        switch store.settings.themeMode {
        case .light: return Color(hex: scheme == .dark ? 0xFFC35A : 0xB45A00)
        case .dark: return Color(hex: scheme == .dark ? 0xB9B9FF : 0x5552B8)
        case .system: return .primary
        }
    }

    private var refreshButton: some View {
        let refreshing = store.isManuallyRefreshingStatuses
        return Button {
            Task { await store.refreshAllStatuses(manual: true) }
        } label: {
            Group {
                if refreshing && !reduceMotion {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate.clockwise, isActive: true)
                } else {
                    Image(systemName: refreshing ? "hourglass" : "arrow.clockwise")
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(GlassPalette(scheme: scheme).secondary)
            .frame(width: 32, height: 32)
        }
        .buttonStyle(SidebarActionButtonStyle())
        .disabled(refreshing)
        .accessibilityLabel(refreshing ? lang.t("正在刷新仓库状态", "Refreshing Repositories")
                                      : lang.t("刷新所有仓库状态", "Refresh All Repositories"))
        .help(lang.t("刷新所有仓库状态 (⌘R)", "Refresh All Repositories (⌘R)"))
    }
}

// MARK: - Custom Add-Repository Popover

private struct AddRepoPopoverContent: View {
    @Binding var isPresented: Bool
    @Environment(AppStore.self) private var store
    @Environment(\.appLanguage) private var lang

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lang.t("添加仓库与分组", "Add Repositories & Groups"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 2)

            popoverRow(title: lang.t("添加已有本地仓库", "Add Existing Local Repository"), subtitle: lang.t("选择一个或多个 .git 目录", "Select one or more .git directories"), icon: "folder.badge.plus", tint: Color(hex: 0x4A8EF7)) {
                isPresented = false
                store.addLocalRepositoryPanel()
            }
            popoverRow(title: lang.t("从 URL 克隆仓库", "Clone from URL"), subtitle: lang.t("支持 HTTPS / SSH 地址", "Supports HTTPS / SSH URLs"), icon: "arrow.down.circle.fill", tint: Color(hex: 0x32B5AD)) {
                isPresented = false
                store.showCloneSheet = true
            }
            popoverRow(title: lang.t("初始化全新仓库", "Initialize New Repository"), subtitle: lang.t("在目标目录执行 git init", "Run git init in a folder"), icon: "plus.square.fill", tint: Color(hex: 0x39B87A)) {
                isPresented = false
                store.initNewRepositoryPanel()
            }

            Divider().padding(.vertical, 4).padding(.horizontal, 8)

            popoverRow(title: lang.t("扫描文件夹批量导入", "Scan Folder to Import"), subtitle: lang.t("自动发现多层级本地仓库", "Discover nested local repos"), icon: "doc.text.magnifyingglass", tint: Color(hex: 0xF29F3D)) {
                isPresented = false
                store.showScanSheet = true
            }
            if SourcetreeImporter.canImport() {
                popoverRow(title: lang.t("从 Sourcetree 导入", "Import from Sourcetree"), subtitle: lang.t("保留原有分组与项目清单", "Keep original groups and repos"), icon: "square.and.arrow.down.on.square.fill", tint: Color(hex: 0x8A63F2)) {
                    isPresented = false
                    store.showSourcetreeImportSheet = true
                }
            }

            Divider().padding(.vertical, 4).padding(.horizontal, 8)

            popoverRow(title: lang.t("新建分组文件夹", "New Group Folder"), subtitle: lang.t("拖拽仓库即可归类整理", "Drag repositories to organize"), icon: "folder.badge.gearshape", tint: Color(hex: 0xEC5B8E)) {
                isPresented = false
                store.showNewGroupSheet = true
            }
        }
        .padding(8)
        .frame(width: 268)
    }

    private func popoverRow(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        AddPopoverItemRow(title: title, subtitle: subtitle, icon: icon, tint: tint, action: action)
    }
}

private struct AddPopoverItemRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(tint.opacity(scheme == .dark ? 0.22 : 0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .background(isHovered ? GitXTheme.subtleFill(scheme: scheme) : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Isolated Hover Row

private struct SidebarHoverableRow<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: Content
    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .background {
                if isSelected {
                    Color.clear.anchorPreference(key: NavigationSelectionAnchor.self, value: .bounds) { $0 }
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(GitXTheme.subtleFill(scheme: scheme))
                }
            }
            .onHover { isHovered = $0 }
    }
}

private struct SidebarRepoDropDelegate: DropDelegate {
    @Binding var draggingRepoId: UUID?
    let onTargetChange: (Bool) -> Void
    let onPerformMove: (UUID) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggingRepoId != nil || info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        onTargetChange(true)
    }

    func dropExited(info: DropInfo) {
        onTargetChange(false)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onTargetChange(false)

        if let id = draggingRepoId {
            onPerformMove(id)
            return true
        }

        guard let provider = info.itemProviders(for: [.plainText]).first else {
            return false
        }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let string = object as? String, let uuid = UUID(uuidString: string) else { return }
            DispatchQueue.main.async {
                onPerformMove(uuid)
            }
        }
        return true
    }
}

private struct SidebarRemoveWorktreeTarget: Identifiable {
    let id = UUID()
    let model: RepositoryWorkspaceModel
    let worktree: GitWorktree
}
