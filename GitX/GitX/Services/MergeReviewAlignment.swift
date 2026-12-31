import Foundation

struct MergeReviewAlignment {
    var ours = [Int: NSRange]()
    var theirs = [Int: NSRange]()
    var base = [Int: [String]]()

    /// Use Git's line alignment against the merged context. A single NUL line
    /// cannot occur in any accepted text input. Each isolated replacement thus
    /// identifies an indexed span, including empty spans and repeated text.
    init(git: MergeReviewGit, parsed: ParsedConflictFile, versions: [Int: String]) async throws {
        var context = [String]()
        var anchors = [Int: ConflictBlock]()
        for segment in parsed.segments {
            switch segment {
            case .context(_, _, let lines):
                context += lines
            case .conflict(let block):
                anchors[context.count + 1] = block
                context.append("\0")
            }
        }
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("MergeReview-\(UUID())", isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: dir) }
        let template = dir.appendingPathComponent("context")
        try Data((context.joined(separator: "\n") + "\n").utf8).write(to: template, options: .withoutOverwriting)

        for (stage, text) in versions {
            if stage == 1 && anchors.values.allSatisfy({ $0.baseLines != nil }) { continue }
            var input = Data(text.utf8)
            if !input.isEmpty && input.last != 10 { input.append(10) }
            let patch = try await git.run([
                "diff", "--no-index", "--no-ext-diff", "--no-textconv", "--no-color",
                "--no-indent-heuristic", "--text", "-U0", "--inter-hunk-context=0", "--", "-", template.path
            ], input: input, limit: MergeReviewSource.byteLimit * 4, isDiff: true)
            var lines = text.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            let textLength = text.utf16.count
            var offsets = [0]
            for line in lines { offsets.append(offsets[offsets.count - 1] + line.utf16.count + 1) }

            for header in patch.split(separator: 10) where header.starts(with: "@@ -".utf8) {
                let fields = String(decoding: header.prefix(90), as: UTF8.self).split(separator: " ")
                guard fields.count >= 4, let row = Int(fields[2].dropFirst()), let block = anchors[row] else {
                    // A change spilling into adjacent context cannot establish the base reliably.
                    continue
                }
                let old = fields[1].dropFirst().split(separator: ",")
                guard let number = old.first.flatMap({ Int($0) }) else { continue }
                let count = old.count == 2 ? Int(old[1]) ?? -1 : 1
                let start = count == 0 ? number : number - 1
                guard start >= 0, count >= 0, start + count <= lines.count else { continue }
                let span = lines[start..<(start + count)]
                if stage == 1 {
                    base[block.id] = Array(span)
                    continue
                }
                let expected = stage == 2 ? block.oursLines : block.theirsLines
                guard span.elementsEqual(expected, by: { $0.utf8.elementsEqual($1.utf8) }) else { continue }
                let location = min(offsets[start], textLength)
                let range = NSRange(location: location, length: max(0, offsets[start + count] - location - 1))
                if stage == 2 { ours[block.id] = range } else { theirs[block.id] = range }
            }
        }
        guard ours.count == anchors.count, theirs.count == anchors.count else { throw MergeReviewError.unaligned }
    }
}
