import Darwin
import Foundation
import os

/// An immutable record of this worktree's file, conflict stages and Git operation.
struct MergeReviewSource: Sendable {
    static let byteLimit = 2 * 1024 * 1024
    let git: MergeReviewGit
    let original: MergeReviewFile
    let stages: [Int: Stage]
    let operation: [Data?]
    let forInlineEditor: Bool
    let resolution: MergeReviewResolved?

    struct Stage: Equatable, Sendable {
        let mode: String
        let oid: String
    }

    static func accepts(path: String) -> Bool {
        !path.isEmpty && !path.utf8.contains(0) &&
            path.utf8.split(separator: 47, omittingEmptySubsequences: false).allSatisfy {
                let part = String(decoding: $0, as: UTF8.self)
                return !part.isEmpty && part != "." && part != ".." && part.lowercased() != ".git"
            }
    }

    init(repoPath: String, path: String, runner: GitRunner, forInlineEditor: Bool = false,
         reopening: Bool = false) async throws {
        try Task.checkCancellation()
        guard repoPath.hasPrefix("/"), !repoPath.utf8.contains(0), Self.accepts(path: path),
              let dir = GitService.resolveGitDirectory(at: repoPath) else { throw MergeReviewError.unsupported }
        git = MergeReviewGit(repo: repoPath, dir: dir, path: path, runner: runner)
        operation = try git.operation()
        if reopening {
            let resolved = try await MergeReviewResolved.file(git)
            resolution = resolved
            stages = resolved.stages
        } else {
            resolution = nil
            stages = try await git.stages()
        }
        self.forInlineEditor = forInlineEditor
        original = try MergeReviewFile(repo: repoPath, path: path, read: forInlineEditor ? .inline : .bounded)
    }

    static func validateText(_ text: String) throws {
        guard !text.utf8.contains(0) else { throw MergeReviewError.unsupported }
        guard text.utf8.count <= byteLimit else { throw MergeReviewError.tooLarge }
        var lines = 1, length = 0
        for byte in text.utf8 {
            if byte == 10 {
                length = 0
                lines += 1
            } else {
                length += 1
            }
            guard lines <= 50_000, length <= 128 * 1024 else { throw MergeReviewError.tooLarge }
        }
    }

    static func text(_ data: Data) throws -> String {
        guard data.count <= byteLimit else { throw MergeReviewError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw MergeReviewError.unsupported }
        try validateText(text)
        return text
    }

    func snapshot() async throws -> MergeReviewSnapshot {
        let text = try Self.text(original.bytes)
        var names = stages.values.map(\.oid)
        if let resolution { names.append(resolution.conflict.oid) }
        let blobs = try await git.blobs(names, limit: names.count * (Self.byteLimit + 128))
        let versions = try stages.mapValues { entry in
            guard let data = blobs[entry.oid] else { throw MergeReviewError.unsupported }
            return try Self.text(data).replacingOccurrences(of: "\r\n", with: "\n")
        }
        guard let ours = versions[2], let theirs = versions[3] else { throw MergeReviewError.unsupported }
        var parsed: ParsedConflictFile
        if let resolution {
            parsed = try await resolution.parse(git: git, original: original, text: text, blobs: blobs)
        } else {
            parsed = try parseWorkingText(text)
        }
        let alignment = try await MergeReviewAlignment(git: git, parsed: parsed,
                                                       versions: versions.filter { (1...3).contains($0.key) })
        // Reuse the actual working context, including clean merges and manual edits.
        for index in parsed.segments.indices {
            guard case .conflict(let block) = parsed.segments[index], block.baseLines == nil,
                  let base = alignment.base[block.id] else { continue }
            parsed.segments[index] = .conflict(ConflictBlock(
                id: block.id, startLine: block.startLine, endLine: block.endLine,
                oursLabel: block.oursLabel, baseLabel: nil, theirsLabel: block.theirsLabel,
                oursLines: block.oursLines, baseLines: base, theirsLines: block.theirsLines
            ))
        }
        try Task.checkCancellation()
        return MergeReviewSnapshot(parsed: parsed, ours: ours, theirs: theirs,
                                   oursRanges: alignment.ours, theirsRanges: alignment.theirs,
                                   stagedResult: versions[0])
    }

    /// Git can insert LF-only markers into a CRLF file (and vice versa).
    /// Only count terminated content lines when choosing a reversible conversion.
    private func parseWorkingText(_ text: String) throws -> ParsedConflictFile {
        let parsed = ConflictParser.parse(text: text, path: git.path)
        let blocks = parsed.blocks
        guard !blocks.isEmpty else { throw MergeReviewError.unaligned }
        guard blocks.count <= 500 else { throw MergeReviewError.tooLarge }
        guard parsed.lineEnding == "\r\n" else { return parsed }
        var markers = Set<Int>()
        for block in blocks {
            markers.insert(block.startLine)
            markers.insert(block.endLine)
            let divider = block.startLine + 1 + block.oursLines.count
            markers.insert(divider)
            if let base = block.baseLines { markers.insert(divider + 1 + base.count) }
        }
        var usesCRLF: Bool?
        let lines = original.bytes.split(separator: 10, omittingEmptySubsequences: false)
        for (i, line) in lines.dropLast().enumerated() where !markers.contains(i + 1) {
            let crlf = line.last == 13
            if let usesCRLF, usesCRLF != crlf { throw MergeReviewError.mixedEndings }
            usesCRLF = crlf
        }
        guard usesCRLF == false else { return parsed }
        return ParsedConflictFile(path: parsed.path, lineEnding: "\n", hasTrailingNewline: parsed.hasTrailingNewline,
                                  isBinary: false, existsOnDisk: true, segments: parsed.segments)
    }
}

struct MergeReviewGit: Sendable {
    let repo: String
    let dir: String
    let path: String
    let runner: GitRunner

    /// Compare raw marker contents as well as the presence of the operation. Unmerged
    /// entries may also exist without MERGE_HEAD (e.g. after applying a stash).
    func operation() throws -> [Data?] {
        guard GitService.resolveGitDirectory(at: repo) == dir else { throw MergeReviewError.changed }
        return try ["HEAD", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD",
                    "rebase-merge/head-name", "rebase-apply/head-name"].map { name in
            let file = dir + "/" + name
            guard FileManager.default.fileExists(atPath: file) else { return nil }
            return try MergeReviewFile(repo: dir, path: name).bytes
        }
    }

    func stages(resolved: Bool = false, index: String? = nil) async throws -> [Int: MergeReviewSource.Stage] {
        let flags = resolved ? ["--stage", "--resolve-undo"] : ["--unmerged"]
        let data = try await run(["ls-files"] + flags + ["-z", "--", path], index: index,
                                 limit: resolved ? MergeReviewResolved.metadataLimit : 64 * 1024)
        return try Self.parseStages(data, path: path, resolved: resolved)
    }

    static func parseStages(_ data: Data, path: String, resolved: Bool) throws -> [Int: MergeReviewSource.Stage] {
        guard data.last == 0 else { throw MergeReviewError.unsupported }
        var stages = [Int: MergeReviewSource.Stage]()
        for row in data.split(separator: 0) {
            guard let tab = row.firstIndex(of: 9) else { throw MergeReviewError.unsupported }
            // Even with --literal-pathspecs, --resolve-undo can return records
            // for the same basename in other directories. Never mix their stages.
            guard row[(tab + 1)...].elementsEqual(path.utf8) else { continue }
            let fields = String(decoding: row[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, ["100644", "100755"].contains(fields[0]),
                  [40, 64].contains(fields[1].utf8.count),
                  fields[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let stage = Int(fields[2]), (0...3).contains(stage), stages[stage] == nil else {
                throw MergeReviewError.unsupported
            }
            stages[stage] = .init(mode: String(fields[0]), oid: String(fields[1]))
        }
        guard stages[2] != nil, stages[3] != nil, (stages[0] != nil) == resolved else {
            throw MergeReviewError.unsupported
        }
        return stages
    }

    func blobs(_ names: [String], limit: Int) async throws -> [String: Data] {
        let entries = Set(names)
        let input = Data(entries.map { "\($0)\n" }.joined().utf8)
        let data = try await run(["cat-file", "--batch"], input: input, limit: limit)
        var result = [String: Data]()
        var start = 0
        for oid in entries {
            guard let newline = data[start...].firstIndex(of: 10) else { throw MergeReviewError.unsupported }
            let header = String(decoding: data[start..<newline], as: UTF8.self).split(separator: " ")
            guard header.count == 3, header[0] == oid, header[1] == "blob",
                  let size = Int(header[2]), size >= 0, size < data.count - newline - 1 else {
                throw MergeReviewError.unsupported
            }
            let end = newline + 1 + size
            result[oid] = data[(newline + 1)..<end]
            start = end + 1
        }
        return result
    }

    /// Bound the raw pipe, before lossy string conversion or large allocations.
    @discardableResult
    func run(_ args: [String], input: Data? = nil, index: String? = nil,
             limit: Int = 64 * 1024, isDiff: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let bytes = OSAllocatedUnfairLock(initialState: Data())
        let result = try await runner.run(
            args: ["--literal-pathspecs", "--no-replace-objects"] + args,
            in: repo, stdinData: input, allowFailure: isDiff,
            extraEnvironment: ["GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0",
                               "GIT_DIR": dir, "GIT_WORK_TREE": repo, "GIT_INDEX_FILE": index ?? dir + "/index"]
        ) { handle in
            var data = Data()
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { throw MergeReviewError.tooLarge }
                data.append(chunk)
            }
            bytes.withLock { [data] in $0 = data }
        }
        try Task.checkCancellation()
        guard result.succeeded || (isDiff && result.exitCode == 1) else { throw MergeReviewError.unaligned }
        return bytes.withLock { $0 }
    }
}

struct MergeReviewFile: Equatable, Sendable {
    enum Read {
        case bounded, inline, matching(Data)
    }

    let bytes: Data
    let mode: mode_t
    let inode: ino_t
    let device: dev_t

    init(repo: String, path: String, read: Read = .bounded) throws {
        let root = open(repo, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard root >= 0 else { throw MergeReviewError.unsupported }
        defer { close(root) }
        try self.init(parent: root, path: path, read: read)
    }

    init(parent: Int32, path: String, read: Read) throws {
        let fd = openat(parent, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw MergeReviewError.unsupported }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw MergeReviewError.unsupported }
        guard let size = Int(exactly: info.st_size), size >= 0 else { throw MergeReviewError.tooLarge }
        if case .bounded = read, size > MergeReviewSource.byteLimit { throw MergeReviewError.tooLarge }
        if case .matching(let expected) = read, size != expected.count { throw MergeReviewError.changed }

        // The inline editor reads the whole file, independent of the three-pane
        // display budget. Subsequent checks reuse its bytes and compare in chunks.
        var data = Data()
        var offset = 0
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard chunk.count <= size - offset else { throw MergeReviewError.changed }
            if case .matching(let expected) = read {
                let start = expected.startIndex + offset
                guard chunk == expected[start..<(start + chunk.count)] else { throw MergeReviewError.changed }
            } else {
                if case .inline = read { try Task.checkCancellation() }
                data.append(chunk)
            }
            offset += chunk.count
        }
        guard offset == size else { throw MergeReviewError.changed }
        if case .matching(let expected) = read { bytes = expected } else { bytes = data }
        mode = info.st_mode
        inode = info.st_ino
        device = info.st_dev
    }
}
