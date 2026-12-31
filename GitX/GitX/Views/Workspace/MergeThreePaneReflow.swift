import AppKit

/// A second, temporarily viewless TextKit layout on the same text storage.
/// The live text view remains usable with its matching gutter until all changed
/// columns have finished. All TextKit access stays on the main actor.
@MainActor
final class MergeThreePaneReflow {
    private let storage: NSTextStorage
    private let manager = NSLayoutManager()
    private let container: NSTextContainer
    private let spacing = MergeParagraphSpacing()
    private var padding: MergePanePadding
    private var installed = false
    private var offset = 0
    private let column: MergeThreePaneColumn
    private let wrap: Bool
    var geometry: MergeThreePaneColumn.Geometry { column.measure(using: wrap ? manager : nil) }

    init?(_ column: MergeThreePaneColumn, wrapping: Bool) {
        let view = column.textView
        guard let storage = view.textStorage, let current = view.layoutManager,
              let old = view.textContainer else { return nil }
        self.storage = storage
        self.column = column
        self.wrap = wrapping
        padding = column.padding
        spacing.before = column.spacing.before
        let width = wrapping ? column.wrapWidth : view.maxSize.width
        container = NSTextContainer(containerSize: NSSize(width: width, height: old.containerSize.height))
        container.lineFragmentPadding = old.lineFragmentPadding
        manager.backgroundLayoutEnabled = false
        manager.usesFontLeading = current.usesFontLeading
        manager.delegate = spacing
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
    }

    func align(to plan: MergePanePadding) {
        padding = plan
        let before = column.spacingOffsets(for: plan)
        guard spacing.before != before else { return }
        let old = spacing.before
        spacing.before = before
        // A newly created layout already starts at zero.
        guard offset > 0 else { return }
        let changed = Set(old.keys).union(before.keys).filter { old[$0] != before[$0] }
        if let first = changed.min(), let last = changed.max() {
            let range = NSRange(location: first, length: min(storage.length, last + 1) - first)
            if range.length > 0 {
                manager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                offset = manager.firstUnlaidCharacterIndex()
            }
        }
    }

    static func typeset(_ candidates: [MergeThreePaneReflow?]) async {
        let work = candidates.compactMap { $0 }
        var next = 0
        while work.contains(where: { !$0.finished }) {
            guard !Task.isCancelled else { return }
            let end = ProcessInfo.processInfo.systemUptime + 0.005
            repeat {
                work[next].advance()
                next = (next + 1) % work.count
            } while ProcessInfo.processInfo.systemUptime < end && work.contains(where: { !$0.finished })
            try? await Task.sleep(nanoseconds: 300_000)
        }
    }

    private var finished: Bool { offset >= storage.length }

    private func advance() {
        guard !finished else { return }
        let end = min(offset + 768, storage.length)
        manager.ensureLayout(forCharacterRange: NSRange(location: offset, length: end - offset))
        offset = max(end, manager.firstUnlaidCharacterIndex())
    }

    func discard() {
        if !installed { storage.removeLayoutManager(manager) }
    }

    func install() {
        let view = column.textView
        guard view.textStorage === storage, let previous = view.layoutManager else { return }
        let selection = view.selectedRanges
        let delegate = view.delegate
        view.textContainer?.textView = nil
        container.textView = view
        storage.removeLayoutManager(previous)
        installed = true
        manager.backgroundLayoutEnabled = true
        if view.delegate !== delegate { view.delegate = delegate }
        if view.selectedRanges != selection { view.selectedRanges = selection }
        column.didReflow(spacing: spacing, padding: padding, wrapping: wrap)
    }
}
