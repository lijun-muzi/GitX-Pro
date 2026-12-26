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
    private let service: FileTraceService
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @State private var tab: FileTraceTab
    @State private var history: FileHistory?
    @State private var selection: FileHistoryEntry?

    init(request: FileTraceRequest) {
        self.request = request
        service = FileTraceService(repositoryPath: request.repositoryPath)
        _tab = State(initialValue: request.tab)
    }

    var body: some View {
        GlassSheetContainer {
            HStack(spacing: 12) {
                GlassSheetBadgeIcon(symbol: "clock.arrow.circlepath")
                VStack(alignment: .leading, spacing: 4) {
                    Text(lang.t("文件追溯", "File History & Blame"))
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    pathLabel(lang.t("起点", "From") + " · " + versionLabel(request.origin))
                }
                Spacer()
                GlassPillSegmentedControl(options: FileTraceTab.allCases, selection: $tab) {
                    $0 == .history ? lang.t("文件历史", "History") : lang.t("逐行归属", "Blame")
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
            HStack(spacing: 12) {
                if tab == .history, let path = request.origin.historyPath {
                    pathLabel(lang.t("历史起点", "History from") + " · \(request.origin.revision.prefix(10)) · \(path)")
                } else if tab == .blame, selection == nil, case .workingTree(_, let headPath?) = request.origin {
                    pathLabel(lang.t("工作区内容对照", "Working tree against") + " HEAD · " + headPath)
                } else if tab == .blame {
                    pathLabel(lang.t("逐行归属", "Blame") + " · " + versionLabel(selection?.origin ?? request.origin))
                }
                Spacer()
                if selection != nil {
                    Button(lang.t("回到起点", "Back to Start")) { selection = nil }
                        .buttonStyle(GlassSecondaryButtonStyle())
                    if tab == .history {
                        Button(lang.t("查看此版本的逐行归属", "Blame This Version")) { tab = .blame }
                            .buttonStyle(GlassPrimaryButtonStyle())
                    }
                }
                Button(lang.t("关闭", "Close")) { dismiss() }
                    .buttonStyle(GlassSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(minWidth: 760, idealWidth: 920, minHeight: 440, idealHeight: 580)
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
                HStack(spacing: 14) {
                    commitList(page)
                        .frame(width: 300)
                        .workspacePanel()
                    if let selection {
                        FileTraceLoader(load: { try await service.diff(selection) }) { files in
                            DiffView(files: files, headerTitle: versionLabel(selection.origin), mode: .readOnly)
                        }
                        .id(selection)
                    } else {
                        ContentUnavailableView(lang.t("选择提交查看差异", "Select a commit to view its diff"),
                                               systemImage: "doc.text.magnifyingglass")
                            .workspacePanel()
                    }
                }
            }
        }
    }

    private func commitList(_ page: FileHistory) -> some View {
        let count = page.entries.count
        return VStack(alignment: .leading, spacing: 0) {
            Text(page.hasMore ? lang.t("最近 \(count) 条 · 跟随重命名", "Latest \(count) · Following renames")
                              : lang.t("\(count) 条记录 · 跟随重命名", "\(count) commits · Following renames"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(12)
            GlassHairlineDivider()
            List(selection: $selection) {
                ForEach(page.entries) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(entry.status).font(.caption.monospaced().bold())
                            Text(verbatim: entry.subject).font(.system(size: 12, weight: .medium))
                                .lineLimit(1).help(entry.subject)
                        }
                        HStack(spacing: 6) {
                            Text(entry.hash.prefix(8)).monospaced().help(entry.hash)
                            Text(verbatim: entry.author).lineLimit(1)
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
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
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
