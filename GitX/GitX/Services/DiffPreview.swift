import Foundation

/// Read omitted lines from the unmodified side of the exact patch Git produced.
/// Its blob exists even for an unstaged diff whose new side only exists on disk.
enum DiffPreview {
    // Bound the extra memory for a preview, including a multi-file stash.
    private static let maxBytes = 16 * 1024 * 1024
    private static let maxLines = 200_000

    static func parse(_ patch: String, at path: String, runner: GitRunner = .shared) async -> [DiffFile] {
        await addingContext(to: DiffParser.parse(diffText: patch)) { args, input, _ in
            try await runner.run(args: args, in: path, stdinData: input).stdout
        }
    }

    typealias BatchRead = (_ args: [String], _ input: Data, _ outputLimit: Int) async throws -> String

    /// Keep the caller's object access policy (including local-only, bounded reads in File History).
    /// A missing or unreadable base must not hide a patch that was already loaded successfully.
    static func addingContext(to files: [DiffFile], read: BatchRead) async -> [DiffFile] {
        var files = files
        let ids = files.map(baseBlob)
        let unique = Set(ids.compactMap { $0 })
        guard !unique.isEmpty, !Task.isCancelled,
              let originals = try? await loadBlobs(unique, read: read) else { return files }

        var remaining = maxLines
        for (index, id) in ids.enumerated() {
            guard !Task.isCancelled, remaining > 0 else { break }
            guard let id, let original = originals[id] else { continue }
            let gaps = contextGaps(for: files[index], original: original, limit: remaining)
            remaining -= gaps.values.reduce(0) { $0 + $1.lines.count }
            files[index].contextGaps = gaps
        }
        return files
    }

    private static func baseBlob(_ file: DiffFile) -> String? {
        guard !file.isBinary, !file.isTruncated, !file.hunks.isEmpty,
              !file.rawText.contains("\ndeleted file mode "),
              let header = file.rawText.range(of: "\nindex ") else { return nil }
        let id = file.rawText[header.upperBound...].prefix { $0.isHexDigit }
        guard (id.count == 40 || id.count == 64), id.contains(where: { $0 != "0" }) else { return nil }
        return String(id)
    }

    /// Batch both queries so a stash with many files still takes just two Git invocations.
    private static func loadBlobs(_ ids: Set<String>, read: BatchRead) async throws -> [String: String] {
        func request(_ flag: String, _ names: [String], payloadBytes: Int = 0) async throws -> String {
            try Task.checkCancellation()
            let input = Data((names.joined(separator: "\n") + "\n").utf8)
            // Allow for the SHA-256 ID, type, decimal size and delimiters of each batch record.
            return try await read(["cat-file", flag], input, payloadBytes + 128 * names.count)
        }
        let info = try await request("--batch-check", ids.sorted())
        var budget = maxBytes
        var requested: [String] = []
        for record in info.split(separator: "\n") {
            let fields = record.split(separator: " ")
            guard fields.count == 3, fields[1] == "blob", let size = Int(fields[2]),
                  size > 0, size <= budget else { continue }
            budget -= size
            requested.append(String(fields[0]))
        }
        guard !requested.isEmpty else { return [:] }

        let output = try await request("--batch", requested, payloadBytes: maxBytes - budget)
        var bytes = output.utf8[...]
        var originals: [String: String] = [:]
        for id in requested {
            try Task.checkCancellation()
            // --batch frames each blob as "<id> blob <byte count>\n<content>\n".
            guard let newline = bytes.firstIndex(of: 10) else { break }
            let fields = String(decoding: bytes[..<newline], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, fields[0] == id, fields[1] == "blob",
                  let size = Int(fields[2]), size > 0 else { break }
            let start = bytes.index(after: newline)
            guard let end = bytes.index(start, offsetBy: size, limitedBy: bytes.endIndex),
                  end < bytes.endIndex, bytes[end] == 10 else { break }
            originals[id] = String(decoding: bytes[start..<end], as: UTF8.self)
            bytes = bytes[bytes.index(after: end)...]
        }
        return originals
    }

    static func contextGaps(for file: DiffFile, original: String, limit: Int = maxLines) -> [Int: DiffContextGap] {
        guard !file.isBinary, !file.isTruncated, !file.hunks.isEmpty,
              !original.utf8.contains(0), limit > 0 else { return [:] }
        var lines = original.utf8.split(separator: 10, maxSplits: limit + 1, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count <= limit, !Task.isCancelled else { return [:] }

        var gaps: [Int: DiffContextGap] = [:]
        var old = 0, new = 0
        func appendGap(until end: Int, before index: Int) {
            guard end > old else { return }
            gaps[index] = DiffContextGap(oldStart: old + 1, newStart: new + 1,
                                         lines: lines[old..<end].map { String(decoding: $0, as: UTF8.self) })
        }
        for (index, hunk) in file.hunks.enumerated() {
            guard !Task.isCancelled else { return [:] }
            // A zero-count range starts just after the numbered line (e.g. -0,0).
            let oldOffset = hunk.oldStart - (hunk.oldCount == 0 ? 0 : 1)
            let newOffset = hunk.newStart - (hunk.newCount == 0 ? 0 : 1)
            guard oldOffset >= old, oldOffset <= lines.count, newOffset >= new,
                  oldOffset - old == newOffset - new, hunk.oldCount <= lines.count - oldOffset else { return [:] }
            appendGap(until: oldOffset, before: index)
            old = oldOffset
            new = newOffset
            // Reject transformed or incomplete previews rather than mixing different text.
            for line in hunk.lines {
                if line.oldLineNumber != nil {
                    guard old < lines.count, lines[old].elementsEqual(line.content.utf8) else { return [:] }
                    old += 1
                }
                if line.newLineNumber != nil { new += 1 }
            }
            guard old - oldOffset == hunk.oldCount, new - newOffset == hunk.newCount else { return [:] }
        }
        appendGap(until: lines.count, before: file.hunks.count)
        return gaps
    }
}
