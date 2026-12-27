import SwiftUI

struct GlobalDashboardView: View {
    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var compact = false

    private var palette: GlassPalette { GlassPalette(scheme: scheme) }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 290, maximum: 400), spacing: 14)]
    }

    var body: some View {
        let overview = store.overview
        SlimScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    overviewHeader(missing: overview.missing)
                    DashboardMetrics(compact: compact) {
                        HeroKPITile(
                            title: lang.t("全部仓库", "All Repositories"),
                            value: "\(overview.total)",
                            subtitle: overview.missing > 0 ? lang.t("\(overview.missing) 个失效", "\(overview.missing) missing") : lang.t("全部正常", "All healthy")
                        )
                        HeroKPITile(
                            title: lang.t("有未提交改动", "Uncommitted Changes"),
                            value: "\(overview.dirty)",
                            subtitle: overview.dirty > 0 ? lang.t("待整理提交", "Pending commit") : lang.t("工作区干净", "Clean working tree")
                        )
                        HeroKPITile(
                            title: lang.t("待推送提交", "Unpushed Commits"),
                            value: "\(overview.unpushedCommits)",
                            subtitle: overview.unpushedCommits > 0 ? lang.t("领先远端", "Ahead of remote") : lang.t("已同步", "Synced")
                        )
                        HeroKPITile(
                            title: lang.t("今日提交", "Commits Today"),
                            value: "\(store.globalStats?.todayCommits ?? 0)",
                            subtitle: lang.t("连续 \(store.globalStats?.currentStreak ?? 0) 天", "\(store.globalStats?.currentStreak ?? 0)d streak")
                        )
                    }
                }

                // Compact Cross-Repo Heatmap Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        let heading = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                                              : AnyLayout(HStackLayout(spacing: 6))
                        heading {
                            Text(lang.t("跨仓库提交热力图", "Cross-Repo Commit Heatmap"))
                                .font(.system(size: 14, weight: .semibold))
                            if let stats = store.globalStats {
                                Text(lang.t("近一年共 \(stats.totalCommits) 次提交 · 活跃 \(stats.activeDays) 天", "\(stats.totalCommits) commits · \(stats.activeDays) active days in past year"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                session.selectedDestination = .globalStats
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(lang.t("查看完整统计", "Full Stats"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.selection, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .actionPointer()
                    }

                    if store.isLoadingGlobalStats && store.globalStats == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(lang.t("正在汇总跨仓库提交记录...", "Aggregating commits across repositories..."))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 92)
                    } else if let stats = store.globalStats, !stats.weeks.isEmpty {
                        ContributionHeatmapView(stats: stats, compact: true)
                    } else {
                        Text(lang.t("添加仓库后将自动生成跨仓库年度提交热力图", "Add repositories to generate a cross-repo yearly commit heatmap"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 72)
                    }
                }
                .glassCard(padding: compact ? 12 : 16)

                repositoryControls(overview)

                // Repository Cards or Compact List
                if overview.total == 0 {
                    emptyOnboardingCard
                } else if overview.visible.isEmpty {
                    Text(lang.t("当前筛选条件下没有匹配的仓库", "No repositories match the current filter"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .glassCard()
                } else if store.settings.showCompactDashboard {
                    LazyVStack(spacing: 1) {
                        ForEach(overview.visible) { repo in
                            compactRepoRow(repo)
                        }
                    }
                    .glassCard(padding: 5)
                } else {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(overview.visible) { repo in
                            DashboardRepoCardView(repo: repo, summary: store.statusSummaries[repo.id])
                        }
                    }
                }
            }
            .padding(.horizontal, compact ? 16 : 24)
            .padding(.top, 18)
            .padding(.bottom, session.isSidebarVisible ? 28 : 92)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 800 } action: { compact = $0 }
    }

    private func overviewHeader(missing: Int) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(lang.t("全局总览", "Overview"))
                    .font(.system(size: 22, weight: .semibold))
                Text(store.isBatchFetching ? store.batchProgressText : DateDisplay.fullDateString(from: Date(), language: lang))
                    .font(.callout)
                    .foregroundStyle(palette.secondary)
            }
            Spacer(minLength: 0)
            Button {
                Task { await store.fetchAllRepositories() }
            } label: {
                Label(store.isBatchFetching ? lang.t("抓取中…", "Fetching…") : lang.t("全部抓取", "Fetch All"),
                      systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(GlassSecondaryButtonStyle())
            .fixedSize()
            .disabled(store.isBatchFetching)

            Menu {
                Button {
                    store.showScanSheet = true
                } label: {
                    Label(lang.t("扫描目录", "Scan Folder"), systemImage: "doc.text.magnifyingglass")
                }
                if SourcetreeImporter.canImport() {
                    Button {
                        store.showSourcetreeImportSheet = true
                    } label: {
                        Label(lang.t("导入 Sourcetree", "Import Sourcetree"), systemImage: "square.and.arrow.down.on.square")
                    }
                }
                if missing > 0 {
                    Divider()
                    Button(role: .destructive) {
                        store.cleanupMissingRepositories()
                    } label: {
                        Label(lang.t("清理失效 (\(missing))", "Clean Missing (\(missing))"), systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 32, height: 32)
                    .background(palette.grouped, in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .actionPointer()
            .accessibilityLabel(lang.t("更多仓库操作", "More Repository Actions"))
            .help(lang.t("更多仓库操作", "More Repository Actions"))
        }
    }

    private func repositoryControls(_ overview: RepositoryOverview) -> some View {
        @Bindable var bindableStore = store
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                             : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            GlassPillSegmentedControl(
                options: RepoFilter.allCases,
                selection: $bindableStore.activeFilter,
                label: { "\($0.title(in: lang)) (\(overview.count(for: $0)))" }
            )

            if !compact { Spacer() }

            HStack(spacing: 12) {
                searchField
                GlassCircleIconButton(
                    symbol: store.settings.showCompactDashboard ? "square.grid.2x2" : "list.bullet",
                    size: 34,
                    iconSize: 13,
                    useCardSurface: true,
                    help: store.settings.showCompactDashboard ? lang.t("切换为卡片网格", "Switch to Card Grid") : lang.t("切换为紧凑列表", "Switch to Compact List")
                ) {
                    store.settings.showCompactDashboard.toggle()
                    store.saveSettings()
                }
            }
        }
    }

    private var searchField: some View {
        @Bindable var bindableStore = store
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField(lang.t("搜索仓库名称或路径...", "Search repository name or path..."), text: $bindableStore.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(width: compact ? nil : 220)
            if !store.searchText.isEmpty {
                Button {
                    store.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .actionPointer()
                .accessibilityLabel(lang.t("清除搜索", "Clear Search"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
        .background {
            Capsule(style: .continuous)
                .fill(palette.grouped)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                }
        }
    }

    private var emptyOnboardingCard: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(palette.selection)
                    .frame(width: 58, height: 58)
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(palette.accent)
            }
            Text(lang.t("欢迎使用 GitX", "Welcome to GitX"))
                .font(.system(size: 19, weight: .semibold))
            Text(lang.t("你可以一键导入 Sourcetree 里现有的项目分组，也可以扫描代码目录或手动添加本地仓库。", "Import your existing Sourcetree groups in one click, scan a code folder, or add local repositories manually."))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            let actions = compact ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            actions {
                if SourcetreeImporter.canImport() {
                    Button {
                        store.showSourcetreeImportSheet = true
                    } label: {
                        Label(lang.t("一键导入 Sourcetree 仓库", "Import Sourcetree Repos"), systemImage: "square.and.arrow.down.on.square")
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(size: .large))
                }
                Button {
                    store.showScanSheet = true
                } label: {
                    Label(lang.t("扫描文件夹", "Scan Folder"), systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .large))
                Button {
                    store.addLocalRepositoryPanel()
                } label: {
                    Label(lang.t("添加本地仓库", "Add Local Repo"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .large))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
        .glassCard(padding: 24)
    }

    private func compactRepoRow(_ repo: SavedRepository) -> some View {
        DashboardCompactRepoRow(repo: repo, summary: store.statusSummaries[repo.id])
    }
}

private struct DashboardRepoCardView: View {
    @Environment(\.colorScheme) private var scheme
    private var palette: GlassPalette { GlassPalette(scheme: scheme) }

    let repo: SavedRepository
    let summary: RepositoryStatusSummary?
    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.appLanguage) private var lang
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 11) {
                RepoAvatarBadge(size: 42, cornerRadius: 11.5, imagePath: store.iconPath(for: repo))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(repo.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if repo.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    Text(repo.abbreviatedPath)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if summary?.isMissing == true {
                    StatusBadgePill(text: lang.t("已失效", "Missing"), icon: "exclamationmark.triangle.fill", tint: palette.secondary)
                } else if let summary {
                    StatusBadgePill(text: summary.currentBranch, icon: "arrow.triangle.branch", tint: palette.accent)
                        .help(summary.currentBranch)
                }
            }

            if let summary, !summary.isMissing {
                Text(summary.lastCommitSubject ?? lang.t("暂无提交记录", "No commits yet"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if summary.conflictedCount > 0 {
                        StatusBadgePill(text: lang.t("冲突 \(summary.conflictedCount)", "\(summary.conflictedCount) conflicts"), tint: Color.red)
                    }
                    if summary.totalDirtyCount > 0 {
                        StatusBadgePill(text: lang.t("改动 \(summary.totalDirtyCount)", "\(summary.totalDirtyCount) dirty"), tint: palette.accent)
                    } else {
                        StatusBadgePill(text: lang.t("工作区干净", "Clean"), icon: "checkmark", tint: palette.secondary)
                    }
                    if summary.aheadCount > 0 {
                        StatusBadgePill(text: "↑\(summary.aheadCount)", tint: palette.accent)
                    }
                    if summary.behindCount > 0 {
                        StatusBadgePill(text: "↓\(summary.behindCount)", tint: palette.accent)
                    }
                    // Keep the controls mounted while the pointer crosses into a button.
                    Spacer(minLength: 24)
                        .frame(height: 24)
                        .overlay(alignment: .trailing) { quickActions }
                    Text(DateDisplay.relativeString(from: summary.lastCommitDate, language: lang))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.secondary)
                }
            } else if summary == nil {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 38)
            } else {
                HStack {
                    Text(lang.t("本地目录已移动或被删除", "Directory moved or deleted"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondary)
                    Spacer()
                    Button(lang.t("移除记录", "Remove")) {
                        store.removeRepository(repo.id)
                    }
                    .buttonStyle(GlassDestructiveButtonStyle(size: .compact))
                }
            }
        }
        .glassCard()
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.accent.opacity(isHovered ? 0.4 : 0))
                .allowsHitTesting(false)
        }
        .actionPointer()
        .contentShape(Rectangle())
        .onTapGesture {
            store.openRepository(repo.id, in: session)
        }
        .contextMenu {
            if summary?.isMissing != true {
                fetchButton
                Divider()
            }
            Button(lang.t("设置项目图标...", "Set Project Icon...")) {
                store.chooseRepositoryIconPanel(for: repo.id)
            }
            if repo.iconFileName != nil {
                Button(lang.t("恢复默认图标", "Reset to Default Icon")) {
                    store.resetRepositoryIcon(for: repo.id)
                }
            }
            Divider()
            openButtons
            Divider()
            Button(lang.t("从列表移除", "Remove from List"), role: .destructive) {
                store.removeRepository(repo.id)
            }
        }
        .onHover { isHovered = $0 }
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: icon, action: action)
            .help(title)
            .accessibilityLabel(title)
    }

    private var fetchButton: some View {
        actionButton(lang.t("抓取", "Fetch"), icon: "arrow.down.circle") {
            Task { await store.fetchSingleRepository(repo) }
        }
    }

    @ViewBuilder private var openButtons: some View {
        actionButton(lang.t("在 Finder 中显示", "Reveal in Finder"), icon: "folder") {
            store.openInFinder(repo)
        }
        actionButton(lang.t("在终端中打开", "Open in Terminal"), icon: "terminal") {
            store.openInTerminal(repo)
        }
    }

    private var quickActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                fetchButton
                openButtons
            }
            .labelStyle(QuickActionIcon())
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .fixedSize()

            Menu {
                fetchButton
                openButtons
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel(lang.t("更多仓库操作", "More Repository Actions"))
            .actionPointer()
        }
        .foregroundStyle(.secondary)
        .background(GitXTheme.subtleFill(scheme: scheme), in: Capsule())
    }

    private struct QuickActionIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.icon
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .actionPointer()
        }
    }
}

private struct DashboardCompactRepoRow: View {
    private var palette: GlassPalette { GlassPalette(scheme: scheme) }

    let repo: SavedRepository
    let summary: RepositoryStatusSummary?
    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            RepoAvatarBadge(size: 32, cornerRadius: 8.5, imagePath: store.iconPath(for: repo))
            Text(repo.name)
                .font(.system(size: 13.5, weight: .semibold))
                .frame(width: 140, alignment: .leading)
                .lineLimit(1)
            if let summary, !summary.isMissing {
                StatusBadgePill(text: summary.currentBranch, icon: "arrow.triangle.branch", tint: palette.accent)
                Text(summary.lastCommitSubject ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if summary.totalDirtyCount > 0 {
                    StatusBadgePill(text: lang.t("改动 \(summary.totalDirtyCount)", "\(summary.totalDirtyCount) dirty"), tint: palette.accent)
                }
                if summary.aheadCount > 0 {
                    StatusBadgePill(text: "↑\(summary.aheadCount)", tint: palette.accent)
                }
                Text(DateDisplay.relativeString(from: summary.lastCommitDate, language: lang))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondary)
                    .frame(width: 72, alignment: .trailing)
            } else if summary == nil {
                Spacer()
                ProgressView().controlSize(.small)
            } else {
                StatusBadgePill(text: lang.t("已失效", "Missing"), tint: palette.secondary)
                Spacer()
                Button(lang.t("移除", "Remove")) { store.removeRepository(repo.id) }
                    .buttonStyle(GlassDestructiveButtonStyle(size: .compact))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9.5)
        .background(
            isHovered ? palette.selection : Color.clear,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(Rectangle())
        .actionPointer()
        .onHover { isHovered = $0 }
        .onTapGesture {
            session.selectedDestination = .repository(repo.id)
        }
        .contextMenu {
            Button(lang.t("设置项目图标...", "Set Project Icon...")) {
                store.chooseRepositoryIconPanel(for: repo.id)
            }
            if repo.iconFileName != nil {
                Button(lang.t("恢复默认图标", "Reset to Default Icon")) {
                    store.resetRepositoryIcon(for: repo.id)
                }
            }
            Divider()
            Button(lang.t("从列表移除", "Remove from List"), role: .destructive) {
                store.removeRepository(repo.id)
            }
        }
    }
}
