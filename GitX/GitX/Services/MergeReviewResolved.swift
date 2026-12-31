import Darwin
import Foundation
import os

/// REUC survives some aborts and does not identify its merge. Require both the
/// current parents' entries and the original conflicted tree written by ort.
/// Reading that tree keeps the real hunk boundaries, labels and automatic edits.
struct MergeReviewResolved: Sendable {
    typealias Stage = MergeReviewSource.Stage
    let merge: Merge
    let stages: [Int: Stage]
    let conflict: Stage

    struct Merge: Sendable {
        let head: String
        let incoming: String
        let base: String
        let tree: String
        private let marker: MergeReviewFile
        private let automatic: MergeReviewFile

        init?(_ git: MergeReviewGit) async throws {
            guard let marker = try? MergeReviewFile(repo: git.dir, path: "MERGE_HEAD"),
                  let automatic = try? MergeReviewFile(repo: git.dir, path: "AUTO_MERGE"),
                  let incoming = Self.objectID(marker.bytes), let tree = Self.objectID(automatic.bytes),
                  try git.operation().dropFirst(2).allSatisfy({ $0 == nil }),
                  let head = Self.objectID(try await git.run(["rev-parse", "--verify", "HEAD^{commit}"])),
                  let base = Self.objectID(try await git.run(["merge-base", "--all", head, incoming], isDiff: true))
            else { return nil }
            self.head = head
            self.incoming = incoming
            self.base = base
            self.tree = tree
            self.marker = marker
            self.automatic = automatic
        }

        // Do not interpret multiple merge heads, revision expressions or ref names.
        private static func objectID(_ bytes: Data) -> String? {
            let id = bytes.last == 10 ? bytes.dropLast() : bytes
            guard (id.count == 40 || id.count == 64),
                  id.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            return String(decoding: id, as: UTF8.self)
        }

        func verify(_ git: MergeReviewGit) async throws {
            guard try await Self.objectID(git.run(["rev-parse", "--verify", "HEAD^{commit}"])) == head,
                  try MergeReviewFile(repo: git.dir, path: "MERGE_HEAD") == marker,
                  try MergeReviewFile(repo: git.dir, path: "AUTO_MERGE") == automatic else {
                throw MergeReviewError.changed
            }
        }
    }

    static func file(_ git: MergeReviewGit) async throws -> Self {
        guard let merge = try await Merge(git),
              let item = try await candidates(git, paths: [git.path], merge: merge).first else {
            throw MergeReviewError.unavailable
        }
        return item.resolution
    }

    static func paths(in repo: String, runner: GitRunner) async throws -> [String] {
        try Task.checkCancellation()
        guard repo.hasPrefix("/"), !repo.utf8.contains(0),
              let dir = GitService.resolveGitDirectory(at: repo),
              FileManager.default.fileExists(atPath: dir + "/MERGE_HEAD") else { return [] }
        let git = MergeReviewGit(repo: repo, dir: dir, path: "", runner: runner)
        let undo = try await git.run(["ls-files", "--resolve-undo", "-z"], limit: metadataLimit)
        guard !undo.isEmpty, let merge = try await Merge(git) else { return [] }

        // Only pass REUC paths to the index and tree queries. Keep path arguments
        // bounded, and compare original UTF-8 bytes even for canonically equal names.
        var seen = Set<Data>()
        var batch = [String]()
        var length = 0
        var result = [String]()
        for row in undo.split(separator: 0) {
            guard let tab = row.firstIndex(of: 9) else { continue }
            let bytes = row[(tab + 1)...]
            guard seen.insert(bytes).inserted, let path = String(data: bytes, encoding: .utf8),
                  MergeReviewSource.accepts(path: path) else { continue }
            if length + bytes.count > 32 * 1024 || batch.count >= 256 {
                result += try await supported(git, paths: batch, merge: merge)
                batch.removeAll(keepingCapacity: true)
                length = 0
            }
            batch.append(path)
            length += bytes.count
        }
        result += try await supported(git, paths: batch, merge: merge)
        try await merge.verify(git)
        return result
    }

    private typealias Candidate = (path: String, resolution: Self)
    static let metadataLimit = 8 * 1024 * 1024

    private static func candidates(_ git: MergeReviewGit, paths: [String], merge: Merge) async throws -> [Candidate] {
        guard !paths.isEmpty else { return [] }
        let index = try await git.run(["ls-files", "--stage", "--resolve-undo", "-z", "--"] + paths,
                                      limit: metadataLimit)
        let requested = Set(paths.map { Data($0.utf8) })
        var entries = [Data: [Int: Stage]]()
        for row in index.split(separator: 0) {
            guard let tab = row.firstIndex(of: 9) else { continue }
            let key = row[(tab + 1)...]
            guard requested.contains(key) else { continue }
            let fields = String(decoding: row[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, let stage = Int(fields[2]) else { continue }
            entries[key, default: [:]][stage] = Stage(mode: String(fields[0]), oid: String(fields[1]))
        }
        let eligible = paths.filter { path in
            guard let stages = entries[Data(path.utf8)] else { return false }
            return stages[0] != nil && stages[2] != nil && stages[3] != nil &&
                stages.values.allSatisfy { $0.mode == "100644" || $0.mode == "100755" }
        }
        guard !eligible.isEmpty else { return [] }

        func tree(_ id: String) async throws -> [Data: Stage] {
            let data = try await git.run(["ls-tree", "-z", "--full-tree", id, "--"] + eligible, limit: metadataLimit)
            var values = [Data: Stage]()
            for row in data.split(separator: 0) {
                guard let tab = row.firstIndex(of: 9) else { continue }
                let fields = String(decoding: row[..<tab], as: UTF8.self).split(separator: " ")
                guard fields.count == 3 else { continue }
                values[row[(tab + 1)...]] = Stage(mode: String(fields[0]), oid: String(fields[2]))
            }
            return values
        }

        let base = try await tree(merge.base)
        let ours = try await tree(merge.head)
        let theirs = try await tree(merge.incoming)
        let automatic = try await tree(merge.tree)
        return eligible.compactMap { path in
            let key = Data(path.utf8)
            guard let stages = entries[key], stages[1] == base[key],
                  stages[2] == ours[key], stages[3] == theirs[key],
                  let conflict = automatic[key], ["100644", "100755"].contains(conflict.mode),
                  conflict.oid != stages[2]?.oid, conflict.oid != stages[3]?.oid else { return nil }
            return (path, Self(merge: merge, stages: stages, conflict: conflict))
        }
    }

    // Cache only immutable blob properties. In particular, a cached hit must
    // never be used to validate the user's current working file or index.
    private struct BlobKey: Hashable, Sendable {
        let directory: String
        let head: String
        let incoming: String
        let tree: String
        let oid: String
    }

    private enum Kind: Sendable {
        case unsupported, text, conflicted

        init(_ data: Data) {
            guard let text = try? MergeReviewSource.text(data) else { self = .unsupported; return }
            guard data.range(of: Data("<<<<<<<".utf8)) != nil else { self = .text; return }
            let count = ConflictParser.parse(text: text, path: "").blocks.count
            self = (1...500).contains(count) ? .conflicted : .text
        }
    }

    private static let kinds = OSAllocatedUnfairLock(initialState: [BlobKey: Kind]())

    // Batch-check availability and sizes even on a cache hit. Read only the
    // previously unseen blobs, bounding both the pipe and the retained metadata.
    private static func supported(_ git: MergeReviewGit, paths: [String], merge: Merge) async throws -> [String] {
        let items = try await candidates(git, paths: paths, merge: merge)
        guard !items.isEmpty else { return [] }
        let names = Set(items.flatMap { $0.resolution.objects })
        let input = Data(names.map { "\($0)\n" }.joined().utf8)
        let check = try await git.run(["cat-file", "--batch-check"], input: input, limit: metadataLimit)
        var sizes = [String: Int]()
        for line in check.split(separator: 10) {
            let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
            if fields.count == 3, fields[1] == "blob", let size = Int(fields[2]),
               size >= 0, size <= MergeReviewSource.byteLimit { sizes[String(fields[0])] = size }
        }
        @Sendable func key(_ oid: String) -> BlobKey {
            BlobKey(directory: git.dir, head: merge.head, incoming: merge.incoming, tree: merge.tree, oid: oid)
        }
        var known = kinds.withLock { [sizes] cache in
            var found = [String: Kind]()
            for oid in sizes.keys { found[oid] = cache[key(oid)] }
            return found
        }
        let limit = 8 * 1024 * 1024
        var group = [String]()
        var budget = 0
        func inspect(_ batch: [String]) async throws {
            let blobs = try await git.blobs(batch, limit: limit)
            for (oid, data) in blobs {
                try Task.checkCancellation()
                let kind = Kind(data)
                known[oid] = kind
                kinds.withLock { cache in
                    if cache.count >= 4096 { cache.removeAll(keepingCapacity: true) }
                    cache[key(oid)] = kind
                }
            }
        }
        for (oid, size) in sizes where known[oid] == nil {
            let cost = size + 128
            if budget + cost > limit {
                try await inspect(group)
                group.removeAll(keepingCapacity: true)
                budget = 0
            }
            group.append(oid)
            budget += cost
        }
        if !group.isEmpty { try await inspect(group) }

        let root = open(git.repo, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard root >= 0 else { return [] }
        defer { close(root) }
        return try items.compactMap { item in
            try Task.checkCancellation()
            guard known[item.resolution.conflict.oid] == .conflicted,
                  item.resolution.objects.allSatisfy({ (known[$0] ?? .unsupported) != .unsupported }) else { return nil }
            let file = openat(root, item.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { return nil }
            defer { close(file) }
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size <= MergeReviewSource.byteLimit else { return nil }
            return item.path
        }
    }

    private var objects: [String] { stages.values.map(\.oid) + [conflict.oid] }

    func parse(git: MergeReviewGit, original: MergeReviewFile, text: String,
               blobs: [String: Data]) async throws -> ParsedConflictFile {
        guard let stage = stages[0], let staged = blobs[stage.oid], let data = blobs[conflict.oid] else {
            throw MergeReviewError.unavailable
        }
        // Never fold later edits into the staged result. A normal LF index with
        // CRLF checkout is allowed only if Git's conversion gives that exact blob.
        let crlf = text.contains("\r\n")
        if crlf && text.replacingOccurrences(of: "\r\n", with: "").utf8.contains(10) {
            throw MergeReviewError.mixedEndings
        }
        if staged != original.bytes {
            guard crlf, staged.elementsEqual(text.replacingOccurrences(of: "\r\n", with: "\n").utf8),
                  try await git.run(["check-attr", "-z", "filter", "--", git.path])
                    .elementsEqual((git.path + "\0filter\0unspecified\0").utf8),
                  try await git.run(["hash-object", "--stdin", "--path=" + git.path], input: original.bytes)
                    .elementsEqual((stage.oid + "\n").utf8) else { throw MergeReviewError.unstaged }
        }
        if (original.mode & 0o100 != 0) != (stage.mode == "100755") {
            let fileMode = try await git.run(["config", "--type=bool", "--default=true", "--get", "core.fileMode"])
            guard fileMode.elementsEqual("false\n".utf8) else { throw MergeReviewError.unstaged }
        }
        let conflictText = try MergeReviewSource.text(data)
        let parsed = ConflictParser.parse(text: conflictText, path: git.path)
        guard !parsed.blocks.isEmpty else { throw MergeReviewError.unavailable }
        guard parsed.blocks.count <= 500 else { throw MergeReviewError.tooLarge }
        let ending = text.utf8.contains(10) ? (crlf ? "\r\n" : "\n") : parsed.lineEnding
        return ParsedConflictFile(path: git.path, lineEnding: ending, hasTrailingNewline: parsed.hasTrailingNewline,
                                  isBinary: false, existsOnDisk: true, segments: parsed.segments)
    }
}
