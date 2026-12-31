import Foundation

/// One value per review snapshot. Ranges refer to the live LF result in UTF-16.
struct MergeDraft: Sendable {
    enum Resolution: Sendable {
        case pending, ours, theirs, both, manual
    }

    struct Anchor: Identifiable, Sendable {
        let block: ConflictBlock
        var id: Int { block.id }
        var range: NSRange
        // A final blank line and a deletion can both occupy zero UTF-16
        // units. Remember which side of the omitted LF each anchor was on.
        enum Ending: Sendable { case ordinary, finalLine, afterFinalLine }
        var ending: Ending = .ordinary
        var hasLines: Bool { range.length > 0 || ending == .finalLine }
        var resolution: Resolution
        // A subsequent manual edit changes review status, but it doesn't
        // retroactively choose a different source. Undo restores both values.
        var adopted: Resolution?
        var edited = false
        var crossedBoundary = false
    }

    /// Inverse edits keep only the replaced substring, not a copy of the whole file.
    struct UndoEdit {
        fileprivate let documentID: UUID
        let range: NSRange
        let replacement: String
        fileprivate let anchors: [Anchor]
        fileprivate let activeID: Int?
        fileprivate let dirty: Bool
    }

    let documentID = UUID()
    private let source: ParsedConflictFile
    // Reconstructed conflict markers need not have the same final LF as
    // the staged file. A normal, unresolved draft uses the marker file.
    private let stagedTrailingLF: Bool?
    private(set) var text = ""
    private(set) var anchors: [Anchor] = []
    private(set) var isDirty = false
    private(set) var activeBlockID: Int?
    private(set) var navigationRevision = 0
    private(set) var revision = 0

    var remainingCount: Int { anchors.lazy.filter { $0.resolution == .pending }.count }
    var activeAnchor: Anchor? { anchors.first { $0.id == activeBlockID } }

    init(snapshot: MergeReviewSnapshot) {
        self.init(parsed: snapshot.parsed)
    }

    init(parsed: ParsedConflictFile) {
        source = parsed
        stagedTrailingLF = nil
        build(choices: [:])
    }

    /// Stage 0 already contains a complete resolution. Recover only the
    /// anchors and decisions, never rebuild the text from the old sides.
    init(reopening snapshot: MergeReviewSnapshot, result: String) throws {
        try Task.checkCancellation()
        let parsed = snapshot.parsed
        guard parsed.existsOnDisk, !parsed.isBinary, !result.utf8.contains(0) else {
            throw MergeReviewError.unsupported
        }
        let recovered = try MergeDraftReopen.recover(in: parsed, result: result)
        source = parsed
        text = result
        stagedTrailingLF = recovered.trailingLF
        anchors = recovered.anchors
        activeBlockID = anchors.first?.id
    }

    /// Import the in-place resolver's choices only when the worktree still matches.
    /// The snapshot may have enriched a missing diff3 base from the index.
    @discardableResult
    mutating func importChoices(from file: ParsedConflictFile) -> Bool {
        guard stagedTrailingLF == nil, !isDirty, !file.isBinary, file.existsOnDisk,
              file.path.utf8.elementsEqual(source.path.utf8),
              file.hasTrailingNewline == source.hasTrailingNewline,
              file.lineEnding == source.lineEnding,
              file.segments.count == source.segments.count else { return false }
        var choices: [Int: ConflictResolutionChoice] = [:]
        for (old, fresh) in zip(file.segments, source.segments) {
            switch (old, fresh) {
            case let (.context(_, _, a), .context(_, _, b)):
                guard Self.sameLines(a, b) else { return false }
            case let (.conflict(a), .conflict(b)):
                guard a.id == b.id, a.startLine == b.startLine, a.endLine == b.endLine,
                      Self.sameLines(a.oursLines, b.oursLines), Self.sameLines(a.theirsLines, b.theirsLines),
                      a.baseLines == nil || a.baseLines == b.baseLines else { return false }
                if a.isResolved { choices[a.id] = a.choice }
            default: return false
            }
        }
        if !choices.isEmpty {
            build(choices: choices)
            isDirty = true
            revision &+= 1
        }
        return true
    }

    private static func sameLines(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }

    private mutating func build(choices: [Int: ConflictResolutionChoice]) {
        // Count each chunk once. Repeated text.utf16.count on the growing result
        // would be quadratic on files with many non-ASCII conflicts.
        text = ""
        anchors.removeAll(keepingCapacity: true)
        var offset = 0
        for segment in source.segments {
            let piece: String
            switch segment {
            case .context(_, _, let lines):
                piece = Self.lines(lines)
            case .conflict(var block):
                block.choice = choices[block.id] ?? .unresolved
                piece = Self.lines(block.resolvedLines() ?? block.baseLines ?? block.oursLines)
                let resolution: Resolution
                switch block.choice {
                case .unresolved: resolution = .pending
                case .ours: resolution = .ours
                case .theirs: resolution = .theirs
                case .bothOursFirst, .bothTheirsFirst: resolution = .both
                case .custom: resolution = .manual
                }
                let adopted = resolution == .manual || resolution == .pending ? nil : resolution
                anchors.append(Anchor(block: block, range: NSRange(location: offset, length: piece.utf16.count),
                                      resolution: resolution, adopted: adopted, edited: resolution == .manual))
            }
            text += piece
            offset += piece.utf16.count
        }
        if !source.hasTrailingNewline, text.hasSuffix("\n") {
            text.removeLast()
            omitSeparator(at: offset - 1, before: anchors.count)
        }
        activeBlockID = (anchors.first { $0.resolution == .pending } ?? anchors.first)?.id
    }

    private mutating func omitSeparator(at end: Int, before limit: Int) {
        for index in (0..<limit).reversed() {
            let range = anchors[index].range
            guard NSMaxRange(range) > end else { break }
            let start = min(range.location, end)
            anchors[index].ending = range.location > end ? .afterFinalLine : .finalLine
            anchors[index].range = NSRange(location: start, length: end - start)
        }
    }

    private mutating func restoreSeparator(at end: Int, before limit: Int) {
        // The previous line owns the restored LF. Any intervening deletions
        // now sit just after it, even if all three started at the same offset.
        for index in (0..<limit).reversed() {
            let anchor = anchors[index]
            guard NSMaxRange(anchor.range) == end, anchor.ending != .ordinary else { break }
            anchors[index].ending = .ordinary
            if anchor.ending == .finalLine {
                anchors[index].range.length += 1
                break
            }
            anchors[index].range.location += 1
        }
    }

    mutating func navigate(by step: Int) {
        guard !anchors.isEmpty else { return }
        let current = anchors.firstIndex { $0.id == activeBlockID } ?? 0
        let next = (current + step % anchors.count + anchors.count) % anchors.count
        activeBlockID = anchors[next].id
        navigationRevision &+= 1
    }

    mutating func activate(_ id: Int) {
        if anchors.contains(where: { $0.id == id }) { activeBlockID = id }
    }

    private static func lines(_ lines: [String]) -> String {
        lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// Each result anchor owns the LF following its lines. At a shared boundary
    /// a typed newline before a block is context, not part of the next choice.
    @discardableResult
    mutating func edit(_ range: NSRange, replacingWith value: String) -> UndoEdit? {
        guard let inverse = replaceText(range, with: value) else { return nil }
        let lower = range.location, upper = NSMaxRange(range)
        let inserted = inverse.range.length
        let delta = inserted - range.length
        var firstTouched: Int?
        for index in anchors.indices {
            let original = anchors[index].range
            let start = original.location, end = NSMaxRange(original)
            let atEmpty = start == end && lower == start && range.length == 0
            let prefix = lower == start && range.length == 0 && !value.hasSuffix("\n")
            if upper <= start && !((atEmpty || prefix) && firstTouched == nil) {
                anchors[index].range.location += delta
                continue
            }
            if lower >= end && !atEmpty { continue }

            let contained = lower >= start && upper <= end
            if contained {
                anchors[index].range.length += delta
            } else {
                // A paste spanning context or several blocks belongs to none of
                // them. Only untouched fragments remain eligible for replacement.
                let left = max(0, lower - start), right = max(0, end - upper)
                anchors[index].range = NSRange(location: left > 0 ? start : lower + inserted,
                                               length: left + right)
                anchors[index].crossedBoundary = true
            }
            if anchors[index].ending != .ordinary {
                anchors[index].ending = anchors[index].range.length > 0 ? .finalLine : .ordinary
            }
            anchors[index].edited = true
            if anchors[index].resolution != .pending { anchors[index].resolution = .manual }
            if firstTouched == nil { firstTouched = anchors[index].id }
        }
        if let firstTouched { activeBlockID = firstTouched }
        return inverse
    }

    /// A manual confirmation changes review state even if the preview was kept verbatim.
    @discardableResult
    mutating func choose(_ choice: Resolution, for id: Int, replacingEdits: Bool = false) -> UndoEdit? {
        guard let index = anchors.firstIndex(where: { $0.id == id }) else { return nil }
        let anchor = anchors[index]
        let lines: [String]
        switch choice {
        case .pending: return nil
        case .manual:
            let inverse = replaceText(NSRange(location: anchor.range.location, length: 0), with: "")
            anchors[index].resolution = .manual
            activeBlockID = id
            return inverse
        case .ours: lines = anchor.block.oursLines
        case .theirs: lines = anchor.block.theirsLines
        case .both: lines = anchor.block.oursLines + anchor.block.theirsLines
        }
        guard !anchor.crossedBoundary, !anchor.edited || replacingEdits else { return nil }

        var target = anchor.range
        let tail = !(stagedTrailingLF ?? source.hasTrailingNewline) && NSMaxRange(target) == text.utf16.count &&
            (anchor.ending != .ordinary || !anchors[(index + 1)...].contains { $0.ending != .ordinary })
        let beforeNewline = NSMaxRange(target) < text.utf16.count && target.length > 0
            && (text as NSString).character(at: NSMaxRange(target) - 1) != 10
            && (text as NSString).character(at: NSMaxRange(target)) == 10
        var replacement = tail || beforeNewline ? lines.joined(separator: "\n") : Self.lines(lines)
        var separator = 0
        if tail {
            if anchor.ending == .afterFinalLine && !lines.isEmpty {
                replacement = "\n" + replacement
                separator = 1
            } else if lines.isEmpty && anchor.hasLines && target.location > 0 &&
                        (text as NSString).character(at: target.location - 1) == 10 {
                target.location -= 1
                target.length += 1
            }
        }
        // An explicit choice can accept the preview byte-for-byte. Record the
        // decision for undo without touching NSTextStorage or its layout.
        let replacementLength = replacement.utf16.count
        let unchanged = target.length == replacementLength &&
            (text as NSString).substring(with: target).utf8.elementsEqual(replacement.utf8)
        let editRange = unchanged ? NSRange(location: target.location, length: 0) : target
        guard let inverse = replaceText(editRange, with: unchanged ? "" : replacement) else { return nil }
        if separator > 0 {
            restoreSeparator(at: target.location, before: index)
        } else if target.location < anchor.range.location {
            omitSeparator(at: target.location, before: index)
        }
        anchors[index].range = NSRange(location: target.location + separator, length: replacementLength - separator)
        if tail && !lines.isEmpty {
            anchors[index].ending = .finalLine
        } else if tail && (target.location < anchor.range.location || anchor.ending == .afterFinalLine) {
            anchors[index].ending = .afterFinalLine
        } else {
            anchors[index].ending = .ordinary
        }
        anchors[index].resolution = choice
        anchors[index].adopted = choice
        anchors[index].edited = false
        for next in anchors.indices.dropFirst(index + 1) {
            anchors[next].range.location += replacementLength - target.length
            if tail { anchors[next].ending = anchors[index].ending == .ordinary ? .ordinary : .afterFinalLine }
        }
        activeBlockID = id
        return inverse
    }

    @discardableResult
    mutating func restore(_ edit: UndoEdit) -> UndoEdit? {
        guard documentID == edit.documentID,
              let inverse = replaceText(edit.range, with: edit.replacement) else { return nil }
        anchors = edit.anchors
        activeBlockID = edit.activeID
        isDirty = edit.dirty
        return inverse
    }

    private mutating func replaceText(_ range: NSRange, with value: String) -> UndoEdit? {
        let old = text as NSString
        guard range.location >= 0, range.location <= old.length,
              range.length >= 0, range.length <= old.length - range.location else { return nil }
        let inserted = NSRange(location: range.location, length: value.utf16.count)
        let inverse = UndoEdit(documentID: documentID, range: inserted, replacement: old.substring(with: range),
                               anchors: anchors, activeID: activeBlockID, dirty: isDirty)
        if range.length != 0 || !value.isEmpty {
            text = old.replacingCharacters(in: range, with: value)
        }
        isDirty = true
        revision &+= 1
        return inverse
    }
}
