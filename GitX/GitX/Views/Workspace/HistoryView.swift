import SwiftUI

struct HistoryView: View {
    private var repositoryAccent: Color {
        GlassPalette(scheme: scheme).accent
    }
    @Bindable var model: RepositoryWorkspaceModel
    let reopenConflict: (GitFileChange) -> GlassMenuAction?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @State private var resetTarget: (hash: String, mode: String, label: String)?
    @State private var fileTrace: FileTraceRequest?
    @State private var hoveredInlineDropListId: UUID?
    @State private var hoveredInlineDropUnversioned = false

    private let rowHeight: CGFloat = 34
    private let splitInset: CGFloat = 8
    private static let columnKey = "history.columnWidths"
    @State private var widths = UserDefaults.standard.dictionary(forKey: columnKey) as? [String: CGFloat] ?? [:]
    @State private var graphPan: CGFloat = 0
    @State private var scrollY: CGFloat = 0
    @State private var tablePosition = ScrollPosition()
    @State private var viewportWidth: CGFloat?
    @State private var detailListWidth: CGFloat?
    @AppStorage private var paneLayout: HistoryPaneLayout

    init(model: RepositoryWorkspaceModel, reopenConflict: @escaping (GitFileChange) -> GlassMenuAction?) {
        self.model = model
        self.reopenConflict = reopenConflict
        _paneLayout = HistoryPaneLayout.preference(for: model.repository.id)
    }

    private enum BranchScopeOption: String, CaseIterable, Identifiable {
        case all = "所有分支"
        case current = "当前分支"
        var id: String { rawValue }
        func title(in lang: AppLanguage, compact: Bool) -> String {
            switch self {
            case .all: return lang.t("所有分支", compact ? "All" : "All Branches")
            case .current: return lang.t("当前分支", compact ? "Current" : "Current Branch")
            }
        }
    }

    var body: some View {
        GeometryReader { historyGeo in
            let historyWidth = max(1, historyGeo.size.width)
            let isCompact = WorkspaceLayoutMetrics.isHistoryCompact(for: historyWidth)
            let columns = HistoryColumns(viewport: viewportWidth ?? max(1, historyWidth - 32),
                                         lanes: model.maxLanesOverall, overrides: widths)
            let wrapSearch = historyWidth < (lang.isEnglish ? 1030 : 800)
            let filterLayout = wrapSearch
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))

            VStack(spacing: 10) {
                filterLayout {
                    historyFilters(isCompact: isCompact)
                        .fixedSize(horizontal: !wrapSearch, vertical: false)
                    HStack(spacing: 8) {
                        historySearch.frame(minWidth: wrapSearch ? 0 : 200, maxWidth: wrapSearch ? .infinity : 330)
                        GlassPillSegmentedControl(
                            options: HistoryPaneLayout.allCases,
                            selection: $paneLayout,
                            label: { $0.title(in: lang) },
                            symbol: { $0.symbol },
                            selectedTint: repositoryAccent,
                            compact: true
                        )
                        .fixedSize()
                        .navigationGlass(in: Capsule())
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(lang.t("历史布局", "History Layout"))
                        .workspaceInput()
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 16)

                HistoryPanes(layout: paneLayout) {
                    historyTable(columns).workspacePanel()
                } details: {
                    if paneLayout == .detailsOnly && !model.isSelectingUncommittedInHistory && model.selectedCommit == nil {
                        emptyDetails
                    } else {
                        commitDetailPane(width: max(0, historyWidth - 32))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .frame(width: historyWidth, height: max(1, historyGeo.size.height), alignment: .topLeading)
        }
        .sheet(item: $fileTrace) { FileTraceSheet(request: $0) }
        .confirmationDialog(
            lang.t("确认执行 \(resetTarget?.label ?? "")？", "Confirm \(resetTarget?.label ?? "")?"),
            isPresented: Binding(
                get: { resetTarget != nil },
                set: { if !$0 { resetTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(lang.t("确认重置", "Confirm Reset"), role: resetTarget?.mode == "--hard" ? .destructive : .none) {
                if let target = resetTarget {
                    Task { await model.resetToCommit(target.hash, mode: target.mode) }
                }
                resetTarget = nil
            }
            Button(lang.t("取消", "Cancel"), role: .cancel) { resetTarget = nil }
        } message: {
            Text(resetTarget?.mode == "--hard" ? lang.t("Hard Reset 会丢弃工作区与暂存区中的所有未提交改动！", "Hard reset discards all uncommitted changes in the working tree and index!") : lang.t("将当前分支指针移动到目标提交。", "Move the current branch pointer to the target commit."))
        }
        .task {
            await model.loadHistoryIfNeeded()
        }
        .task(id: model.historyFilter) {
            guard model.historySearchPending else { return }
            if !model.historyFilter.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled, model.historySearchPending else { return }
            await model.loadHistory(reset: true)
        }
    }

    private func historyFilters(isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 6 : 10) {
            GlassPillSegmentedControl(
                options: BranchScopeOption.allCases,
                selection: Binding(
                    get: { model.historyAllBranches ? .all : .current },
                    set: { option in
                        let next = (option == .all)
                        if model.historyAllBranches != next {
                            model.historyAllBranches = next
                            Task { await model.loadHistory(reset: true) }
                        }
                    }
                ),
                label: { $0.title(in: lang, compact: isCompact) },
                compact: isCompact
            )

            // Only the all-branches traversal uses remote-tracking branches as starting points.
            if model.historyAllBranches {
                let help = lang.t(
                    "包含仅从远程跟踪分支可达的提交。关闭后，已有提交的远程标记仍会显示，也可按远程名称搜索。",
                    "Include commits reachable only from remote-tracking branches. Turning this off keeps remote badges and ref searches on the remaining commits."
                )
                GlassFilterTogglePill(
                    title: isCompact ? lang.t("远程独有提交", "Remote-Only Commits")
                                     : lang.t("包含远程独有提交", "Include Remote-Only Commits"),
                    icon: "cloud",
                    isOn: $model.historyIncludeRemotes,
                    compact: isCompact
                )
                .help(help)
                .accessibilityHint(help)
                .accessibilityAddTraits(model.historyIncludeRemotes ? .isSelected : [])
                .onChange(of: model.historyIncludeRemotes) { _, _ in
                    Task { await model.loadHistory(reset: true) }
                }
            }

            GlassFilterTogglePill(
                title: lang.t("拓扑排序", "Topo Order"),
                icon: "point.3.connected.trianglepath.dotted",
                isOn: $model.historyTopoOrder,
                compact: isCompact
            )
            .onChange(of: model.historyTopoOrder) { _, _ in
                Task { await model.loadHistory(reset: true) }
            }
        }
    }

    private var emptyDetails: some View {
        VStack(spacing: 12) {
            if model.isLoadingHistory {
                ProgressView(lang.t("正在加载提交历史...", "Loading commit history..."))
            } else {
                Text(lang.t("尚未选择提交", "No commit selected"))
                    .foregroundStyle(.secondary)
            }
            Button(lang.t("显示提交图", "Show Commit Graph")) { paneLayout = .split }
                .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                .workspaceInput()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .workspacePanel()
    }

    private var historySearch: some View {
        HistorySearchField(
            search: $model.historySearch,
            loading: model.isLoadingHistory && !model.historyFilter.isEmpty
        )
    }

    private func historyTable(_ columns: HistoryColumns) -> some View {
        let pan = min(graphPan, columns.graphOverflow)
        let overflows = columns.total > (viewportWidth ?? .infinity)
        return SlimScrollView([.horizontal, .vertical], viewportWidth: $viewportWidth) {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    if !model.changes.isEmpty && model.historyFilter.isEmpty {
                        uncommittedTopRow(columns, pan: pan)
                        Divider().padding(.leading, columns[.graph])
                    }
                    ForEach(model.graphRows) { row in
                        commitRow(row, columns: columns, pan: pan)
                    }
                    if model.hasMoreCommits && !model.graphRows.isEmpty {
                        Button {
                            Task { await model.loadHistory(reset: false) }
                        } label: {
                            HStack(spacing: 6) {
                                if model.isLoadingHistory { ProgressView().controlSize(.mini) }
                                Text(lang.t("加载更多提交...", "Load More Commits..."))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isLoadingHistory || model.historySearchPending)
                        .foregroundStyle(repositoryAccent)
                    }
                } header: {
                    header(columns)
                }
            }
            .frame(width: columns.total, alignment: .leading)
            // Pan the graph first, keeping headers and text together. Once its
            // last lane is visible, the remaining scroll moves the whole table.
            .offset(x: pan)
            .frame(width: columns.scrollWidth, alignment: .leading)
        }
        .scrollPosition($tablePosition)
        .scrollIndicatorsFlash(onAppear: overflows)
        .scrollIndicatorsFlash(trigger: overflows)
        .onScrollGeometryChange(for: CGPoint.self) { geometry in
            columns.graphOverflow > 0 ? geometry.contentOffset : .zero
        } action: { _, value in
            graphPan = columns.graphPan(for: value.x)
            scrollY = value.y
        }
        .defaultScrollAnchor(.topLeading, for: .alignment)
        .id(model.loadedHistoryFilter)
        .onChange(of: model.loadedHistoryFilter) {
            tablePosition = ScrollPosition()
            graphPan = 0
            scrollY = 0
        }
        .overlay {
            if model.graphRows.isEmpty {
                if model.isLoadingHistory {
                    ProgressView(lang.t("正在加载提交历史...", "Loading commit history..."))
                } else if !model.historyFilter.isEmpty || model.changes.isEmpty {
                    Text(lang.t("没有找到匹配的提交记录", "No matching commits found"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func header(_ columns: HistoryColumns) -> some View {
        HStack(spacing: 0) {
            ForEach(HistoryColumns.Column.allCases, id: \.self) { column in
                let previous = previousColumn(column)
                Text(columnTitle(column))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(width: columns[column], height: 30, alignment: column == .date ? .trailing : .leading)
                    .overlay {
                        // Dragging the label moves its leading edge. The handle
                        // at the trailing edge always resizes the column itself.
                        resizeArea(previous, width: columns[previous])
                            .padding(.trailing, 7)
                    }
                    .overlay(alignment: .trailing) {
                        resizeArea(column, width: columns[column])
                            .frame(width: 7)
                            .background(alignment: .trailing) {
                                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: 16)
                            }
                    }
            }
        }
        .background(GlassPalette(scheme: scheme).surface)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func previousColumn(_ column: HistoryColumns.Column) -> HistoryColumns.Column {
        switch column {
        case .graph, .description: return .graph
        case .commit: return .description
        case .author: return .commit
        case .email: return .author
        case .date: return .email
        }
    }

    private func columnTitle(_ column: HistoryColumns.Column) -> String {
        switch column {
        case .graph: return lang.t("图表", "Graph")
        case .description: return lang.t("描述与分支", "Description & Refs")
        case .commit: return lang.t("提交", "Commit")
        case .author: return lang.t("作者", "Author")
        case .email: return lang.t("邮箱", "Email")
        case .date: return lang.t("时间", "Date")
        }
    }

    private func resizeArea(_ column: HistoryColumns.Column, width: CGFloat) -> some View {
        HorizontalResizeHandle(
            onDrag: { widths[column.rawValue] = column.clamped(width + $0) },
            onEnd: { delta in
                widths[column.rawValue] = column.clamped(width + delta)
                UserDefaults.standard.set(widths, forKey: Self.columnKey)
            },
            onReset: {
                widths.removeValue(forKey: column.rawValue)
                UserDefaults.standard.set(widths, forKey: Self.columnKey)
            }
        )
        .help(lang.t("拖动调整「\(columnTitle(column))」宽度，双击复原",
                     "Drag to resize \(columnTitle(column)). Double-click to reset."))
    }

    private func commitRow(_ row: CommitGraphRow, columns: HistoryColumns, pan: CGFloat) -> some View {
        let isSelected = model.selectedCommit?.hash == row.commit.hash

        return HistoryCommitRowHoverWrapper(isSelected: isSelected) {
            HStack(spacing: 0) {
            // Graph Canvas
            Canvas { context, size in
                let midY = size.height / 2
                func xFor(_ lane: Int) -> CGFloat {
                    columns.laneX(lane, pan: pan)
                }

                // Pass-through vertical lines
                for edge in row.passThroughEdges {
                    let x = xFor(edge.fromLane)
                    guard x >= -1 && x <= size.width + 1 else { continue }
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(path, with: .color(GitXTheme.graphLaneColor(edge.colorIndex)), lineWidth: 2)
                }

                // Incoming curves (top -> node)
                for edge in row.incomingEdges {
                    let fromX = xFor(edge.fromLane)
                    let toX = xFor(edge.toLane)
                    var path = Path()
                    path.move(to: CGPoint(x: fromX, y: 0))
                    if edge.fromLane == edge.toLane {
                        path.addLine(to: CGPoint(x: toX, y: midY))
                    } else {
                        path.addCurve(
                            to: CGPoint(x: toX, y: midY),
                            control1: CGPoint(x: fromX, y: midY * 0.55),
                            control2: CGPoint(x: toX, y: midY * 0.45)
                        )
                    }
                    context.stroke(path, with: .color(GitXTheme.graphLaneColor(edge.colorIndex)), lineWidth: 2)
                }

                // Outgoing curves (node -> bottom)
                for edge in row.outgoingEdges {
                    let fromX = xFor(edge.fromLane)
                    let toX = xFor(edge.toLane)
                    var path = Path()
                    path.move(to: CGPoint(x: fromX, y: midY))
                    if edge.fromLane == edge.toLane {
                        path.addLine(to: CGPoint(x: toX, y: size.height))
                    } else {
                        path.addCurve(
                            to: CGPoint(x: toX, y: size.height),
                            control1: CGPoint(x: fromX, y: midY + (size.height - midY) * 0.45),
                            control2: CGPoint(x: toX, y: midY + (size.height - midY) * 0.55)
                        )
                    }
                    context.stroke(path, with: .color(GitXTheme.graphLaneColor(edge.colorIndex)), lineWidth: 2)
                }

                // Commit Node Dot
                let cx = xFor(row.lane)
                let dotRadius: CGFloat = row.commit.refs.isEmpty ? 3.6 : 4.8
                let dotRect = CGRect(x: cx - dotRadius, y: midY - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
                let lane = GitXTheme.graphLaneColor(row.colorIndex)
                let dot = Path(ellipseIn: dotRect)
                context.fill(dot, with: .color(GlassPalette(scheme: scheme).surface))
                context.stroke(dot, with: .color(lane), lineWidth: 1.8)
                if isSelected {
                    context.fill(Path(ellipseIn: dotRect.insetBy(dx: 2, dy: 2)), with: .color(lane))
                }
            }
            .frame(width: columns.canvasWidth, height: rowHeight)
            .clipped()
            .padding(.horizontal, HistoryColumns.graphPadding)
            .overlay {
                let x = columns.laneX(row.lane, pan: pan)
                if x < 0 || x > columns.canvasWidth {
                    Button {
                        let target = CGPoint(x: columns.centeredPan(for: row.lane), y: scrollY)
                        tablePosition.scrollTo(point: target)
                    } label: {
                        Image(systemName: x < 0 ? "chevron.left" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(GitXTheme.graphLaneColor(row.colorIndex))
                            .frame(width: 14, height: rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(lang.t("定位此提交的图表节点", "Reveal this commit in the graph"))
                    .accessibilityLabel(lang.t("定位图表节点", "Reveal graph node"))
                    .frame(maxWidth: .infinity, alignment: x < 0 ? .leading : .trailing)
                }
            }

            Self.descriptionCell(row.commit, width: columns[.description], scheme: scheme, language: lang, help: DescriptionHelp.init)
                .frame(height: rowHeight)

            Text(columns[.commit] >= 300 ? row.commit.hash : row.commit.shortHash)
                .lineLimit(1)
                .help(row.commit.hash)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .frame(width: columns[.commit], alignment: .leading)

            Text(row.commit.authorName)
                .help("\(row.commit.authorName) <\(row.commit.authorEmail)>")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(width: columns[.author], alignment: .leading)

            emailCell(row.commit.authorEmail, columns: columns)

            Text(DateDisplay.historyString(from: row.commit.authorDate))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(width: columns[.date], alignment: .trailing)
        }
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectCommit(row.commit)
        }
        .contextMenu {
            Button(lang.t("复制 Commit Hash", "Copy Commit Hash")) {
                model.copyToClipboard(row.commit.hash, label: lang.t("已复制 \(row.commit.shortHash)", "Copied \(row.commit.shortHash)"))
            }
            Button(lang.t("复制提交信息", "Copy Commit Message")) {
                model.copyToClipboard(row.commit.subject, label: lang.t("已复制提交说明", "Copied commit message"))
            }
            Divider()
            Button(lang.t("从此提交创建分支...", "Create Branch from Commit...")) {
                model.branchStartPoint = row.commit.hash
                model.showCreateBranchSheet = true
            }
            Button(lang.t("从此提交创建标签...", "Create Tag from Commit...")) {
                model.tagTargetHash = row.commit.hash
                model.showCreateTagSheet = true
            }
            Button(lang.t("基于此提交新建工作树...", "New Worktree from Commit...")) {
                model.worktreePresetBranch = nil
                model.worktreeStartPoint = row.commit.hash
                model.showCreateWorktreeSheet = true
            }
            Divider()
            Button(lang.t("检出此提交 (Detached HEAD)", "Checkout Commit (Detached HEAD)")) {
                Task { await model.checkoutCommit(row.commit.hash) }
            }
            Button(lang.t("Cherry-pick 到当前分支", "Cherry-pick to Current Branch")) {
                Task { await model.cherryPick(row.commit.hash) }
            }
            Button(lang.t("Revert 此提交", "Revert Commit")) {
                Task { await model.revertCommit(row.commit.hash) }
            }
            Divider()
            Menu(lang.t("重置当前分支到此提交 (Reset)", "Reset Current Branch to Commit")) {
                Button(lang.t("Soft (保留暂存区和工作区)", "Soft (keep index and working tree)")) {
                    resetTarget = (row.commit.hash, "--soft", "Reset --soft")
                }
                Button(lang.t("Mixed (保留工作区)", "Mixed (keep working tree)")) {
                    resetTarget = (row.commit.hash, "--mixed", "Reset --mixed")
                }
                Button(lang.t("Hard (丢弃所有未提交改动)", "Hard (discard all uncommitted changes)"), role: .destructive) {
                    resetTarget = (row.commit.hash, "--hard", "Reset --hard")
                }
            }
        }
    }

    static func refHelp(_ ref: GitRef, language: AppLanguage) -> String {
        let type: String
        switch ref.kind {
        case .head: type = language.t("当前位置 HEAD", "Current HEAD")
        case .localBranch: type = language.t("本地分支", "Local branch")
        case .remoteBranch: type = language.t("远程跟踪分支", "Remote-tracking branch")
        case .tag: type = language.t("标签", "Tag")
        }
        return "\(type) · \(ref.name)"
    }

    /// Sibling regions keep the description's help from masking the individual badges.
    static func descriptionCell<Help: ViewModifier>(
        _ commit: GitCommit, width: CGFloat, scheme: ColorScheme, language: AppLanguage = L10n.current,
        help: @escaping (String) -> Help
    ) -> some View {
        // Leave room for the subject even when several long refs point at one commit.
        let limit = min(4, max(1, Int((width - 100) / 145)))
        let labels = commit.refs.map { refHelp($0, language: language) }
        let description = [labels.joined(separator: "\n"), commit.subject, commit.body]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return HStack(spacing: 5) {
            ForEach(commit.refs.prefix(limit)) { ref in
                let label = refHelp(ref, language: language)
                refBadge(ref, maxLabelWidth: min(115, width * 0.3), scheme: scheme)
                    .accessibilityLabel(Text(verbatim: label))
                    .modifier(help(label))
            }
            if commit.refs.count > limit {
                let hidden = labels.dropFirst(limit).joined(separator: "\n")
                Text("+\(commit.refs.count - limit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(GlassPalette(scheme: scheme).secondary)
                    .fixedSize()
                    .padding(.vertical, 2)
                    .accessibilityLabel(Text(verbatim: hidden))
                    .modifier(help(hidden))
            }
            HStack(spacing: 5) {
                Text(commit.subject)
                    .font(.system(size: 12, weight: commit.refs.contains(where: { $0.kind == .head }) ? .bold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .frame(maxHeight: .infinity)
            .modifier(help(description))
        }
        .padding(.horizontal, 9)
        .frame(width: width, alignment: .leading)
        .clipped()
        .contentShape(Rectangle())
    }

    struct DescriptionHelp: ViewModifier {
        let text: String

        func body(content: Content) -> some View {
            content.contentShape(Rectangle()).help(Text(verbatim: text))
        }
    }

    private static func refBadge(_ ref: GitRef, maxLabelWidth: CGFloat, scheme: ColorScheme) -> some View {
        let color: Color
        let icon: String
        switch ref.kind {
        case .head:
            color = GlassPalette(scheme: scheme).accent
            icon = "location.fill"
        case .localBranch:
            color = Color(hex: scheme == .dark ? 0x61DFA4 : 0x14754E)
            icon = "arrow.triangle.branch"
        case .remoteBranch:
            color = Color(hex: scheme == .dark ? 0xC5B6FF : 0x6842A7)
            icon = "cloud"
        case .tag:
            color = Color(hex: scheme == .dark ? 0xFFD688 : 0x905711)
            icon = "tag.fill"
        }
        return HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 8.5, weight: .bold))
            Text(verbatim: ref.name)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: maxLabelWidth, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(ref.kind == .head ? GlassPalette(scheme: scheme).surface : color.opacity(0.1))
        }
    }

    private func emailCell(_ address: String, columns: HistoryColumns) -> some View {
        Text(verbatim: address.isEmpty ? "—" : address)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 9)
            .frame(width: columns[.email], alignment: .leading)
            .help(address)
    }

    private func uncommittedTopRow(_ columns: HistoryColumns, pan: CGFloat) -> some View {
        let isSelected = model.isSelectingUncommittedInHistory
        let stagedCount = model.stagedFiles.count
        let unstagedCount = model.unstagedFiles.count

        return HStack(spacing: 0) {
            Canvas { context, size in
                let midY = size.height / 2
                let cx = columns.laneX(0, pan: pan)
                var line = Path()
                line.move(to: CGPoint(x: cx, y: midY))
                line.addLine(to: CGPoint(x: cx, y: size.height))
                context.stroke(line, with: .color(Color(hex: 0xF06A4E).opacity(0.65)), style: StrokeStyle(lineWidth: 2, dash: [3, 2]))

                let r: CGFloat = 4.6
                let dotRect = CGRect(x: cx - r, y: midY - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: dotRect), with: .color(scheme == .dark ? Color(hex: 0x161A24) : .white))
                context.stroke(Path(ellipseIn: dotRect), with: .color(Color(hex: 0xF06A4E)), style: StrokeStyle(lineWidth: 1.8, dash: [2.5, 1.8]))
            }
            .frame(width: columns.canvasWidth, height: rowHeight + 2)
            .clipped()
            .padding(.horizontal, HistoryColumns.graphPadding)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    StatusBadgePill(text: lang.t("工作区", "Workspace"), icon: "pencil.line", tint: Color(hex: scheme == .dark ? 0xFFD688 : 0x905711))
                    Text(lang.t("未提交改动", "Uncommitted Changes"))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                    if model.changesViewMode == .changelists {
                        let modified = model.modifiedChangesCount
                        let added = model.addedChangesCount
                        let deleted = model.deletedChangesCount
                        if modified > 0 {
                            StatusBadgePill(
                                text: lang.t("更改 \(modified)", "Modified \(modified)"),
                                tint: GitXTheme.changeKindColor(.modified, scheme: scheme)
                            )
                        }
                        if added > 0 {
                            StatusBadgePill(
                                text: lang.t("新增 \(added)", "Added \(added)"),
                                tint: GitXTheme.changeKindColor(.untracked, scheme: scheme)
                            )
                        }
                        if deleted > 0 {
                            StatusBadgePill(
                                text: lang.t("删除 \(deleted)", "Deleted \(deleted)"),
                                tint: GitXTheme.changeKindColor(.deleted, scheme: scheme)
                            )
                        }
                    } else {
                        if stagedCount > 0 {
                            StatusBadgePill(text: lang.t("已暂存 \(stagedCount)", "Staged \(stagedCount)"), tint: Color(hex: 0x10B981))
                        }
                        if unstagedCount > 0 {
                            StatusBadgePill(text: lang.t("未暂存 \(unstagedCount)", "Unstaged \(unstagedCount)"), tint: Color(hex: 0xF59E0B))
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                Text(lang.t("未提交改动 (\(model.changes.count))", "Uncommitted Changes (\(model.changes.count))"))
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(width: columns[.description], height: rowHeight + 2, alignment: .leading)
            .clipped()

            Text("WIP")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: 0xF06A4E))
                .padding(.horizontal, 9)
                .frame(width: columns[.commit], alignment: .leading)

            Text(lang.t("当前本地", "Local"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(width: columns[.author], alignment: .leading)

            emailCell("", columns: columns)

            Text(lang.t("实时", "Live"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(hex: 0xF06A4E))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(width: columns[.date], alignment: .trailing)
        }
        .frame(height: rowHeight + 2)
        .background {
            let palette = GlassPalette(scheme: scheme)
            isSelected ? palette.selection : palette.sidebar.opacity(0.5)
        }
        .actionPointer()
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectUncommittedInHistory()
        }
    }

    @ViewBuilder private func detailSplit<Files: View, Preview: View>(
        width: CGFloat, @ViewBuilder files: () -> Files, @ViewBuilder preview: () -> Preview
    ) -> some View {
        let minimum = WorkspaceLayoutMetrics.historyDetailLeftMinWidth
        let maximum = max(minimum, min(480, width - WorkspaceLayoutMetrics.historyDetailRightMinWidth - 1))
        let current = min(maximum, max(minimum, detailListWidth ?? (width * 0.32).rounded()))
        let resize: (CGFloat) -> Void = { delta in
            detailListWidth = min(maximum, max(minimum, current + delta))
        }
        HStack(spacing: 0) {
            files().frame(width: current)
            Divider()
                .overlay {
                    HorizontalResizeHandle(onDrag: resize, onEnd: resize, onReset: { detailListWidth = nil })
                        .frame(width: 12)
                        .help(lang.t("拖动调整文件列表宽度，双击复原", "Drag to resize the file list. Double-click to reset."))
                }
                .accessibilityElement()
                .accessibilityLabel(lang.t("文件列表宽度", "File list width"))
                .accessibilityAdjustableAction { direction in
                    resize(direction == .increment ? 20 : -20)
                }
                .zIndex(1)
            preview().frame(maxWidth: .infinity)
        }
    }

    private func commitDetailPane(width: CGFloat) -> some View {
        detailSplit(width: width) {
            // Left: Either inline Uncommitted Changes + Quick Commit OR Commit Metadata + Changed Files
            VStack(alignment: .leading, spacing: 10) {
                if model.isSelectingUncommittedInHistory {
                    inlineUncommittedPane
                } else if let commit = model.selectedCommit {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(commit.subject)
                            .font(.system(size: 13.5, weight: .bold))
                            .lineLimit(2)
                        let attribution = HStack(spacing: 8) {
                            Text(commit.shortHash)
                                .font(.system(size: 10.5, design: .monospaced))
                                .fixedSize()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(GitXTheme.subtleFill(scheme: scheme), in: Capsule())
                            Text(commit.authorName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help(commit.authorName)
                        }
                        let timestamp = Text(DateDisplay.historyString(from: commit.authorDate))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                attribution
                                timestamp
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                attribution
                                timestamp
                            }
                        }
                        if !commit.body.isEmpty {
                            Text(commit.body)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                                .padding(.top, 2)
                        }
                    }

                    Divider()

                    Text(lang.t("变更文件 (\(model.selectedCommitFiles.count))", "Changed Files (\(model.selectedCommitFiles.count))"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    SlimScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(model.selectedCommitFiles) { file in
                                let isSelected = model.selectedCommitFilePath == file.path
                                HStack(spacing: 6) {
                                    Text(file.status)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(file.status == "A" ? Color(hex: 0x10B981) : (file.status == "D" ? Color(hex: 0xEF4444) : Color(hex: 0xF59E0B)))
                                        .frame(width: 14)
                                    Text(file.path)
                                        .font(.system(size: 11.5))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    if file.additions > 0 {
                                        Text("+\(file.additions)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Color(hex: 0x10B981))
                                    }
                                    if file.deletions > 0 {
                                        Text("-\(file.deletions)")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(Color(hex: 0xEF4444))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .modifier(HistoryFileRowStyle(isSelected: isSelected, accent: repositoryAccent))
                                .onTapGesture {
                                    model.selectCommitFile(file)
                                }
                                .help(file.path)
                                .contextMenu {
                                    FileCopyMenu(origin: .commit(path: file.path, hash: commit.hash),
                                                 model: model, lang: lang, trace: $fileTrace)
                                }
                            }
                        }
                    }
                } else {
                    Text(lang.t("选择上方任意提交查看详情", "Select a commit above to inspect details"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .workspacePanel(padding: 12)
            .padding(.trailing, splitInset)
        } preview: {
            // Right: Conflict Resolver or Diff
            if model.isSelectingUncommittedInHistory, let file = model.selectedFile {
                if file.isConflicted {
                    ConflictResolverView(model: model, file: file, fileTrace: $fileTrace)
                        .workspaceInput()
                        .padding(.leading, splitInset)
                        .frame(minWidth: WorkspaceLayoutMetrics.historyDetailRightMinWidth)
                } else {
                    DiffView(
                        files: model.activeDiffFiles,
                        isLoading: model.isLoadingDiff,
                        headerTitle: file.path,
                        copyMenu: FileCopyMenu(origin: .init(file: file), model: model, lang: lang, trace: $fileTrace),
                        mode: model.changesViewMode == .changelists ? .readOnly : (model.selectedFileIsStaged ? .staged : (file.isUntracked ? .readOnly : .unstaged)),
                        onStageHunk: { diffFile, hunk in
                            Task { await model.stageHunk(file: diffFile, hunk: hunk) }
                        },
                        onUnstageHunk: { diffFile, hunk in
                            Task { await model.unstageHunk(file: diffFile, hunk: hunk) }
                        },
                        onDiscardHunk: { diffFile, hunk in
                            Task { await model.discardHunk(file: diffFile, hunk: hunk) }
                        }
                    )
                    .padding(.leading, splitInset)
                    .frame(minWidth: WorkspaceLayoutMetrics.historyDetailRightMinWidth)
                }
            } else {
                DiffView(
                    files: model.selectedCommitDiffFiles,
                    isLoading: model.isLoadingCommitDiff,
                    headerTitle: model.selectedCommitFilePath,
                    copyMenu: model.selectedCommitFilePath.flatMap { path in
                        model.selectedCommit.map { commit in
                            FileCopyMenu(origin: .commit(path: path, hash: commit.hash),
                                         model: model, lang: lang, trace: $fileTrace)
                        }
                    },
                    loadError: model.commitDiffError,
                    mode: .readOnly
                )
                .padding(.leading, splitInset)
                .frame(minWidth: WorkspaceLayoutMetrics.historyDetailRightMinWidth)
            }
        }
    }

    private var inlineUncommittedPane: some View {
        let isChangeListMode = model.changesViewMode == .changelists
        let repoAccent = repositoryAccent

        return VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Text(lang.t("未提交改动 (\(model.changes.count))", "Uncommitted Changes (\(model.changes.count))"))
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            model.setUseTreeView(!model.useTreeView)
                        }
                    } label: {
                        Image(systemName: model.useTreeView ? "list.bullet" : "folder.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(model.useTreeView ? repoAccent : .secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                model.useTreeView
                                    ? repoAccent.opacity(scheme == .dark ? 0.22 : 0.13)
                                    : GitXTheme.subtleFill(scheme: scheme),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .help(model.useTreeView ? lang.t("切换为平铺列表", "Switch to Flat List") : lang.t("切换为目录树视图", "Switch to Tree View"))

                    if isChangeListMode {
                        Button {
                            model.moveAfterCreatePaths = []
                            model.showCreateChangeListSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(repoAccent)
                                .frame(width: 22, height: 22)
                                .background(repoAccent.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(lang.t("新建变更列表", "New Changelist"))
                    } else if !model.unstagedFiles.isEmpty {
                        Button(lang.t("全部暂存", "Stage All")) {
                            Task { await model.stageAll() }
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xF06A4E))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(hex: 0xF06A4E).opacity(0.12), in: Capsule())
                        .buttonStyle(.plain)
                    }

                    Button(lang.t("完整视图", "Full View")) {
                        model.selectedTab = .changes
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x3B82F6))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(hex: 0x3B82F6).opacity(0.12), in: Capsule())
                    .buttonStyle(.plain)
                }

                GlassPillSegmentedControl(
                    options: ChangesViewMode.allCases,
                    selection: Binding(
                        get: { model.changesViewMode },
                        set: { newMode in
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                model.setChangesViewMode(newMode)
                            }
                        }
                    ),
                    label: { $0.title(in: lang) },
                    fullWidth: true,
                    compact: true
                )
            }

            Divider()

            SlimScrollView {
                LazyVStack(alignment: .leading, spacing: isChangeListMode ? 6 : 2) {
                    if isChangeListMode {
                        ForEach(model.changeListSections) { section in
                            inlineChangeListSection(section)
                        }
                        if !model.allUnversionedFiles.isEmpty || hoveredInlineDropUnversioned {
                            inlineUnversionedSection
                        }
                    } else if model.useTreeView {
                        if !model.stagedFiles.isEmpty {
                            Text(lang.t("已暂存 (\(model.stagedFiles.count))", "Staged (\(model.stagedFiles.count))"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(hex: 0x10B981))
                                .padding(.horizontal, 6)
                                .padding(.top, 2)
                            ForEach(model.allStagedTreeRows) { row in
                                if row.isDirectory {
                                    inlineTreeDirectoryRow(
                                        row,
                                        accent: Color(hex: 0x10B981),
                                        isProtected: false,
                                        showCheckbox: false,
                                        otherLists: []
                                    )
                                } else if let file = row.change {
                                    inlineChangeRow(file, staged: true, indent: CGFloat(row.depth * 13), showDirectory: false)
                                }
                            }
                        }
                        if !model.unstagedFiles.isEmpty {
                            Text(lang.t("未暂存 (\(model.unstagedFiles.count))", "Unstaged (\(model.unstagedFiles.count))"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(hex: 0xF06A4E))
                                .padding(.horizontal, 6)
                                .padding(.top, model.stagedFiles.isEmpty ? 2 : 6)
                            ForEach(model.allUnstagedTreeRows) { row in
                                if row.isDirectory {
                                    inlineTreeDirectoryRow(
                                        row,
                                        accent: Color(hex: 0xF06A4E),
                                        isProtected: false,
                                        showCheckbox: false,
                                        otherLists: []
                                    )
                                } else if let file = row.change {
                                    inlineChangeRow(file, staged: false, indent: CGFloat(row.depth * 13), showDirectory: false)
                                }
                            }
                        }
                    } else {
                        ForEach(model.stagedFiles) { file in
                            inlineChangeRow(file, staged: true)
                        }
                        ForEach(model.unstagedFiles) { file in
                            inlineChangeRow(file, staged: false)
                        }
                    }
                }
            }

            Divider()

            // Quick single-line commit bar right inside History
            HStack(spacing: 7) {
                let selectedCount = isChangeListMode ? model.selectedFilesForChangeListCommit.count : 0
                let placeholder = isChangeListMode
                    ? lang.t(
                        "快捷提交摘要（已选 \(selectedCount) 个文件）...",
                        "Quick commit summary (\(selectedCount) selected)..."
                    )
                    : lang.t("快捷提交摘要...", "Quick commit summary...")
                TextField(placeholder, text: $model.commitSummary)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(GitXTheme.subtleFill(scheme: scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
                    }
                    .onSubmit {
                        if model.canCommit {
                            Task { await model.submitCommit() }
                        }
                    }

                Button(lang.t("提交", "Commit")) {
                    Task { await model.submitCommit() }
                }
                .buttonStyle(GlassPrimaryButtonStyle(size: .compact))
                .disabled(!model.canCommit)
            }
            .workspaceInput()
        }
    }

    private func inlineChangeListSection(_ section: ChangeListSection) -> some View {
        let list = section.list
        let accent = GitXTheme.accentColor(for: list.accentIndex)
        let isDropTargeted = hoveredInlineDropListId == list.id
        let checkState = model.checkState(for: section)
        let displayName = list.displayName(in: lang)
        let checkSymbol: String = {
            switch checkState {
            case .all: return "checkmark.square.fill"
            case .partial: return "minus.square.fill"
            case .none: return "square"
            }
        }()

        // The outer lazy stack only defers whole sections. A single visible
        // changelist can contain thousands of draggable files and menus.
        return LazyVStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        model.toggleChangeListCollapsed(id: list.id)
                    }
                } label: {
                    Image(systemName: list.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if list.isExcludedFromCommit {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xF29F3D))
                        .frame(width: 13, height: 13)
                } else {
                    Button {
                        model.toggleChangeListCommitSelection(section)
                    } label: {
                        Image(systemName: checkSymbol)
                            .font(.system(size: 12))
                            .foregroundStyle(checkState == .none ? .secondary : accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(section.allActiveFiles.isEmpty)
                }

                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)

                Text(displayName)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)

                Text(lang.t("\(section.allActiveFiles.count) 个文件", "\(section.allActiveFiles.count) file(s)"))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 0.5)
                    .background(accent.opacity(0.13), in: Capsule())

                if list.isActive {
                    Text(lang.t("激活", "Active"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 0.5)
                        .background(accent.opacity(scheme == .dark ? 0.22 : 0.12), in: Capsule())
                }

                if list.isExcludedFromCommit {
                    Text(lang.t("不提交", "Protected"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xF29F3D))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 0.5)
                        .background(Color(hex: 0xF29F3D).opacity(scheme == .dark ? 0.20 : 0.12), in: Capsule())
                }

                Spacer(minLength: 4)

                Menu {
                    if !list.isActive {
                        Button {
                            model.setActiveChangeList(id: list.id)
                        } label: {
                            Label(lang.t("设为激活列表", "Set as Active"), systemImage: "bolt.circle")
                        }
                    }

                    Button {
                        Task { await model.stashChangeList(section) }
                    } label: {
                        Label(lang.t("贮藏此列表", "Stash Changelist"), systemImage: "archivebox")
                    }
                    .disabled(section.allActiveFiles.isEmpty)

                    Button {
                        model.toggleChangeListProtection(id: list.id)
                    } label: {
                        Label(
                            list.isExcludedFromCommit
                                ? lang.t("关闭不提交保护", "Disable Commit Protection")
                                : lang.t("开启不提交保护", "Protect from Commit"),
                            systemImage: list.isExcludedFromCommit ? "lock.open" : "lock"
                        )
                    }

                    Button {
                        model.editingChangeList = list
                    } label: {
                        Label(lang.t("编辑列表...", "Edit List..."), systemImage: "pencil")
                    }

                    if !list.isDefault {
                        Divider()
                        Button(role: .destructive) {
                            model.deleteChangeList(id: list.id)
                        } label: {
                            Label(lang.t("删除变更列表", "Delete Changelist"), systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(GitXTheme.subtleFill(scheme: scheme), in: Circle())
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)

            if !list.isCollapsed {
                let otherLists = model.changeListState.lists.filter { $0.id != list.id }
                if section.allActiveFiles.isEmpty {
                    let emptyText: String = {
                        if list.isExcludedFromCommit && section.rememberedCleanCount > 0 {
                            return lang.t(
                                "当前无改动，已记住 \(section.rememberedCleanCount) 个保护路径",
                                "No changes · \(section.rememberedCleanCount) protected path(s) remembered"
                            )
                        }
                        return lang.t("拖入文件归类到此列表", "Drag files here")
                    }()
                    Text(emptyText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 24)
                        .padding(.vertical, 3)
                } else if model.useTreeView {
                    ForEach(section.allTreeRows) { row in
                        if row.isDirectory {
                            inlineTreeDirectoryRow(
                                row,
                                accent: accent,
                                isProtected: list.isExcludedFromCommit,
                                showCheckbox: true,
                                otherLists: otherLists
                            )
                        } else if let file = row.change {
                            inlineChangeListFileRow(
                                file,
                                in: list,
                                accent: accent,
                                otherLists: otherLists,
                                indent: CGFloat(row.depth * 13),
                                showDirectory: false
                            )
                        }
                    }
                } else {
                    ForEach(section.allActiveFiles) { file in
                        inlineChangeListFileRow(file, in: list, accent: accent, otherLists: otherLists)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isDropTargeted ? accent.opacity(scheme == .dark ? 0.14 : 0.08) : GitXTheme.subtleFill(scheme: scheme).opacity(0.5))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isDropTargeted ? accent : GitXTheme.cardBorder(scheme: scheme).opacity(0.7), lineWidth: isDropTargeted ? 1.5 : 0.75)
                .allowsHitTesting(false)
        }
        .dropDestination(for: String.self) { droppedPaths, _ in
            guard !droppedPaths.isEmpty else { return false }
            model.moveFiles(droppedPaths, to: list.id)
            return true
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.14)) {
                if targeted {
                    hoveredInlineDropListId = list.id
                } else if hoveredInlineDropListId == list.id {
                    hoveredInlineDropListId = nil
                }
            }
        }
    }

    @ViewBuilder
    private func workingFileMenu(_ file: GitFileChange, staged: Bool = true) -> some View {
        if staged, let reopen = reopenConflict(file) {
            Button(reopen.title, systemImage: reopen.icon, action: reopen.action)
                .disabled(reopen.isDisabled)
            Divider()
        }
        FileCopyMenu(origin: .init(file: file), model: model, lang: lang, trace: $fileTrace)
        Divider()
        SourceFileMenu(file: file, model: model, lang: lang)
    }

    private func inlineChangeListFileRow(
        _ file: GitFileChange,
        in list: ChangeList,
        accent: Color,
        otherLists: [ChangeList],
        indent: CGFloat = 0,
        showDirectory: Bool = true
    ) -> some View {
        let isSelected = model.selectedFile?.path == file.path
        let isChecked = !list.isExcludedFromCommit && model.selectedCommitPaths.contains(file.path)
        let kind: GitChangeKind = {
            if file.isConflicted { return .unmerged }
            if file.isUntracked { return .untracked }
            return file.indexKind ?? file.workTreeKind ?? .modified
        }()
        let kindColor = GitXTheme.changeKindColor(kind, scheme: scheme)

        return HStack(spacing: 6) {
            if list.isExcludedFromCommit {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(hex: 0xF29F3D).opacity(0.85))
                    .frame(width: 12, height: 12)
            } else {
                Button {
                    model.toggleFileCommitSelection(file.path, in: list)
                } label: {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12))
                        .foregroundStyle(isChecked ? accent : .secondary)
                }
                .buttonStyle(.plain)
            }

            Text(kind.label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 15.5, height: 15.5)
                .background(kindColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            HStack(spacing: 5) {
                Text(file.fileName)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(GitXTheme.changeFileNameColor(kind, scheme: scheme, isProtected: list.isExcludedFromCommit))
                    .strikethrough(kind == .deleted)
                    .lineLimit(1)
                    .layoutPriority(1)
                if showDirectory && !file.directoryPath.isEmpty {
                    Text(file.directoryPath)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 2)
        }
        .padding(.leading, 16 + indent)
        .padding(.trailing, 6)
        .padding(.vertical, 3.5)
        .background(isSelected ? repositoryAccent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectFile(file, staged: false)
        }
        .actionPointer(.grabIdle)
        .draggable(file.path)
        .contextMenu {
            workingFileMenu(file)
            Divider()
            if !list.isExcludedFromCommit {
                Button(isChecked ? lang.t("取消勾选提交", "Exclude from Commit") : lang.t("勾选加入提交", "Include in Commit")) {
                    model.toggleFileCommitSelection(file.path, in: list)
                }
            }
            Menu(lang.t("移动到变更列表", "Move to Changelist")) {
                ForEach(otherLists) { target in
                    Button {
                        model.moveFiles([file.path], to: target.id)
                    } label: {
                        Label(
                            target.displayName(in: lang),
                            systemImage: target.isExcludedFromCommit ? "lock.fill" : "list.bullet.rectangle.portrait"
                        )
                    }
                }
                if file.isUntracked {
                    Divider()
                    Button {
                        model.moveFilesToUnversioned([file.path])
                    } label: {
                        Label(lang.t("移回新增 / 未跟踪", "Move Back to New / Unversioned"), systemImage: "arrow.uturn.down.circle")
                    }
                }
                if !otherLists.isEmpty {
                    Divider()
                }
                Button {
                    model.moveAfterCreatePaths = [file.path]
                    model.showCreateChangeListSheet = true
                } label: {
                    Label(lang.t("新建变更列表并移动...", "New Changelist and Move..."), systemImage: "plus")
                }
            }
        }
    }

    private var inlineUnversionedSection: some View {
        let accent = GitXTheme.changeKindColor(.untracked, scheme: scheme)
        let checkState = model.unversionedCheckState()
        let checkSymbol: String = {
            switch checkState {
            case .all: return "checkmark.square.fill"
            case .partial: return "minus.square.fill"
            case .none: return "square"
            }
        }()

        return LazyVStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        model.isUnversionedCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: model.isUnversionedCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    model.toggleUnversionedSelection()
                } label: {
                    Image(systemName: checkSymbol)
                        .font(.system(size: 12))
                        .foregroundStyle(checkState == .none ? .secondary : accent)
                }
                .buttonStyle(.plain)
                .disabled(model.allUnversionedFiles.isEmpty)

                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)

                Text(lang.t("新增 / 未跟踪", "New / Unversioned"))
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)

                Text(lang.t("\(model.allUnversionedFiles.count) 个文件", "\(model.allUnversionedFiles.count) file(s)"))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 0.5)
                    .background(accent.opacity(0.13), in: Capsule())

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)

            if !model.isUnversionedCollapsed {
                let otherLists = model.changeListState.lists.filter { !$0.isDefault }
                if model.allUnversionedFiles.isEmpty {
                    Text(lang.t("拖入未跟踪文件", "Drop untracked files here"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 24)
                        .padding(.vertical, 3)
                } else if model.useTreeView {
                    ForEach(model.allUnversionedTreeRows) { row in
                        if row.isDirectory {
                            inlineTreeDirectoryRow(
                                row,
                                accent: accent,
                                isProtected: false,
                                showCheckbox: true,
                                otherLists: otherLists
                            )
                        } else if let file = row.change {
                            inlineUnversionedFileRow(
                                file,
                                accent: accent,
                                otherLists: otherLists,
                                indent: CGFloat(row.depth * 13),
                                showDirectory: false
                            )
                        }
                    }
                } else {
                    ForEach(model.allUnversionedFiles) { file in
                        inlineUnversionedFileRow(file, accent: accent, otherLists: otherLists)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hoveredInlineDropUnversioned ? accent.opacity(scheme == .dark ? 0.14 : 0.08) : GitXTheme.subtleFill(scheme: scheme).opacity(0.5))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(hoveredInlineDropUnversioned ? accent : GitXTheme.cardBorder(scheme: scheme).opacity(0.7), lineWidth: hoveredInlineDropUnversioned ? 1.5 : 0.75)
                .allowsHitTesting(false)
        }
        .dropDestination(for: String.self) { droppedPaths, _ in
            let untrackedSet = Set(model.changes.filter(\.isUntracked).map(\.path))
            let validPaths = droppedPaths.filter { untrackedSet.contains($0) }
            guard !validPaths.isEmpty else { return false }
            model.moveFilesToUnversioned(validPaths)
            return true
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.14)) {
                hoveredInlineDropUnversioned = targeted
            }
        }
    }

    private func inlineTreeDirectoryRow(
        _ row: FlatFileTreeRow,
        accent: Color,
        isProtected: Bool,
        showCheckbox: Bool,
        otherLists: [ChangeList]
    ) -> some View {
        let dirCheckState = showCheckbox ? model.checkState(forFilePaths: row.descendantFilePaths, isProtected: isProtected) : .none
        let dirCheckSymbol: String = {
            switch dirCheckState {
            case .all: return "checkmark.square.fill"
            case .partial: return "minus.square.fill"
            case .none: return "square"
            }
        }()

        return HStack(spacing: 5) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    model.toggleTreeDirectoryCollapsed(row.collapseKey)
                }
            } label: {
                Image(systemName: row.isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 11, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showCheckbox {
                if isProtected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(hex: 0xF29F3D).opacity(0.85))
                        .frame(width: 12, height: 12)
                } else {
                    Button {
                        model.toggleFilesCommitSelection(row.descendantFilePaths, isProtected: isProtected)
                    } label: {
                        Image(systemName: dirCheckSymbol)
                            .font(.system(size: 12))
                            .foregroundStyle(dirCheckState == .none ? .secondary : accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            Image(systemName: "folder.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(accent.opacity(0.85))

            Text(row.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isProtected ? .secondary : .primary)
                .lineLimit(1)

            Text("\(row.descendantFilePaths.count)")
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 2)
        }
        .padding(.leading, CGFloat(row.depth * 13 + 12))
        .padding(.trailing, 6)
        .padding(.vertical, 2.5)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.14)) {
                model.toggleTreeDirectoryCollapsed(row.collapseKey)
            }
        }
        .contextMenu {
            if showCheckbox && !isProtected {
                Button(dirCheckState == .all ? lang.t("取消勾选此目录", "Uncheck Directory") : lang.t("勾选此目录下全部文件", "Check Directory")) {
                    model.toggleFilesCommitSelection(row.descendantFilePaths, isProtected: isProtected)
                }
            }
            if model.changesViewMode == .changelists {
                Menu(lang.t("将此目录 \(row.descendantFilePaths.count) 个文件移动到", "Move \(row.descendantFilePaths.count) File(s) to")) {
                    ForEach(otherLists) { target in
                        Button {
                            model.moveFiles(row.descendantFilePaths, to: target.id)
                        } label: {
                            Label(
                                target.displayName(in: lang),
                                systemImage: target.isExcludedFromCommit ? "lock.fill" : "list.bullet.rectangle.portrait"
                            )
                        }
                    }
                    if !otherLists.isEmpty {
                        Divider()
                    }
                    Button {
                        model.moveAfterCreatePaths = row.descendantFilePaths
                        model.showCreateChangeListSheet = true
                    } label: {
                        Label(lang.t("新建变更列表并移动...", "New Changelist and Move..."), systemImage: "plus")
                    }
                }
            }
        }
    }

    private func inlineUnversionedFileRow(
        _ file: GitFileChange,
        accent: Color,
        otherLists: [ChangeList],
        indent: CGFloat = 0,
        showDirectory: Bool = true
    ) -> some View {
        let isSelected = model.selectedFile?.path == file.path
        let isChecked = model.selectedCommitPaths.contains(file.path)

        return HStack(spacing: 6) {
            Button {
                model.toggleUnversionedFileSelection(file.path)
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(isChecked ? accent : .secondary)
            }
            .buttonStyle(.plain)

            Text(GitChangeKind.untracked.label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 15.5, height: 15.5)
                .background(accent, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            HStack(spacing: 5) {
                Text(file.fileName)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(GitXTheme.changeFileNameColor(.untracked, scheme: scheme))
                    .lineLimit(1)
                    .layoutPriority(1)
                if showDirectory && !file.directoryPath.isEmpty {
                    Text(file.directoryPath)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 2)
        }
        .padding(.leading, 16 + indent)
        .padding(.trailing, 6)
        .padding(.vertical, 3.5)
        .background(isSelected ? repositoryAccent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectFile(file, staged: false)
        }
        .actionPointer(.grabIdle)
        .draggable(file.path)
        .contextMenu {
            workingFileMenu(file)
            Divider()
            Button(isChecked ? lang.t("取消勾选提交", "Exclude from Commit") : lang.t("勾选加入提交", "Include in Commit")) {
                model.toggleUnversionedFileSelection(file.path)
            }
            Button {
                Task { await model.stageFile(file) }
            } label: {
                Label(lang.t("加入版本控制并移入「更改」", "Add to Version Control (Move to Changes)"), systemImage: "plus.circle")
            }
            Menu(lang.t("移动到变更列表", "Move to Changelist")) {
                ForEach(otherLists) { target in
                    Button {
                        model.moveFiles([file.path], to: target.id)
                    } label: {
                        Label(
                            target.displayName(in: lang),
                            systemImage: target.isExcludedFromCommit ? "lock.fill" : "list.bullet.rectangle.portrait"
                        )
                    }
                }
                if !otherLists.isEmpty {
                    Divider()
                }
                Button {
                    model.moveAfterCreatePaths = [file.path]
                    model.showCreateChangeListSheet = true
                } label: {
                    Label(lang.t("新建变更列表并移动...", "New Changelist and Move..."), systemImage: "plus")
                }
            }
        }
    }

    private func inlineChangeRow(
        _ file: GitFileChange,
        staged: Bool,
        indent: CGFloat = 0,
        showDirectory: Bool = true
    ) -> some View {
        let isSelected = model.selectedFile?.path == file.path && model.selectedFileIsStaged == staged
        let kind = file.displayKind(forStaged: staged)
        let kindColor = GitXTheme.changeKindColor(kind, scheme: scheme)

        return HStack(spacing: 6) {
            Button {
                Task {
                    if staged { await model.unstageFile(file) } else { await model.stageFile(file) }
                }
            } label: {
                Image(systemName: staged ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(staged ? Color(hex: 0x10B981) : .secondary)
            }
            .buttonStyle(.plain)

            Text(kind.label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 15.5, height: 15.5)
                .background(kindColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            HStack(spacing: 5) {
                Text(file.fileName)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(GitXTheme.changeFileNameColor(kind, scheme: scheme))
                    .strikethrough(kind == .deleted)
                    .lineLimit(1)
                    .layoutPriority(1)
                if showDirectory && !file.directoryPath.isEmpty {
                    Text(file.directoryPath)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 2)
            if staged {
                StatusBadgePill(text: lang.t("已暂存", "Staged"), tint: Color(hex: 0x10B981))
            }
        }
        .padding(.leading, 6 + indent)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .modifier(HistoryFileRowStyle(isSelected: isSelected, accent: Color(hex: 0xF06A4E)))
        .onTapGesture {
            model.selectFile(file, staged: staged)
        }
        .contextMenu {
            workingFileMenu(file, staged: staged)
        }
    }
}

private struct HistoryFileRowStyle: ViewModifier {
    let isSelected: Bool
    let accent: Color
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(
                isSelected ? accent.opacity(0.14) : (isHovered ? GitXTheme.subtleFill(scheme: scheme) : Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
            .pointerStyle(.grabIdle)
            .onHover { isHovered = $0 }
    }
}

private struct HistoryCommitRowHoverWrapper<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        content
            .background(
                isSelected
                    ? GlassPalette(scheme: scheme).selection
                    : (isHovered ? GitXTheme.subtleFill(scheme: scheme).opacity(0.7) : Color.clear)
            )
            .actionPointer()
            .onHover { isHovered = $0 }
    }
}
