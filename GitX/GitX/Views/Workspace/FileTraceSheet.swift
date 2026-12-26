import SwiftUI

enum FileTraceTab: CaseIterable, Identifiable {
    case history, blame
    var id: Self { self }
}

struct FileTraceRequest: Identifiable {
    let id = UUID()
    let repositoryPath: String
    let origin: FileTraceOrigin
    let tab: FileTraceTab
}

struct FileTraceSheet: View {
    let request: FileTraceRequest
    @State private var size = FileTraceReaderLayout.sheetSize(
        for: (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.size
    )

    var body: some View {
        FileTraceReader(request: request, size: size)
            .id(request.id)
            .frame(width: size.width, height: size.height)
            .background { FileTraceScreen(size: $size).allowsHitTesting(false) }
            .presentationSizing(.fitted)
    }
}

private struct FileTraceReader: View {
    let request: FileTraceRequest
    let size: CGSize
    private let service: FileTraceService
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fileTrace.wrapsLines") private var wrapsLines = false
    @State private var tab: FileTraceTab
    @State private var history: FileHistory?
    @State private var browser = FileTraceHistoryState()
    @FocusState private var searchFocused: Bool

    init(request: FileTraceRequest, size: CGSize) {
        self.request = request
        self.size = size
        service = FileTraceService(repositoryPath: request.repositoryPath)
        _tab = State(initialValue: request.tab)
    }

    private var compact: Bool { size.width < 640 }

    private var barLayout: AnyLayout {
        compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        let selection = browser.visibleSelection
        GlassSheetContainer {
            barLayout {
                HStack(spacing: 12) {
                    GlassSheetBadgeIcon(symbol: "clock.arrow.circlepath")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lang.t("文件追溯", "File History & Blame"))
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        pathLabel(lang.t("起点", "From") + " · " + versionLabel(request.origin))
                    }
                }
                HStack(spacing: 12) {
                    GlassFilterTogglePill(title: lang.t("自动换行", "Wrap Lines"), icon: "return.left", isOn: $wrapsLines)
                        .accessibilityValue(wrapsLines ? lang.t("开", "On") : lang.t("关", "Off"))
                        .help(lang.t("自动换行显示差异和逐行归属中的代码", "Wrap code in diffs and blame"))
                    GlassPillSegmentedControl(options: FileTraceTab.allCases, selection: $tab) {
                        $0 == .history ? lang.t("文件历史", "History") : lang.t("逐行归属", "Blame")
                    }
                }
                .fixedSize()
            }
        } content: {
            switch tab {
            case .history:
                historyPane
            case .blame:
                let origin = selection?.origin ?? request.origin
                FileTraceLoader(load: { try await service.blame(origin) }) { lines in
                    if lines.isEmpty {
                        Text(lang.t("空文件，没有可归属的行。", "This file has no lines to blame."))
                            .foregroundStyle(.secondary)
                    } else {
                        FileBlameTable(lines: lines)
                    }
                }
                .id(origin)
                .workspacePanel()
            }
        } footer: {
            barLayout {
                if tab == .history, let path = request.origin.historyPath {
                    pathLabel(lang.t("历史起点", "History from") + " · \(request.origin.revision.prefix(10)) · \(path)")
                } else if tab == .blame, selection == nil, case .workingTree(_, let headPath?) = request.origin {
                    pathLabel(lang.t("工作区内容对照", "Working tree against") + " HEAD · " + headPath)
                } else if tab == .blame {
                    pathLabel(lang.t("逐行归属", "Blame") + " · " + versionLabel(selection?.origin ?? request.origin))
                } else if !compact {
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    if selection != nil || (tab == .history && browser.selection != nil) {
                        Button(lang.t("回到起点", "Back to Start")) { browser.backToStart() }
                            .buttonStyle(GlassSecondaryButtonStyle())
                        if tab == .history, selection != nil {
                            Button(lang.t("查看此版本的逐行归属", "Blame This Version")) { tab = .blame }
                                .buttonStyle(GlassPrimaryButtonStyle())
                        }
                    }
                    Button(lang.t("关闭", "Close")) { dismiss() }
                        .buttonStyle(GlassSecondaryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
                .fixedSize()
            }
        }
    }

    private func versionLabel(_ origin: FileTraceOrigin) -> String {
        switch origin {
        case .workingTree(let path, _): return lang.t("工作区", "Working tree") + " · " + path
        case .commit(let path, let hash): return "\(hash.prefix(10)) · \(path)"
        }
    }

    private func pathLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11.5, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(text)
            .textSelection(.enabled)
    }

    private var historyPane: some View {
        FileTraceLoader(load: {
            if let history { return history }
            let page = try await service.history(request.origin)
            try Task.checkCancellation()
            history = page
            return page
        }) { page in
            if page.entries.isEmpty {
                Text(lang.t("此文件尚无提交记录。", "This file has no committed history."))
                    .foregroundStyle(.secondary)
            } else {
                FileTraceHistorySplit {
                    commitList(page)
                } preview: {
                    diffPreview
                }
            }
        }
    }

    private var diffPreview: some View {
        ZStack {
            if let selection = browser.selection {
                // Keep a filtered-out diff loaded but inactive so clearing the
                // search restores its scroll position without running Git again.
                FileTraceLoader(load: { try await service.diff(selection) }) { files in
                    DiffView(files: files, headerTitle: versionLabel(selection.origin), mode: .readOnly)
                }
                .id(selection)
                .workspacePane(visible: browser.visibleSelection != nil)
            }
            if browser.visibleSelection == nil {
                let title = browser.selection == nil
                    ? lang.t("选择提交查看差异", "Select a commit to view its diff")
                    : lang.t("所选提交不在搜索结果中", "Selected commit hidden by search")
                ContentUnavailableView(title, systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .workspacePanel()
            }
        }
    }

    private var searchField: some View {
        let hint = lang.t("搜索提交说明、作者、哈希或改名前后的路径", "Search messages, authors, hashes or old and new paths")
        return WorkspaceSearchField(text: $browser.query, prompt: lang.t("搜索文件历史", "Search file history"), hint: hint) {
            Button { searchFocused = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(SearchActionStyle())
            .keyboardShortcut("f", modifiers: .command)
            .focusable(false)
            .help(hint + " (⌘F)")
            .accessibilityLabel(lang.t("搜索文件历史", "Search file history"))
        }
        .focused($searchFocused)
    }

    private func commitList(_ page: FileHistory) -> some View {
        let count = page.entries.count
        let results = browser.results(in: page)
        let selection = Binding(get: { browser.visibleSelection }, set: { browser.select($0) })
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                searchField
                HStack {
                    if browser.isFiltering {
                        Text(lang.t("匹配 \(results.count) / \(count) 条", "\(results.count) of \(count) commits"))
                    } else {
                        Text(lang.t("\(count) 条记录", "\(count) commits"))
                    }
                    Spacer(minLength: 0)
                    Text(lang.t("跟随重命名", "Following renames"))
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                if page.hasMore {
                    Text(lang.t("仅搜索最近加载的 \(count) 条记录", "Search covers only the latest \(count) loaded commits"))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            GlassHairlineDivider()
            ScrollViewReader { proxy in
                List(selection: selection) {
                    ForEach(results) { entry in
                        commitRow(entry)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: browser.query, initial: true) {
                    if let id = browser.visibleSelection?.id {
                        proxy.scrollTo(id, anchor: .center)
                    } else if let first = results.first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
                .onChange(of: size) {
                    if let id = browser.visibleSelection?.id { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .overlay {
                if results.isEmpty {
                    VStack(spacing: 10) {
                        Text(lang.t("没有匹配的提交", "No matching commits")).foregroundStyle(.secondary)
                        Button(lang.t("清除搜索", "Clear Search")) { browser.query = "" }
                            .buttonStyle(GlassSecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private func commitRow(_ entry: FileHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(entry.status).font(.caption.monospaced().bold())
                Text(verbatim: entry.subject).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).help(entry.subject)
            }
            HStack(spacing: 6) {
                Text(entry.hash.prefix(8)).monospaced().help(entry.hash)
                Text(verbatim: entry.author).lineLimit(1).help(entry.author)
                Spacer(minLength: 0)
                Text(entry.date, style: .date).fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            let path = entry.oldPath.map { "\($0) → \(entry.path)" } ?? entry.path
            Text(verbatim: path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(path)
        }
        .padding(.vertical, 4)
        .tag(entry)
    }
}

private struct FileBlameTable: View {
    let lines: [FileBlameLine]
    @Environment(\.appLanguage) private var lang
    @State private var viewportWidth: CGFloat?
    @State private var widestRow: CGFloat = 0
    private let inset: CGFloat = 12

    var body: some View {
        SlimScrollView([.horizontal, .vertical], viewportWidth: $viewportWidth) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(lines) { line in
                        HStack(spacing: 12) {
                            Text(verbatim: "\(line.number)")
                                .frame(width: 46, alignment: .trailing)
                                .foregroundStyle(.secondary)
                            Text(verbatim: line.hash.map { String($0.prefix(8)) } ?? "—")
                                .frame(width: 72, alignment: .leading)
                                .foregroundStyle(Color.accentColor)
                                .help(line.hash ?? lang.t("未提交", "Uncommitted"))
                            let author = line.hash == nil ? lang.t("未提交", "Uncommitted") : line.author
                            Text(verbatim: author)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .frame(width: 130, alignment: .leading)
                                .help(author)
                            Divider()
                            if line.isTruncated {
                                Text(lang.t("已截断", "Truncated"))
                                    .font(.caption.bold())
                                    .foregroundStyle(.orange)
                                    .help(lang.t("每行最多预览 2 KiB。", "Preview limited to 2 KiB per line."))
                            }
                            Text(verbatim: line.code)
                                .lineLimit(1)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        // The service caps each preview at 2 KiB. Measure only realized
                        // rows, since the lazy stack otherwise sizes itself to the header.
                        .fixedSize(horizontal: true, vertical: false)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.up) } action: { width in
                            if width > widestRow { widestRow = width }
                        }
                        .frame(height: 23)
                        .textSelection(.enabled)
                    }
                } header: {
                    HStack(spacing: 12) {
                        Text(lang.t("行号", "Line")).frame(width: 46, alignment: .trailing)
                        Text(lang.t("提交", "Commit")).frame(width: 72, alignment: .leading)
                        Text(lang.t("作者", "Author")).frame(width: 130, alignment: .leading)
                        Divider()
                        Text(lang.t("代码", "Code"))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            .padding(.horizontal, inset)
            .containerRelativeFrame(.horizontal, alignment: .leading) { containerWidth, _ in
                // A non-overlay vertical scrollbar occupies part of the container.
                max(viewportWidth ?? containerWidth, widestRow + 2 * inset)
            }
        }
        .defaultScrollAnchor(.topLeading, for: .alignment)
    }
}

/// Each version gets a distinct view identity. Leaving it also cancels its running Git command.
private struct FileTraceLoader<Value: Sendable, Content: View>: View {
    let load: @MainActor () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @Environment(\.appLanguage) private var lang
    @State private var value: Value?
    @State private var errorMessage: String?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let value {
                content(value)
            } else if let errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.title2)
                    Text(lang.t("无法加载文件记录", "Could not load file data")).font(.headline)
                    Text(verbatim: errorMessage)
                        .multilineTextAlignment(.center)
                        .lineLimit(6)
                        .textSelection(.enabled)
                    Button(lang.t("重试", "Retry")) { attempt += 1 }
                        .buttonStyle(GlassSecondaryButtonStyle())
                }
                .foregroundStyle(.secondary)
                .padding()
            } else {
                ProgressView(lang.t("正在加载…", "Loading…"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) {
            guard value == nil else { return }
            errorMessage = nil
            do {
                let result = try await load()
                try Task.checkCancellation()
                value = result
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}
