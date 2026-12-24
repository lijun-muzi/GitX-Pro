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
    var onStageHunk: ((DiffFile, DiffHunk) -> Void)? = nil
    var onUnstageHunk: ((DiffFile, DiffHunk) -> Void)? = nil
    var onDiscardHunk: ((DiffFile, DiffHunk) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang

    private var totalAdditions: Int {
        files.reduce(0) { $0 + $1.additionsCount }
    }

    private var totalDeletions: Int {
        files.reduce(0) { $0 + $1.deletionsCount }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = headerTitle ?? files.first?.newPath {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if totalAdditions > 0 {
                        Text("+\(totalAdditions)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x10B981))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color(hex: 0x10B981).opacity(0.13), in: Capsule())
                    }
                    if totalDeletions > 0 {
                        Text("-\(totalDeletions)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0xEF4444))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color(hex: 0xEF4444).opacity(0.13), in: Capsule())
                    }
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

// MARK: - Flattened Row Model

private enum DiffTableRow {
    case binaryNotice
    case truncationNotice
    case fileBanner(String)
    case hunkHeader(DiffFile, DiffHunk)
    case codeLine(DiffLine)

    var height: CGFloat {
        switch self {
        case .binaryNotice: return 48
        case .truncationNotice: return 28
        case .fileBanner: return 26
        case .hunkHeader: return 34
        case .codeLine: return 22
        }
    }

    var copyText: String? {
        if case let .codeLine(line) = self {
            return line.content
        }
        return nil
    }
}

private enum DiffRenderCache {
    static let maxDisplayLineLength = 1500
    static let monoFont = NSFont.monospacedSystemFont(ofSize: 12.0, weight: .regular)
    static let monoBoldFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
    static let lineNumberFont = NSFont.monospacedSystemFont(ofSize: 11.0, weight: .regular)
    static let uiFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let charAdvance: CGFloat = {
        let sample = "MMMMMMMMMM" as NSString
        return sample.size(withAttributes: [.font: monoFont]).width / 10.0
    }()

    static let gutterWidth: CGFloat = 104 // 40 old + 6 + 40 new + 8 + 10 padding

    static func displayText(for content: String, language: AppLanguage = L10n.current) -> String {
        if content.count > maxDisplayLineLength {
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
    var lineNumberText: NSColor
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
        lineNumberText: NSColor.tertiaryLabelColor,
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
        lineNumberText: NSColor.tertiaryLabelColor,
        codeText: NSColor.labelColor,
        secondaryText: NSColor.secondaryLabelColor,
        warningText: NSColor(srgbRed: 0xFB/255, green: 0xBF/255, blue: 0x24/255, alpha: 1.0)
    )
}

// MARK: - AppKit Virtualized NSTableView Wrapper

private struct NativeDiffTableView: NSViewRepresentable {
    @Environment(\.isGlassUI) private var glass
    let files: [DiffFile]
    let mode: DiffActionMode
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
        scrollView.hasHorizontalScroller = true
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
        column.minWidth = WorkspaceLayoutMetrics.changesRightMinWidth
        column.width = 900
        tableView.addTableColumn(column)

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        tableView.copyHandler = { [weak coordinator = context.coordinator] in
            coordinator?.copySelectedLines(from: tableView)
        }

        scrollView.documentView = tableView
        SlimScroller.install(in: scrollView)
        scrollView.contentView.postsFrameChangedNotifications = true

        context.coordinator.tableView = tableView
        context.coordinator.scrollView = scrollView
        context.coordinator.column = column
        context.coordinator.observeResize()

        updateCoordinatorData(context.coordinator, tableView: tableView)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onStageHunk = onStageHunk
        coordinator.onUnstageHunk = onUnstageHunk
        coordinator.onDiscardHunk = onDiscardHunk

        let identity = computeIdentity(files: files, mode: mode, isDark: isDark, language: language)
        if coordinator.lastIdentity != identity, let tableView = coordinator.tableView {
            updateCoordinatorData(coordinator, tableView: tableView)
        }
    }

    private func computeIdentity(files: [DiffFile], mode: DiffActionMode, isDark: Bool, language: AppLanguage) -> String {
        var hasher = Hasher()
        hasher.combine(mode)
        hasher.combine(isDark)
        hasher.combine(glass)
        hasher.combine(language.rawValue)
        hasher.combine(files.count)
        for file in files {
            hasher.combine(file.id)
            hasher.combine(file.isBinary)
            hasher.combine(file.isTruncated)
            hasher.combine(file.hunks.count)
            for hunk in file.hunks {
                hasher.combine(hunk.header)
                hasher.combine(hunk.lines.count)
                if let first = hunk.lines.first {
                    hasher.combine(first.kind)
                    hasher.combine(first.content.hashValue)
                }
                if let last = hunk.lines.last {
                    hasher.combine(last.kind)
                    hasher.combine(last.content.hashValue)
                }
            }
        }
        return "\(hasher.finalize())"
    }

    private func updateCoordinatorData(_ coordinator: Coordinator, tableView: NSTableView) {
        var flattened: [DiffTableRow] = []
        var maxChars = 60
        let showFileBanners = files.count > 1

        for file in files {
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
            for hunk in file.hunks {
                flattened.append(.hunkHeader(file, hunk))
                for line in hunk.lines {
                    let len = min(line.content.count, DiffRenderCache.maxDisplayLineLength + 16)
                    if len > maxChars { maxChars = len }
                    flattened.append(.codeLine(line))
                }
            }
        }

        coordinator.rows = flattened
        coordinator.mode = mode
        coordinator.isDark = isDark
        coordinator.glass = glass
        coordinator.language = language
        coordinator.contentWidth = DiffRenderCache.gutterWidth + 24 + CGFloat(maxChars) * DiffRenderCache.charAdvance + 36
        coordinator.lastIdentity = computeIdentity(files: files, mode: mode, isDark: isDark, language: language)
        coordinator.syncColumnWidth()
        tableView.reloadData()
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var rows: [DiffTableRow] = []
        var mode: DiffActionMode = .readOnly
        var isDark: Bool = false
        var glass = false
        var language: AppLanguage = .zhHans
        var contentWidth: CGFloat = 600
        var lastIdentity: String = ""

        var onStageHunk: ((DiffFile, DiffHunk) -> Void)?
        var onUnstageHunk: ((DiffFile, DiffHunk) -> Void)?
        var onDiscardHunk: ((DiffFile, DiffHunk) -> Void)?

        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?
        weak var column: NSTableColumn?
        private var resizeObserver: NSObjectProtocol?

        deinit {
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

        func syncColumnWidth() {
            guard let clipWidth = scrollView?.contentView.bounds.width, let column else { return }
            let target = max(clipWidth, contentWidth)
            if abs(column.width - target) > 0.5 {
                column.width = target
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            rows[row].height
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .codeLine = rows[row] { return true }
            return false
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let item = rows[row]
            var palette = DiffRenderCache.palette(isDark: isDark)
            if glass { palette.lineNumberText = NSColor(GlassPalette(scheme: isDark ? .dark : .light).secondary) }

            switch item {
            case let .codeLine(line):
                let id = NSUserInterfaceItemIdentifier("DiffLineCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffLineCellView) ?? {
                    let v = DiffLineCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(line: line, palette: palette, language: language)
                return cell

            case let .hunkHeader(file, hunk):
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
                cell.configure(text: path, color: palette.secondaryText, background: palette.bannerBG, monospaced: true)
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
                    background: palette.warningText.withAlphaComponent(0.08),
                    monospaced: false
                )
                return cell

            case .binaryNotice:
                let id = NSUserInterfaceItemIdentifier("DiffNoticeCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffNoticeCellView) ?? {
                    let v = DiffNoticeCellView()
                    v.identifier = id
                    return v
                }()
                cell.configure(text: language.t("二进制文件，暂不预览文本 Diff", "Binary file — text diff preview unavailable"), color: palette.secondaryText, background: .clear, monospaced: false)
                return cell
            }
        }

        func copySelectedLines(from tableView: NSTableView) {
            let selected = tableView.selectedRowIndexes
            guard !selected.isEmpty else { return }
            let text = selected.compactMap { idx -> String? in
                guard idx >= 0 && idx < rows.count else { return nil }
                return rows[idx].copyText
            }.joined(separator: "\n")
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

// MARK: - Custom NSTableView (⌘C & Context Menu)

private final class DiffTableView: NSTableView {
    var copyHandler: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        copyHandler?()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return !selectedRowIndexes.isEmpty
        }
        return super.validateUserInterfaceItem(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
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
    private var displayString: String = ""

    override var isFlipped: Bool { true }

    func configure(line: DiffLine, palette: DiffPalette, language: AppLanguage) {
        self.line = line
        self.palette = palette
        self.displayString = DiffRenderCache.displayText(for: line.content, language: language)
        needsDisplay = true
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

        let codeOrigin = NSPoint(x: DiffRenderCache.gutterWidth + 12, y: yText)

        // Code content (fast plain draw unless inline highlight ranges exist)
        if line.highlightRanges.isEmpty {
            (displayString as NSString).draw(
                at: codeOrigin,
                withAttributes: [
                    .font: DiffRenderCache.monoFont,
                    .foregroundColor: palette.codeText
                ]
            )
        } else {
            let attr = NSMutableAttributedString(
                string: displayString,
                attributes: [
                    .font: DiffRenderCache.monoFont,
                    .foregroundColor: palette.codeText
                ]
            )
            let hlColor = line.kind == .addition ? palette.additionHighlight : palette.deletionHighlight
            let totalLen = attr.length
            let chars = Array(displayString)
            for range in line.highlightRanges {
                let lower = max(0, min(range.lowerBound, chars.count))
                let upper = max(lower, min(range.upperBound, chars.count))
                guard lower < upper else { continue }
                let nsRange = NSRange(
                    displayString.index(displayString.startIndex, offsetBy: lower)..<displayString.index(displayString.startIndex, offsetBy: upper),
                    in: displayString
                )
                if NSMaxRange(nsRange) <= totalLen {
                    attr.addAttribute(.backgroundColor, value: hlColor, range: nsRange)
                }
            }
            attr.draw(at: codeOrigin)
        }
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
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        label.lineBreakMode = .byTruncatingMiddle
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

    func configure(text: String, color: NSColor, background: NSColor, monospaced: Bool) {
        layer?.backgroundColor = background.cgColor
        label.stringValue = text
        label.textColor = color
        label.font = monospaced ? DiffRenderCache.monoBoldFont : DiffRenderCache.uiFont
    }
}
