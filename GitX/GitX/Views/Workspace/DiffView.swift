import AppKit
import SwiftUI

enum DiffActionMode: Equatable {
    case readOnly
    case unstaged
    case staged
}

struct DiffView: View {
    let files: [DiffFile]
    var isLoading: Bool = false
    var headerTitle: String? = nil
    var copyMenu: FileCopyMenu? = nil
    var loadError: String? = nil
    var mode: DiffActionMode = .readOnly
    var wrapsLines: Bool = false
    var onStageHunk: ((DiffFile, DiffHunk) -> Void)? = nil
    var onUnstageHunk: ((DiffFile, DiffHunk) -> Void)? = nil
    var onDiscardHunk: ((DiffFile, DiffHunk) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = headerTitle ?? files.first?.newPath {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    SelectableFilePath(path: title, copyMenu: copyMenu)
                    Spacer()
                    DiffTotals(files: files).equatable()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                .help(title)
                .contextMenu { copyMenu }
                GlassHairlineDivider()
            }

            if isLoading {
                ProgressView(lang.t("加载 Diff...", "Loading diff..."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError {
                notice(lang.t("加载差异失败", "Could not load diff"), detail: loadError, icon: "exclamationmark.triangle")
            } else if files.isEmpty {
                notice(lang.t("没有可显示的文本差异", "No text diff to display"))
            } else if files.count == 1, let file = files.first,
                      file.hunks.isEmpty, !file.isBinary, !file.isTruncated {
                metadataNotice(file)
            } else {
                NativeDiffTableView(
                    files: files,
                    mode: mode,
                    wrapsLines: wrapsLines,
                    isDark: scheme == .dark,
                    language: lang,
                    onStageHunk: onStageHunk,
                    onUnstageHunk: onUnstageHunk,
                    onDiscardHunk: onDiscardHunk
                )
            }
        }
        .workspacePanel()
    }

    @ViewBuilder
    private func metadataNotice(_ file: DiffFile) -> some View {
        if file.rawText.contains("\nrename from "), let oldPath = file.oldPath {
            notice(lang.t("文件已重命名，内容未变", "File renamed without content changes"),
                   detail: "\(oldPath)\n↓\n\(file.newPath)", icon: "arrow.right.doc")
        } else if file.rawText.contains("\nold mode ") {
            let modes = file.rawText.split(separator: "\n").filter {
                $0.hasPrefix("old mode ") || $0.hasPrefix("new mode ")
            }
            notice(lang.t("文件模式已更改", "File mode changed"), detail: modes.joined(separator: "\n"))
        } else if file.rawText.contains("\nnew file mode ") {
            notice(lang.t("新增空文件", "Empty file added"))
        } else if file.rawText.contains("\ndeleted file mode ") {
            notice(lang.t("删除空文件", "Empty file deleted"))
        } else {
            notice(lang.t("没有可显示的文本差异", "No text diff to display"))
        }
    }

    private func notice(_ title: String, detail: String? = nil, icon: String = "doc.plaintext") -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(title).font(.system(size: 12.5))
            if let detail {
                Text(detail)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .help(detail)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// Scope line counting to changes in the preview, independent of the action
// closures, window layout and selection state of the surrounding workspace.
private struct DiffTotals: View, Equatable {
    let files: [DiffFile]

    private var counts: (added: Int, deleted: Int) {
        var added = 0
        var deleted = 0
        for file in files {
            for hunk in file.hunks {
                for line in hunk.lines {
                    switch line.kind {
                    case .addition: added += 1
                    case .deletion: deleted += 1
                    case .context, .meta: break
                    }
                }
            }
        }
        return (added, deleted)
    }

    var body: some View {
        let totals = counts
        if totals.added > 0 { badge("+\(totals.added)", color: Color(hex: 0x10B981)) }
        if totals.deleted > 0 { badge("-\(totals.deleted)", color: Color(hex: 0xEF4444)) }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.13), in: Capsule())
    }
}

// MARK: - Flattened Row Model

private enum DiffTableRow: Sendable {
    case binaryNotice
    case truncationNotice
    case fileBanner(String)
    case hunkHeader(file: Int, hunk: Int)
    case contextGap(DiffContextGap, shown: Int)
    case codeLine(DiffLine)

    var height: CGFloat {
        switch self {
        case .binaryNotice: return 48
        case .truncationNotice: return 28
        case .fileBanner: return 26
        case .hunkHeader: return 34
        case .contextGap: return 26
        case .codeLine: return 22
        }
    }

    var copyText: String? {
        if case let .codeLine(line) = self {
            return line.content
        }
        return nil
    }

    static func wraps(for rows: ArraySlice<Self>, width: CGFloat) -> [Int: DiffLineWrap] {
        var result: [Int: DiffLineWrap] = [:]
        for index in rows.indices {
            if Task.isCancelled { break }
            guard case .codeLine(let line) = rows[index],
                  let layout = DiffLineWrap.layout(line.content, width: width) else { continue }
            result[index] = layout
        }
        return result
    }

    // Leave the main actor for large previews. Cancellation propagates from the current layout task.
    static func largePreviewWraps(for rows: ArraySlice<Self>, width: CGFloat) async -> [Int: DiffLineWrap] {
        wraps(for: rows, width: width)
    }
}

private enum DiffRenderCache {
    static let maxDisplayLineLength = 1500
    static let monoFont = DiffLineWrap.font
    static let monoBoldFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
    static let lineNumberFont = NSFont.monospacedSystemFont(ofSize: 11.0, weight: .regular)
    static let uiFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let charAdvance = DiffLineWrap.advance

    static let gutterWidth: CGFloat = 104 // 40 old + 6 + 40 new + 8 + 10 padding
    static let codeStart = gutterWidth + 12
    static let trailingInset: CGFloat = 12

    static func displayText(for content: String, language: AppLanguage = L10n.current) -> String {
        if content.utf8.count > maxDisplayLineLength,
           content.prefix(maxDisplayLineLength + 1).count > maxDisplayLineLength {
            return String(content.prefix(maxDisplayLineLength)) + language.t(" … [行过长已截断]", " … [line truncated]")
        }
        return content
    }

    static func palette(isDark: Bool) -> DiffPalette {
        isDark ? .dark : .light
    }
}

private struct DiffPalette {
    let additionBG: NSColor
    let deletionBG: NSColor
    let additionHighlight: NSColor
    let deletionHighlight: NSColor
    let additionPrefix: NSColor
    let deletionPrefix: NSColor
    let hunkHeaderBG: NSColor
    let bannerBG: NSColor
    let gutterDivider: NSColor
    let lineNumberText: NSColor
    let codeText: NSColor
    let secondaryText: NSColor
    let warningText: NSColor

    static let light = DiffPalette(
        additionBG: NSColor(srgbRed: 0xDC/255, green: 0xFC/255, blue: 0xE7/255, alpha: 1.0),
        deletionBG: NSColor(srgbRed: 0xFE/255, green: 0xE2/255, blue: 0xE2/255, alpha: 1.0),
        additionHighlight: NSColor(srgbRed: 0x86/255, green: 0xEF/255, blue: 0xAC/255, alpha: 1.0),
        deletionHighlight: NSColor(srgbRed: 0xFC/255, green: 0xA5/255, blue: 0xA5/255, alpha: 1.0),
        additionPrefix: NSColor(srgbRed: 0x05/255, green: 0x96/255, blue: 0x69/255, alpha: 1.0),
        deletionPrefix: NSColor(srgbRed: 0xDC/255, green: 0x26/255, blue: 0x26/255, alpha: 1.0),
        hunkHeaderBG: NSColor.black.withAlphaComponent(0.04),
        bannerBG: NSColor.black.withAlphaComponent(0.025),
        gutterDivider: NSColor.black.withAlphaComponent(0.06),
        lineNumberText: NSColor(GlassPalette(scheme: .light).secondary),
        codeText: NSColor.labelColor,
        secondaryText: NSColor.secondaryLabelColor,
        warningText: NSColor(srgbRed: 0xD9/255, green: 0x77/255, blue: 0x06/255, alpha: 1.0)
    )

    static let dark = DiffPalette(
        additionBG: NSColor(srgbRed: 0x10/255, green: 0xB9/255, blue: 0x81/255, alpha: 0.16),
        deletionBG: NSColor(srgbRed: 0xEF/255, green: 0x44/255, blue: 0x44/255, alpha: 0.16),
        additionHighlight: NSColor(srgbRed: 0x10/255, green: 0xB9/255, blue: 0x81/255, alpha: 0.38),
        deletionHighlight: NSColor(srgbRed: 0xEF/255, green: 0x44/255, blue: 0x44/255, alpha: 0.38),
        additionPrefix: NSColor(srgbRed: 0x34/255, green: 0xD3/255, blue: 0x99/255, alpha: 1.0),
        deletionPrefix: NSColor(srgbRed: 0xF8/255, green: 0x71/255, blue: 0x71/255, alpha: 1.0),
        hunkHeaderBG: NSColor.white.withAlphaComponent(0.06),
        bannerBG: NSColor.white.withAlphaComponent(0.035),
        gutterDivider: NSColor.white.withAlphaComponent(0.08),
        lineNumberText: NSColor(GlassPalette(scheme: .dark).secondary),
        codeText: NSColor.labelColor,
        secondaryText: NSColor.secondaryLabelColor,
        warningText: NSColor(srgbRed: 0xFB/255, green: 0xBF/255, blue: 0x24/255, alpha: 1.0)
    )
}

// MARK: - AppKit Virtualized NSTableView Wrapper

private struct NativeDiffTableView: NSViewRepresentable {
    let files: [DiffFile]
    let mode: DiffActionMode
    let wrapsLines: Bool
    let isDark: Bool
    let language: AppLanguage
    var onStageHunk: ((DiffFile, DiffHunk) -> Void)?
    var onUnstageHunk: ((DiffFile, DiffHunk) -> Void)?
    var onDiscardHunk: ((DiffFile, DiffHunk) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wrapsLines
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let tableView = DiffTableView()
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.usesAutomaticRowHeights = false
        tableView.style = .plain
        tableView.columnAutoresizingStyle = .noColumnAutoresizing

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DiffColumn"))
        column.minWidth = wrapsLines ? 1 : WorkspaceLayoutMetrics.changesRightMinWidth
        column.width = 900
        tableView.addTableColumn(column)

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.sourceText = { [weak coordinator = context.coordinator] selection in
            coordinator?.sourceText(for: selection)
        }

        scrollView.documentView = tableView
        SlimScroller.install(in: scrollView)
        scrollView.contentView.postsFrameChangedNotifications = true

        context.coordinator.tableView = tableView
        context.coordinator.scrollView = scrollView
        context.coordinator.column = column
        context.coordinator.wrapsLines = wrapsLines
        context.coordinator.observeResize()

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onStageHunk = onStageHunk
        coordinator.onUnstageHunk = onUnstageHunk
        coordinator.onDiscardHunk = onDiscardHunk

        guard let tableView = coordinator.tableView else { return }
        tableView.setWorkspaceInputActive(context.environment.workspaceIsActive)
        let restyle = coordinator.isDark != isDark || coordinator.language != language
        coordinator.isDark = isDark
        coordinator.language = language
        let rewrap = coordinator.wrapsLines != wrapsLines
        if rewrap {
            coordinator.wrapsLines = wrapsLines
            coordinator.column?.minWidth = wrapsLines ? 1 : WorkspaceLayoutMetrics.changesRightMinWidth
            nsView.hasHorizontalScroller = !wrapsLines
            SlimScroller.install(in: nsView)
        }
        // Unchanged arrays share storage, so repeated layout passes don't
        // hash the full patch. A new snapshot also compares gap contents.
        if coordinator.mode != mode || coordinator.files != files {
            updateCoordinatorData(coordinator, tableView: tableView)
        } else {
            if rewrap { coordinator.syncColumnWidth() }
            if restyle { tableView.reloadData() }
        }
    }

    private func updateCoordinatorData(_ coordinator: Coordinator, tableView: NSTableView) {
        var flattened: [DiffTableRow] = []
        let showFileBanners = files.count > 1
        let lineCount = files.reduce(0) { count, file in
            file.hunks.reduce(count) { $0 + 1 + $1.lines.count } + file.contextGaps.count
        }
        flattened.reserveCapacity(lineCount + files.count)
        for (fileIndex, file) in files.enumerated() {
            if showFileBanners {
                flattened.append(.fileBanner(file.newPath))
            }
            if file.isBinary {
                flattened.append(.binaryNotice)
                continue
            }
            if file.isTruncated {
                flattened.append(.truncationNotice)
            }
            for (index, hunk) in file.hunks.enumerated() {
                if let gap = file.contextGaps[index] {
                    flattened.append(.contextGap(gap, shown: 0))
                }
                flattened.append(.hunkHeader(file: fileIndex, hunk: index))
                flattened.append(contentsOf: hunk.lines.lazy.map(DiffTableRow.codeLine))
            }
            if let gap = file.contextGaps[file.hunks.count] {
                flattened.append(.contextGap(gap, shown: 0))
            }
        }

        coordinator.files = files
        coordinator.rows = flattened
        coordinator.mode = mode
        coordinator.updateContentWidth()
        tableView.deselectAll(nil)
        tableView.reloadData()
        tableView.scroll(.zero)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var rows: [DiffTableRow] = []
        var mode: DiffActionMode = .readOnly
        var isDark: Bool = false
        var language: AppLanguage = .zhHans
        var contentWidth: CGFloat = 600
        var files: [DiffFile] = []
        var wrapsLines = false
        private var wrapWidth: CGFloat?
        private var layouts: [Int: DiffLineWrap] = [:]
        private var layoutTask: Task<Void, Never>?

        var onStageHunk: ((DiffFile, DiffHunk) -> Void)?
        var onUnstageHunk: ((DiffFile, DiffHunk) -> Void)?
        var onDiscardHunk: ((DiffFile, DiffHunk) -> Void)?

        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?
        weak var column: NSTableColumn?
        private var resizeObserver: NSObjectProtocol?

        deinit {
            layoutTask?.cancel()
            if let resizeObserver {
                NotificationCenter.default.removeObserver(resizeObserver)
            }
        }

        func observeResize() {
            guard let clipView = scrollView?.contentView else { return }
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                self?.syncColumnWidth()
            }
        }

        func syncColumnWidth(inserted: Range<Int>? = nil) {
            guard let clipWidth = scrollView?.contentView.bounds.width, let column else { return }
            let target = wrapsLines ? max(1, floor(clipWidth)) : max(clipWidth, contentWidth)
            if abs(column.width - target) > 0.5 {
                column.width = target
            }
            // During initial placement the clip may briefly have no usable width.
            let width = wrapsLines && target > DiffRenderCache.codeStart
                ? max(1, target - DiffRenderCache.codeStart - DiffRenderCache.trailingInset) : nil
            guard inserted != nil || wrapWidth != width else { return }
            let incremental = wrapWidth == width && layoutTask == nil ? inserted : nil
            wrapWidth = width
            layoutTask?.cancel()
            layoutTask = nil
            guard let width else {
                layouts.removeAll()
                if inserted == nil { reloadLayout() }
                return
            }
            let pending = rows[incremental ?? rows.indices]
            guard !pending.isEmpty else { return }
            if pending.count > 2_000 || pending.reduce(0, { $0 + ($1.copyText?.utf8.count ?? 0) }) > 64 * 1024 {
                layoutTask = Task { @MainActor [weak self] in
                    let result = await DiffTableRow.largePreviewWraps(for: pending, width: width)
                    guard let self, !Task.isCancelled else { return }
                    self.layoutTask = nil
                    self.storeLayouts(result, incremental: incremental != nil)
                    self.reloadLayout()
                }
            } else {
                let result = DiffTableRow.wraps(for: pending, width: width)
                storeLayouts(result, incremental: incremental != nil)
                if inserted == nil { reloadLayout() }
            }
        }

        private func storeLayouts(_ result: [Int: DiffLineWrap], incremental: Bool) {
            if incremental { layouts.merge(result) { _, new in new } }
            else { layouts = result }
        }

        /// Width changes replace visual fragments only. Keep the logical selection, expanded
        /// rows and the first visible source line, even when its previous height was much larger.
        private func reloadLayout() {
            guard let tableView, let scrollView else { return }
            let clip = scrollView.contentView
            let first = tableView.rows(in: clip.bounds).location
            let offset = rows.indices.contains(first) ? clip.bounds.minY - tableView.rect(ofRow: first).minY : 0
            let selection = tableView.selectedRowIndexes
            tableView.reloadData()
            if selection != tableView.selectedRowIndexes {
                tableView.selectRowIndexes(selection, byExtendingSelection: false)
            }
            var viewport = clip.bounds
            if wrapsLines { viewport.origin.x = 0 }
            if rows.indices.contains(first) {
                let rect = tableView.rect(ofRow: first)
                viewport.origin.y = rect.minY + min(offset, max(0, rect.height - 1))
            }
            clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
            scrollView.reflectScrolledClipView(clip)
        }

        func updateContentWidth(inserted: Range<Int>? = nil) {
            if inserted == nil { layouts.removeAll() }
            let longest = rows.reduce(60) { width, row in
                guard case .codeLine(let line) = row else { return width }
                return max(width, min(line.content.utf8.count, DiffRenderCache.maxDisplayLineLength + 16))
            }
            contentWidth = DiffRenderCache.gutterWidth + 60 + CGFloat(longest) * DiffRenderCache.charAdvance
            syncColumnWidth(inserted: inserted ?? rows.indices)
        }

        func setContextLines(_ count: Int, in cell: NSTableCellView) {
            guard let tableView, let scrollView else { return }
            let row = tableView.row(for: cell)
            guard rows.indices.contains(row), case let .contextGap(gap, shown) = rows[row],
                  (0...gap.lines.count).contains(count), shown != count else { return }

            let clip = scrollView.contentView
            let origin = clip.bounds.origin
            let start = row + 1
            var selection = tableView.selectedRowIndexes
            rows[row] = .contextGap(gap, shown: count)
            if count > shown {
                let extra = (shown..<count).lazy.map { DiffTableRow.codeLine(gap.line(at: $0)) }
                rows.insert(contentsOf: extra, at: start + shown)
            } else {
                rows.removeSubrange((start + count)..<(start + shown))
                selection.remove(integersIn: (start + count)..<(start + shown))
            }
            selection.shift(startingAt: start + shown, by: count - shown)
            // Keep existing row heights while new lines are measured. Resetting a tall line
            // above this disclosure to one row would move the button out of the viewport.
            let changeStart = start + min(count, shown)
            if !layouts.isEmpty {
                var retained: [Int: DiffLineWrap] = [:]
                for (index, layout) in layouts {
                    if index < changeStart { retained[index] = layout }
                    else if index >= start + shown { retained[index + count - shown] = layout }
                }
                layouts = retained
            }
            updateContentWidth(inserted: changeStart..<(start + count))
            tableView.reloadData()
            tableView.selectRowIndexes(selection, byExtendingSelection: false)
            // Keep the disclosure under the pointer, even if a scrollbar appeared.
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard let layout = layouts[row] else { return rows[row].height }
            return rows[row].height + CGFloat(layout.count - 1) * DiffLineWrap.lineHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .codeLine = rows[row] { return true }
            return false
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let item = rows[row]
            let palette = DiffRenderCache.palette(isDark: isDark)

            switch item {
            case let .contextGap(gap, shown):
                let id = NSUserInterfaceItemIdentifier("DiffContextCell")
                let cell = tableView.makeView(withIdentifier: id, owner: nil) as? DiffContextCellView ?? DiffContextCellView()
                cell.identifier = id
                cell.configure(total: gap.lines.count, shown: shown, language: language,
                               width: tableColumn?.width ?? tableView.bounds.width) { [weak self, weak cell] count in
                    guard let cell else { return }
                    self?.setContextLines(count, in: cell)
                }
                return cell

            case let .codeLine(line):
                let id = NSUserInterfaceItemIdentifier("DiffLineCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffLineCellView) ?? {
                    let v = DiffLineCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(line: line, palette: palette, language: language, layout: layouts[row],
                               showFullLine: wrapWidth != nil && layoutTask == nil)
                return cell

            case let .hunkHeader(fileIndex, hunkIndex):
                let file = files[fileIndex]
                let hunk = file.hunks[hunkIndex]
                let id = NSUserInterfaceItemIdentifier("DiffHunkHeaderCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffHunkHeaderCellView) ?? {
                    let v = DiffHunkHeaderCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(
                    header: hunk.header,
                    mode: mode,
                    palette: palette,
                    language: language,
                    onStage: onStageHunk.map { fn in { fn(file, hunk) } },
                    onUnstage: onUnstageHunk.map { fn in { fn(file, hunk) } },
                    onDiscard: onDiscardHunk.map { fn in { fn(file, hunk) } }
                )
                return cell

            case let .fileBanner(path):
                let id = NSUserInterfaceItemIdentifier("DiffNoticeCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffNoticeCellView) ?? {
                    let v = DiffNoticeCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(text: path, color: palette.secondaryText, background: palette.bannerBG, isFilePath: true)
                return cell

            case .truncationNotice:
                let id = NSUserInterfaceItemIdentifier("DiffNoticeCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffNoticeCellView) ?? {
                    let v = DiffNoticeCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(
                    text: language.t("文件差异过大，已自动截断预览以保证流畅滚动（完整补丁操作不受影响）", "Diff preview truncated for smooth scrolling (full patch operations unaffected)"),
                    color: palette.warningText,
                    background: palette.warningText.withAlphaComponent(0.08)
                )
                return cell

            case .binaryNotice:
                let id = NSUserInterfaceItemIdentifier("DiffNoticeCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffNoticeCellView) ?? {
                    let v = DiffNoticeCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(text: language.t("二进制文件，暂不预览文本 Diff", "Binary file — text diff preview unavailable"), color: palette.secondaryText, background: .clear)
                return cell
            }
        }

        func sourceText(for selected: IndexSet) -> String {
            selected.compactMap { idx -> String? in
                guard rows.indices.contains(idx) else { return nil }
                return rows[idx].copyText
            }.joined(separator: "\n")
        }
    }
}

// MARK: - Custom NSTableView (⌘C & Context Menu)

final class DiffTableView: NSTableView {
    fileprivate var sourceText: ((IndexSet) -> String?)?

    var selectedSourceText: String? { sourceText?(selectedRowIndexes) }

    override var acceptsFirstResponder: Bool { !isHidden && super.acceptsFirstResponder }

    @objc func copy(_ sender: Any?) {
        guard !isHidden, let text = selectedSourceText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard !isHidden else { return false }
        if item.action == #selector(copy(_:)) {
            return !selectedRowIndexes.isEmpty
        }
        return super.validateUserInterfaceItem(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0, delegate?.tableView?(self, shouldSelectRow: row) == false { return nil }
        if row >= 0 && !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        guard !selectedRowIndexes.isEmpty else { return nil }
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: L10n.t("复制选中行", "Copy Selected Lines"), action: #selector(copy(_:)), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)
        return menu
    }
}

// MARK: - Direct-Draw DiffLineCellView (Zero Subview Overhead)

private final class DiffLineCellView: NSTableCellView {
    private var line: DiffLine?
    private var palette: DiffPalette = .light
    private var displayString: NSString = ""
    private var layout: DiffLineWrap?
    private var highlightedText: NSAttributedString?

    override var isFlipped: Bool { true }

    func configure(line: DiffLine, palette: DiffPalette, language: AppLanguage,
                   layout: DiffLineWrap?, showFullLine: Bool) {
        self.line = line
        self.palette = palette
        self.layout = layout
        let text = showFullLine || layout != nil
            ? line.content : DiffRenderCache.displayText(for: line.content, language: language)
        displayString = text as NSString
        highlightedText = nil
        if !line.highlightRanges.isEmpty {
            let attr = NSMutableAttributedString(string: text, attributes: codeAttributes)
            let color = line.kind == .addition ? palette.additionHighlight : palette.deletionHighlight
            for range in line.highlightRanges {
                guard range.lowerBound >= 0,
                      let lower = text.index(text.startIndex, offsetBy: range.lowerBound, limitedBy: text.endIndex),
                      let upper = text.index(lower, offsetBy: range.count, limitedBy: text.endIndex) else { continue }
                attr.addAttribute(.backgroundColor, value: color, range: NSRange(lower..<upper, in: text))
            }
            highlightedText = attr
        }
        needsDisplay = true
    }

    private var codeAttributes: [NSAttributedString.Key: Any] {
        [.font: DiffRenderCache.monoFont, .foregroundColor: palette.codeText]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line else { return }

        // Background tint
        switch line.kind {
        case .addition:
            palette.additionBG.setFill()
            bounds.fill()
        case .deletion:
            palette.deletionBG.setFill()
            bounds.fill()
        case .context, .meta:
            break
        }

        // Subtle gutter divider line
        palette.gutterDivider.setFill()
        NSRect(x: DiffRenderCache.gutterWidth - 10, y: 0, width: 1, height: bounds.height).fill()

        let yText: CGFloat = 3.5

        // Old & New line numbers (right-aligned in gutter)
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: DiffRenderCache.lineNumberFont,
            .foregroundColor: palette.lineNumberText
        ]
        if let oldNum = line.oldLineNumber {
            let s = String(oldNum) as NSString
            let w = s.size(withAttributes: numAttrs).width
            s.draw(at: NSPoint(x: max(4, 42 - w), y: yText + 0.5), withAttributes: numAttrs)
        }
        if let newNum = line.newLineNumber {
            let s = String(newNum) as NSString
            let w = s.size(withAttributes: numAttrs).width
            s.draw(at: NSPoint(x: max(46, 86 - w), y: yText + 0.5), withAttributes: numAttrs)
        }

        // Prefix (+/-)
        let prefixChar: String
        let prefixColor: NSColor
        switch line.kind {
        case .addition:
            prefixChar = "+"
            prefixColor = palette.additionPrefix
        case .deletion:
            prefixChar = "-"
            prefixColor = palette.deletionPrefix
        case .context, .meta:
            prefixChar = " "
            prefixColor = palette.secondaryText
        }
        (prefixChar as NSString).draw(
            at: NSPoint(x: DiffRenderCache.gutterWidth - 2, y: yText),
            withAttributes: [
                .font: DiffRenderCache.monoBoldFont,
                .foregroundColor: prefixColor
            ]
        )

        var point = NSPoint(x: DiffRenderCache.codeStart, y: yText)
        guard let layout else {
            if let highlightedText { highlightedText.draw(at: point) }
            else { displayString.draw(at: point, withAttributes: codeAttributes) }
            return
        }
        // Draw only intersecting fragments. A single minified source line can span many screens.
        let stride = DiffLineWrap.lineHeight
        let first = max(0, Int((dirtyRect.minY - yText) / stride))
        let end = min(layout.count, Int(ceil((dirtyRect.maxY - yText) / stride)))
        guard first < end else { return }
        let attributes = codeAttributes
        for index in first..<end {
            let range = layout.range(at: index)
            point.y = yText + CGFloat(index) * stride
            if let highlightedText {
                highlightedText.attributedSubstring(from: range).draw(at: point)
            } else {
                (displayString.substring(with: range) as NSString).draw(at: point, withAttributes: attributes)
            }
        }
    }
}

// MARK: - Unchanged lines

private final class DiffContextCellView: NSTableCellView {
    private let chevron = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let toggle = NSButton()
    private let step = NSButton()
    private let all = NSButton()
    private lazy var chevronPosition = chevron.centerXAnchor.constraint(equalTo: leadingAnchor)
    private lazy var labelPosition = label.leadingAnchor.constraint(equalTo: leadingAnchor)
    private var onChange: ((Int) -> Void)?
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = DiffRenderCache.uiFont
        label.textColor = .secondaryLabelColor
        chevron.contentTintColor = .secondaryLabelColor
        for view in [chevron, label, toggle, step, all] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        // The transparent button covers the gutter, label and the empty part of the row.
        for button in [toggle, step, all] {
            button.isBordered = false
            button.font = DiffRenderCache.uiFont
            button.contentTintColor = .controlAccentColor
            button.target = self
            button.action = #selector(changeContext(_:))
        }
        toggle.title = ""
        toggle.isTransparent = true
        NSLayoutConstraint.activate([
            toggle.leadingAnchor.constraint(equalTo: leadingAnchor),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor),
            toggle.heightAnchor.constraint(equalTo: heightAnchor),
            step.heightAnchor.constraint(equalTo: heightAnchor),
            all.heightAnchor.constraint(equalTo: heightAnchor),
            chevronPosition, labelPosition,
            step.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 16),
            all.leadingAnchor.constraint(equalTo: step.trailingAnchor, constant: 12)
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    func configure(total: Int, shown: Int, language: AppLanguage, width: CGFloat, onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
        let collapsed = shown == 0
        chevron.image = NSImage(systemSymbolName: collapsed ? "chevron.down" : "chevron.up", accessibilityDescription: nil)
        label.stringValue = collapsed
            ? language.t("\(total) 行未修改", "\(total) unchanged \(total == 1 ? "line" : "lines")")
            : language.t("收起 \(shown) 行", "Collapse \(shown) \(shown == 1 ? "line" : "lines")")
        toggle.tag = collapsed ? total : 0
        toggle.setAccessibilityLabel(collapsed
            ? language.t("展开 \(total) 行未修改代码", "Show \(total) unchanged \(total == 1 ? "line" : "lines")")
            : label.stringValue)
        let remaining = total - shown
        step.isHidden = total <= 200 || remaining <= 50
        step.title = language.t(collapsed ? "展开 50 行" : "再展开 50 行", collapsed ? "Show 50 lines" : "Show 50 more")
        step.tag = min(shown + 50, total)
        all.isHidden = collapsed || remaining == 0
        let remainingTitle = language.t("展开剩余 \(remaining) 行", "Show remaining \(remaining)")
        all.title = remainingTitle
        all.tag = total
        // Wrapped previews have no horizontal scroller. Keep the actions reachable in a narrow split.
        let compact = width < (language.isEnglish ? 490 : 405)
        chevronPosition.constant = compact ? 14 : (DiffRenderCache.gutterWidth - 10) / 2
        labelPosition.constant = compact ? 28 : DiffRenderCache.codeStart
        let actionStart = labelPosition.constant + label.intrinsicContentSize.width + 16 + step.intrinsicContentSize.width + 12
        if !all.isHidden, actionStart + all.intrinsicContentSize.width + 6 > width {
            all.title = language.t("展开剩余", "Show rest")
            all.toolTip = remainingTitle
        } else {
            all.toolTip = nil
        }
        all.setAccessibilityLabel(remainingTitle)
        hovered = false
    }

    @objc private func changeContext(_ sender: NSButton) { onChange?(sender.tag) }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        (hovered ? NSColor.controlAccentColor.withAlphaComponent(0.10) : NSColor.labelColor.withAlphaComponent(0.045)).setFill()
        bounds.fill()
    }
}

// MARK: - Hunk Header Cell View

private final class DiffHunkHeaderCellView: NSTableCellView {
    private let headerLabel = NSTextField(labelWithString: "")
    private let discardButton = NSButton(title: "", target: nil, action: nil)
    private let stageButton = NSButton(title: "", target: nil, action: nil)
    private let unstageButton = NSButton(title: "", target: nil, action: nil)
    private let separator = NSBox()

    private var onStage: (() -> Void)?
    private var onUnstage: (() -> Void)?
    private var onDiscard: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        headerLabel.font = DiffRenderCache.monoBoldFont
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerLabel)

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        let stack = NSStackView(views: [discardButton, stageButton, unstageButton])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        configureButton(discardButton, tint: NSColor(srgbRed: 0xEF/255, green: 0x44/255, blue: 0x44/255, alpha: 1.0), action: #selector(handleDiscard))
        configureButton(stageButton, tint: NSColor(srgbRed: 0x05/255, green: 0x96/255, blue: 0x69/255, alpha: 1.0), action: #selector(handleStage))
        configureButton(unstageButton, tint: NSColor(srgbRed: 0xD9/255, green: 0x77/255, blue: 0x06/255, alpha: 1.0), action: #selector(handleUnstage))

        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            headerLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: stack.leadingAnchor, constant: -10),

            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureButton(_ btn: NSButton, tint: NSColor, action: Selector) {
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 12
        btn.layer?.backgroundColor = tint.withAlphaComponent(0.13).cgColor
        btn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        btn.contentTintColor = tint
        btn.target = self
        btn.action = action
        btn.attributedTitle = NSAttributedString(
            string: "  \(btn.title)  ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: tint
            ]
        )
        btn.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func applyButtonTitle(_ btn: NSButton, title: String, tint: NSColor) {
        btn.attributedTitle = NSAttributedString(
            string: "  \(title)  ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: tint
            ]
        )
    }

    func configure(
        header: String,
        mode: DiffActionMode,
        palette: DiffPalette,
        language: AppLanguage,
        onStage: (() -> Void)?,
        onUnstage: (() -> Void)?,
        onDiscard: (() -> Void)?
    ) {
        layer?.backgroundColor = palette.hunkHeaderBG.cgColor
        headerLabel.stringValue = header
        headerLabel.textColor = palette.secondaryText

        applyButtonTitle(discardButton, title: language.t("回滚区块", "Discard Hunk"), tint: NSColor(srgbRed: 0xEF/255, green: 0x44/255, blue: 0x44/255, alpha: 1.0))
        applyButtonTitle(stageButton, title: language.t("暂存区块", "Stage Hunk"), tint: NSColor(srgbRed: 0x05/255, green: 0x96/255, blue: 0x69/255, alpha: 1.0))
        applyButtonTitle(unstageButton, title: language.t("取消暂存区块", "Unstage Hunk"), tint: NSColor(srgbRed: 0xD9/255, green: 0x77/255, blue: 0x06/255, alpha: 1.0))

        self.onStage = onStage
        self.onUnstage = onUnstage
        self.onDiscard = onDiscard

        discardButton.isHidden = !(mode == .unstaged && onDiscard != nil)
        stageButton.isHidden = !(mode == .unstaged && onStage != nil)
        unstageButton.isHidden = !(mode == .staged && onUnstage != nil)
    }

    @objc private func handleStage() { onStage?() }
    @objc private func handleUnstage() { onUnstage?() }
    @objc private func handleDiscard() { onDiscard?() }
}

// MARK: - Notice / File Banner Cell View

private final class DiffNoticeCellView: NSTableCellView {
    private let label = SelectableFilePath.Viewport(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(text: String, color: NSColor, background: NSColor, isFilePath: Bool = false) {
        layer?.backgroundColor = background.cgColor
        label.text.isSelectable = isFilePath
        label.configure(text, font: isFilePath ? DiffRenderCache.monoBoldFont : DiffRenderCache.uiFont, color: color)
    }
}
