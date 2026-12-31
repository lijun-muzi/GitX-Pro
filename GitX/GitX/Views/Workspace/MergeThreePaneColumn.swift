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

final class MergePaneTextView: NSTextView {
    var localUndo: UndoManager?
    override var undoManager: UndoManager? { localUndo ?? super.undoManager }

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
        let crossedBoundary: Bool
    }

    static let lineHeight: CGFloat = 18
    static let inset: CGFloat = 9
    let role: Role
    let scroll = NSScrollView()
    let textView = MergePaneTextView(frame: .zero)
    private(set) var marks: [Mark] = []
    private(set) var lines = MergeLineMap("")
    private var buttons: [Int: NSButton] = [:]
    private var activeID: Int?
    private var lang: AppLanguage = .zhHans
    private var canReview = true
    private var attributes: [NSAttributedString.Key: Any] = [:]
    private var lastY: CGFloat = 0
    var onChoice: ((Int) -> Void)?
    var onVerticalScroll: (() -> Void)?
    override var isFlipped: Bool { true }

    private var numberWidth: CGFloat { max(31, CGFloat(String(lines.starts.count).count * 7 + 13)) }
    private var actionWidth: CGFloat { 26 }
    private var numberOrigin: CGFloat { role == .ours ? 0 : actionWidth }
    private var actionOrigin: CGFloat { role == .ours ? bounds.width - actionWidth : 0 }
    var scrollY: CGFloat { scroll.contentView.bounds.minY }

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
        scroll.documentView = textView
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    func load(_ text: String) {
        lines = MergeLineMap(text)
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        textView.typingAttributes = attributes
        needsLayout = true
    }

    func apply(_ range: NSRange, replacement: String, alreadyInStorage: Bool) {
        let oldWidth = numberWidth
        lines.replace(range, with: replacement)
        if !alreadyInStorage {
            let value = NSAttributedString(string: replacement, attributes: attributes)
            textView.textStorage?.replaceCharacters(in: range, with: value)
        }
        if oldWidth != numberWidth || textView.minSize.height != documentHeight { needsLayout = true }
    }

    func present(_ draft: MergeDraft, ranges: [Int: NSRange]?, lang: AppLanguage, enabled: Bool) {
        activeID = draft.activeBlockID
        self.lang = lang
        canReview = enabled
        if role == .result { textView.isEditable = enabled }
        let label: String
        switch role {
        case .ours: label = lang.t("左侧版本，只读", "Left version, read only")
        case .result: label = lang.t("合并结果，可编辑", "Merge result, editable")
        case .theirs: label = lang.t("右侧版本，只读", "Right version, read only")
        }
        textView.setAccessibilityLabel(label)
        marks = draft.anchors.compactMap { anchor in
            guard let range = role == .result ? anchor.range : ranges?[anchor.id],
                  range.location != NSNotFound else { return nil }
            let first = lines.row(at: range.location)
            let last = lines.row(at: max(range.location, NSMaxRange(range) - 1))
            return Mark(id: anchor.id, row: first, lastRow: last, empty: range.length == 0,
                        resolution: anchor.resolution, crossedBoundary: anchor.crossedBoundary)
        }
        updateButtons()
        needsDisplay = true
    }

    private var documentHeight: CGFloat {
        max(scroll.contentSize.height, CGFloat(lines.starts.count) * Self.lineHeight + Self.inset * 2)
    }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: numberOrigin + numberWidth, y: 0,
                              width: max(1, bounds.width - numberWidth - actionWidth), height: bounds.height)
        let minimum = NSSize(width: scroll.contentSize.width, height: documentHeight)
        if textView.minSize != minimum { textView.minSize = minimum }
        let size = NSSize(width: max(minimum.width, textView.frame.width), height: minimum.height)
        if textView.frame.size != size { textView.setFrameSize(size) }
        updateButtons()
    }

    func scrollVertically(to offset: CGFloat) {
        let clip = scroll.contentView
        let target = min(max(0, offset.rounded()), max(0, textView.frame.height - clip.bounds.height))
        guard abs(target - scrollY) > 0.25 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        scroll.reflectScrolledClipView(clip)
    }

    @objc private func scrolled() {
        guard lastY != scrollY else { return }
        lastY = scrollY
        needsDisplay = true
        updateButtons()
        onVerticalScroll?()
    }

    func y(for row: Int) -> CGFloat { Self.inset + CGFloat(row) * Self.lineHeight }

    func id(at offset: Int) -> Int? {
        let row = lines.row(at: offset)
        return marks.first { $0.row <= row && $0.lastRow >= row }?.id
    }

    private func updateButtons() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        var visible: [Int: Mark] = [:]
        for mark in marks {
            let top = y(for: mark.row) - scrollY
            guard top + Self.lineHeight > 0, top < bounds.height else { continue }
            // Consecutive deletions can share one insertion point. Navigation
            // brings the active choice to the front, without overlapping controls.
            if visible[mark.row] == nil || activeID == mark.id { visible[mark.row] = mark }
        }
        let ids = Set(visible.values.map(\.id))
        for id in buttons.keys where !ids.contains(id) { buttons.removeValue(forKey: id)?.removeFromSuperview() }
        for mark in visible.values {
            let button: NSButton
            if let reused = buttons[mark.id] {
                button = reused
            } else {
                button = NSButton(title: "", target: self, action: #selector(choose(_:)))
                button.tag = mark.id
                button.isBordered = false
                button.bezelStyle = .inline
                button.imagePosition = .imageOnly
                button.imageScaling = .scaleProportionallyDown
                button.setButtonType(.momentaryPushIn)
                button.focusRingType = .exterior
                addSubview(button)
                buttons[mark.id] = button
            }
            button.frame = NSRect(x: actionOrigin + 1, y: y(for: mark.row) - scrollY,
                                  width: actionWidth - 2, height: Self.lineHeight)
            let title: String
            let symbol: String
            switch role {
            case .ours:
                title = lang.t("第 \(mark.id) 段，采用左侧", "Conflict \(mark.id), accept left")
                symbol = "chevron.right.2"
            case .theirs:
                title = lang.t("第 \(mark.id) 段，采用右侧", "Conflict \(mark.id), accept right")
                symbol = "chevron.left.2"
            case .result:
                title = mark.resolution == .pending
                    ? lang.t("确认第 \(mark.id) 段的结果", "Confirm conflict \(mark.id)")
                    : lang.t("第 \(mark.id) 段已解决", "Conflict \(mark.id) resolved")
                symbol = mark.resolution == .pending ? "checkmark.circle" : "checkmark.circle.fill"
            }
            button.isEnabled = canReview && (role == .result ? mark.resolution == .pending : !mark.crossedBoundary)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            button.contentTintColor = tint(mark)
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
    }

    @objc private func choose(_ sender: NSButton) { onChoice?(sender.tag) }

    private func tint(_ mark: Mark) -> NSColor {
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
            let top = y(for: mark.row) - scrollY
            let height = CGFloat(mark.lastRow - mark.row + 1) * Self.lineHeight
            guard top + height >= dirtyRect.minY, top <= dirtyRect.maxY else { continue }
            let color = tint(mark)
            let active = mark.id == activeID
            let selected = (role == .ours && mark.resolution == .ours)
                || (role == .theirs && mark.resolution == .theirs) || mark.resolution == .both
            color.withAlphaComponent(active ? 0.15 : 0.09).setFill()
            NSRect(x: 0, y: top, width: bounds.width, height: mark.empty ? 2 : height).fill()
            color.withAlphaComponent(selected ? 0.24 : 0.11).setFill()
            NSRect(x: actionOrigin, y: top, width: actionWidth, height: Self.lineHeight).fill()
            if active || selected {
                color.withAlphaComponent(0.85).setFill()
                NSRect(x: role == .ours ? bounds.maxX - 2 : 0, y: top, width: 2, height: height).fill()
            }
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let numbers: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let first = max(0, Int((dirtyRect.minY + scrollY - Self.inset) / Self.lineHeight))
        let end = min(lines.starts.count, Int((dirtyRect.maxY + scrollY - Self.inset) / Self.lineHeight) + 1)
        if first < end {
            for row in first..<end {
                let label = String(row + 1) as NSString
                let size = label.size(withAttributes: numbers)
                label.draw(at: NSPoint(x: numberOrigin + numberWidth - size.width - 7,
                                       y: y(for: row) - scrollY + (Self.lineHeight - size.height) / 2),
                           withAttributes: numbers)
            }
        }
        NSColor.separatorColor.setFill()
        NSRect(x: numberOrigin + numberWidth - 1, y: 0, width: 1, height: bounds.height).fill()
        if role != .ours { NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill() }
    }
}
