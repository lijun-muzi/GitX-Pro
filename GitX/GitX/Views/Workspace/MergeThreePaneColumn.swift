import AppKit

/// UTF-16 line starts shared by the gutter and the conflict overlays. Only scan
/// the inserted substring on an edit, even when the surrounding file is large.
struct MergeLineMap {
    private(set) var starts: [Int] = [0]

    init(_ text: String) {
        replace(NSRange(location: 0, length: 0), with: text)
    }

    func row(at offset: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    mutating func replace(_ range: NSRange, with value: String) {
        let begin = row(at: range.location) + 1
        let end = row(at: NSMaxRange(range)) + 1
        let delta = value.utf16.count - range.length
        if delta != 0 {
            for i in end..<starts.count { starts[i] += delta }
        }
        var added: [Int] = []
        for (offset, unit) in value.utf16.enumerated() where unit == 10 {
            added.append(range.location + offset + 1)
        }
        if begin != end || !added.isEmpty { starts.replaceSubrange(begin..<end, with: added) }
    }
}

/// Virtual rows participate in layout only. The text storage, UTF-16 offsets,
/// copy/paste and undo all continue to use the original characters.
struct MergePanePadding: Equatable {
    struct Gap: Equatable {
        var row: Int
        var height: Int
        var cumulative: Int
    }

    private(set) var gaps: [Gap] = []
    var total: Int { gaps.last?.cumulative ?? 0 }

    mutating func pad(before row: Int, from visualRow: Int, to displayRow: Int) {
        let extra = displayRow - visualRow - total
        guard extra > 0 else { return }
        if gaps.last?.row == row {
            gaps[gaps.count - 1].height += extra
            gaps[gaps.count - 1].cumulative += extra
        } else {
            gaps.append(Gap(row: row, height: extra, cumulative: total + extra))
        }
    }

    func displayRow(for row: Int) -> Int {
        var low = 0, high = gaps.count
        while low < high {
            let mid = (low + high) / 2
            if gaps[mid].row <= row { low = mid + 1 } else { high = mid }
        }
        return row + (low > 0 ? gaps[low - 1].cumulative : 0)
    }

    func extra(at row: Int) -> Int { displayRow(for: row) - row }

    // TextKit moves the unedited suffix with its existing paragraph spacing.
    // Move its row keys too, instead of invalidating every subsequent gap.
    mutating func shift(after first: Int, through last: Int, by delta: Int) {
        guard delta != 0 else { return }
        var moved = MergePanePadding()
        for gap in gaps where gap.row <= first || gap.row > last {
            let row = gap.row <= first ? gap.row : gap.row + delta
            moved.pad(before: row, from: 0, to: moved.total + gap.height)
        }
        self = moved
    }
}

final class MergeParagraphSpacing: NSObject, NSLayoutManagerDelegate {
    var before: [Int: CGFloat] = [:]

    func layoutManager(_ manager: NSLayoutManager, paragraphSpacingBeforeGlyphAt index: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        guard !before.isEmpty else { return 0 }
        return before[manager.characterIndexForGlyph(at: index)] ?? 0
    }
}

final class MergePaneTextView: NSTextView {
    var localUndo: UndoManager?
    override var undoManager: UndoManager? { localUndo ?? super.undoManager }
    private(set) var composing = false
    var onCompositionEnded: (() -> Void)?

    // Text storage can change before hasMarkedText() is set, and insertText
    // can call unmarkText before replacing the provisional characters.
    private func compose(_ operation: () -> Void) {
        let nested = composing
        composing = true
        operation()
        composing = nested
        if !nested && !hasMarkedText() { onCompositionEnded?() }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        compose { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard hasMarkedText() else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        compose { super.insertText(string, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        compose { super.unmarkText() }
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        // NSTextView registers an independent text-only undo here when a
        // manager is exposed, even with allowsUndo off. Only the storage
        // delegate knows how to undo both the text and the review state.
        let history = localUndo
        localUndo = nil
        defer { localUndo = history }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var caret = rect
        if caret.height > MergeThreePaneColumn.lineHeight {
            caret.origin.y = caret.maxY - MergeThreePaneColumn.lineHeight
            caret.size.height = MergeThreePaneColumn.lineHeight
        }
        super.drawInsertionPoint(in: caret, color: color, turnedOn: flag)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if let history = localUndo, isEditable, !hasMarkedText(),
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            if modifiers == [.command] { history.undo(); return true }
            if modifiers == [.shift, .command] { history.redo(); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The text scrolls horizontally inside this view. Line numbers and action
/// buttons live outside the clip view so they remain accessible on long lines.
final class MergeThreePaneColumn: NSView {
    enum Role { case ours, result, theirs }

    struct Mark {
        let id: Int
        let row: Int
        let lastRow: Int
        let empty: Bool
        let resolution: MergeDraft.Resolution
        let adopted: Bool
        let crossedBoundary: Bool
        var displayRow: Int
        var rawRow: Int
        var height: Int
        var endRow: Int { empty ? row : lastRow + 1 }
    }

    struct Geometry {
        var marks: [Mark]
        let rowCount: Int
        let logicalCount: Int
    }

    static let lineHeight: CGFloat = 18
    static let inset: CGFloat = 9
    let role: Role
    let scroll = NSScrollView()
    // Start in TextKit 1. Switching engines on first layoutManager access
    // can clear text marked during the first turn of the event loop.
    let textView = MergePaneTextView(usingTextLayoutManager: false)
    private(set) var marks: [Mark] = []
    private(set) var lines = MergeLineMap("")
    private var buttons: [Int: MergeActionButton] = [:]
    lazy var feedback = MergeBlockFeedback(frame: .zero)
    private var activeID: Int?
    private var lang: AppLanguage = .zhHans
    private var canReview = true
    var inputPending = false {
        didSet {
            if inputPending != oldValue { updateButtons() }
        }
    }
    private var attributes: [NSAttributedString.Key: Any] = [:]
    private(set) var spacing = MergeParagraphSpacing()
    private(set) var padding = MergePanePadding()
    private var invalidSpacing: NSRange?
    private(set) var wrapsLines = false
    private var visualCount = 1
    private var metricsChanged = true
    private struct LineEdit {
        let row: Int
        var last: Int
        let height: Int
    }
    private var editingLine: LineEdit?
    private var pendingLine: LineEdit?
    private var unwrappedX: CGFloat = 0
    private var hiddenCaretOnEntry: Int?
    private var containerWidth: CGFloat = 0
    var rowCount: Int { visualCount }
    var largeDocument: Bool { lines.starts.count > 1_500 || (textView.textStorage?.length ?? 0) > 64 * 1024 }
    var shouldStageResize: Bool { lines.starts.count > 160 || (textView.textStorage?.length ?? 0) > 12 * 1024 }
    var needsStagedUnwrap: Bool { scrollY > Self.lineHeight * 80 || unwrappedX > 0 }
    var wrapWidth: CGFloat { max(1, scroll.contentSize.width - textView.textContainerInset.width * 2) }
    private var lastOrigin: NSPoint = .zero
    private var lastClipWidth: CGFloat = 0
    var onChoice: ((Int) -> Void)?
    var onHover: ((Int, Bool) -> Void)?
    var onScroll: (() -> Void)?
    var onClipResize: (() -> Void)?
    var onVerticalScroll: (() -> Void)?
    override var isFlipped: Bool { true }

    private var numberWidth: CGFloat { max(31, CGFloat(String(lines.starts.count).count * 7 + 13)) }
    private var actionWidth: CGFloat { 26 }
    private var numberOrigin: CGFloat { role == .ours ? 0 : actionWidth }
    private var actionOrigin: CGFloat { role == .ours ? bounds.width - actionWidth : 0 }
    var scrollY: CGFloat { scroll.contentView.bounds.minY }
    var maximumScrollY: CGFloat { max(0, textView.frame.height - scroll.contentView.bounds.height) }

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        clipsToBounds = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.verticalLineScroll = Self.lineHeight
        addSubview(scroll)

        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.maximumLineHeight = Self.lineHeight
        paragraph.minimumLineHeight = Self.lineHeight
        paragraph.tabStops = []
        paragraph.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
        attributes = [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor, .ligature: 0]
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isEditable = role == .result
        textView.isSelectable = true
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.drawsBackground = false
        textView.insertionPointColor = .controlAccentColor
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attributes
        textView.textContainerInset = NSSize(width: 7, height: Self.inset)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.maxSize = NSSize(width: 64_000_000, height: 64_000_000)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = textView.maxSize
        textView.textContainer?.lineFragmentPadding = 0
        textView.layoutManager?.usesFontLeading = false
        textView.layoutManager?.delegate = spacing
        scroll.documentView = textView
        if role == .result { addSubview(feedback) }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    func load(_ text: String) {
        lines = MergeLineMap(text)
        editingLine = nil
        pendingLine = nil
        metricsChanged = true
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        textView.typingAttributes = attributes
        needsLayout = true
    }

    private func fragmentCount(for row: Int) -> Int {
        let first = lines.starts[row]
        let end = row + 1 < lines.starts.count ? lines.starts[row + 1] : textView.textStorage?.length ?? first
        guard end > first else { return 1 }
        return max(1, fragmentRow(at: end - 1) - fragmentRow(at: first) + 1)
    }

    /// Capture the old height *before* NSTextStorage invalidates its glyphs.
    /// Pressing Return, pasting a few lines and undoing them only need the
    /// touched paragraphs measured. Keep a full pass for bulk replacements.
    func willEdit(_ range: NSRange) {
        editingLine = nil
        guard wrapsLines, range.location != NSNotFound, invalidSpacing == nil else { return }
        let row = lines.row(at: range.location)
        let last = lines.row(at: NSMaxRange(range))
        guard last - row < 64 else { return }
        if let pendingLine, pendingLine.row <= row, last <= pendingLine.last {
            editingLine = pendingLine
        } else if !metricsChanged {
            let height = (row...last).reduce(0) { $0 + fragmentCount(for: $1) }
            editingLine = LineEdit(row: row, last: last, height: height)
        }
    }

    func apply(_ original: NSRange, replacement text: String, alreadyInStorage: Bool) {
        var range = original
        var replacement = text
        // Draft anchors own the trailing LF. Replacing it with the very same
        // LF makes TextKit invalidate the next paragraph and lose a wrapped
        // suffix. Keep that separator in storage for programmatic edits.
        if wrapsLines, !alreadyInStorage, range.length > 0, text.utf8.last == 10,
           textView.textStorage?.mutableString.character(at: NSMaxRange(range) - 1) == 10 {
            range.length -= 1
            replacement = String(decoding: text.utf8.dropLast(), as: UTF8.self)
        }
        let oldWidth = numberWidth
        let oldCount = lines.starts.count
        let row = lines.row(at: range.location)
        let last = lines.row(at: NSMaxRange(range))
        if !alreadyInStorage { willEdit(range) }
        lines.replace(range, with: replacement)
        let delta = lines.starts.count - oldCount
        pendingLine = nil
        if var edit = editingLine, edit.row <= row, last <= edit.last, edit.last + delta - edit.row < 64 {
            edit.last += delta
            pendingLine = edit
        }
        editingLine = nil
        metricsChanged = true
        // Offset-only edits move a paragraph with its existing spacing.
        // Rekey it without invalidating unrelated paragraphs.
        if !padding.gaps.isEmpty {
            padding.shift(after: row, through: last, by: delta)
            updateSpacingOffsets()
        }
        if !alreadyInStorage {
            let value = NSAttributedString(string: replacement, attributes: attributes)
            let manager = textView.layoutManager
            let reuseTail = !wrapsLines && oldCount == lines.starts.count && invalidSpacing == nil
                && manager?.firstUnlaidCharacterIndex() == textView.textStorage?.length
            textView.textStorage?.replaceCharacters(in: range, with: value)
            // A partial glyph query immediately after replacement discards
            // TextKit's cached suffix. When the old layout is fully warm, let
            // it rejoin that suffix at the first unchanged paragraph instead.
            if reuseTail, let container = textView.textContainer {
                manager?.ensureLayout(for: container)
            }
        }
        if wrapsLines || oldWidth != numberWidth || textView.minSize.height != documentHeight { needsLayout = true }
    }

    func present(_ draft: MergeDraft, ranges: [Int: NSRange]?, lang: AppLanguage, enabled: Bool) {
        activeID = draft.activeBlockID
        self.lang = lang
        canReview = enabled
        if role == .result { textView.isEditable = enabled }
        let label: String
        switch role {
        case .ours: label = lang.t("左侧版本，只读", "Left version, read only")
        case .result:
            label = textView.isEditable ? lang.t("合并结果，可编辑", "Merge result, editable")
                                        : lang.t("合并结果，只读", "Merge result, read only")
        case .theirs: label = lang.t("右侧版本，只读", "Right version, read only")
        }
        textView.setAccessibilityLabel(label)
        let prior = marks
        marks = draft.anchors.enumerated().compactMap { index, anchor in
            guard let range = role == .result ? anchor.range : ranges?[anchor.id],
                  range.location != NSNotFound else { return nil }
            let first = lines.row(at: range.location)
            let last = lines.row(at: max(range.location, NSMaxRange(range) - 1))
            let empty: Bool
            switch role {
            case .ours: empty = anchor.block.oursLines.isEmpty
            case .theirs: empty = anchor.block.theirsLines.isEmpty
            case .result: empty = !anchor.hasLines
            }
            let adopted = role != .result && (anchor.adopted == .both ||
                anchor.adopted == (role == .ours ? .ours : .theirs))
            let old = index < prior.count ? prior[index] : nil
            if old?.row != first || old?.lastRow != last || old?.empty != empty {
                metricsChanged = true
            }
            return Mark(id: anchor.id, row: first, lastRow: last, empty: empty,
                        resolution: anchor.resolution, adopted: adopted,
                        crossedBoundary: anchor.crossedBoundary, displayRow: old?.displayRow ?? first,
                        rawRow: old?.rawRow ?? first, height: old?.height ?? (empty ? 0 : last - first + 1))
        }
    }

    func spacingOffsets(for plan: MergePanePadding) -> [Int: CGFloat] {
        var before = [Int: CGFloat]()
        for gap in plan.gaps where gap.row < lines.starts.count {
            before[lines.starts[gap.row]] = CGFloat(gap.height) * Self.lineHeight
        }
        return before
    }

    private func updateSpacingOffsets() {
        spacing.before = spacingOffsets(for: padding)
    }

    private func setPadding(_ plan: MergePanePadding) {
        guard padding != plan else { return }
        let previous = spacing.before
        padding = plan
        updateSpacingOffsets()
        let changed = Set(previous.keys).union(spacing.before.keys).filter { previous[$0] != spacing.before[$0] }
        if let first = changed.min(), let last = changed.max() {
            let range = NSRange(location: first, length: last - first + 1)
            invalidSpacing = invalidSpacing.map { NSUnionRange($0, range) } ?? range
        }
        needsLayout = true
    }

    private func invalidateParagraphs() {
        guard let invalidSpacing else { return }
        self.invalidSpacing = nil
        let document = NSRange(location: 0, length: textView.textStorage?.length ?? 0)
        if let range = invalidSpacing.intersection(document), range.length > 0 {
            textView.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
    }

    func align(_ plan: MergePanePadding, starts: [Int]) {
        for index in marks.indices {
            marks[index].displayRow = index < starts.count ? starts[index] : marks[index].rawRow
        }
        setPadding(plan)
        updateButtons()
        needsDisplay = true
    }

    private var documentHeight: CGFloat {
        let count = wrapsLines ? visualCount : lines.starts.count
        return max(scroll.contentSize.height, CGFloat(count + padding.total) * Self.lineHeight + Self.inset * 2)
    }

    func layoutScrollView() {
        scroll.frame = NSRect(x: numberOrigin + numberWidth, y: 0,
                              width: max(1, bounds.width - numberWidth - actionWidth), height: bounds.height)
    }

    /// TextKit's used rect excludes inter-paragraph padding. Query only block
    /// edges and visible line numbers, not every line in a large document.
    private func fragmentRow(at offset: Int, using layout: NSLayoutManager? = nil) -> Int {
        guard let manager = layout ?? textView.layoutManager else { return 0 }
        let glyph = manager.glyphIndexForCharacter(at: offset)
        let y = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY
        return Int((y / Self.lineHeight).rounded())
    }

    func displayRow(for row: Int) -> Int {
        guard wrapsLines else { return padding.displayRow(for: row) }
        let offset = lines.starts[row]
        guard offset < (textView.textStorage?.length ?? 0) else { return visualCount - 1 + padding.extra(at: row) }
        return fragmentRow(at: offset)
    }

    struct Viewport {
        let offset: Int
        let screenY: CGFloat
        let followCaret: Bool
    }

    private func insertionPoint(at offset: Int, length: Int) -> NSPoint {
        let origin = textView.textContainerOrigin
        guard let manager = textView.layoutManager, length > 0 else { return origin }
        if offset == length, lines.starts.last == length {
            return NSPoint(x: origin.x, y: y(for: displayRow(for: lines.starts.count - 1)))
        }
        let glyph = manager.glyphIndexForCharacter(at: min(offset, length - 1))
        let box = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = offset == length ? box.maxX : manager.location(forGlyphAt: glyph).x
        return NSPoint(x: origin.x + x, y: origin.y + box.minY)
    }

    func viewport() -> Viewport? {
        guard let manager = textView.layoutManager, let container = textView.textContainer,
              let length = textView.textStorage?.length, length > 0 else { return nil }
        let selection = textView.selectedRange()
        let caret = min(selection.location, length)
        let point = insertionPoint(at: caret, length: length)
        let clip = scroll.contentView.bounds
        let visible = clip.contains(point) && point.y + Self.lineHeight <= clip.maxY
        if !wrapsLines { hiddenCaretOnEntry = visible ? nil : caret }
        if visible && hiddenCaretOnEntry != caret {
            return Viewport(offset: caret, screenY: point.y - scrollY, followCaret: selection.length == 0)
        }
        let sample = NSPoint(x: clip.minX, y: scrollY + bounds.height * 0.25)
        let glyph = manager.glyphIndex(for: sample, in: container)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let offset = manager.characterIndexForGlyph(at: glyph)
        return Viewport(offset: offset, screenY: y(for: fragmentRow(at: offset)) - scrollY, followCaret: false)
    }

    func restore(_ position: Viewport) {
        guard let length = textView.textStorage?.length, position.offset <= length else { return }
        let point = insertionPoint(at: position.offset, length: length)
        scrollVertically(to: point.y - position.screenY)
        guard !wrapsLines, position.followCaret else { return }
        revealHorizontally(point)
    }

    private func revealHorizontally(_ point: NSPoint) {
        // A horizontal reader offset wins unless the insertion point was
        // actually visible before unwrapping and would now be clipped.
        let clip = scroll.contentView
        guard point.x < clip.bounds.minX || point.x + 2 > clip.bounds.maxX else { return }
        let x = point.x < clip.bounds.minX ? point.x - 8 : point.x + 8 - clip.bounds.width
        clip.scroll(to: NSPoint(x: max(0, min(x, textView.frame.width - clip.bounds.width)), y: scrollY))
        scroll.reflectScrolledClipView(clip)
    }

    private func setWrapping(_ wrap: Bool) {
        guard wrap != wrapsLines else { return }
        if wrap { unwrappedX = scroll.contentView.bounds.minX }
        wrapsLines = wrap
        scroll.hasHorizontalScroller = !wrap
        textView.isHorizontallyResizable = !wrap
    }

    func didReflow(spacing: MergeParagraphSpacing, padding: MergePanePadding, wrapping wrap: Bool) {
        self.spacing = spacing
        self.padding = padding
        invalidSpacing = nil
        setWrapping(wrap)
        if !wrap, let manager = textView.layoutManager, let container = textView.textContainer {
            let width = ceil(manager.usedRect(for: container).maxX) + textView.textContainerInset.width * 2
            textView.setFrameSize(NSSize(width: max(scroll.contentSize.width, width), height: textView.frame.height))
        }
        containerWidth = textView.textContainer?.containerSize.width ?? 0
        metricsChanged = true
        pendingLine = nil
        textView.needsDisplay = true
        needsLayout = true
    }

    func prepare(wrapping wrap: Bool, deferWidth: Bool = false) {
        layoutScrollView()
        let changed = wrap != wrapsLines
        setWrapping(wrap)
        // Do not speculatively typeset an entire unwrapped file in parallel
        // with its replacement. Visible text still lays out on demand.
        if let manager = textView.layoutManager, manager.backgroundLayoutEnabled == deferWidth {
            manager.backgroundLayoutEnabled = !deferWidth
        }
        let width = wrap ? (deferWidth ? containerWidth : wrapWidth) : textView.maxSize.width
        if changed || width != containerWidth {
            pendingLine = nil
            containerWidth = width
            textView.textContainer?.containerSize = NSSize(width: width, height: textView.maxSize.height)
            metricsChanged = true
            needsLayout = true
        }
        guard metricsChanged else { return }
        metricsChanged = false
        invalidateParagraphs()
        if wrap, let edit = pendingLine {
            pendingLine = nil
            let delta = (edit.row...edit.last).reduce(0) { $0 + fragmentCount(for: $1) } - edit.height
            visualCount += delta
            for i in marks.indices {
                let mark = marks[i]
                if mark.row > edit.last {
                    marks[i].rawRow += delta
                } else if mark.lastRow >= edit.row - 1 {
                    // Deleting the final line of a conflict moves its end
                    // to the previous paragraph, just outside the edit.
                    if mark.row >= edit.row {
                        marks[i].rawRow = displayRow(for: mark.row) - padding.extra(at: mark.row)
                    }
                    if mark.empty {
                        marks[i].height = 0
                    } else {
                        let end = mark.lastRow > edit.last ? mark.rawRow + mark.height + delta :
                            displayRow(for: mark.lastRow) - padding.extra(at: mark.lastRow) + fragmentCount(for: mark.lastRow)
                        marks[i].height = max(1, end - marks[i].rawRow)
                    }
                }
            }
            needsLayout = true
            return
        }
        let result = measure(using: wrap ? textView.layoutManager : nil)
        marks = result.marks
        visualCount = result.rowCount
        needsLayout = true
    }

    var geometry: Geometry { Geometry(marks: marks, rowCount: visualCount, logicalCount: lines.starts.count) }

    // The same calculation serves both the live column and an already
    // typeset candidate. Only the live column owns selection and editing.
    func measure(using manager: NSLayoutManager?) -> Geometry {
        let length = textView.textStorage?.length ?? 0
        var count = lines.starts.count
        if let manager, length > 0 {
            let trailingLF = lines.starts.last == length
            let last = lines.starts.count - (trailingLF ? 2 : 1)
            count = fragmentRow(at: length - 1, using: manager) + (trailingLF ? 2 : 1) - padding.extra(at: last)
        }
        var result = Geometry(marks: marks, rowCount: count, logicalCount: lines.starts.count)
        for (i, mark) in marks.enumerated() {
            result.marks[i].rawRow = mark.row
            result.marks[i].height = mark.empty ? 0 : mark.lastRow - mark.row + 1
            guard let manager else { continue }
            let start = lines.starts[mark.row]
            let first = start < length ? fragmentRow(at: start, using: manager) - padding.extra(at: mark.row) : count - 1
            result.marks[i].rawRow = first
            guard !mark.empty, lines.starts[mark.lastRow] < length else { continue }
            let end = mark.endRow < lines.starts.count ? lines.starts[mark.endRow] : length
            let last = fragmentRow(at: end - 1, using: manager) - padding.extra(at: mark.lastRow)
            result.marks[i].height = max(1, last - first + 1)
        }
        return result
    }

    override func layout() {
        super.layout()
        invalidateParagraphs()
        layoutScrollView()
        let minimum = NSSize(width: scroll.contentSize.width, height: documentHeight)
        if textView.minSize != minimum { textView.minSize = minimum }
        if !wrapsLines && unwrappedX > 0, let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: container)
        }
        // While a narrower width is being typeset, the old layout and its
        // gutter stay active. Keep its right edge reachable, including the
        // insertion point while continued typing supersedes a pending layout.
        let narrowing = wrapsLines && containerWidth > wrapWidth
        let width = wrapsLines ? max(minimum.width, containerWidth + textView.textContainerInset.width * 2)
                               : max(minimum.width, textView.frame.width)
        let size = NSSize(width: width, height: minimum.height)
        if textView.frame.size != size { textView.setFrameSize(size) }
        if narrowing {
            let selection = textView.selectedRange()
            if role == .result, selection.length == 0, let length = textView.textStorage?.length,
               selection.location <= length {
                let point = insertionPoint(at: selection.location, length: length)
                if point.y >= scrollY && point.y < scroll.contentView.bounds.maxY { revealHorizontally(point) }
            }
        } else if wrapsLines && scroll.contentView.bounds.minX != 0 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scrollY))
        } else if !wrapsLines && unwrappedX > 0 {
            scroll.contentView.scroll(to: NSPoint(x: min(unwrappedX, width - minimum.width), y: scrollY))
            unwrappedX = 0
        }
        updateButtons()
    }

    func scrollVertically(to offset: CGFloat) {
        let clip = scroll.contentView
        let target = min(max(0, offset.rounded()), maximumScrollY)
        guard abs(target - scrollY) > 0.25 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        scroll.reflectScrolledClipView(clip)
    }

    @objc private func scrolled() {
        if lastClipWidth != scroll.contentView.bounds.width {
            lastClipWidth = scroll.contentView.bounds.width
            onClipResize?()
        }
        let origin = scroll.contentView.bounds.origin
        guard origin != lastOrigin else { return }
        let vertical = lastOrigin.y != origin.y
        lastOrigin = origin
        onScroll?()
        guard vertical else { return }
        needsDisplay = true
        updateButtons()
        onVerticalScroll?()
    }

    func y(for row: Int) -> CGFloat { Self.inset + CGFloat(row) * Self.lineHeight }

    func id(at offset: Int) -> Int? {
        let row = lines.row(at: offset)
        return marks.first { $0.row <= row && $0.lastRow >= row }?.id
    }

    func resetButtons() {
        buttons.values.forEach { $0.resetInteraction() }
    }

    func showTarget(id: Int, source: MergeDraft.Resolution, preview: Bool, change: NSRange? = nil) {
        guard role == .result, let mark = marks.first(where: { $0.id == id }) else { return }
        let top = y(for: mark.displayRow) - scrollY
        let rect = NSRect(x: actionWidth, y: top, width: max(0, bounds.width - actionWidth),
                          height: CGFloat(max(1, mark.height)) * Self.lineHeight).intersection(bounds)
        var fragments: [NSRect] = []
        if !rect.isEmpty, let change, NSMaxRange(change) <= (textView.textStorage?.length ?? 0),
           let manager = textView.layoutManager, let container = textView.textContainer {
            guard manager.firstUnlaidCharacterIndex() >= NSMaxRange(change) ||
                  (!largeDocument && lines.starts.count <= 128) else {
                feedback.show(id: id, source: source, in: rect, preview: preview, fragments: [])
                return
            }
            let glyphs = manager.glyphRange(forCharacterRange: change, actualCharacterRange: nil)
            let origin = textView.textContainerOrigin
            manager.enumerateEnclosingRects(forGlyphRange: glyphs,
                                            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                            in: container) { [self] box, stop in
                let local = textView.convert(box.offsetBy(dx: origin.x, dy: origin.y), to: self)
                let visible = local.insetBy(dx: -1, dy: 0).intersection(scroll.frame).intersection(rect)
                if !visible.isEmpty { fragments.append(visible) }
                if fragments.count == 6 { stop.pointee = true }
            }
        }
        feedback.show(id: id, source: source, in: rect, preview: preview, fragments: fragments)
    }

    private func updateButtons() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        var visible: [Int: Mark] = [:]
        for mark in marks {
            let top = y(for: mark.displayRow) - scrollY
            guard top + Self.lineHeight > 0, top < bounds.height else { continue }
            // Consecutive deletions can share one insertion point. Navigation
            // brings the active choice to the front, without overlapping controls.
            if visible[mark.displayRow] == nil || activeID == mark.id { visible[mark.displayRow] = mark }
        }
        let ids = Set(visible.values.map(\.id))
        for id in buttons.keys where !ids.contains(id) {
            let button = buttons.removeValue(forKey: id)
            button?.resetInteraction()
            button?.removeFromSuperview()
        }
        for mark in visible.values {
            let button: MergeActionButton
            if let reused = buttons[mark.id] {
                button = reused
            } else {
                button = MergeActionButton(direction: role == .ours ? 1 : role == .theirs ? -1 : 0)
                button.target = self
                button.action = #selector(choose(_:))
                button.tag = mark.id
                button.onHover = { [weak self, id = mark.id] entered in self?.onHover?(id, entered) }
                addSubview(button)
                buttons[mark.id] = button
            }
            // The adjacent split handle owns 4 pt on either side of the line.
            button.frame = NSRect(x: actionOrigin + 4, y: y(for: mark.displayRow) - scrollY,
                                  width: actionWidth - 8, height: Self.lineHeight)
            let title: String
            let symbol: String
            switch role {
            case .ours:
                title = mark.resolution == .ours
                    ? lang.t("已采用左侧 · 定位第 \(mark.id) 段", "Left accepted · Go to conflict \(mark.id)")
                    : lang.t("第 \(mark.id) 段，采用左侧", "Conflict \(mark.id), accept left")
                symbol = "chevron.right.2"
            case .theirs:
                title = mark.resolution == .theirs
                    ? lang.t("已采用右侧 · 定位第 \(mark.id) 段", "Right accepted · Go to conflict \(mark.id)")
                    : lang.t("第 \(mark.id) 段，采用右侧", "Conflict \(mark.id), accept right")
                symbol = "chevron.left.2"
            case .result:
                title = mark.resolution == .pending
                    ? lang.t("确认第 \(mark.id) 段的结果", "Confirm conflict \(mark.id)")
                    : lang.t("第 \(mark.id) 段已解决", "Conflict \(mark.id) resolved")
                symbol = mark.resolution == .pending ? "circle.dashed" : "checkmark.circle.fill"
            }
            let enabled = canReview && !inputPending &&
                (role == .result ? mark.resolution == .pending : !mark.crossedBoundary)
            button.configure(symbol: symbol, tint: tint(mark), label: title, enabled: enabled)
        }
    }

    @objc private func choose(_ sender: NSButton) { onChoice?(sender.tag) }

    private func tint(_ mark: Mark) -> NSColor {
        if mark.adopted { return .secondaryLabelColor }
        switch role {
        case .ours: return .systemBlue
        case .theirs: return .systemPurple
        case .result: return mark.resolution == .pending ? .systemOrange : .systemGreen
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dirtyRect = dirtyRect.intersection(bounds)
        guard !dirtyRect.isEmpty else { return }
        (role == .result ? NSColor.textBackgroundColor : NSColor.controlBackgroundColor).setFill()
        dirtyRect.fill()
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        NSRect(x: numberOrigin, y: 0, width: numberWidth, height: bounds.height).fill()
        for mark in marks {
            let top = y(for: mark.displayRow) - scrollY
            let height = CGFloat(max(1, mark.height)) * Self.lineHeight
            guard top + height >= dirtyRect.minY, top <= dirtyRect.maxY else { continue }
            let color = tint(mark)
            let active = mark.id == activeID
            let neutralAlpha: CGFloat = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.14 : 0.08
            let fill = mark.adopted ? NSColor.labelColor.withAlphaComponent(neutralAlpha)
                : color.withAlphaComponent(active ? 0.15 : 0.09)
            fill.setFill()
            NSRect(x: 0, y: top, width: bounds.width, height: mark.empty ? 2 : height).fill()
            color.withAlphaComponent(mark.adopted ? 0.08 : 0.11).setFill()
            NSRect(x: actionOrigin, y: top, width: actionWidth, height: Self.lineHeight).fill()
            if active || mark.adopted {
                color.withAlphaComponent(mark.adopted ? 0.32 : 0.85).setFill()
                NSRect(x: role == .ours ? bounds.maxX - 2 : 0, y: top, width: 2, height: height).fill()
            }
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let numbers: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let firstVisible = max(0, Int((dirtyRect.minY + scrollY - Self.inset) / Self.lineHeight))
        var low = 0
        if wrapsLines, let manager = textView.layoutManager, let container = textView.textContainer {
            // Never probe the document midpoint to draw a gutter at the top.
            let point = NSPoint(x: 0, y: CGFloat(firstVisible) * Self.lineHeight)
            let glyph = manager.glyphIndex(for: point, in: container)
            if glyph < manager.numberOfGlyphs {
                low = max(0, lines.row(at: manager.characterIndexForGlyph(at: glyph)) - 1)
            } else {
                low = lines.starts.count - 1
            }
        } else {
            var high = lines.starts.count
            while low < high {
                let mid = (low + high) / 2
                if displayRow(for: mid) < firstVisible { low = mid + 1 } else { high = mid }
            }
        }
        for row in low..<lines.starts.count {
            let top = y(for: displayRow(for: row)) - scrollY
            if top >= dirtyRect.maxY { break }
            let label = String(row + 1) as NSString
            let size = label.size(withAttributes: numbers)
            label.draw(at: NSPoint(x: numberOrigin + numberWidth - size.width - 7,
                                   y: top + (Self.lineHeight - size.height) / 2),
                       withAttributes: numbers)
        }
        NSColor.separatorColor.setFill()
        NSRect(x: numberOrigin + numberWidth - 1, y: 0, width: 1, height: bounds.height).fill()
        if role != .ours { NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill() }
    }
}
