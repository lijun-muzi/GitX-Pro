import Darwin
import Foundation
import os

/// Preserve the clicked version even if the workspace selection subsequently changes.
enum FileTraceOrigin: Hashable, Sendable {
    case workingTree(path: String, headPath: String?)
    case commit(path: String, hash: String)

    init(file: GitFileChange) {
        let headPath: String?
        if file.isUntracked || file.indexKind == .added || file.indexKind == .copied {
            // A deleted file may once have occupied this path. It isn't the new file.
            headPath = nil
        } else if file.indexKind == .renamed || file.workTreeKind == .renamed {
            headPath = file.oldPath ?? file.path
        } else {
            headPath = file.path
        }
        self = .workingTree(path: file.path, headPath: headPath)
    }

    var path: String {
        switch self {
        case .workingTree(let path, _), .commit(let path, _): return path
        }
    }

    var historyPath: String? {
        switch self {
        case .workingTree(_, let headPath): return headPath
        case .commit(let path, _): return path
        }
    }

    var revision: String {
        switch self {
        case .workingTree: return "HEAD"
        case .commit(_, let hash): return hash
        }
    }
}

struct FileHistoryEntry: Identifiable, Hashable, Sendable {
    let hash: String
    let author: String
    let date: Date
    let subject: String
    let status: String
    let path: String
    let oldPath: String?

    var id: String { hash }
    var origin: FileTraceOrigin { .commit(path: path, hash: hash) }
}

struct FileHistory: Sendable {
    let entries: [FileHistoryEntry]
    let hasMore: Bool
}

struct FileBlameLine: Identifiable, Sendable {
    let number: Int
    let hash: String? // Git's all-zero object ID denotes an uncommitted line.
    let author: String
    let code: String // Bounded preview only, never retain a minified file in a single row.
    let isTruncated: Bool

    var id: Int { number }
}

enum FileTraceError: LocalizedError, Equatable {
    case invalidTarget, missing, unsupported, binary, noHistory, tooLarge, outputLimit, malformed

    var errorDescription: String? {
        switch self {
        case .invalidTarget: return L10n.t("文件路径或提交 ID 无效。", "Invalid file path or commit ID.")
        case .missing:
            return L10n.t("此版本中文件已删除或不存在。请在文件历史中选择较早的提交。",
                          "The file is deleted or missing in this version. Select an earlier commit in File History.")
        case .unsupported:
            return L10n.t("逐行归属仅支持普通文件，无法读取符号链接或目录。",
                          "Blame is only available for regular files. Links and directories are unsupported.")
        case .binary:
            return L10n.t("无法显示二进制或非 UTF-8 文件的逐行归属。", "Blame requires a UTF-8 text file.")
        case .noHistory:
            return L10n.t("此文件尚无提交记录。", "This file has no committed history.")
        case .tooLarge:
            return L10n.t("文件过大，逐行归属限 1 MiB、5,000 行以内。", "Blame is limited to 1 MiB and 5,000 lines.")
        case .outputLimit:
            return L10n.t("Git 输出过大，已停止加载。", "Git output is too large to display.")
        case .malformed:
            return L10n.t("无法解析 Git 返回的文件记录。", "Could not read the file records returned by Git.")
        }
    }
}

/// Nonisolated async methods keep file I/O, Git and parsing off the main actor.
struct FileTraceService: Sendable {
    let repositoryPath: String
    var runner: GitRunner = .shared

    static let historyLimit = 200
    static let byteLimit = 1_048_576
    static let lineLimit = 5_000
    static let previewByteLimit = 2_048

    func history(_ origin: FileTraceOrigin, limit: Int = historyLimit) async throws -> FileHistory {
        try validate(origin)
        guard let path = origin.historyPath else { return FileHistory(entries: [], hasMore: false) }
        let count = min(max(1, limit), Self.historyLimit)
        // Follow the actual rename on the merged branch. Treating the merge's
        // first-parent diff as another rename can hide the branch's later edits.
        let data = try await git([
            "log", "--follow", "--find-renames", "--topo-order", "--diff-merges=off",
            "--no-show-signature", "--no-color", "--no-notes", "--no-ext-diff", "--no-textconv",
            "--max-count=\(count + 1)", "--format=%x00%H%x00%an%x00%at%x00%s",
            "--name-status", "-z", origin.revision, "--", path
        ])
        // An empty field marks each commit. Even a literal path can produce several
        // -z records if a directory previously occupied that name.
        var fields = data.split(separator: 0, omittingEmptySubsequences: false)[...]
        func nextField() throws -> String {
            guard let bytes = fields.popFirst(), let text = String(data: bytes, encoding: .utf8) else {
                throw FileTraceError.malformed
            }
            return text
        }
        var entries: [FileHistoryEntry] = []
        var trackedPath = path
        while fields.count > 1 {
            try Task.checkCancellation()
            guard try nextField().isEmpty else { throw FileTraceError.malformed }
            let hash = try nextField()
            let author = try nextField()
            guard Self.isObjectID(hash), let timestamp = try Int64(nextField()) else { throw FileTraceError.malformed }
            let subject = try nextField()
            var entry: FileHistoryEntry?
            while fields.first?.isEmpty == false {
                guard let status = try nextField().drop(while: { $0 == "\n" }).first else { throw FileTraceError.malformed }
                let oldPath = (status == "R" || status == "C") ? try nextField() : nil
                let filePath = try nextField()
                guard filePath == trackedPath else { continue }
                if let oldPath { try validatePath(oldPath) }
                entry = FileHistoryEntry(hash: hash, author: author, date: Date(timeIntervalSince1970: Double(timestamp)),
                                         subject: subject, status: String(status), path: filePath, oldPath: oldPath)
            }
            guard let entry else { continue }
            if entries.count == count { return FileHistory(entries: entries, hasMore: true) }
            entries.append(entry)
            trackedPath = entry.oldPath ?? entry.path
        }
        return FileHistory(entries: entries, hasMore: false)
    }

    func diff(_ entry: FileHistoryEntry) async throws -> [DiffFile] {
        try validate(entry.origin)
        if let oldPath = entry.oldPath { try validatePath(oldPath) }
        // Include both paths for rename detection. Cap the patch before DiffParser allocates lines.
        let paths = [entry.oldPath, entry.path].compactMap { $0 }
        let data = try await git([
            "show", "--format=", "--no-show-signature", "--no-color", "--no-ext-diff", "--no-textconv",
            "--root", "--diff-merges=first-parent", "--find-renames", "--submodule=short",
            "--src-prefix=a/", "--dst-prefix=b/", "--unified=3", "--full-index", entry.hash, "--"
        ] + paths)
        // Use the old blob from this exact first-parent patch, even across a rename.
        // Filter directory replacements before asking for any additional objects.
        let files = DiffParser.parse(diffText: String(decoding: data, as: UTF8.self))
            .filter { $0.newPath == entry.path }
        let preview = await DiffPreview.addingContext(to: files) { args, input, limit in
            let output = try await git(args, input: input, maxBytes: limit)
            guard let text = String(data: output, encoding: .utf8) else { throw FileTraceError.binary }
            return text
        }
        try Task.checkCancellation()
        return preview
    }

    func blame(_ origin: FileTraceOrigin) async throws -> [FileBlameLine] {
        try validate(origin)
        guard let path = origin.historyPath else { throw FileTraceError.noHistory }
        let info = try await git(["ls-tree", "-lz", origin.revision, "--", path])
        guard !info.isEmpty else { throw FileTraceError.missing }
        let fields = String(decoding: info.prefix { $0 != 9 }, as: UTF8.self).split(separator: " ")
        guard fields.count == 4, fields[0] == "100644" || fields[0] == "100755",
              fields[1] == "blob", let size = Int(fields[3]) else { throw FileTraceError.unsupported }
        guard size <= Self.byteLimit else { throw FileTraceError.tooLarge }

        let contents: Data
        var args = ["blame", "--line-porcelain", "--encoding=UTF-8", "--no-progress", "--no-textconv"]
        let input: Data?
        switch origin {
        case .workingTree(let currentPath, _):
            // Feed the checked snapshot to Git against the pre-rename HEAD path.
            contents = try readWorkingFile(currentPath)
            input = contents
            args += ["--contents", "-"]
        case .commit(_, let hash):
            contents = try await git(["cat-file", "blob", String(fields[2])], maxBytes: Self.byteLimit)
            input = nil
            args.append(hash)
        }
        guard !contents.isEmpty else { return [] }
        guard !contents.contains(0), String(data: contents, encoding: .utf8) != nil else { throw FileTraceError.binary }
        let lineCount = contents.reduce(contents.last == 10 ? 0 : 1) { $0 + ($1 == 10 ? 1 : 0) }
        guard lineCount <= Self.lineLimit else { throw FileTraceError.tooLarge }
        let output = try await git(args + ["--", path], input: input, maxBytes: 8 * Self.byteLimit)
        return try parseBlame(output)
    }

    private func parseBlame(_ output: Data) throws -> [FileBlameLine] {
        // Split on LF bytes, preserving indentation, empty source lines and CRLF.
        var lines = output.split(separator: 10).makeIterator()
        var result: [FileBlameLine] = []
        while let header = lines.next() {
            try Task.checkCancellation()
            let parts = String(decoding: header, as: UTF8.self).split(separator: " ")
            guard parts.count >= 3, Self.isObjectID(String(parts[0])),
                  let number = Int(parts[2]), number == result.count + 1 else { throw FileTraceError.malformed }
            guard number <= Self.lineLimit else { throw FileTraceError.tooLarge }
            let hash = parts[0].allSatisfy { $0 == "0" } ? nil : String(parts[0])
            var author: String?
            while let field = lines.next() {
                if field.first == 9 {
                    guard let author else { throw FileTraceError.malformed }
                    let code = field.dropFirst().dropLast(field.last == 13 ? 1 : 0)
                    // A single grapheme can contain arbitrarily many bytes. Bound by bytes
                    // and stop before any partial UTF-8 scalar, before SwiftUI sees the row.
                    var end = min(code.startIndex + Self.previewByteLimit, code.endIndex)
                    while end > code.startIndex, end < code.endIndex, code[end] & 0xc0 == 0x80 { end -= 1 }
                    result.append(FileBlameLine(number: number, hash: hash, author: author,
                                                code: String(decoding: code[..<end], as: UTF8.self),
                                                isTruncated: end < code.endIndex))
                    break
                }
                if field.starts(with: "author ".utf8) {
                    author = String(decoding: field.dropFirst(7), as: UTF8.self)
                }
            }
            guard result.count == number else { throw FileTraceError.malformed }
        }
        return result
    }

    private func validate(_ origin: FileTraceOrigin) throws {
        try Task.checkCancellation()
        try validatePath(origin.path)
        if let path = origin.historyPath { try validatePath(path) }
        if case .commit(_, let hash) = origin, !Self.isObjectID(hash) { throw FileTraceError.invalidTarget }
    }

    private static func isObjectID(_ text: String) -> Bool {
        (text.utf8.count == 40 || text.utf8.count == 64) && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private func validatePath(_ path: String) throws {
        guard !path.isEmpty, !path.utf8.contains(0) else { throw FileTraceError.invalidTarget }
        for part in path.utf8.split(separator: 47, omittingEmptySubsequences: false) {
            let name = String(decoding: part, as: UTF8.self)
            guard !name.isEmpty, name != ".", name != "..", name.lowercased() != ".git" else {
                throw FileTraceError.invalidTarget
            }
        }
    }

    private func readWorkingFile(_ path: String) throws -> Data {
        let root = open(repositoryPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw GitError.directoryNotFound(repositoryPath) }
        defer { close(root) }
        // Reject symlinks in every component atomically, including parent directories.
        let fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR: throw FileTraceError.missing
            case ELOOP: throw FileTraceError.unsupported
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw FileTraceError.unsupported }
        guard info.st_size <= Self.byteLimit else { throw FileTraceError.tooLarge }
        let data = try handle.read(upToCount: Self.byteLimit + 1) ?? Data()
        guard data.count <= Self.byteLimit else { throw FileTraceError.tooLarge }
        return data
    }

    private func git(_ args: [String], input: Data? = nil, maxBytes: Int = 2 * byteLimit) async throws -> Data {
        try Task.checkCancellation()
        let result = OSAllocatedUnfairLock(initialState: Data())
        try await runner.run(
            args: ["--literal-pathspecs", "-c", "core.quotePath=false"] + args,
            in: repositoryPath, stdinData: input,
            extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1"]
        ) { handle in
            var data = Data()
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard data.count + chunk.count <= maxBytes else { throw FileTraceError.outputLimit }
                data.append(chunk)
            }
            result.withLock { [data] in $0 = data }
        }
        try Task.checkCancellation()
        return result.withLock { $0 }
    }
}
