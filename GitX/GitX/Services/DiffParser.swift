import Foundation

enum DiffParser {
    static func parse(diffText: String, maxLines: Int = 6000) -> [DiffFile] {
        guard !diffText.isEmpty else { return [] }

        // Git delimits records with LF. Swift treats CRLF as one Character, so split
        // on bytes to keep each original CR in the hunk for git apply.
        let rawLines = diffText.utf8.split(separator: 10, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        var files: [DiffFile] = []

        var currentOldPath: String?
        var currentNewPath: String?
        var currentIsBinary = false
        var currentIsTruncated = false
        var currentHunks: [DiffHunk] = []
        var currentRawLines: [String] = []

        var hunkHeader: String?
        var hunkOldStart = 0
        var hunkOldCount = 0
        var hunkNewStart = 0
        var hunkNewCount = 0
        var oldCursor = 0
        var newCursor = 0
        var hunkLines: [DiffLine] = []

        var nextLineID = 1
        var nextHunkID = 1
        var totalParsedLines = 0

        func flushHunk() {
            guard let header = hunkHeader else { return }
            let highlighted = applyInlineHighlights(to: hunkLines)
            currentHunks.append(DiffHunk(
                id: nextHunkID,
                header: header,
                oldStart: hunkOldStart,
                oldCount: hunkOldCount,
                newStart: hunkNewStart,
                newCount: hunkNewCount,
                lines: highlighted
            ))
            nextHunkID += 1
            hunkHeader = nil
            hunkLines.removeAll(keepingCapacity: true)
        }

        func flushFile() {
            flushHunk()
            if let newPath = currentNewPath ?? currentOldPath {
                files.append(DiffFile(
                    oldPath: currentOldPath,
                    newPath: newPath,
                    isBinary: currentIsBinary,
                    isTruncated: currentIsTruncated,
                    hunks: currentHunks,
                    rawText: currentRawLines.joined(separator: "\n")
                ))
            }
            currentOldPath = nil
            currentNewPath = nil
            currentIsBinary = false
            currentIsTruncated = false
            currentHunks.removeAll(keepingCapacity: true)
            currentRawLines.removeAll(keepingCapacity: true)
        }

        for (idx, line) in rawLines.enumerated() {
            if idx == rawLines.count - 1 && line.isEmpty {
                continue
            }

            if line.hasPrefix("diff --git ") {
                flushFile()
                currentRawLines.append(line)
                let pair = parseGitHeaderPaths(line)
                currentOldPath = pair.old
                currentNewPath = pair.new
                continue
            }

            if totalParsedLines >= maxLines {
                currentIsTruncated = true
                continue
            }

            currentRawLines.append(line)

            if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
                currentIsBinary = true
                continue
            }

            // A pure rename/copy has no ---/+++ lines. These headers have no a/ or b/ prefix.
            if hunkHeader == nil, line.hasPrefix("rename ") || line.hasPrefix("copy ") {
                let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { continue }
                if parts[1] == "from" { currentOldPath = decodePath(String(parts[2])) }
                if parts[1] == "to" { currentNewPath = decodePath(String(parts[2])) }
                continue
            }

            if line.hasPrefix("--- ") && hunkHeader == nil {
                let path = stripDiffPrefix(String(line.dropFirst(4)), prefix: "a/")
                if path != "/dev/null" {
                    currentOldPath = path
                }
                continue
            }

            if line.hasPrefix("+++ ") && hunkHeader == nil {
                let path = stripDiffPrefix(String(line.dropFirst(4)), prefix: "b/")
                if path != "/dev/null" {
                    currentNewPath = path
                }
                continue
            }

            if line.hasPrefix("@@ ") {
                flushHunk()
                hunkHeader = line
                if let range = parseHunkHeader(line) {
                    hunkOldStart = range.oldStart
                    hunkOldCount = range.oldCount
                    hunkNewStart = range.newStart
                    hunkNewCount = range.newCount
                    oldCursor = range.oldStart
                    newCursor = range.newStart
                }
                continue
            }

            guard hunkHeader != nil else { continue }

            totalParsedLines += 1
            if line.hasPrefix("+") {
                hunkLines.append(DiffLine(
                    id: nextLineID,
                    kind: .addition,
                    oldLineNumber: nil,
                    newLineNumber: newCursor,
                    content: String(line.dropFirst())
                ))
                newCursor += 1
            } else if line.hasPrefix("-") {
                hunkLines.append(DiffLine(
                    id: nextLineID,
                    kind: .deletion,
                    oldLineNumber: oldCursor,
                    newLineNumber: nil,
                    content: String(line.dropFirst())
                ))
                oldCursor += 1
            } else if line.hasPrefix(" ") {
                hunkLines.append(DiffLine(
                    id: nextLineID,
                    kind: .context,
                    oldLineNumber: oldCursor,
                    newLineNumber: newCursor,
                    content: String(line.dropFirst())
                ))
                oldCursor += 1
                newCursor += 1
            } else if line.hasPrefix("\\") {
                hunkLines.append(DiffLine(
                    id: nextLineID,
                    kind: .meta,
                    oldLineNumber: nil,
                    newLineNumber: nil,
                    content: line
                ))
            } else {
                hunkLines.append(DiffLine(
                    id: nextLineID,
                    kind: .context,
                    oldLineNumber: oldCursor,
                    newLineNumber: newCursor,
                    content: line
                ))
                oldCursor += 1
                newCursor += 1
            }
            nextLineID += 1
        }

        flushFile()
        return files
    }

    /// Generates a valid unified diff patch for a single hunk suitable for `git apply`.
    static func buildHunkPatch(filePath: String, oldPath: String? = nil, hunk: DiffHunk) -> String {
        let aPath = patchPath("a/" + (oldPath ?? filePath))
        let bPath = patchPath("b/" + filePath)
        var lines: [String] = []
        lines.append("diff --git \(aPath) \(bPath)")
        lines.append("--- \(aPath)")
        lines.append("+++ \(bPath)")
        lines.append(hunk.header)

        for line in hunk.lines {
            switch line.kind {
            case .context:
                lines.append(" " + line.content)
            case .addition:
                lines.append("+" + line.content)
            case .deletion:
                lines.append("-" + line.content)
            case .meta:
                lines.append(line.content)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Computes paired deletion/addition inline character highlight ranges using common prefix/suffix.
    private static func applyInlineHighlights(to lines: [DiffLine]) -> [DiffLine] {
        var result = lines
        var i = 0
        while i < result.count {
            if result[i].kind == .deletion {
                let delStart = i
                while i < result.count && result[i].kind == .deletion { i += 1 }
                let delEnd = i
                let addStart = i
                while i < result.count && result[i].kind == .addition { i += 1 }
                let addEnd = i

                let pairCount = min(delEnd - delStart, addEnd - addStart)
                for p in 0..<pairCount {
                    let dIdx = delStart + p
                    let aIdx = addStart + p
                    let (dRanges, aRanges) = diffCharacterRanges(
                        old: result[dIdx].content,
                        new: result[aIdx].content
                    )
                    result[dIdx].highlightRanges = dRanges
                    result[aIdx].highlightRanges = aRanges
                }
            } else {
                i += 1
            }
        }
        return result
    }

    private static func diffCharacterRanges(old: String, new: String) -> ([Range<Int>], [Range<Int>]) {
        // Long lines are displayed intact in wrap mode, but never need a full character array here.
        let oldChars = Array(old.prefix(501))
        let newChars = Array(new.prefix(501))
        let oldLen = oldChars.count
        let newLen = newChars.count

        if oldLen == 0 || newLen == 0 || oldLen > 500 || newLen > 500 {
            return ([], [])
        }

        var prefix = 0
        let minLen = min(oldLen, newLen)
        while prefix < minLen && oldChars[prefix] == newChars[prefix] {
            prefix += 1
        }

        var suffix = 0
        while suffix < (minLen - prefix) && oldChars[oldLen - 1 - suffix] == newChars[newLen - 1 - suffix] {
            suffix += 1
        }

        let oldChangedEnd = oldLen - suffix
        let newChangedEnd = newLen - suffix

        // Only highlight when the lines share meaningful similarity
        let shared = prefix + suffix
        let maxLen = max(oldLen, newLen)
        guard shared > 0 && Double(shared) / Double(maxLen) >= 0.2 else {
            return ([], [])
        }

        let oldRange = prefix < oldChangedEnd ? [prefix..<oldChangedEnd] : []
        let newRange = prefix < newChangedEnd ? [prefix..<newChangedEnd] : []
        return (oldRange, newRange)
    }

    private static func parseGitHeaderPaths(_ line: String) -> (old: String?, new: String?) {
        let rest = line.dropFirst("diff --git ".count)
        // Spaces alone do not trigger Git quoting. For same-path binary/mode
        // changes even " b/" can be part of the name, so prefer the midpoint.
        let middle = rest.index(rest.startIndex, offsetBy: rest.count / 2)
        let separator: String.Index
        if rest[middle...].hasPrefix(" b/") || rest[middle...].hasPrefix(" \"b/") {
            separator = middle
        } else if let split = rest.range(of: " \"b/") ?? rest.range(of: " b/") ?? rest.range(of: " ") {
            separator = split.lowerBound
        } else {
            return (nil, String(rest))
        }
        return (
            stripDiffPrefix(String(rest[..<separator]), prefix: "a/"),
            stripDiffPrefix(String(rest[separator...].dropFirst()), prefix: "b/")
        )
    }

    private static func stripDiffPrefix(_ path: String, prefix: String) -> String {
        // Git appends a tab to ---/+++ paths containing a space.
        let cleaned = decodePath(path.hasSuffix("\t") ? String(path.dropLast()) : path)
        return cleaned.hasPrefix(prefix) ? String(cleaned.dropFirst(prefix.count)) : cleaned
    }

    // Git quotes paths using C escapes. Octal sequences encode UTF-8 bytes,
    // not Unicode scalars. Never unescape an unquoted path or a hunk body.
    private static func decodePath(_ path: String) -> String {
        guard path.first == "\"", path.last == "\"", path.utf8.count >= 2 else { return path }
        var input = path.utf8.dropFirst().dropLast().makeIterator()
        var bytes: [UInt8] = []
        while let byte = input.next() {
            guard byte == UInt8(ascii: "\\") else {
                bytes.append(byte)
                continue
            }
            guard let escape = input.next() else { return path }
            switch Unicode.Scalar(escape) {
            case "\"", "\\": bytes.append(escape)
            case "a": bytes.append(7)
            case "b": bytes.append(8)
            case "t": bytes.append(9)
            case "n": bytes.append(10)
            case "v": bytes.append(11)
            case "f": bytes.append(12)
            case "r": bytes.append(13)
            case "0"..."3":
                let zero = UInt8(ascii: "0")
                let octal = zero...UInt8(ascii: "7")
                guard let second = input.next(), let third = input.next(),
                      octal.contains(second), octal.contains(third) else { return path }
                bytes.append((escape - zero) * 64 + (second - zero) * 8 + (third - zero))
            default: return path
            }
        }
        return String(bytes: bytes, encoding: .utf8) ?? path
    }

    /// Encode literal paths only when writing a new patch for git apply.
    static func patchPath(_ path: String) -> String {
        let special = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: " \"\\"))
        guard path.rangeOfCharacter(from: special) != nil else { return path }
        var result = "\""
        for scalar in path.unicodeScalars {
            switch scalar {
            case "\"", "\\":
                result.append("\\")
                result.unicodeScalars.append(scalar)
            case "\0"..."\u{1f}", "\u{7f}": result += String(format: "\\%03o", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    private static func parseHunkHeader(_ header: String) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int)? {
        // @@ -oldStart,oldCount +newStart,newCount @@
        let scanner = header.split(separator: " ")
        guard scanner.count >= 3 else { return nil }
        let oldPart = scanner[1].dropFirst() // drop '-'
        let newPart = scanner[2].dropFirst() // drop '+'

        let oldNums = oldPart.split(separator: ",").compactMap { Int($0) }
        let newNums = newPart.split(separator: ",").compactMap { Int($0) }
        guard let oldStart = oldNums.first, let newStart = newNums.first else { return nil }
        let oldCount = oldNums.count > 1 ? oldNums[1] : 1
        let newCount = newNums.count > 1 ? newNums[1] : 1
        return (oldStart, oldCount, newStart, newCount)
    }
}
