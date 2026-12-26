import SwiftUI

/// Header, rows and the single column handle use the same coordinates.
struct FileBlameColumns {
    static let widthKey = "fileTrace.blame.authorWidth"
    static let defaultAuthorWidth: CGFloat = 96
    static let minAuthorWidth: CGFloat = 56
    static let minCodeWidth: CGFloat = 180
    static let inset: CGFloat = 12
    static let numberWidth: CGFloat = 42
    static let hashWidth: CGFloat = 66
    static let gap: CGFloat = 10
    static let hitWidth: CGFloat = 12
    static let dividerGap: CGFloat = 16
    private static let authorStart = inset + numberWidth + hashWidth + 2 * gap

    let viewport: CGFloat
    let authorWidth: CGFloat
    let maximum: CGFloat

    init(viewport: CGFloat, preferred: CGFloat) {
        self.viewport = viewport
        let room = viewport - Self.authorStart - Self.dividerGap - Self.inset - Self.minCodeWidth
        maximum = max(Self.minAuthorWidth, min(360, room))
        let width = preferred.isFinite ? preferred.rounded() : Self.defaultAuthorWidth
        authorWidth = min(maximum, max(Self.minAuthorWidth, width))
    }

    var dividerCenter: CGFloat { Self.authorStart + authorWidth + Self.dividerGap / 2 }
    var codeStart: CGFloat { Self.authorStart + authorWidth + Self.dividerGap }
    var codeWidth: CGFloat { max(1, viewport - codeStart - Self.inset) }

    func resized(by delta: CGFloat) -> CGFloat {
        min(maximum, max(Self.minAuthorWidth, (authorWidth + delta).rounded()))
    }

    func tableWidth(widestCode: CGFloat, wrapsLines: Bool) -> CGFloat {
        wrapsLines ? viewport : max(viewport, codeStart + widestCode + Self.inset)
    }
}

struct FileBlameTable: View {
    let lines: [FileBlameLine]
    var wrapsLines: Bool = false

    @Environment(\.appLanguage) private var lang
    @AppStorage(FileBlameColumns.widthKey) private var preferredWidth = Double(FileBlameColumns.defaultAuthorWidth)
    @State private var dragWidth: CGFloat?
    @State private var hovering = false
    @State private var viewportWidth: CGFloat?
    @State private var widestCode: CGFloat = 0
    @State private var atEnd = false
    @State private var position = ScrollPosition()

    var body: some View {
        GeometryReader { geometry in
            let columns = FileBlameColumns(viewport: viewportWidth ?? geometry.size.width,
                                           preferred: dragWidth ?? preferredWidth)
            let width = columns.tableWidth(widestCode: widestCode, wrapsLines: wrapsLines)
            let height = NSScrollView.contentSize(
                forFrameSize: geometry.size, horizontalScrollerClass: width > columns.viewport ? SlimScroller.self : nil,
                verticalScrollerClass: nil, borderType: .noBorder, controlSize: .regular,
                scrollerStyle: NSScroller.preferredScrollerStyle
            ).height
            SlimScrollView([.horizontal, .vertical], viewportWidth: $viewportWidth) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(lines) { line in
                            row(line, columns: columns)
                        }
                    } header: {
                        header(columns)
                    }
                }
                // Discard the lazy stack's single-line height estimates when changing
                // wrap mode. Keep the scroll view and its data loader mounted.
                .id(wrapsLines)
                .padding(.horizontal, FileBlameColumns.inset)
                // SwiftUI's bottom anchor includes the non-overlay horizontal scroller.
                .padding(.bottom, geometry.size.height - height)
                .frame(width: width, alignment: .leading)
                .frame(minHeight: height, alignment: .topLeading)
                // One handle in document coordinates moves with horizontal scrolling.
                // It spans the header, the rows and the unused area of short files.
                .overlay(alignment: .topLeading) {
                    resizeHandle(columns)
                        .offset(x: columns.dividerCenter - FileBlameColumns.hitWidth / 2)
                }
            }
            .defaultScrollAnchor(.topLeading, for: .alignment)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.visibleRect.maxY >= scroll.contentSize.height - 1 && scroll.visibleRect.minY > 0
            } action: { _, value in
                atEnd = value
            }
            .onChange(of: wrapsLines) {
                if atEnd { position.scrollTo(edge: .bottom) }
            }
        }
    }

    private func header(_ columns: FileBlameColumns) -> some View {
        HStack(spacing: FileBlameColumns.gap) {
            Text(lang.t("行号", "Line")).frame(width: FileBlameColumns.numberWidth, alignment: .trailing)
            Text(lang.t("提交", "Commit")).frame(width: FileBlameColumns.hashWidth, alignment: .leading)
            Text(lang.t("作者", "Author")).frame(width: columns.authorWidth, alignment: .leading)
            Text(lang.t("代码", "Code"))
                .padding(.leading, FileBlameColumns.dividerGap - FileBlameColumns.gap)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func row(_ line: FileBlameLine, columns: FileBlameColumns) -> some View {
        let author = line.hash == nil ? lang.t("未提交", "Uncommitted") : line.author
        return HStack(alignment: .firstTextBaseline, spacing: FileBlameColumns.gap) {
            Text(verbatim: "\(line.number)")
                .frame(width: FileBlameColumns.numberWidth, alignment: .trailing)
                .foregroundStyle(.secondary)
            Text(verbatim: line.hash.map { String($0.prefix(8)) } ?? "—")
                .frame(width: FileBlameColumns.hashWidth, alignment: .leading)
                .foregroundStyle(Color.accentColor)
                .help(line.hash ?? lang.t("未提交", "Uncommitted"))
            Text(verbatim: author)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .frame(width: columns.authorWidth, alignment: .leading)
                .help(author)
            code(line, columns: columns)
                .padding(.leading, FileBlameColumns.dividerGap - FileBlameColumns.gap)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 4)
        .frame(minHeight: 23, alignment: .leading)
        .textSelection(.enabled)
    }

    private func code(_ line: FileBlameLine, columns: FileBlameColumns) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if line.isTruncated {
                Text(lang.t("已截断", "Truncated"))
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                    .fixedSize()
                    .help(lang.t("每行最多预览 2 KiB。", "Preview limited to 2 KiB per line."))
            }
            // Preserve the exact preview for copying. Only layout inserts line breaks.
            Text(verbatim: line.code)
                .lineLimit(wrapsLines ? nil : 1)
                .fixedSize(horizontal: !wrapsLines, vertical: true)
        }
        .frame(width: wrapsLines ? columns.codeWidth : nil, alignment: .leading)
        // Measure just the bounded code previews of realized rows. Changing the author
        // width can then shrink the scroll range as well as expand it.
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.up) } action: { width in
            if !wrapsLines, width > widestCode { widestCode = width }
        }
    }

    private func resizeHandle(_ columns: FileBlameColumns) -> some View {
        HorizontalResizeHandle(
            onDrag: { dragWidth = columns.resized(by: $0) },
            onEnd: { delta in
                preferredWidth = columns.resized(by: delta)
                dragWidth = nil
            },
            onReset: {
                preferredWidth = FileBlameColumns.defaultAuthorWidth
                dragWidth = nil
            }
        )
        .frame(width: FileBlameColumns.hitWidth)
        .frame(maxHeight: .infinity)
        .background {
            Rectangle()
                .fill(hovering || dragWidth != nil ? Color.blue.opacity(0.55) : Color(nsColor: .separatorColor))
                .frame(width: 1)
        }
        .onHover { hovering = $0 }
        .help(lang.t("拖动调整作者列宽，双击复原", "Drag to resize the author column. Double-click to reset."))
        .accessibilityElement()
        .accessibilityLabel(lang.t("作者列宽", "Author column width"))
        .accessibilityValue("\(Int(columns.authorWidth)) pt")
        .accessibilityAdjustableAction { direction in
            preferredWidth = columns.resized(by: direction == .increment ? 10 : -10)
        }
        .accessibilityAction(named: Text(lang.t("恢复默认宽度", "Reset Width"))) {
            preferredWidth = FileBlameColumns.defaultAuthorWidth
        }
    }
}
