import AppKit
import SwiftUI

/// AppKit owns the selection, marked text and two-dimensional scroll positions.
/// The binding only carries document state; SwiftUI updates never reset the caret.
final class MergeThreePaneHost: NSView, NSTextViewDelegate, NSTextStorageDelegate {
    let left = MergeThreePaneColumn(role: .ours)
    let center = MergeThreePaneColumn(role: .result)
    let right = MergeThreePaneColumn(role: .theirs)
    private var columns: [MergeThreePaneColumn] { [left, center, right] }
    private let snapshot: MergeReviewSnapshot
    private let documentID: UUID
    private var binding: Binding<MergeDraft>
    private var lang: AppLanguage
    private var enabled: Bool
    private var split: MergePaneSplit
    private var wrapsLines: Bool
    private var lastWidths: [CGFloat] = []
    private var lastClipWidths: [CGFloat] = []
    private var measuredWidths: [CGFloat] = []
    private var resizeTask: Task<Void, Never>?
    private struct Composition {
        var original: NSRange
        var delta = 0
        var current: NSRange { NSRange(location: original.location, length: original.length + delta) }

        mutating func include(_ edit: NSRange, change: Int) {
            let union = NSUnionRange(current, edit)
            original = NSRange(location: union.location, length: union.length - delta)
            delta += change
        }
    }
    private var composition: Composition?
    private var composing: Bool {
        composition != nil || center.textView.composing || center.textView.hasMarkedText()
    }
    private var applying = false
    private var syncing = false
    private var detached = false
    private var locateOnLayout = true
    private var revision: Int
    private var navigation: Int
    private var activeID: Int?
    private let history = UndoManager()
    private let status = NSTextField(labelWithString: "")
    private var blockStatus = ""
    private let confirm = NSButton()
    private let both = NSButton()
    private let rule = NSBox()
    private let barHeight: CGFloat = 36

    override var isFlipped: Bool { true }

    init(snapshot: MergeReviewSnapshot, draft: Binding<MergeDraft>, lang: AppLanguage, enabled: Bool,
         split: MergePaneSplit = .init(), wrapsLines: Bool = false) {
        self.snapshot = snapshot
        self.binding = draft
        self.lang = lang
        self.enabled = enabled
        self.split = split
        self.wrapsLines = wrapsLines
        let value = draft.wrappedValue
        documentID = value.documentID
        revision = value.revision
        navigation = value.navigationRevision
        super.init(frame: .zero)
        for column in columns {
            addSubview(column)
            column.onVerticalScroll = { [weak self, weak column] in
                if let column { self?.synchronize(from: column) }
            }
            column.onScroll = { [weak self] in self?.clearFeedback() }
            column.onClipResize = { [weak self] in
                guard let self, !self.syncing, self.wrapsLines, !self.detached else { return }
                self.needsLayout = true
            }
            let source: MergeDraft.Resolution = column === left ? .ours : column === right ? .theirs : .manual
            column.onHover = { [weak self] id, entered in
                self?.hover(id: id, source: source, entered: entered)
            }
        }
        left.onChoice = { [weak self] id in self?.accept(.ours, id: id) }
        right.onChoice = { [weak self] id in self?.accept(.theirs, id: id) }
        center.onChoice = { [weak self] id in self?.accept(.manual, id: id) }
        left.load(snapshot.ours)
        center.load(value.text)
        right.load(snapshot.theirs)
        history.levelsOfUndo = 100
        center.textView.localUndo = history
        center.textView.onCompositionEnded = { [weak self] in self?.commitComposition() }
        center.textView.textStorage?.delegate = self
        columns.forEach { $0.textView.delegate = self }
        rule.boxType = .separator
        status.font = .systemFont(ofSize: 11.5, weight: .medium)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        addSubview(status)
        addSubview(rule)
        for button in [both, confirm] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = #selector(review(_:))
            addSubview(button)
        }
        present(value)
        placeInsertionPoint(in: value)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.intersection(bounds).fill()
    }

    func detach() {
        detached = true
        cancelResize()
        clearFeedback()
        center.textView.textStorage?.delegate = nil
        center.textView.onCompositionEnded = nil
        composition = nil
        columns.forEach { $0.textView.delegate = nil }
        history.removeAllActions()
    }

    func update(draft: Binding<MergeDraft>, lang: AppLanguage, enabled: Bool,
                split: MergePaneSplit = .init(), wrapsLines: Bool = false) {
        let value = draft.wrappedValue
        guard value.documentID == documentID, !detached else { return }
        binding = draft
        if self.split != split || self.wrapsLines != wrapsLines {
            cancelResize()
            clearFeedback()
            self.split = split
            self.wrapsLines = wrapsLines
            needsLayout = true
        }
        let changed = value.revision != revision
        let locate = value.navigationRevision != navigation
        if changed || locate { cancelResize() }
        guard changed || locate || value.activeBlockID != activeID || self.lang != lang || self.enabled != enabled else { return }
        clearFeedback()
        self.lang = lang
        self.enabled = enabled
        applying = true
        defer { applying = false }
        if changed {
            // Only an external draft replacement takes this path.
            history.removeAllActions()
            composition = nil
            center.load(value.text)
        }
        present(value)
        if changed || locate { placeInsertionPoint(in: value) }
        if locate {
            layoutSubtreeIfNeeded()
            locateActiveBlock(resetHorizontal: true)
        }
    }

    private func placeInsertionPoint(in draft: MergeDraft) {
        // Loading text leaves AppKit's selection at EOF. Only move it when a
        // file opens or the user explicitly navigates, never on a keystroke.
        guard let anchor = draft.activeAnchor, !center.textView.hasMarkedText() else { return }
        center.textView.setSelectedRange(NSRange(location: anchor.range.location, length: 0))
    }

    private func present(_ draft: MergeDraft) {
        revision = draft.revision
        navigation = draft.navigationRevision
        activeID = draft.activeBlockID
        left.present(draft, ranges: snapshot.oursRanges, lang: lang, enabled: enabled)
        center.present(draft, ranges: nil, lang: lang, enabled: enabled)
        right.present(draft, ranges: snapshot.theirsRanges, lang: lang, enabled: enabled)
        columns.forEach { $0.inputPending = composition != nil }
        // An NSTextStorage callback can run before TextKit has invalidated
        // its old glyphs. Measure the new fragments in layout, never here.
        needsLayout = true
        guard let anchor = draft.activeAnchor else {
            both.isHidden = true
            confirm.isHidden = true
            return
        }
        let message: String
        switch anchor.resolution {
        case .pending where anchor.crossedBoundary:
            message = lang.t("跨段编辑，请核对并确认。撤销后可重新选侧。", "Edits span blocks. Review and confirm, or undo to choose a side.")
        case .pending where anchor.edited:
            message = lang.t("已手动编辑，待确认", "Manually edited, awaiting confirmation")
        case .pending where anchor.block.baseLines != nil:
            message = lang.t("共同版本预览，待确认", "Base preview, awaiting confirmation")
        case .pending:
            message = lang.t("左侧版本预览，待确认", "Left preview, awaiting confirmation")
        case .ours: message = lang.t("已采用左侧", "Accepted left")
        case .theirs: message = lang.t("已采用右侧", "Accepted right")
        case .both: message = lang.t("已保留双方", "Accepted both")
        case .manual: message = lang.t("已确认合并结果", "Merge result confirmed")
        }
        blockStatus = lang.t("第 \(anchor.id) 段", "Conflict \(anchor.id)") + "  ·  " + message
        updateStatus()
        both.title = lang.t("保留双方", "Keep Both")
        both.toolTip = lang.t("先插入左侧内容，再插入右侧内容", "Insert the left version followed by the right version")
        both.isEnabled = enabled && !anchor.crossedBoundary
        confirm.title = lang.t("确认此段", "Confirm Block")
        confirm.isEnabled = enabled && anchor.resolution == .pending
        if composition != nil { showInputPending() }
    }

    private func updateStatus() {
        guard composition == nil else { return }
        let pending = wrapsLines != center.wrapsLines
        let value = pending ? lang.t("正在排版，可继续编辑", "Updating layout. You can keep editing.") + "  ·  " + blockStatus
                            : blockStatus
        guard value != status.stringValue else { return }
        status.stringValue = value
        status.toolTip = value
    }

    private func showInputPending() {
        status.stringValue = lang.t("正在组字，请先选词或取消输入", "Finish or cancel text input before resolving conflicts.")
        status.toolTip = status.stringValue
        both.isEnabled = false
        confirm.isEnabled = false
    }

    override func layout() {
        super.layout()
        syncing = true
        defer { syncing = false }
        let sizes = split.widths(for: bounds.width)
        let widths = [sizes.left, sizes.center, sizes.right]
        let height = max(0, bounds.height - barHeight)
        let heightChanged = height != center.bounds.height
        var x: CGFloat = 0
        for (column, width) in zip(columns, widths) {
            column.frame = NSRect(x: x, y: 0, width: width, height: height)
            column.layoutScrollView()
            x += width
        }
        // A change to the system scroller style can also resize the clip
        // without changing the outer split or even the window frame.
        let clips = columns.map(\.wrapWidth)
        let resizing = !lastWidths.isEmpty && (lastWidths != widths || lastClipWidths != clips)
        let toggling = wrapsLines != center.wrapsLines
        if resizing || heightChanged { clearFeedback() }
        if resizing { cancelResize() }
        lastWidths = widths
        lastClipWidths = clips
        let staging = widths.allSatisfy { $0 > 0 } && (toggling
            ? columns.contains(where: \.largeDocument) && (wrapsLines || columns.contains(where: \.needsStagedUnwrap))
            : wrapsLines && measuredWidths != clips && columns.contains(where: \.shouldStageResize))
        if !staging { cancelResize() }
        let reflow = !staging && (toggling || (wrapsLines && measuredWidths != clips))
        let position = reflow && !locateOnLayout ? center.viewport() : nil
        for column in columns where column.bounds.width > 0 {
            column.prepare(wrapping: staging ? column.wrapsLines : wrapsLines, deferWidth: staging)
        }
        updateStatus()
        if !staging { measuredWidths = columns.map(\.wrapWidth) }
        alignConflicts()
        columns.forEach { $0.layoutSubtreeIfNeeded() }
        if staging && !composing && resizeTask == nil { scheduleResize(clips) }
        if let position {
            center.restore(position)
            syncing = false
            synchronize(from: center)
            syncing = true
        }
        rule.frame = NSRect(x: 0, y: height, width: bounds.width, height: 1)
        var trailing = bounds.width - 10
        for button in [confirm, both] {
            let size = button.fittingSize
            trailing -= size.width
            button.frame = NSRect(x: trailing, y: height + (barHeight - size.height) / 2,
                                  width: size.width, height: size.height)
            trailing -= 8
        }
        status.frame = NSRect(x: 12, y: height + 10, width: max(0, trailing - 12), height: 17)
        if locateOnLayout && height > 0 {
            locateOnLayout = false
            locateActiveBlock()
        }
    }

    private func cancelResize() {
        resizeTask?.cancel()
        resizeTask = nil
    }

    private func scheduleResize(_ widths: [CGFloat]) {
        let expected = revision
        let wrap = wrapsLines
        resizeTask = Task { @MainActor [weak self] in
            // Coalesce events from the same frame. Each turn then advances
            // the changed columns in rotation for at most a few milliseconds.
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, let panes = self?.columns else { return }
            var work = panes.map { pane in
                wrap && pane.textView.textContainer?.containerSize.width == pane.wrapWidth
                    ? nil : MergeThreePaneReflow(pane, wrapping: wrap)
            }
            defer { work.forEach { $0?.discard() } }
            // Unwrapped row counts are known from the logical line map.
            // Prepare the final spacing immediately and typeset only once.
            if wrap { await MergeThreePaneReflow.typeset(work) }
            guard !Task.isCancelled else { return }
            // Different wrapping can add or remove virtual spacing even in
            // the third, unchanged column. Prepare that spacing before the
            // swap too, so restoring a scrolled viewport never lays out a tail.
            let metrics = panes.indices.map { work[$0]?.geometry ?? panes[$0].geometry }
            let plans = Self.alignment(metrics, wrapped: wrap).plans
            for i in panes.indices where panes[i].padding != plans[i] {
                if work[i] == nil && panes[i].spacing.before != panes[i].spacingOffsets(for: plans[i]) {
                    work[i] = MergeThreePaneReflow(panes[i], wrapping: wrap)
                }
                work[i]?.align(to: plans[i])
            }
            await MergeThreePaneReflow.typeset(work)
            guard let self, !Task.isCancelled else { return }
            self.resizeTask = nil
            guard !self.detached, !self.composing, self.wrapsLines == wrap, self.lastClipWidths == widths,
                  self.revision == expected else { return }
            guard self.columns.map(\.wrapWidth) == widths else {
                self.needsLayout = true
                return
            }
            let position = self.center.viewport()
            self.syncing = true
            self.applying = true
            self.clearFeedback()
            work.forEach { $0?.install() }
            self.measuredWidths = widths
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
            if let position { self.center.restore(position) }
            self.applying = false
            self.syncing = false
            self.synchronize(from: self.center)
        }
    }

    private func alignConflicts() {
        let panes = columns
        let (plans, starts) = Self.alignment(panes.map(\.geometry), wrapped: center.wrapsLines)
        for j in panes.indices { panes[j].align(plans[j], starts: starts) }
    }

    private static func alignment(_ panes: [MergeThreePaneColumn.Geometry], wrapped: Bool)
        -> (plans: [MergePanePadding], starts: [Int]) {
        var plans = Array(repeating: MergePanePadding(), count: panes.count)
        let conflicts = panes[1].marks
        // A manual edit can merge two logical blocks onto a single text line.
        // Never insert spacing inside a line or invent a missing side range.
        guard panes.allSatisfy({ pane in
            pane.marks.count == conflicts.count && zip(pane.marks, pane.marks.dropFirst()).allSatisfy {
                $0.endRow <= $1.row
            }
        }) else {
            return (plans, [])
        }
        var starts = [Int]()
        for i in conflicts.indices {
            var first = 0, height = 1
            for j in panes.indices {
                let mark = panes[j].marks[i]
                first = max(first, mark.rawRow + plans[j].total)
                height = max(height, mark.height)
            }
            starts.append(first)
            for j in panes.indices {
                let mark = panes[j].marks[i]
                plans[j].pad(before: mark.row, from: mark.rawRow, to: first)
                plans[j].pad(before: mark.endRow, from: mark.rawRow + mark.height, to: first + height)
            }
        }
        if wrapped {
            let end = panes.indices.map { panes[$0].rowCount + plans[$0].total }.max() ?? 0
            for j in panes.indices {
                plans[j].pad(before: panes[j].logicalCount, from: panes[j].rowCount, to: end)
            }
        }
        return (plans, starts)
    }

    private func locateActiveBlock(resetHorizontal: Bool = false, preferredY: CGFloat? = nil) {
        let previous = syncing
        syncing = true
        defer { syncing = previous }
        let positions = columns.compactMap { column -> (MergeThreePaneColumn, CGFloat)? in
            guard let mark = column.marks.first(where: { $0.id == activeID }) else { return nil }
            return (column, column.y(for: mark.displayRow))
        }
        // Pick a common on-screen Y inside all three scrollable ranges. Where
        // these don't intersect, clamp to the closest possible positions.
        let low = max(0, positions.map { $1 - $0.maximumScrollY }.max() ?? 0)
        let high = min(center.bounds.height - MergeThreePaneColumn.lineHeight, positions.map { $1 }.min() ?? 0)
        let desired = preferredY ?? center.bounds.height * 0.32
        let point = max(min(low, high), min(desired, max(low, high)))
        for (column, y) in positions {
            if resetHorizontal {
                column.scroll.contentView.scroll(to: NSPoint(x: 0, y: column.scrollY))
            }
            column.scrollVertically(to: y - point)
        }
    }

    private func synchronize(from source: MergeThreePaneColumn) {
        guard !syncing, !applying, !detached, source.bounds.height > 0 else { return }
        syncing = true
        defer { syncing = false }
        let focus = source.bounds.height * 0.32
        let pivot = source.scrollY + focus
        let next = source.marks.firstIndex { source.y(for: $0.displayRow) > pivot } ?? source.marks.endIndex
        let before = next > 0 ? source.marks[next - 1] : nil
        let after = next < source.marks.count ? source.marks[next] : nil
        for target in columns where target !== source {
            // Interpolate between corresponding conflicts, not between file lengths.
            func delta(_ mark: MergeThreePaneColumn.Mark?) -> CGFloat? {
                guard let mark, let match = target.marks.first(where: { $0.id == mark.id }) else { return nil }
                return target.y(for: match.displayRow) - source.y(for: mark.displayRow)
            }
            let offset: CGFloat
            if let before, let after, let a = delta(before), let b = delta(after) {
                let start = source.y(for: before.displayRow)
                let weight = (pivot - start) / max(1, source.y(for: after.displayRow) - start)
                offset = a + (b - a) * weight
            } else {
                offset = delta(before) ?? delta(after) ?? 0
            }
            target.scrollVertically(to: source.scrollY + offset)
        }
    }

    private func clearFeedback() {
        center.feedback.clear()
        columns.forEach { $0.resetButtons() }
    }

    private func hover(id: Int, source: MergeDraft.Resolution, entered: Bool) {
        if !entered {
            let effect = center.feedback
            if effect.preview && effect.blockID == id && effect.source == source { effect.clear() }
            return
        }
        guard !composing, let value = current, let anchor = value.anchors.first(where: { $0.id == id }),
              anchor.resolution != source else { return }
        center.showTarget(id: id, source: source, preview: true)
    }

    @objc private func review(_ sender: NSButton) {
        if let activeID { accept(sender === both ? .both : .manual, id: activeID) }
    }

    private var current: MergeDraft? {
        guard !detached, enabled, !applying else { return nil }
        let value = binding.wrappedValue
        return value.documentID == documentID && value.revision == revision ? value : nil
    }

    func accept(_ choice: MergeDraft.Resolution, id: Int, overwrite: Bool = false) {
        // Only the input method may finish marked text. Forcing unmarkText
        // here can commit an unconfirmed phonetic spelling to the draft.
        guard !composing, var draft = current, let anchor = draft.anchors.first(where: { $0.id == id }) else { return }
        clearFeedback()
        if choice == .manual && anchor.resolution != .pending { return }
        if choice == anchor.resolution && !anchor.edited &&
            (choice != .both || anchor.block.choice != .bothTheirsFirst) {
            activate(id, in: draft)
            return
        }
        if choice != .manual && anchor.edited && !overwrite && !anchor.crossedBoundary {
            guard let window else { return }
            let check = NSAlert()
            check.messageText = lang.t("替换第 \(id) 段的手动编辑？", "Replace manual edits in conflict \(id)?")
            check.informativeText = lang.t("只会替换这一段。你也可以取消，然后确认手动结果。", "Only this block will be replaced. Cancel to keep and confirm your edits.")
            check.addButton(withTitle: lang.t("取消", "Cancel"))
            check.addButton(withTitle: lang.t("替换此段", "Replace Block"))
            let expected = draft.revision
            check.beginSheetModal(for: window) { [weak self] result in
                guard result == .alertSecondButtonReturn, self?.revision == expected else { return }
                self?.accept(choice, id: id, overwrite: true)
            }
            return
        }
        guard let inverse = draft.choose(choice, for: id, replacingEdits: overwrite) else { return }
        if anchor.resolution == .both && choice == .both {
            let replacement = (draft.text as NSString).substring(with: inverse.range)
            if replacement.utf8.elementsEqual(inverse.replacement.utf8) {
                activate(id, in: binding.wrappedValue)
                return
            }
        }
        let origin = choice == .ours ? left : choice == .theirs ? right : center
        let y = origin.marks.first { $0.id == id }.map { origin.y(for: $0.displayRow) - origin.scrollY }
        publish(draft, inverse: inverse, typed: false, preferredY: y, accepted: choice)
    }

    private func activate(_ id: Int, in value: MergeDraft) {
        guard value.activeBlockID != id else { return }
        var draft = value
        draft.activate(id)
        binding.wrappedValue = draft
        present(draft)
    }

    private func restore(_ edit: MergeDraft.UndoEdit) {
        guard var draft = current, let inverse = draft.restore(edit) else { return }
        publish(draft, inverse: inverse, typed: false)
    }

    private func publish(_ draft: MergeDraft, inverse: MergeDraft.UndoEdit, typed: Bool,
                         preferredY: CGFloat? = nil, accepted: MergeDraft.Resolution? = nil,
                         alreadyMeasured: Bool = false) {
        cancelResize()
        clearFeedback()
        applying = true
        defer { applying = false }
        var change: NSRange?
        let replaced = NSRange(location: inverse.range.location, length: inverse.replacement.utf16.count)
        if !alreadyMeasured && (replaced.length > 0 || inverse.range.length > 0) {
            let value = (draft.text as NSString).substring(with: inverse.range)
            if accepted != nil {
                change = MergeBlockFeedback.changedRange(old: inverse.replacement, new: value, at: inverse.range.location)
            }
            center.apply(replaced, replacement: value, alreadyInStorage: typed)
        }
        history.registerUndo(withTarget: self) { owner in owner.restore(inverse) }
        history.setActionName(typed ? lang.t("编辑结果", "Edit Result") : lang.t("处理冲突", "Resolve Conflict"))
        binding.wrappedValue = draft
        present(draft)
        if !typed {
            window?.makeFirstResponder(center.textView)
            center.textView.setSelectedRange(NSRange(location: inverse.range.location, length: 0))
            layoutSubtreeIfNeeded()
            if history.isUndoing || history.isRedoing {
                center.textView.scrollRangeToVisible(center.textView.selectedRange())
            } else {
                locateActiveBlock(preferredY: preferredY)
                if let accepted, let id = draft.activeBlockID {
                    center.showTarget(id: id, source: accepted, preview: false, change: change)
                }
            }
        }
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                     range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters), var draft = current else { return }
        // The storage reports the actual post-edit range, including IME updates.
        // Do not rewrite the text view, which would discard marked text.
        let oldRange = NSRange(location: range.location, length: range.length - delta)
        let inserted = (textStorage.string as NSString).substring(with: range)
        if center.textView.composing || composition != nil {
            // Keep marked text local to AppKit. In particular a save shortcut
            // must never see the intermediate spelling or a partial undo.
            clearFeedback()
            cancelResize()
            if composition == nil {
                columns.forEach { $0.inputPending = true }
                showInputPending()
            }
            var edit = composition ?? Composition(original: oldRange)
            edit.include(oldRange, change: delta)
            composition = edit
            center.apply(oldRange, replacement: inserted, alreadyInStorage: true)
            let provisional = (textStorage.string as NSString).substring(with: edit.current)
            draft.edit(edit.original, replacingWith: provisional)
            center.present(draft, ranges: nil, lang: lang, enabled: enabled)
            needsLayout = true
            return
        }
        guard let inverse = draft.edit(oldRange, replacingWith: inserted) else { return }
        publish(draft, inverse: inverse, typed: true)
    }

    private func commitComposition() {
        guard let edit = composition, var draft = current else { return }
        composition = nil
        let value = (center.textView.string as NSString).substring(with: edit.current)
        let original = (draft.text as NSString).substring(with: edit.original)
        if original.utf8.elementsEqual(value.utf8) {
            present(draft)
        } else if let inverse = draft.edit(edit.original, replacingWith: value) {
            publish(draft, inverse: inverse, typed: true, alreadyMeasured: true)
        }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool {
        guard current != nil else { return false }
        if let value = replacementString, value.utf8.contains(13) {
            let normalized = value.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            textView.insertText(normalized, replacementRange: affectedCharRange)
            return false
        }
        if textView === center.textView {
            cancelResize()
            center.willEdit(affectedCharRange)
        }
        return true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let text = notification.object as? NSTextView, window?.firstResponder === text,
              !text.hasMarkedText(), !center.textView.composing, composition == nil, let draft = current,
              let column = columns.first(where: { $0.textView === text }),
              let id = column.id(at: text.selectedRange().location), id != activeID else { return }
        clearFeedback()
        activate(id, in: draft)
    }
}
