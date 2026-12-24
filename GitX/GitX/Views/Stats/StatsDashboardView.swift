import Charts
import SwiftUI

enum StatsDashboardMode {
    case global
    case singleRepo(SavedRepository)
}

/// The overview and both statistics pages share the same four metrics layout.
/// Keep the classic banner in one row even in a narrow window.
struct DashboardMetrics<Content: View>: View {
    let compact: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if compact {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                content
            }
        } else {
            HStack(spacing: 12) { content }
        }
    }
}

struct StatsDashboardView: View {
    let mode: StatsDashboardMode
    var externalStats: StatsSnapshot? = nil
    var externalLoading: Bool = false
    var onRefresh: (() async -> Void)? = nil

    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @Environment(\.isGlassUI) private var isGlassUI
    @State private var narrow = false
    @State private var selectedDay: DailyContribution?
    @State private var isRefreshHovered = false

    private var palette: GlassPalette { GlassPalette(scheme: scheme) }
    private var compact: Bool { isGlassUI && narrow }
    private var panelRadius: CGFloat { isGlassUI ? 12 : 20 }
    private var panelInset: CGFloat { compact ? 12 : 18 }
    private var chartLayout: AnyLayout {
        compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
    }

    private func barStyle(for index: Int) -> AnyShapeStyle {
        isGlassUI ? AnyShapeStyle(palette.accent) : AnyShapeStyle(GitXTheme.accentGradient(for: index))
    }

    private var stats: StatsSnapshot? {
        switch mode {
        case .global: return store.globalStats
        case .singleRepo: return externalStats
        }
    }

    private var isLoading: Bool {
        switch mode {
        case .global: return store.isLoadingGlobalStats
        case .singleRepo: return externalLoading
        }
    }

    private var accentIndex: Int {
        switch mode {
        case .global: return 3
        case let .singleRepo(repo): return repo.accentIndex
        }
    }

    private var titleText: String {
        switch mode {
        case .global: return lang.t("全局提交统计", "Global Commit Statistics")
        case let .singleRepo(repo): return lang.t("\(repo.name) 仓库洞察", "\(repo.name) Insights")
        }
    }

    private var subtitleText: String {
        switch mode {
        case .global: return lang.t("汇总全部本地仓库近一年的提交活动、连续天数与项目投入分布", "Commit activity, streaks, and repository breakdown across the past year")
        case .singleRepo: return lang.t("分析本仓库近一年的提交热力图、周频次趋势、贡献者与热点文件", "Yearly commit heatmap, weekly trend, contributors, and hot files")
        }
    }

    var body: some View {
        SlimScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GradientHeroBanner(accentIndex: accentIndex) {
                    statsHeader
                } content: {
                    DashboardMetrics(compact: compact) {
                        HeroKPITile(
                            title: lang.t("近一年总提交", "Commits (Past Year)"),
                            value: "\(stats?.totalCommits ?? 0)",
                            subtitle: lang.t("活跃 \(stats?.activeDays ?? 0) 天", "\(stats?.activeDays ?? 0) active days")
                        )
                        HeroKPITile(
                            title: lang.t("当前连续提交", "Current Streak"),
                            value: "\(stats?.currentStreak ?? 0)",
                            subtitle: lang.t("天", "days")
                        )
                        HeroKPITile(
                            title: lang.t("最长连续提交", "Longest Streak"),
                            value: "\(stats?.longestStreak ?? 0)",
                            subtitle: lang.t("天", "days")
                        )
                        HeroKPITile(
                            title: lang.t("近 7 天 / 今日", "Last 7 Days / Today"),
                            value: "\(stats?.weekCommits ?? 0)",
                            subtitle: lang.t("今日 +\(stats?.todayCommits ?? 0)", "Today +\(stats?.todayCommits ?? 0)")
                        )
                    }
                }

                heatmapPanel

                if let stats {
                    charts(stats)

                    // Hot files card for single-repo view
                    if case .singleRepo = mode, !stats.hotFiles.isEmpty {
                        hotFiles(stats)
                    }
                }
            }
            .padding(.horizontal, compact ? 16 : 24)
            .padding(.top, 18)
            .padding(.bottom, modeBottomPadding)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 800 } action: { narrow = $0 }
        .task {
            if case .global = mode, store.globalStats == nil {
                await store.loadGlobalStats()
            }
        }
    }

    private var heatmapPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(lang.t("年度提交热力图（52 周）", "Yearly Commit Heatmap (52 Weeks)"), systemImage: "square.grid.3x3.fill")
                    .font(.system(size: 14.5, weight: .semibold))
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                }
            }

            if let stats, !stats.weeks.isEmpty {
                ContributionHeatmapView(weeks: stats.weeks, compact: false) { day in
                    selectedDay = day
                }
            } else if !isLoading {
                Text(lang.t("暂无提交记录可展示", "No commits to display"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                ProgressView(lang.t("正在分析 Git 提交日志...", "Analyzing Git commit history..."))
                    .frame(maxWidth: .infinity, minHeight: 110)
            }

            if let day = selectedDay {
                Divider().padding(.vertical, 4)
                let layout = isGlassUI ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                       : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(DateDisplay.fullDateString(from: day.date, language: lang))
                            .font(.system(size: 12.5, weight: .bold))
                        Text(day.count == 0 ? lang.t("当天没有提交记录", "No commits on this day") : lang.t("共 \(day.count) 次提交", "\(day.count) commits"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    if !isGlassUI { Spacer() }
                    if !day.repoBreakdown.isEmpty {
                        let entries = day.repoBreakdown.sorted { $0.value > $1.value }
                        if isGlassUI {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .leading)], spacing: 8) {
                                ForEach(entries, id: \.key) { name, count in
                                    HStack(spacing: 5) {
                                        Text(name)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .help(name)
                                        Text("\(count)")
                                            .monospacedDigit()
                                            .foregroundStyle(palette.accent)
                                            .fixedSize()
                                    }
                                    .font(.callout)
                                }
                            }
                        } else {
                            HStack(spacing: 6) {
                                ForEach(entries, id: \.key) { name, count in
                                    StatusBadgePill(text: "\(name) · \(count)", tint: GitXTheme.accentColor(for: SavedRepository.stableAccentIndex(for: name)))
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: isGlassUI ? .infinity : nil, alignment: .leading)
                .padding(10)
                .background(GitXTheme.subtleFill(scheme: scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .glassCard(cornerRadius: panelRadius, padding: panelInset)
    }

    private func charts(_ stats: StatsSnapshot) -> some View {
        chartLayout {
            // Weekly Trend Chart (Swift Charts)
            VStack(alignment: .leading, spacing: 12) {
                Label(lang.t("近 12 周提交趋势", "12-Week Commit Trend"), systemImage: "chart.bar.fill")
                    .font(.system(size: 14, weight: .semibold))
                Chart(stats.weeklyTrend) { point in
                    BarMark(
                        x: .value(lang.t("周", "Week"), point.label),
                        y: .value(lang.t("提交数", "Commits"), point.count)
                    )
                    .foregroundStyle(barStyle(for: accentIndex))
                    .cornerRadius(isGlassUI ? 3 : 6)
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 210)
            }
            .glassCard(cornerRadius: panelRadius, padding: panelInset)
            .frame(maxWidth: .infinity)

            // The comparison panel stacks below the trend in narrow windows.
            switch mode {
            case .global:
                VStack(alignment: .leading, spacing: 12) {
                    Label(lang.t("项目提交占比排行", "Repository Breakdown"), systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 14, weight: .semibold))
                    if stats.repoActivity.isEmpty {
                        Text(lang.t("暂无活跃仓库数据", "No active repository data"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(stats.repoActivity.prefix(8)) { item in
                                if isGlassUI {
                                    Button {
                                        session.selectedDestination = .repository(item.id)
                                    } label: {
                                        activityRow(item)
                                    }
                                    .buttonStyle(ActivityRowStyle())
                                } else {
                                    activityRow(item)
                                        .onTapGesture {
                                            session.selectedDestination = .repository(item.id)
                                        }
                                }
                            }
                        }
                    }
                }
                .glassCard(cornerRadius: panelRadius, padding: panelInset)
                .frame(maxWidth: .infinity)

            case .singleRepo:
                VStack(alignment: .leading, spacing: 12) {
                    Label(lang.t("贡献者分布", "Contributors"), systemImage: "person.2.fill")
                        .font(.system(size: 14, weight: .semibold))
                    if stats.authors.isEmpty {
                        Text(lang.t("暂无贡献者数据", "No contributor data"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(stats.authors) { author in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(author.name)
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(lang.t("\(author.commitCount) 次 (\(Int(author.share * 100))%)", "\(author.commitCount) (\(Int(author.share * 100))%)"))
                                            .font(.system(size: 11, design: .rounded))
                                            .foregroundStyle(.secondary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(GitXTheme.subtleFill(scheme: scheme))
                                            Capsule()
                                                .fill(barStyle(for: accentIndex))
                                                .frame(width: max(4, geo.size.width * author.share))
                                        }
                                    }
                                    .frame(height: 6)
                                }
                            }
                        }
                    }
                }
                .glassCard(cornerRadius: panelRadius, padding: panelInset)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func hotFiles(_ stats: StatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(lang.t("高频修改文件（热点排行）", "Frequently Changed Files (Hotspots)"), systemImage: "flame")
                .font(.system(size: 14, weight: .semibold))
            let tint = isGlassUI ? palette.accent : GitXTheme.accentColor(for: accentIndex)
            let maxCount = max(1, stats.hotFiles.first?.changeCount ?? 1)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 10)], spacing: 8) {
                ForEach(stats.hotFiles) { file in
                    HStack(spacing: 8) {
                        Text(file.path)
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(file.changeCount)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(tint.opacity(0.14), in: Capsule())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(GitXTheme.subtleFill(scheme: scheme))
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(tint.opacity(0.08))
                                .frame(width: geo.size.width * CGFloat(file.changeCount) / CGFloat(maxCount))
                        }
                    }
                    .help(file.path)
                }
            }
        }
        .glassCard(cornerRadius: panelRadius, padding: panelInset)
    }

    private func activityRow(_ item: RepoActivityStat) -> some View {
        HStack(spacing: 10) {
            RepoAvatarBadge(name: item.name, accentIndex: item.accentIndex, size: 22, cornerRadius: 6, imagePath: store.iconPath(forRepoId: item.id))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(lang.t("\(item.commitCount) 次 (\(Int(item.share * 100))%)", "\(item.commitCount) (\(Int(item.share * 100))%)"))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(GitXTheme.subtleFill(scheme: scheme))
                        Capsule()
                            .fill(barStyle(for: item.accentIndex))
                            .frame(width: max(4, geo.size.width * item.share))
                    }
                }
                .frame(height: 6)
            }
        }
        .contentShape(Rectangle())
    }

    private func refresh() {
        Task {
            if let onRefresh {
                await onRefresh()
            } else {
                await store.loadGlobalStats(force: true)
            }
        }
    }

    private var statsHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(titleText)
                    .font(isGlassUI ? .system(size: 22, weight: .semibold) : .system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(isGlassUI ? Color.primary : .white)
                    .lineLimit(isGlassUI ? 2 : nil)
                    .truncationMode(isGlassUI ? .middle : .tail)
                Text(subtitleText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isGlassUI ? palette.secondary : Color.white.opacity(0.84))
            }
            Spacer()
            if isGlassUI {
                Button(action: refresh) {
                    Label(isLoading ? lang.t("统计中…", "Calculating…") : lang.t("刷新数据", "Refresh"),
                          systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlassSecondaryButtonStyle())
                .fixedSize()
                .disabled(isLoading)
            } else {
                Button(action: refresh) {
                    HStack(spacing: 5.5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(isLoading ? lang.t("统计中...", "Calculating...") : lang.t("刷新数据", "Refresh"))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13.5)
                    .frame(height: 32)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(isRefreshHovered ? 0.28 : 0.18))
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(Color.white.opacity(isRefreshHovered ? 0.48 : 0.30), lineWidth: 1)
                            }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .opacity(isLoading ? 0.65 : 1)
                .onHover { isRefreshHovered = $0 }
            }
        }
    }

    private var modeBottomPadding: CGFloat {
        switch mode {
        case .global: return isGlassUI && session.isSidebarVisible ? 28 : 92
        case .singleRepo: return 28
        }
    }
}

private struct ActivityRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActivityRowBody(configuration: configuration)
    }
}

private struct ActivityRowBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        configuration.label
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(GlassPalette(scheme: scheme).selection)
                    .opacity(configuration.isPressed ? 1 : (hovered ? 0.65 : 0))
            }
            .contentShape(Rectangle())
            .actionPointer()
            .onHover { hovered = $0 }
    }
}
