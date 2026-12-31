import AppKit
import SwiftUI
import Testing
@testable import GitX

struct MergeDraftTests {
    private let example = """
    // start 🪐
    <<<<<<< HEAD
    left
    left 2
    ||||||| base
    ancestor
    =======
    right
    >>>>>>> feature
    common
    <<<<<<< HEAD
    alpha
    =======
    beta
    >>>>>>> feature
    end

    """

    private func parsed(_ text: String) -> ParsedConflictFile {
        ConflictParser.parse(text: text, path: "Fiction.swift")
    }

    private func contents(_ draft: MergeDraft, _ index: Int) -> String {
        (draft.text as NSString).substring(with: draft.anchors[index].range)
    }

    private func requireEdit(_ edit: MergeDraft.UndoEdit?) throws -> MergeDraft.UndoEdit {
        try #require(edit)
    }

    @Test func previewUsesBaseAndKeepsAutomaticContextWithoutAcceptingEither() {
        var draft = MergeDraft(parsed: parsed(example.replacingOccurrences(of: "\n", with: "\r\n")))
        #expect(draft.text == "// start 🪐\nancestor\ncommon\nalpha\nend\n")
        #expect(!draft.isDirty)
        #expect(draft.remainingCount == 2)
        #expect(draft.activeBlockID == 1)
        draft.navigate(by: -1)
        #expect(draft.activeBlockID == 2)
        draft.navigate(by: 1)
        #expect(draft.activeBlockID == 1)
        let before = draft.text
        let decision = draft.choose(.ours, for: 2)
        #expect(decision?.range.length == 0 && decision?.replacement.isEmpty == true)
        #expect(contents(draft, 1) == "alpha\n")
        #expect(draft.text == before)
        #expect(draft.isDirty && draft.remainingCount == 1)
        draft.choose(.manual, for: 1)
        #expect(draft.anchors[0].adopted == nil && draft.anchors[1].adopted == .ours)
        #expect(draft.text == before)
        #expect(draft.remainingCount == 0)
    }

    @Test func replacementsFollowEditsBeforeAndBetweenBlocks() {
        var draft = MergeDraft(parsed: parsed(example))
        draft.edit(NSRange(location: 0, length: 0), replacingWith: "中文 👩🏽‍🚀\nextra\n")
        draft.choose(.ours, for: 1)
        let common = (draft.text as NSString).range(of: "common")
        draft.edit(common, replacingWith: "🚀")
        draft.choose(.theirs, for: 2)
        draft.choose(.theirs, for: 1)
        #expect(draft.text == "中文 👩🏽‍🚀\nextra\n// start 🪐\nright\n🚀\nbeta\nend\n")
        #expect(contents(draft, 1) == "beta\n")
        draft.choose(.both, for: 1)
        #expect(contents(draft, 0) == "left\nleft 2\nright\n")
        #expect(contents(draft, 1) == "beta\n")
        #expect(draft.remainingCount == 0)
    }

    @Test func manualChoiceUndoRedoAndIdentityAreIndependent() throws {
        var a = MergeDraft(parsed: parsed(example))
        var b = MergeDraft(parsed: parsed(example))
        let original = a.text
        let edit = try requireEdit(a.edit((a.text as NSString).range(of: "ancestor"), replacingWith: "手工\n🪶"))
        #expect(a.remainingCount == 2)
        #expect(a.choose(.ours, for: 1) == nil)
        #expect(contents(a, 0) == "手工\n🪶\n")
        let decision = try requireEdit(a.choose(.manual, for: 1))
        #expect(a.remainingCount == 1)
        #expect(b.restore(decision) == nil)
        #expect(!b.isDirty && b.text == original)
        let redo = try requireEdit(a.restore(decision))
        #expect(a.remainingCount == 2)
        let revert = try requireEdit(a.restore(redo))
        #expect(a.remainingCount == 1)
        a.restore(revert)
        a.restore(edit)
        #expect(!a.isDirty && a.text == original)
        #expect(contents(a, 0) == "ancestor\n")
        a.edit(a.anchors[0].range, replacingWith: "")
        #expect(a.anchors[0].range.length == 0)
        a.choose(.theirs, for: 1, replacingEdits: true)
        #expect(contents(a, 0) == "right\n")
        #expect(contents(a, 1) == "alpha\n")
    }

    @Test func crossBlockPasteCannotBeSilentlyOverwritten() throws {
        var draft = MergeDraft(parsed: parsed(example))
        let range = (draft.text as NSString).range(of: "cestor\ncommon\nal")
        let undo = try requireEdit(draft.edit(range, replacingWith: "💠\n手工"))
        let result = draft.text
        #expect(draft.anchors.map(\.crossedBoundary) == [true, true])
        #expect(draft.choose(.theirs, for: 1, replacingEdits: true) == nil)
        #expect(draft.choose(.ours, for: 2) == nil)
        #expect(result == draft.text && result.contains("an💠\n手工pha"))
        draft.restore(undo)
        #expect(draft.anchors.map(\.crossedBoundary) == [false, false])
        draft.edit(NSRange(location: 0, length: draft.text.utf16.count), replacingWith: "all new")
        for id in [1, 2] { draft.choose(.manual, for: id) }
        #expect(draft.remainingCount == 0 && draft.text == "all new")
    }

    @Test(arguments: [true, false])
    func emptyAnchorsAndEOFStayOrdered(terminalLF: Bool) {
        let ending = terminalLF ? "\n" : ""
        let conflict = "<<<<<<< HEAD\n=======\ninsert\n>>>>>>> side"
        var draft = MergeDraft(parsed: parsed("head\n" + conflict + ending))
        #expect(draft.text == "head" + ending)
        draft.choose(.theirs, for: 1)
        #expect(draft.text == "head\ninsert" + ending)
        draft.choose(.ours, for: 1)
        #expect(draft.text == "head" + ending)
        let two = conflict + "\n" + conflict + "\ntail" + ending
        draft = MergeDraft(parsed: parsed(two))
        #expect(draft.anchors.map(\.range.location) == [0, 0])
        draft.choose(.theirs, for: 2)
        draft.choose(.theirs, for: 1)
        #expect(draft.text == "insert\ninsert\ntail" + ending)
        draft.choose(.ours, for: 1)
        #expect(draft.text == "insert\ntail" + ending)
        #expect(contents(draft, 1) == "insert\n")
    }

    @Test func consecutiveEmptyChoicesRestoreOnlyTheirOwnSeparators() throws {
        let block = "<<<<<<< HEAD\n=======\ninsert\n>>>>>>> side"
        let blank = "<<<<<<< HEAD\n=======\n\n>>>>>>> side"
        let input = [block, blank, block].joined(separator: "\n")
        var draft = MergeDraft(parsed: parsed(input))
        draft.choose(.theirs, for: 1)
        draft.choose(.theirs, for: 3)
        #expect(draft.text == "insert\ninsert")
        #expect(contents(draft, 0) == "insert\n")
        #expect(draft.anchors[1].range.location == 7)
        let inverse = try requireEdit(draft.choose(.ours, for: 1))
        #expect(draft.text == "insert")
        draft.restore(inverse)
        draft.choose(.theirs, for: 2)
        #expect(draft.text == "insert\n\ninsert")
        draft.choose(.ours, for: 3)
        #expect(draft.text == "insert\n")
        draft.choose(.ours, for: 2)
        #expect(draft.text == "insert")
        draft = MergeDraft(parsed: parsed("\n" + input))
        draft.choose(.theirs, for: 3)
        #expect(draft.text == "\ninsert")
    }

    @Test func inlineChoicesAreImportedAtomicallyAndCannotReplaceNewerEdits() throws {
        var inline = parsed(example)
        for i in inline.segments.indices {
            guard case .conflict(var block) = inline.segments[i] else { continue }
            block.choice = block.id == 1 ? .custom("手写\n🚀") : .bothTheirsFirst
            inline.segments[i] = .conflict(block)
        }
        var changed = MergeDraft(parsed: parsed(example.replacingOccurrences(of: "common", with: "different")))
        let before = changed.text
        let mismatch = changed.importChoices(from: inline)
        #expect(!mismatch)
        #expect(!changed.isDirty && changed.text == before)
        var draft = MergeDraft(parsed: parsed(example))
        let imported = draft.importChoices(from: inline)
        #expect(imported)
        #expect(draft.text == ConflictParser.render(file: inline))
        #expect(draft.isDirty && draft.remainingCount == 0)
        #expect(draft.anchors[0].edited)
        #expect(draft.anchors[0].adopted == nil && draft.anchors[1].adopted == .both)
        draft.edit(NSRange(location: 0, length: 0), replacingWith: "// safe\n")
        let repeated = draft.importChoices(from: inline)
        #expect(!repeated)
        #expect(draft.text.hasPrefix("// safe\n"))
    }

    @Test func incrementalLineMapMatchesFullDocumentAfterReplacement() {
        var text = "😀\n\nabc\n尾"
        var lines = MergeLineMap(text)
        for (needle, insertion) in [("abc", "a\nb\n🍃"), ("😀\n", ""), ("\na\nb", "🥑"), ("尾", "\n\n")] {
            let range = (text as NSString).range(of: needle)
            text = (text as NSString).replacingCharacters(in: range, with: insertion)
            lines.replace(range, with: insertion)
            #expect(lines.starts == MergeLineMap(text).starts)
            for (row, offset) in lines.starts.enumerated() {
                #expect(lines.row(at: offset) == row)
            }
        }
    }

    @Test(arguments: [598, 780])
    @MainActor func nativeBaselinesAlignWithoutAddingTextOrScrollingOnReselect(height: Int) throws {
        let prefix = String(repeating: "sky\n", count: 11)
        let suffix = String(repeating: "nebula\n", count: 14)
        let left = prefix + "// start 🪐\nleft\nleft 2\ncommon\nalpha\nend\n" + suffix
        let right = prefix + "// start 🪐\nright\ncommon\nbeta\nend\n" + suffix
        let snapshot = MergeReviewSnapshot(
            parsed: parsed(prefix + example + suffix), ours: left, theirs: right,
            oursRanges: [1: (left as NSString).range(of: "left\nleft 2"), 2: (left as NSString).range(of: "alpha")],
            theirsRanges: [1: (right as NSString).range(of: "right"), 2: (right as NSString).range(of: "beta")]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .zhHans, enabled: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 1020, height: height)
        view.layoutSubtreeIfNeeded()
        let columns = [view.left, view.center, view.right]
        #expect(view.center.textView.selectedRange().location == draft.anchors[0].range.location)
        draft.navigate(by: 1)
        view.update(draft: binding, lang: .zhHans, enabled: true)
        #expect(view.center.textView.selectedRange().location == draft.anchors[1].range.location)
        for choice in [MergeDraft.Resolution.ours, .theirs] {
            view.left.scrollVertically(to: 8)
            let position = view.left.scrollY
            view.accept(choice, id: 1)
            view.layoutSubtreeIfNeeded()
            #expect(abs(view.left.scrollY - position) < 0.5)
            #expect(columns.map { $0.textView.string } == [left, draft.text, right])
            for column in columns {
                #expect(column.lines.starts == MergeLineMap(column.textView.string).starts)
            }
            for i in 0...1 {
                let baselines = try columns.map { column -> CGFloat in
                    let manager = try #require(column.textView.layoutManager)
                    let offset = column.lines.starts[column.marks[i].row]
                    let glyph = manager.glyphIndexForCharacter(at: offset)
                    let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    return fragment.minY + manager.location(forGlyphAt: glyph).y
                        + column.textView.textContainerOrigin.y - column.scrollY
                }
                #expect(baselines.max()! - baselines.min()! < 0.5)
            }
        }
    }

    @Test @MainActor func softWrappingUsesNativeFragmentsAndPreservesDraftAndHistory() throws {
        let a = String(repeating: "Code123", count: 22)
        let b = String(repeating: "月亮👩🏽‍🚀", count: 15) + "\n\n尾"
        let second = "\ncommon\n<<<<<<< HEAD\nalpha\n=======\nbeta\n>>>>>>> side\n"
        let source = "<<<<<<< HEAD\n\(a)\n=======\n\(b)\n>>>>>>> side" + second
        let left = a + "\ncommon\nalpha\n", right = b + "\ncommon\nbeta\n"
        let combined = b + "\ncommon\nalpha\n"
        let snapshot = MergeReviewSnapshot(
            parsed: parsed(source), ours: left, theirs: right,
            oursRanges: [1: (left as NSString).range(of: a), 2: (left as NSString).range(of: "alpha")],
            theirsRanges: [1: (right as NSString).range(of: b), 2: (right as NSString).range(of: "beta")]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 990, height: 460)
        view.layoutSubtreeIfNeeded()
        let columns = [view.left, view.center, view.right]
        let editor = view.center.textView
        let history = try #require(editor.undoManager)
        history.groupsByEvent = false
        history.beginUndoGrouping()
        view.accept(.theirs, id: 1)
        history.endUndoGrouping()
        let revision = draft.revision
        let selection = NSRange(location: 0, length: 2)
        editor.setSelectedRange(selection)
        let split = MergePaneSplit().moving(.left, by: -80, in: 990).moving(.right, by: -36, in: 990)
        for width: CGFloat in [990, 810, 1200] {
            view.frame.size.width = width
            view.update(draft: binding, lang: .en, enabled: true, split: split, wrapsLines: true)
            view.layoutSubtreeIfNeeded()
            let sizes = split.widths(for: width)
            #expect(columns.map { $0.frame.width } == [sizes.left, sizes.center, sizes.right])
            for column in columns {
                let container = try #require(column.textView.textContainer)
                #expect(container.containerSize.width == column.scroll.contentSize.width - 14)
                #expect(!column.scroll.hasHorizontalScroller && column.scroll.contentView.bounds.minX == 0)
                #expect(column.marks[0].height > 1)
                #expect(column.lines.starts == MergeLineMap(column.textView.string).starts)
                let mark = column.marks[1]
                let manager = try #require(column.textView.layoutManager)
                let glyph = manager.glyphIndexForCharacter(at: column.lines.starts[mark.row])
                let rect = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                #expect(rect.minY == CGFloat(view.center.marks[1].displayRow) * MergeThreePaneColumn.lineHeight)
                let button = try #require(column.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 1 })
                #expect(button.frame.minX >= 4 && button.frame.maxX <= column.bounds.width - 4)
            }
            #expect(editor.selectedRange() == selection && draft.revision == revision)
            #expect(editor.string == combined && editor.string == draft.text)
        }
        view.update(draft: binding, lang: .en, enabled: true, split: split, wrapsLines: false)
        view.layoutSubtreeIfNeeded()
        #expect(columns.allSatisfy { $0.scroll.hasHorizontalScroller })
        #expect(view.left.marks[0].height == 1 && view.right.marks[0].height == 3)
        history.undo()
        #expect(editor.string == left && !view.right.marks[0].adopted)
        history.redo()
        #expect(editor.string == combined && view.right.marks[0].adopted)
    }

    @Test @MainActor func feedbackTracksOnlyTheCurrentChoiceAndDismissesOnUndoAndResize() throws {
        let left = "03:25\n", right = "06:35\n"
        let source = "<<<<<<< HEAD\n\(left)=======\n\(right)>>>>>>> side\n"
        let range = NSRange(location: 0, length: 5)
        let snapshot = MergeReviewSnapshot(parsed: parsed(source), ours: left, theirs: right,
                                           oursRanges: [1: range], theirsRanges: [1: range])
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 320)
        view.layoutSubtreeIfNeeded()
        let history = try #require(view.center.textView.undoManager)
        history.groupsByEvent = false
        let arrow = try #require(view.right.subviews.compactMap { $0 as? MergeActionButton }.first)
        let confirm = try #require(view.center.subviews.compactMap { $0 as? MergeActionButton }.first)
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 0, pressure: 0))
        let effect = view.center.feedback
        confirm.mouseEntered(with: event)
        #expect(effect.preview && effect.source == .manual && effect.blockID == 1)
        confirm.mouseExited(with: event)
        #expect(effect.blockID == nil)
        arrow.mouseEntered(with: event)
        #expect(effect.preview && effect.source == .theirs && !draft.isDirty)
        history.beginUndoGrouping()
        arrow.performClick(nil)
        history.endUndoGrouping()
        #expect(!effect.preview && effect.source == .theirs && !arrow.hovered)
        #expect(draft.text == right && !confirm.isEnabled && view.right.marks[0].adopted)
        let revision = draft.revision
        arrow.performClick(nil)
        #expect(effect.blockID == nil && revision == draft.revision)
        history.beginUndoGrouping()
        view.accept(.both, id: 1)
        history.endUndoGrouping()
        #expect(effect.source == .both && view.left.marks[0].adopted && view.right.marks[0].adopted)
        history.undo()
        #expect(effect.blockID == nil && !view.left.marks[0].adopted && view.right.marks[0].adopted)
        history.undo()
        #expect(confirm.isEnabled && !view.left.marks[0].adopted && !view.right.marks[0].adopted)
        arrow.mouseEntered(with: event)
        view.update(draft: binding, lang: .en, enabled: true, wrapsLines: true)
        view.layoutSubtreeIfNeeded()
        #expect(effect.blockID == nil && !arrow.hovered)
        history.beginUndoGrouping()
        confirm.performClick(nil)
        history.endUndoGrouping()
        #expect(effect.source == .manual && !view.left.marks[0].adopted && !view.right.marks[0].adopted)
        view.update(draft: binding, lang: .en, enabled: false, wrapsLines: true)
        view.layoutSubtreeIfNeeded()
        arrow.mouseEntered(with: event)
        #expect(effect.blockID == nil && !arrow.isEnabled && !arrow.hovered)
    }

    @Test @MainActor func boundedChangeEmphasisPreservesUnicodeAndIgnoresUnchangedText() {
        let plain = MergeBlockFeedback.changedRange(old: "at 03:25\n", new: "at 06:35\n", at: 10)
        #expect(plain == NSRange(location: 14, length: 3))
        let emoji = MergeBlockFeedback.changedRange(old: "x👩🏽‍🚀!", new: "x👩🏻‍🚀!", at: 0)
        #expect(emoji == NSRange(location: 1, length: "👩🏻‍🚀".utf16.count))
        #expect(MergeBlockFeedback.changedRange(old: "ok", new: "ok", at: 0) == nil)
        #expect(MergeBlockFeedback.changedRange(old: "ok", new: String(repeating: "x", count: 5000), at: 0) == nil)
    }

    @Test @MainActor func repeatingChoiceOnlyRetargetsTheFooter() throws {
        let left = "left\nleft 2\nalpha", right = "right\nbeta"
        let snapshot = MergeReviewSnapshot(
            parsed: parsed(example), ours: left, theirs: right,
            oursRanges: [1: (left as NSString).range(of: "left\nleft 2"), 2: (left as NSString).range(of: "alpha")],
            theirsRanges: [1: (right as NSString).range(of: "right"), 2: (right as NSString).range(of: "beta")]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let view = MergeThreePaneHost(snapshot: snapshot, draft: Binding(get: { draft }, set: { draft = $0 }),
                                      lang: .en, enabled: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 400)
        view.layoutSubtreeIfNeeded()
        let history = try #require(view.center.textView.undoManager)
        history.groupsByEvent = false
        let arrow = try #require(view.left.subviews.compactMap { $0 as? MergeActionButton }.first { $0.tag == 1 })
        let both = try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Keep Both" })
        for id in [1, 2] {
            history.beginUndoGrouping()
            view.accept(.ours, id: id)
            history.endUndoGrouping()
        }
        let before = draft
        arrow.performClick(nil)
        #expect(before.activeBlockID == 2 && draft.activeBlockID == 1)
        #expect(before.text == draft.text && before.revision == draft.revision)
        #expect(view.center.feedback.blockID == nil)
        history.beginUndoGrouping()
        both.performClick(nil)
        history.endUndoGrouping()
        #expect(contents(draft, 0) == "left\nleft 2\nright\n" && contents(draft, 1) == "alpha\n")
        history.undo()
        #expect(draft.text == before.text)
        history.undo()
        #expect(draft.anchors[1].resolution == .pending)
    }

    private final class FragmentCounter: NSObject, NSLayoutManagerDelegate {
        var count = 0

        func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect usedRect: UnsafeMutablePointer<NSRect>,
                           baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer,
                           forGlyphRange range: NSRange) -> Bool {
            count += 1
            return false
        }
    }

    @MainActor private func awaitWrapping(_ view: MergeThreePaneHost) async throws {
        let columns = [view.left, view.center, view.right]
        for _ in 0..<500 {
            view.layoutSubtreeIfNeeded()
            if columns.allSatisfy({ $0.wrapsLines && $0.textView.textContainer?.containerSize.width == $0.wrapWidth &&
                $0.textView.textStorage?.layoutManagers.count == 1 }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The requested line wrapping did not finish.")
    }

    private func longSnapshot(suffix: String = "") -> MergeReviewSnapshot {
        let start = String(repeating: "k", count: 35) + "\n"
        let middle = String(repeating: "夜空🪐 " + String(repeating: "z", count: 28) + "\n", count: 1_600)
        let first = "<<<<<<< HEAD\nleft\n=======\nright\n>>>>>>> side\n"
        let last = "<<<<<<< HEAD\nalpha\n=======\nbeta\n>>>>>>> side\n"
        let left = start + "left\n" + middle + "alpha\n" + suffix
        let right = start + "right\n" + middle + "beta\n" + suffix
        return MergeReviewSnapshot(
            parsed: parsed(start + first + middle + last + suffix), ours: left, theirs: right,
            oursRanges: [1: (left as NSString).range(of: "left"), 2: (left as NSString).range(of: "alpha")],
            theirsRanges: [1: (right as NSString).range(of: "right"), 2: (right as NSString).range(of: "beta")]
        )
    }

    @Test @MainActor func stagedWrappingKeepsCaretAndRealignsTheUnchangedColumn() async throws {
        let snapshot = longSnapshot()
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 1152, height: 400)
        view.layoutSubtreeIfNeeded()
        let editor = view.center.textView
        let storage = try #require(editor.textStorage)
        // Initial layout must not ask TextKit for the end of all three files.
        #expect(!view.center.wrapsLines)
        try await awaitWrapping(view)
        let history = try #require(editor.undoManager)
        history.groupsByEvent = false
        let split = MergePaneSplit().moving(.left, by: 126, in: 1152)
        editor.setSelectedRange(NSRange(location: 30, length: 0))
        view.update(draft: binding, lang: .en, enabled: true, split: split, wrapsLines: true)
        view.layoutSubtreeIfNeeded()
        history.beginUndoGrouping()
        for _ in 0..<5 {
            editor.insertText("x", replacementRange: editor.selectedRange())
            view.layoutSubtreeIfNeeded()
            let manager = try #require(editor.layoutManager)
            let glyph = manager.glyphIndexForCharacter(at: editor.selectedRange().location)
            let x = manager.location(forGlyphAt: glyph).x + editor.textContainerOrigin.x
            let clip = view.center.scroll.contentView.bounds
            #expect(clip.minX <= x && x < clip.maxX)
        }
        history.endUndoGrouping()
        let selection = editor.selectedRange()
        try await awaitWrapping(view)
        #expect(editor === view.center.textView && editor.textStorage === storage && editor.delegate === view)
        #expect(editor.selectedRange() == selection && editor.string == draft.text && draft.text.contains("xxxxx"))
        #expect(view.center.rowCount > view.right.rowCount)
        for column in [view.left, view.center, view.right] {
            let manager = try #require(column.textView.layoutManager)
            let mark = column.marks[1]
            let glyph = manager.glyphIndexForCharacter(at: column.lines.starts[mark.row])
            let rect = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            #expect(rect.minY == CGFloat(view.center.marks[1].displayRow) * MergeThreePaneColumn.lineHeight)
            #expect(column.scroll.contentView.bounds.minX == 0)
        }
        history.undo()
        #expect(draft.text == snapshot.ours && editor.string == draft.text)
        history.redo()
        #expect(draft.text.contains("xxxxx") && draft.text == editor.string)
    }

    @Test @MainActor func pendingReflowCannotOverrideMarkedInputToggleOrAnotherFile() async throws {
        let snapshot = longSnapshot()
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        view.frame = NSRect(x: 0, y: 0, width: 1080, height: 400)
        view.layoutSubtreeIfNeeded()
        let editor = view.center.textView
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let implicit = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("yun", selectedRange: NSRange(location: 3, length: 0), replacementRange: implicit)
        view.frame.size.width = 940
        view.layoutSubtreeIfNeeded()
        #expect(editor.hasMarkedText())
        try await Task.sleep(for: .milliseconds(30))
        view.accept(.theirs, id: 1)
        #expect(editor.hasMarkedText() && draft.text == snapshot.ours && !draft.isDirty)
        editor.insertText("云", replacementRange: implicit)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        view.update(draft: binding, lang: .en, enabled: true, wrapsLines: false)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
        #expect(!view.center.wrapsLines && editor.textStorage?.layoutManagers.count == 1)
        #expect(draft.text == "云" + snapshot.ours && editor.string == draft.text)
        view.update(draft: binding, lang: .en, enabled: true, wrapsLines: true)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        view.detach()
        let oldText = editor.string
        draft = MergeDraft(snapshot: snapshot)
        let next = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { next.detach() }
        next.frame = view.frame
        next.layoutSubtreeIfNeeded()
        next.accept(.theirs, id: 1)
        try await awaitWrapping(next)
        #expect(editor.textStorage?.layoutManagers.count == 1 && editor.string == oldText)
        #expect(next.center.textView.string == draft.text && !draft.text.hasPrefix("云"))
        #expect(draft.remainingCount == 1 && draft.anchors[0].resolution == .theirs)
    }

    @Test @MainActor func stagedUnwrapAtEndPreservesLongLineAndInsertionPoint() async throws {
        let snapshot = longSnapshot(suffix: String(repeating: "蓝星👩🏽‍🚀", count: 80) + " END\n")
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 400)
        try await awaitWrapping(view)
        let editor = view.center.textView
        let selection = NSRange(location: draft.text.utf16.count - 2, length: 0)
        editor.setSelectedRange(selection)
        view.center.scrollVertically(to: view.center.maximumScrollY)
        let before = editor.layoutManager
        for mode in [false, true, false] {
            view.update(draft: binding, lang: .en, enabled: true, wrapsLines: mode)
            view.layoutSubtreeIfNeeded()
            #expect(editor.layoutManager === before && view.center.wrapsLines)
            try await Task.sleep(for: .milliseconds(20))
        }
        for _ in 0..<500 where view.center.wrapsLines { try await Task.sleep(for: .milliseconds(10)) }
        let manager = try #require(editor.layoutManager)
        let glyph = manager.glyphIndexForCharacter(at: selection.location)
        let x = manager.location(forGlyphAt: glyph).x + editor.textContainerOrigin.x
        let clip = view.center.scroll.contentView.bounds
        #expect(clip.minX < x && x < clip.maxX)
        #expect(editor.selectedRange() == selection && editor.string == snapshot.ours && !draft.isDirty)
        for column in [view.left, view.center, view.right] {
            #expect(!column.wrapsLines && column.scroll.hasHorizontalScroller)
            #expect(column.textView.textStorage?.layoutManagers.count == 1)
            #expect(column.rowCount == column.lines.starts.count)
        }
    }

    @Test @MainActor func returnAndUndoDoNotMeasureTheWrappedTail() async throws {
        let snapshot = longSnapshot()
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 1080, height: 400)
        try await awaitWrapping(view)
        let editor = view.center.textView
        let manager = try #require(editor.layoutManager)
        let history = try #require(editor.undoManager)
        history.groupsByEvent = false
        let prior = manager.delegate
        let counter = FragmentCounter()
        manager.delegate = counter
        defer { manager.delegate = prior }
        let rows = view.center.rowCount
        let last = view.center.marks[1].rawRow
        for inserted in ["\n", "\n云🪐\n"] {
            counter.count = 0
            history.beginUndoGrouping()
            editor.insertText(inserted, replacementRange: NSRange(location: 5, length: 0))
            history.endUndoGrouping()
            view.layoutSubtreeIfNeeded()
            #expect(counter.count < 128)
            #expect(view.center.marks[1].rawRow == last + view.center.rowCount - rows)
            #expect(editor.string == draft.text && editor.string.contains(inserted))
            history.undo()
            #expect(counter.count < 256 && view.center.marks[1].rawRow == last)
            #expect(editor.string == snapshot.ours && view.center.rowCount == rows)
        }
    }

    @Test @MainActor func wrappedChoiceLeavesTheSharedLineEndingAndCachedTailIntact() throws {
        let intro = String(repeating: "星轨日记 e\u{0301}月光 🔭\n", count: 8)
        let tail = String(repeating: "夜观🌖 " + String(repeating: "abcXYZ", count: 12) + "\n", count: 360)
        let a = "0000/east01 🪐", b = "0000/west02 🪐", base = "0000/base00 🪐"
        let source = intro + "<<<<<<< HEAD\n\(a)\n||||||| base\n\(base)\n=======\n\(b)\n>>>>>>> side\n" + tail
        let range = NSRange(location: intro.utf16.count, length: a.utf16.count)
        let snapshot = MergeReviewSnapshot(parsed: parsed(source), ours: intro + a + "\n" + tail,
                                           theirs: intro + b + "\n" + tail, oursRanges: [1: range], theirsRanges: [1: range])
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 1152, height: 760)
        view.layoutSubtreeIfNeeded()
        let editor = view.center.textView
        let manager = try #require(editor.layoutManager)
        let history = try #require(editor.undoManager)
        let original = draft.text
        history.groupsByEvent = false
        #expect(view.window == nil && view.center.wrapsLines)
        #expect(manager.firstUnlaidCharacterIndex() == original.utf16.count)
        for choice in [MergeDraft.Resolution.ours, .theirs] {
            history.beginUndoGrouping()
            view.accept(choice, id: 1)
            history.endUndoGrouping()
            #expect(manager.firstUnlaidCharacterIndex() == draft.text.utf16.count)
            #expect(editor.string == (choice == .ours ? snapshot.ours : snapshot.theirs))
            #expect(editor.string.utf8.elementsEqual(draft.text.utf8))
            history.undo()
            #expect(editor.string.utf8.elementsEqual(original.utf8) && !draft.isDirty)
            #expect(manager.firstUnlaidCharacterIndex() == original.utf16.count)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func localReplacementKeepsTheLaidOutSuffix(wrap: Bool) async throws {
        let tail = String(repeating: "星云 🪐 0123456789\n", count: 2_000)
        let snapshot = MergeReviewSnapshot(
            parsed: parsed("<<<<<<< HEAD\nsame\n=======\nother\n>>>>>>> side\n" + tail),
            ours: "same\n" + tail, theirs: "other\n" + tail,
            oursRanges: [1: NSRange(location: 0, length: 4)], theirsRanges: [1: NSRange(location: 0, length: 5)]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let view = MergeThreePaneHost(snapshot: snapshot, draft: Binding(get: { draft }, set: { draft = $0 }),
                                      lang: .en, enabled: true, wrapsLines: wrap)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 1080, height: 400)
        view.layoutSubtreeIfNeeded()
        if wrap { try await awaitWrapping(view) }
        let editor = view.center.textView
        let manager = try #require(editor.layoutManager)
        let container = try #require(editor.textContainer)
        let counter = FragmentCounter()
        let oldDelegate = manager.delegate
        manager.delegate = counter
        defer { manager.delegate = oldDelegate }
        manager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: editor.string.utf16.count),
                                 actualCharacterRange: nil)
        manager.ensureLayout(for: container)
        #expect(counter.count >= 2_000)
        counter.count = 0
        view.accept(.ours, id: 1)
        #expect(counter.count == 0 && draft.remainingCount == 0)
        view.accept(.theirs, id: 1)
        let duringAction = counter.count
        // Also account for work deferred to the next draw or scroll.
        manager.ensureLayout(forBoundingRect: view.center.scroll.contentView.bounds, in: container)
        manager.ensureLayout(for: container)
        #expect(duringAction < 16 && counter.count < 16)
        #expect(draft.text == "other\n" + tail && editor.string == draft.text)
    }

    @Test @MainActor func compositionCommitsOneUndoAcrossEventsAndDoesNotPublishPhoneticInput() throws {
        let text = "note\nleft\n"
        let snapshot = MergeReviewSnapshot(
            parsed: parsed("note\n<<<<<<< HEAD\nleft\n=======\nright\n>>>>>>> side\n"),
            ours: text, theirs: "note\nright\n",
            oursRanges: [1: NSRange(location: 5, length: 4)], theirsRanges: [1: NSRange(location: 5, length: 5)]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 400)
        view.layoutSubtreeIfNeeded()
        let editor = view.center.textView
        let history = try #require(editor.undoManager)
        history.groupsByEvent = false
        history.beginUndoGrouping()
        view.accept(.ours, id: 1)
        history.endUndoGrouping()
        let revision = draft.revision
        let implicit = NSRange(location: NSNotFound, length: 0)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        for spelling in ["y", "yun"] {
            history.beginUndoGrouping()
            editor.setMarkedText(spelling, selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                                 replacementRange: implicit)
            history.endUndoGrouping()
            view.frame.size.width -= 48
            view.layoutSubtreeIfNeeded()
            #expect(editor.hasMarkedText() && editor.string.hasPrefix("note" + spelling))
            #expect(draft.text == text && draft.revision == revision)
        }
        history.beginUndoGrouping()
        editor.insertText("云", replacementRange: implicit)
        history.endUndoGrouping()
        #expect(draft.text == "note云\nleft\n" && draft.revision == revision + 1)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: "z",
                                                  charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
        let handled = editor.performKeyEquivalent(with: event)
        #expect(handled && draft.text == text && editor.string == text && draft.remainingCount == 0)
        history.redo()
        #expect(draft.text == "note云\nleft\n" && editor.string == draft.text)
    }

    @Test(arguments: [true, false])
    @MainActor func markedInputBlocksEveryConflictActionUntilConfirmedOrCancelled(confirmInput: Bool) throws {
        let left = "// start 🪐\nleft\nleft 2\ncommon\nalpha\nend\n"
        let right = "// start 🪐\nright\ncommon\nbeta\nend\n"
        let snapshot = MergeReviewSnapshot(
            parsed: parsed(example), ours: left, theirs: right,
            oursRanges: [1: (left as NSString).range(of: "left\nleft 2"), 2: (left as NSString).range(of: "alpha")],
            theirsRanges: [1: (right as NSString).range(of: "right"), 2: (right as NSString).range(of: "beta")]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .zhHans, enabled: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 940, height: 370)
        view.layoutSubtreeIfNeeded()
        view.accept(.ours, id: 1)
        draft.navigate(by: 1)
        view.update(draft: binding, lang: .zhHans, enabled: true)
        let before = draft
        let editor = view.center.textView
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let implicit = NSRange(location: NSNotFound, length: 0)
        for spelling in ["y", "yu", "yun"] {
            editor.setMarkedText(spelling, selectedRange: NSRange(location: spelling.utf16.count, length: 0),
                                 replacementRange: implicit)
            view.layoutSubtreeIfNeeded()
        }
        let marked = editor.markedRange()
        let controls = try [view.left, view.center, view.right].map { column in
            try #require(column.subviews.compactMap { $0 as? MergeActionButton }.first { $0.tag == 2 })
        }
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        let status = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(status.stringValue.contains("组字") && buttons.count == 2)
        for button in controls + buttons {
            #expect(!button.isEnabled)
            button.performClick(nil)
        }
        for choice in [MergeDraft.Resolution.ours, .theirs, .both, .manual] {
            view.accept(choice, id: 2)
        }
        #expect(editor.hasMarkedText() && editor.markedRange() == marked && editor.string.hasPrefix("yun"))
        #expect(draft.text == before.text && draft.revision == before.revision && draft.remainingCount == 1)
        #expect(view.center.feedback.blockID == nil)
        if confirmInput {
            editor.insertText("云", replacementRange: implicit)
        } else {
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: implicit)
        }
        view.layoutSubtreeIfNeeded()
        #expect(!editor.hasMarkedText() && !status.stringValue.contains("组字"))
        #expect(controls.allSatisfy(\.isEnabled) && buttons.allSatisfy(\.isEnabled))
        controls[2].performClick(nil)
        #expect(draft.remainingCount == 0 && draft.anchors[1].resolution == .theirs)
        #expect(draft.text == (confirmInput ? "云" : "") + left.replacingOccurrences(of: "alpha", with: "beta"))
        #expect(editor.string == draft.text)
    }

    @Test @MainActor func unwrapFollowsVisibleCaretWithoutOverridingScrolledReader() throws {
        let code = String(repeating: "Code", count: 100) + "END"
        let snapshot = MergeReviewSnapshot(
            parsed: parsed("<<<<<<< HEAD\n\(code)\n=======\nother\n>>>>>>> side\n"), ours: code, theirs: "other",
            oursRanges: [1: NSRange(location: 0, length: code.utf16.count)],
            theirsRanges: [1: NSRange(location: 0, length: 5)]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let binding = Binding(get: { draft }, set: { draft = $0 })
        let view = MergeThreePaneHost(snapshot: snapshot, draft: binding, lang: .en, enabled: true, wrapsLines: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 460)
        view.layoutSubtreeIfNeeded()
        let editor = view.center.textView
        let clip = view.center.scroll.contentView
        let offset = code.utf16.count - 1
        editor.setSelectedRange(NSRange(location: offset, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        view.update(draft: binding, lang: .en, enabled: true, wrapsLines: false)
        view.layoutSubtreeIfNeeded()
        let manager = try #require(editor.layoutManager)
        let glyph = manager.glyphIndexForCharacter(at: offset)
        let x = manager.location(forGlyphAt: glyph).x + editor.textContainerOrigin.x
        #expect(clip.bounds.minX < x && x < clip.bounds.maxX)
        clip.scroll(to: NSPoint(x: 108, y: 0))
        for wrap in [true, false] {
            view.update(draft: binding, lang: .en, enabled: true, wrapsLines: wrap)
            view.layoutSubtreeIfNeeded()
        }
        #expect(clip.bounds.minX == 108)
        #expect(editor.selectedRange().location == offset && !draft.isDirty)
    }

    @Test(arguments: ["8", "8123", "光🪐"])
    @MainActor func undoRestoresDecisionAndPermitsImmediateReselection(replacement: String) throws {
        let source = "<<<<<<< HEAD\n4\n||||||| base\n2\n=======\n5\n>>>>>>> side\n"
        let range = NSRange(location: 0, length: 1)
        let snapshot = MergeReviewSnapshot(parsed: parsed(source), ours: "4\n", theirs: "5\n",
                                           oursRanges: [1: range], theirsRanges: [1: range])
        var draft = MergeDraft(snapshot: snapshot)
        let view = MergeThreePaneHost(snapshot: snapshot, draft: Binding(get: { draft }, set: { draft = $0 }),
                                      lang: .en, enabled: true)
        defer { view.detach() }
        let editor = view.center.textView
        let history = try #require(editor.undoManager)
        history.groupsByEvent = false
        history.beginUndoGrouping()
        view.accept(.ours, id: 1)
        history.endUndoGrouping()
        history.beginUndoGrouping()
        editor.setSelectedRange(range)
        editor.insertText(replacement, replacementRange: NSRange(location: NSNotFound, length: 0))
        history.endUndoGrouping()
        let revision = draft.revision
        #expect(draft.activeAnchor?.resolution == .manual)
        #expect(draft.activeAnchor?.adopted == .ours)
        history.undo()
        #expect(draft.revision == revision + 1)
        #expect(editor.string == "4\n" && draft.text == editor.string)
        #expect(draft.activeAnchor?.resolution == .ours && draft.activeAnchor?.edited == false)
        history.redo()
        #expect(editor.string == replacement + "\n" && draft.text == editor.string)
        #expect(draft.activeAnchor?.resolution == .manual && draft.activeAnchor?.edited == true)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: "z",
                                                  charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
        let handled = editor.performKeyEquivalent(with: event)
        #expect(handled && draft.activeAnchor?.resolution == .ours && draft.activeAnchor?.edited == false)
        history.beginUndoGrouping()
        view.accept(.theirs, id: 1)
        history.endUndoGrouping()
        #expect(draft.activeAnchor?.resolution == .theirs && editor.string == "5\n")
        #expect(!view.left.marks[0].adopted && view.right.marks[0].adopted)
    }

    @Test @MainActor func nativeEditsComposeWithArrowsAndUndoWithoutCrossingFiles() throws {
        let left = "// start 🪐\nleft\nleft 2\ncommon\nalpha\nend\n"
        let right = "// start 🪐\nright\ncommon\nbeta\nend\n"
        let snapshot = MergeReviewSnapshot(
            parsed: parsed(example), ours: left, theirs: right,
            oursRanges: [1: (left as NSString).range(of: "left\nleft 2"), 2: (left as NSString).range(of: "alpha")],
            theirsRanges: [1: (right as NSString).range(of: "right"), 2: (right as NSString).range(of: "beta")]
        )
        var draft = MergeDraft(snapshot: snapshot)
        let view = MergeThreePaneHost(snapshot: snapshot, draft: Binding(get: { draft }, set: { draft = $0 }),
                                      lang: .en, enabled: true)
        defer { view.detach() }
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 320)
        view.layoutSubtreeIfNeeded()
        let editor = view.center.textView
        #expect(!view.left.textView.isEditable && !view.right.textView.isEditable && editor.isEditable)
        let history = try #require(editor.undoManager)
        history.groupsByEvent = false
        history.beginUndoGrouping()
        editor.insertText("🧪\r\n", replacementRange: NSRange(location: 0, length: 0))
        history.endUndoGrouping()
        let before = draft.text
        #expect(before.hasPrefix("🧪\n"))
        history.beginUndoGrouping()
        let arrow = try #require(view.right.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 1 })
        arrow.performClick(nil)
        history.endUndoGrouping()
        #expect(draft.text == editor.string && draft.text.contains("right\ncommon\n"))
        #expect(draft.remainingCount == 1)
        history.undo()
        #expect(draft.text == before && editor.string == before && draft.remainingCount == 2)
        history.redo()
        #expect(draft.text == editor.string && draft.remainingCount == 1)
        draft = MergeDraft(snapshot: snapshot)
        history.undo()
        #expect(!draft.isDirty && draft.remainingCount == 2)
    }
}
