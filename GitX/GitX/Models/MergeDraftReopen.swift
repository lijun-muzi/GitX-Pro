import Foundation

/// Relate conflict boundaries to a saved result without running Git or
/// replaying choices. Row numbers are local to the staged text. The editor
/// receives UTF-16 offsets, including a row's terminator when present.
enum MergeDraftReopen {
    private typealias Rows = Range<Int>
    private struct Option {
        let lines: [Int]
        let choice: ConflictResolutionChoice
    }

    private struct Block {
        let source: ConflictBlock
        let position: Int  // Number of preceding context lines.
        let options: [Option]
    }

    private struct Fence {
        let context: Int
        let result: Int
    }

    static func recover(in parsed: ParsedConflictFile, result: String) throws
        -> (anchors: [MergeDraft.Anchor], trailingLF: Bool) {
        // String equality folds canonically equivalent Unicode. Intern the
        // original bytes so e.g. a decomposed manual edit stays manual.
        var ids = [Data: Int]()
        func intern(_ key: Data) -> Int {
            if let known = ids[key] { return known }
            let next = ids.count
            ids[key] = next
            return next
        }
        func token(_ line: String) -> Int { intern(Data(line.utf8)) }
        var lines = result.utf8.split(separator: 10, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        ids.reserveCapacity(lines.count)
        var staged = lines.map { intern(Data($0)) }
        var offsets = [0]
        offsets.reserveCapacity(lines.count + 1)
        for (i, unit) in result.utf16.enumerated() where unit == 10 { offsets.append(i + 1) }
        if offsets.count == lines.count { offsets.append(result.utf16.count) }

        var context = [Int]()
        context.reserveCapacity(lines.count)
        var blocks = [Block]()
        var seen = Set<Int>()
        for segment in parsed.segments {
            switch segment {
            case .context(_, _, let rows):
                context.append(contentsOf: rows.map(token))
            case .conflict(let block):
                guard seen.insert(block.id).inserted else { throw MergeReviewError.unaligned }
                let ours = block.oursLines.map(token), theirs = block.theirsLines.map(token)
                var options = [Option(lines: ours, choice: .ours), Option(lines: theirs, choice: .theirs)]
                if !ours.isEmpty && !theirs.isEmpty {
                    options.append(Option(lines: ours + theirs, choice: .bothOursFirst))
                    options.append(Option(lines: theirs + ours, choice: .bothTheirsFirst))
                }
                if let base = block.baseLines {
                    options.append(Option(lines: base.map(token), choice: .unresolved))
                }
                blocks.append(Block(source: block, position: context.count, options: options))
            }
        }
        guard !blocks.isEmpty else { throw MergeReviewError.unaligned }
        try Task.checkCancellation()

        var trailingLF = result.isEmpty ? parsed.hasTrailingNewline : result.utf8.last == 10
        // With no final terminator, deleting the last conflict can expose
        // an empty context line. Its preceding LF is a separator. Restore
        // that zero-width row only if it makes the complete choices fit.
        if !parsed.hasTrailingNewline, result.isEmpty || trailingLF,
           let blank = ids[Data()], context.last == blank || blocks.last?.options.contains(where: {
               $0.lines.last == blank
           }) == true {
            func fits(_ rows: [Int]) -> Bool {
                exactRanges(blocks[...], context: context, missing: context.indices,
                            staged: rows, gap: rows.indices) != nil
            }
            if !fits(staged) && fits(staged + [blank]) {
                staged.append(blank)
                offsets.append(result.utf16.count)
                trailingLF = false
            }
        }

        let unique = uniquePositions(staged)
        let fences = boundaries(context, staged: staged, unique: unique)
        var anchors = [MergeDraft.Anchor]()
        let body = result as NSString
        for (left, right) in zip(fences, fences.dropFirst()) {
            let first = anchors.count
            guard first < blocks.count else { break }
            guard blocks[first].position <= right.context else { continue }
            var end = first + 1
            while end < blocks.count && blocks[end].position <= right.context { end += 1 }
            let group = blocks[first..<end]
            let gap = (left.result + 1)..<right.result
            let missing = (left.context + 1)..<right.context
            let spans: [Rows?]
            if group.count == 1 && missing.isEmpty {
                // Both neighbouring boundaries are known, even for arbitrary
                // manual text, a completely deleted block or an empty file.
                spans = [gap]
            } else if let exact = exactRanges(group, context: context, missing: missing, staged: staged, gap: gap) {
                spans = exact
            } else {
                spans = survivingChoices(group, context: context[missing], staged: staged, gap: gap, unique: unique)
            }

            var cursor = gap.lowerBound
            for (block, span) in zip(group, spans) {
                // Never guess a replacement range when a manual change has
                // erased the boundary between two blocks. Navigation and
                // editing remain available, but a side cannot replace it.
                let rows = span ?? (cursor..<cursor)
                cursor = rows.upperBound
                let start = offsets[rows.lowerBound], end = offsets[rows.upperBound]
                let range = NSRange(location: start, length: end - start)
                var original = block.source
                let match = span == nil ? nil : block.options.first { staged[rows].elementsEqual($0.lines) }
                original.choice = match?.choice ?? .unresolved
                let resolution: MergeDraft.Resolution
                switch original.choice {
                case .ours: resolution = .ours
                case .theirs: resolution = .theirs
                case .bothTheirsFirst, .bothOursFirst: resolution = .both
                default:
                    resolution = .manual
                    original.choice = .custom(body.substring(with: range))
                }
                var ending: MergeDraft.Anchor.Ending = .ordinary
                if rows.upperBound == staged.count, !staged.isEmpty, !trailingLF {
                    ending = rows.isEmpty ? .afterFinalLine : .finalLine
                }
                anchors.append(MergeDraft.Anchor(
                    block: original, range: range, ending: ending, resolution: resolution,
                    adopted: resolution == .manual ? nil : resolution,
                    edited: resolution == .manual, crossedBoundary: span == nil
                ))
            }
        }
        return (anchors, trailingLF)
    }

    /// A repeated line is not a reliable stand-alone landmark.
    private static func uniquePositions(_ lines: [Int]) -> [Int: Int] {
        var positions = Dictionary<Int, Int>(minimumCapacity: lines.count)
        for (index, line) in lines.enumerated() {
            positions[line] = positions[line] == nil ? index : -1
        }
        return positions
    }

    private static func boundaries(_ context: [Int], staged: [Int], unique: [Int: Int]) -> [Fence] {
        let source = uniquePositions(context)
        let pairs = context.enumerated().compactMap { i, line -> Fence? in
            guard source[line] == i, let row = unique[line], row >= 0 else { return nil }
            return Fence(context: i, result: row)
        }
        // Reordered context must not move an anchor across another one.
        // Only keep matches in order with every earlier and later match.
        var least = staged.count
        var ahead = Array(repeating: least, count: pairs.count)
        for i in pairs.indices.reversed() {
            ahead[i] = least
            least = min(least, pairs[i].result)
        }
        var previous = -1
        var fixed = [Fence(context: -1, result: -1)]
        for (i, pair) in pairs.enumerated() {
            if pair.result > previous && pair.result < ahead[i] { fixed.append(pair) }
            previous = max(previous, pair.result)
        }
        fixed.append(Fence(context: context.count, result: staged.count))

        // Repeated context is usable if the earliest and latest ordered
        // embeddings agree. Search disjoint intervals, never a whole file
        // per conflict.
        var fences = [Fence]()
        for (left, right) in zip(fixed, fixed.dropFirst()) {
            fences.append(left)
            let interval = (left.context + 1)..<right.context
            guard !interval.isEmpty else { continue }
            var first = [Int]()
            var row = left.result + 1
            for i in interval {
                while row < right.result && staged[row] != context[i] { row += 1 }
                guard row < right.result else { break }
                first.append(row)
                row += 1
            }
            guard first.count == interval.count else { continue }
            row = right.result
            for i in interval.reversed() {
                let j = i - interval.lowerBound
                row -= 1
                while row > first[j] && staged[row] != context[i] { row -= 1 }
                if first[j] != row { first[j] = -1 }
            }
            for (i, row) in zip(interval, first) where row >= 0 {
                fences.append(Fence(context: i, result: row))
            }
        }
        fences.append(Fence(context: context.count, result: staged.count))
        return fences
    }

    /// Adjacent conflicts and duplicate separators can admit several valid
    /// sequences of choices. Retain only spans shared by *all* complete paths.
    private static func exactRanges(_ blocks: ArraySlice<Block>, context: [Int], missing: Rows,
                                    staged: [Int], gap: Rows) -> [Rows?]? {
        var positions: Set<Int> = [gap.lowerBound]
        var layers = [(prefix: Int, spans: Set<Rows>)]()
        var start = missing.lowerBound
        for block in blocks {
            let prefix = context[start..<block.position]
            start = block.position
            var spans = Set<Rows>()
            for position in positions {
                let lower = position + prefix.count
                guard lower <= gap.upperBound, staged[position..<lower].elementsEqual(prefix) else { continue }
                for option in block.options {
                    let upper = lower + option.lines.count
                    if upper <= gap.upperBound && staged[lower..<upper].elementsEqual(option.lines) {
                        spans.insert(lower..<upper)
                    }
                }
            }
            // Bound the search on pathological runs of identical/empty alternatives.
            guard !spans.isEmpty, spans.count <= 64 else { return nil }
            layers.append((prefix.count, spans))
            positions = Set(spans.map(\.upperBound))
        }

        let suffix = context[start..<missing.upperBound]
        let last = gap.upperBound - suffix.count
        guard positions.contains(last), staged[last..<gap.upperBound].elementsEqual(suffix) else { return nil }
        positions = [last]
        var spans = [Rows?]()
        for layer in layers.reversed() {
            let valid = layer.spans.filter { positions.contains($0.upperBound) }
            spans.append(valid.count == 1 ? valid.first : nil)
            positions = Set(valid.map { $0.lowerBound - layer.prefix })
        }
        return spans.reversed()
    }

    /// If context was edited, an intact side may still be uniquely identifiable.
    /// Require a line unique to that conflict, verify the entire candidate and
    /// reject competing placements rather than swallowing surrounding edits.
    private static func survivingChoices(_ blocks: ArraySlice<Block>, context: ArraySlice<Int>,
                                         staged: [Int], gap: Rows, unique: [Int: Int]) -> [Rows?] {
        var owners = [Int: Int]()
        for line in context { owners[line] = -1 }
        for (i, block) in blocks.enumerated() {
            for option in block.options {
                for line in option.lines {
                    if let owner = owners[line], owner != i { owners[line] = -1 }
                    else { owners[line] = i }
                }
            }
        }

        let available = Set(staged[gap])
        var found = [Rows?]()
        var end = gap.lowerBound
        blockLoop: for (i, block) in blocks.enumerated() {
            // A nested match is also ambiguous: a neighbouring edit can
            // look like the second half of "keep both". Only the same
            // range (e.g. a side equal to the base) can be counted twice.
            var matches = Set<Rows>()
            for option in block.options where !option.lines.isEmpty && option.lines.count <= gap.count {
                guard let index = option.lines.firstIndex(where: { owners[$0] == i && (unique[$0] ?? -1) >= 0 }),
                      let position = unique[option.lines[index]] else {
                    // A repeated side may still compete with a longer one.
                    // If we cannot rule it out, protect the block without
                    // rescanning the entire gap for each possible start.
                    if option.lines.allSatisfy(available.contains) {
                        found.append(nil)
                        continue blockLoop
                    }
                    continue
                }
                let start = position - index, limit = start + option.lines.count
                if start >= gap.lowerBound, limit <= gap.upperBound,
                   staged[start..<limit].elementsEqual(option.lines) {
                    matches.insert(start..<limit)
                }
            }
            guard matches.count == 1, let match = matches.first else {
                found.append(nil)
                continue
            }
            guard match.lowerBound >= end else { return Array(repeating: nil, count: blocks.count) }
            found.append(match)
            end = match.upperBound
        }
        return found
    }
}
