import Foundation

struct ParsedPorcelainStatus: Equatable, Sendable {
    var branch: String = "HEAD"
    var isDetachedHead: Bool = false
    var upstream: String? = nil
    var ahead: Int = 0
    var behind: Int = 0
    var changes: [GitFileChange] = []
}

enum GitService {
    // MARK: - Pure Parsers (Unit-Testable)

    static func parsePorcelainV2Status(_ raw: String) -> ParsedPorcelainStatus {
        var result = ParsedPorcelainStatus()
        let records = raw.split(separator: "\0", omittingEmptySubsequences: true)
        result.changes.reserveCapacity(records.count)
        var i = 0

        while i < records.count {
            let record = records[i]
            if record.hasPrefix("# branch.head ") {
                let head = String(record.dropFirst("# branch.head ".count))
                if head == "(detached)" {
                    result.branch = L10n.t("HEAD (游离)", "HEAD (Detached)")
                    result.isDetachedHead = true
                } else {
                    result.branch = head
                    result.isDetachedHead = false
                }
            } else if record.hasPrefix("# branch.upstream ") {
                result.upstream = String(record.dropFirst("# branch.upstream ".count))
            } else if record.hasPrefix("# branch.ab ") {
                let parts = String(record.dropFirst("# branch.ab ".count)).split(separator: " ")
                for part in parts {
                    if part.hasPrefix("+"), let val = Int(part.dropFirst()) {
                        result.ahead = val
                    } else if part.hasPrefix("-"), let val = Int(part.dropFirst()) {
                        result.behind = val
                    }
                }
            } else if record.hasPrefix("1 ") {
                // Ordinary changed entry: 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
                let parts = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                if parts.count == 9 {
                    let xy = Array(parts[1])
                    let indexKind = xy.count > 0 ? GitChangeKind.fromCode(xy[0]) : nil
                    let workKind = xy.count > 1 ? GitChangeKind.fromCode(xy[1]) : nil
                    result.changes.append(GitFileChange(
                        path: String(parts[8]),
                        oldPath: nil,
                        indexKind: indexKind,
                        workTreeKind: workKind,
                        isStaged: indexKind != nil,
                        isUnstaged: workKind != nil,
                        isUntracked: false,
                        isConflicted: false
                    ))
                }
            } else if record.hasPrefix("2 ") {
                // Renamed/copied entry: 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>\0<origPath>
                let parts = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                if parts.count == 10 {
                    let xy = Array(parts[1])
                    let indexKind = xy.count > 0 ? GitChangeKind.fromCode(xy[0]) : nil
                    let workKind = xy.count > 1 ? GitChangeKind.fromCode(xy[1]) : nil
                    let origPath = (i + 1 < records.count) ? String(records[i + 1]) : nil
                    if origPath != nil { i += 1 }
                    result.changes.append(GitFileChange(
                        path: String(parts[9]),
                        oldPath: origPath,
                        indexKind: indexKind,
                        workTreeKind: workKind,
                        isStaged: indexKind != nil,
                        isUnstaged: workKind != nil,
                        isUntracked: false,
                        isConflicted: false
                    ))
                }
            } else if record.hasPrefix("u ") {
                // Unmerged entry: u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>
                let parts = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                if parts.count == 11 {
                    result.changes.append(GitFileChange(
                        path: String(parts[10]),
                        oldPath: nil,
                        indexKind: .unmerged,
                        workTreeKind: .unmerged,
                        isStaged: false,
                        isUnstaged: true,
                        isUntracked: false,
                        isConflicted: true,
                        conflictCode: String(parts[1])
                    ))
                }
            } else if record.hasPrefix("? ") {
                let path = String(record.dropFirst(2))
                result.changes.append(GitFileChange(
                    path: path,
                    oldPath: nil,
                    indexKind: nil,
                    workTreeKind: .untracked,
                    isStaged: false,
                    isUnstaged: true,
                    isUntracked: true,
                    isConflicted: false
                ))
            }
            i += 1
        }
        return result
    }

    static func parseRefs(_ raw: String, currentBranch _: String?) -> [GitRef] {
        guard !raw.isEmpty else { return [] }
        // %D separates decorations with comma-space. A comma alone is legal in a ref name.
        let padding = CharacterSet(charactersIn: " \t\r\n")
        return raw.components(separatedBy: ", ").compactMap { decoration in
            let token = decoration.trimmingCharacters(in: padding)
            // A stash can also be reachable from a branch. Only omit Git's own stash ref.
            guard token != "refs/stash" else { return nil }
            let kind: GitRefKind
            let name: Substring
            if token == "HEAD" {
                return GitRef(kind: .head, name: token)
            } else if token.hasPrefix("HEAD -> ") {
                kind = .head
                name = token.trimmingPrefix("HEAD -> ").trimmingPrefix("refs/heads/")
            } else if token.hasPrefix("tag: ") || token.hasPrefix("refs/tags/") {
                kind = .tag
                name = token.trimmingPrefix("tag: ").trimmingPrefix("refs/tags/")
            } else if token.hasPrefix("refs/remotes/") {
                kind = .remoteBranch
                name = token.trimmingPrefix("refs/remotes/")
            } else {
                // Short decorations are ambiguous. Preserve unknown names without claiming a remote.
                kind = .localBranch
                name = token.trimmingPrefix("refs/heads/")
            }
            guard !name.isEmpty else { return nil }
            return GitRef(kind: kind, name: String(name))
        }
    }

    static func convertRemoteToWebURL(_ rawURL: String) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var normalized = trimmed
        if normalized.hasPrefix("git@") {
            let withoutPrefix = String(normalized.dropFirst(4))
            normalized = "https://" + withoutPrefix.replacingOccurrences(of: ":", with: "/", options: [], range: withoutPrefix.range(of: ":"))
        } else if normalized.hasPrefix("ssh://git@") {
            normalized = "https://" + String(normalized.dropFirst("ssh://git@".count))
        }
        if normalized.hasSuffix(".git") {
            normalized = String(normalized.dropLast(4))
        }
        return URL(string: normalized)
    }

    // MARK: - Repository Detection & Summary

    static func isGitRepository(at path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let gitPath = (path as NSString).appendingPathComponent(".git")
        return FileManager.default.fileExists(atPath: gitPath)
    }

    /// Resolves the actual `.git` directory path, including Git worktrees and submodules where `.git` is a pointer file.
    static func resolveGitDirectory(at path: String) -> String? {
        let gitPath = (path as NSString).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitPath, isDirectory: &isDir) else {
            return nil
        }
        if isDir.boolValue {
            return URL(fileURLWithPath: gitPath).standardizedFileURL.path
        }
        guard let content = try? String(contentsOfFile: gitPath, encoding: .utf8) else {
            return nil
        }
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.lowercased().hasPrefix("gitdir:") else { continue }
            let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { continue }
            if target.hasPrefix("/") {
                return URL(fileURLWithPath: target).standardizedFileURL.path
            }
            return URL(fileURLWithPath: path).appendingPathComponent(target).standardizedFileURL.path
        }
        return nil
    }

    /// Resolves the shared Git common directory (`commondir` for linked worktrees, otherwise `.git`).
    static func resolveGitCommonDirectory(at path: String) -> String? {
        guard let gitDir = resolveGitDirectory(at: path) else {
            return nil
        }
        return resolveGitCommonDirectory(gitDirectory: gitDir)
    }

    static func resolveGitCommonDirectory(gitDirectory gitDir: String) -> String {
        let commonDirFile = (gitDir as NSString).appendingPathComponent("commondir")
        guard FileManager.default.fileExists(atPath: commonDirFile),
              let content = try? String(contentsOfFile: commonDirFile, encoding: .utf8) else {
            return WorktreePathHelper.canonicalPath(gitDir)
        }
        let raw = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return WorktreePathHelper.canonicalPath(gitDir)
        }
        if raw.hasPrefix("/") {
            return WorktreePathHelper.canonicalPath(raw)
        }
        let resolved = URL(fileURLWithPath: gitDir).appendingPathComponent(raw).path
        return WorktreePathHelper.canonicalPath(resolved)
    }

    /// Returns a lightweight fingerprint covering HEAD, branches, remotes, tags, and stashes.
    static func refsFingerprint(at path: String, currentBranch: String) async -> String {
        guard let result = try? await GitRunner.shared.run(
            args: ["show-ref", "--head"],
            in: path,
            allowFailure: true
        ) else {
            return currentBranch
        }
        return "\(currentBranch)\n\(result.stdout)"
    }

    // Background reads must not rewrite the index and trigger our own file watcher.
    /// Runs a single `git status --porcelain=v2 --branch -z` together with `log -1` and `remote get-url origin`.
    static func workspaceSnapshot(at path: String) async -> (summary: RepositoryStatusSummary, changes: [GitFileChange]) {
        guard isGitRepository(at: path) else {
            return (.missing, [])
        }
        do {
            async let statusResult = GitRunner.shared.run(
                args: ["status", "--porcelain=v2", "--branch", "-z"],
                in: path,
                allowFailure: true,
                extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0"]
            )
            async let lastCommitResult = GitRunner.shared.run(
                args: ["log", "-1", "--format=%H%x1f%ct%x1f%s"],
                in: path,
                allowFailure: true
            )
            async let remoteResult = GitRunner.shared.run(
                args: ["remote", "get-url", "origin"],
                in: path,
                allowFailure: true
            )

            let status = try await statusResult
            let lastCommit = try await lastCommitResult
            let remote = try await remoteResult

            let parsed = status.succeeded ? parsePorcelainV2Status(status.stdout) : ParsedPorcelainStatus()
            var staged = 0
            var unstaged = 0
            var untracked = 0
            var conflicted = 0
            for change in parsed.changes {
                if change.isConflicted {
                    conflicted += 1
                } else if change.isUntracked {
                    untracked += 1
                } else {
                    if change.isStaged { staged += 1 }
                    if change.isUnstaged { unstaged += 1 }
                }
            }

            var lastHash: String?
            var lastDate: Date?
            var lastSubject: String?
            if lastCommit.succeeded {
                let text = lastCommit.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let pieces = text.split(separator: "\u{1f}", maxSplits: 2).map(String.init)
                if let hash = pieces.first, !hash.isEmpty {
                    lastHash = hash
                }
                if pieces.count > 1, let ts = TimeInterval(pieces[1]) {
                    lastDate = Date(timeIntervalSince1970: ts)
                }
                if pieces.count > 2 {
                    lastSubject = pieces[2]
                }
            }

            let remoteURL = remote.succeeded ? remote.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil

            let summary = RepositoryStatusSummary(
                currentBranch: parsed.branch,
                upstream: parsed.upstream,
                stagedCount: staged,
                unstagedCount: unstaged,
                untrackedCount: untracked,
                conflictedCount: conflicted,
                aheadCount: parsed.ahead,
                behindCount: parsed.behind,
                isMissing: false,
                isDetachedHead: parsed.isDetachedHead,
                lastCommitHash: lastHash,
                lastCommitSubject: lastSubject,
                lastCommitDate: lastDate,
                remoteURL: (remoteURL?.isEmpty == false) ? remoteURL : nil
            )
            return (summary, parsed.changes)
        } catch {
            return (.missing, [])
        }
    }

    static func statusSummary(at path: String) async -> RepositoryStatusSummary {
        await workspaceSnapshot(at: path).summary
    }

    static func workingChanges(at path: String) async throws -> ParsedPorcelainStatus {
        let result = try await GitRunner.shared.run(
            args: ["status", "--porcelain=v2", "--branch", "-z"],
            in: path
        )
        return parsePorcelainV2Status(result.stdout)
    }

    // MARK: - Diff & Staging

    // Keep UTF-8 readable in copied patches and AI input without changing user config.
    private static let diffCommand = ["--literal-pathspecs", "-c", "core.quotePath=false", "diff"]

    private static func newFileHeader(_ path: String) -> String {
        let a = DiffParser.patchPath("a/" + path)
        let b = DiffParser.patchPath("b/" + path)
        return "diff --git \(a) \(b)\nnew file mode 100644\n--- /dev/null\n+++ \(b)"
    }

    static func diff(at path: String, file: GitFileChange, staged: Bool) async throws -> [DiffFile] {
        if file.isUntracked && !staged {
            return await Task.detached(priority: .userInitiated) {
                diffUntracked(at: path, filePath: file.path)
            }.value
        }
        var args = diffCommand + ["--no-color", "--unified=3", "--full-index"]
        if staged {
            args.append("--cached")
        }
        args.append("--")
        args.append(file.path)
        let result = try await GitRunner.shared.run(args: args, in: path, allowFailure: true)
        return await DiffPreview.parse(result.stdout, at: path)
    }

    static func diffUntracked(at path: String, filePath: String) -> [DiffFile] {
        let fullURL = URL(fileURLWithPath: path).appendingPathComponent(filePath)
        let maxBytes = 512 * 1024
        guard let handle = try? FileHandle(forReadingFrom: fullURL) else {
            return []
        }
        defer { try? handle.close() }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: fullURL.path)[.size] as? Int) ?? 0
        guard let data = try? handle.read(upToCount: maxBytes) else {
            return []
        }
        if data.prefix(4096).contains(0) {
            return [DiffFile(
                oldPath: nil,
                newPath: filePath,
                isBinary: true,
                isTruncated: false,
                hunks: [],
                rawText: ""
            )]
        }

        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var rawLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if rawLines.last == "" { rawLines.removeLast() }
        let maxLines = 4000
        let truncatedByBytes = fileSize > maxBytes
        let truncated = truncatedByBytes || rawLines.count > maxLines
        let slice = rawLines.count > maxLines ? Array(rawLines.prefix(maxLines)) : rawLines

        let diffLines = slice.enumerated().map { idx, content in
            DiffLine(id: idx + 1, kind: .addition, oldLineNumber: nil, newLineNumber: idx + 1, content: content)
        }
        let hunk = DiffHunk(
            id: 1,
            header: "@@ -0,0 +1,\(diffLines.count) @@",
            oldStart: 0,
            oldCount: 0,
            newStart: 1,
            newCount: diffLines.count,
            lines: diffLines
        )
        return [DiffFile(
            oldPath: nil,
            newPath: filePath,
            isBinary: false,
            isTruncated: truncated,
            hunks: [hunk],
            rawText: ""
        )]
    }

    static func stagedDiffRaw(at path: String, maxChars: Int = 12_000) async throws -> String {
        let result = try await GitRunner.shared.run(args: diffCommand + ["--cached", "--no-color"], in: path)
        if result.stdout.count > maxChars {
            return String(result.stdout.prefix(maxChars)) + L10n.t("\n... (diff 已截断)", "\n... (diff truncated)")
        }
        return result.stdout
    }

    static func hasHeadCommit(at path: String) async -> Bool {
        guard let result = try? await GitRunner.shared.run(
            args: ["rev-parse", "--verify", "HEAD"],
            in: path,
            allowFailure: true
        ) else {
            return false
        }
        return result.succeeded
    }

    static func diffAgainstHead(at path: String, file: GitFileChange) async throws -> [DiffFile] {
        if file.isUntracked {
            return await Task.detached(priority: .userInitiated) {
                diffUntracked(at: path, filePath: file.path)
            }.value
        }

        let hasHead = await hasHeadCommit(at: path)
        if hasHead {
            let result = try await GitRunner.shared.run(
                args: diffCommand + ["HEAD", "--no-color", "--unified=3", "--full-index", "--", file.path],
                in: path,
                allowFailure: true
            )
            return await DiffPreview.parse(result.stdout, at: path)
        }

        // Unborn branch (no HEAD yet): prefer cached diff, otherwise preview file content as added.
        let cachedResult = try await GitRunner.shared.run(
            args: diffCommand + ["--cached", "--no-color", "--unified=3", "--full-index", "--", file.path],
            in: path,
            allowFailure: true
        )
        let cachedRaw = cachedResult.stdout
        if !cachedRaw.isEmpty {
            return await DiffPreview.parse(cachedRaw, at: path)
        }
        return await Task.detached(priority: .userInitiated) {
            diffUntracked(at: path, filePath: file.path)
        }.value
    }

    static func diffRawForFiles(at path: String, files: [GitFileChange], maxChars: Int = 12_000) async throws -> String {
        guard !files.isEmpty else { return "" }
        let trackedPaths = files.filter { !$0.isUntracked }.map(\.path)
        let untrackedFiles = files.filter(\.isUntracked)

        var chunks: [String] = []
        if !trackedPaths.isEmpty {
            let hasHead = await hasHeadCommit(at: path)
            var args = diffCommand
            args.append(hasHead ? "HEAD" : "--cached")
            args.append(contentsOf: ["--no-color", "--"])
            args.append(contentsOf: trackedPaths)
            let result = try await GitRunner.shared.run(args: args, in: path, allowFailure: true)
            let text = result.stdout.trimmingCharacters(in: .newlines)
            if !text.isEmpty {
                chunks.append(text)
            }
        }

        if !untrackedFiles.isEmpty {
            let perFileLimit = max(1_000, maxChars / max(1, files.count))
            let untrackedText = await Task.detached(priority: .userInitiated) { () -> String in
                var sections: [String] = []
                for file in untrackedFiles {
                    let fullURL = URL(fileURLWithPath: path).appendingPathComponent(file.path)
                    guard let handle = try? FileHandle(forReadingFrom: fullURL) else { continue }
                    defer { try? handle.close() }
                    guard let data = try? handle.read(upToCount: min(64 * 1024, perFileLimit * 4)) else { continue }
                    if data.prefix(4096).contains(0) { continue }
                    let content = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                    if lines.last == "" { lines.removeLast() }
                    let addedLines = lines.map { "+\($0)" }.joined(separator: "\n")
                    let header = newFileHeader(file.path) + "\n@@ -0,0 +1,\(lines.count) @@\n"
                    sections.append(header + addedLines)
                }
                return sections.joined(separator: "\n")
            }.value
            if !untrackedText.isEmpty {
                chunks.append(untrackedText)
            }
        }

        let combined = chunks.joined(separator: "\n")
        if combined.count > maxChars {
            return String(combined.prefix(maxChars)) + L10n.t("\n... (diff 已截断)", "\n... (diff truncated)")
        }
        return combined
    }

    static func generatePatch(at path: String, files: [GitFileChange]) async throws -> String {
        guard !files.isEmpty else { return "" }
        let trackedPaths = files.filter { !$0.isUntracked }.map(\.path)
        let untrackedFiles = files.filter(\.isUntracked)

        var chunks: [String] = []
        if !trackedPaths.isEmpty {
            let hasHead = await hasHeadCommit(at: path)
            var args = diffCommand
            args.append(hasHead ? "HEAD" : "--cached")
            args.append(contentsOf: ["--no-color", "--binary", "--"])
            args.append(contentsOf: trackedPaths)
            let result = try await GitRunner.shared.run(args: args, in: path, allowFailure: true)
            let text = result.stdout.trimmingCharacters(in: .newlines)
            if !text.isEmpty {
                chunks.append(text)
            }
        }

        if !untrackedFiles.isEmpty {
            let maxFileBytes = 5 * 1024 * 1024
            let untrackedText = await Task.detached(priority: .userInitiated) { () -> String in
                var sections: [String] = []
                for file in untrackedFiles {
                    let fullURL = URL(fileURLWithPath: path).appendingPathComponent(file.path)
                    guard let handle = try? FileHandle(forReadingFrom: fullURL) else { continue }
                    defer { try? handle.close() }
                    guard let data = try? handle.read(upToCount: maxFileBytes) else { continue }
                    if data.prefix(4096).contains(0) { continue }
                    let content = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    var lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                    let hadTrailingNewline = content.hasSuffix("\n")
                    if hadTrailingNewline && lines.last == "" {
                        lines.removeLast()
                    }
                    if lines.isEmpty {
                        sections.append(newFileHeader(file.path))
                    } else {
                        var addedLines = lines.map { "+\($0)" }.joined(separator: "\n")
                        if !hadTrailingNewline {
                            addedLines += "\n\\ No newline at end of file"
                        }
                        let header = newFileHeader(file.path) + "\n@@ -0,0 +1,\(lines.count) @@\n"
                        sections.append(header + addedLines)
                    }
                }
                return sections.joined(separator: "\n")
            }.value
            if !untrackedText.isEmpty {
                chunks.append(untrackedText)
            }
        }

        let combined = chunks.joined(separator: "\n")
        return combined.isEmpty ? "" : combined + "\n"
    }

    // "--" stops option parsing, but Git still expands pathspecs by default.
    // Scope literal matching to selections, not commands that accept patterns.
    private static func runForSelection(_ command: [String], paths: [String], at path: String) async throws {
        guard !paths.isEmpty else { return }
        for file in paths { try validateSelectionPath(file) }
        try await GitRunner.shared.run(args: ["--literal-pathspecs"] + command + ["--"] + paths, in: path)
    }

    private static func validateSelectionPath(_ file: String) throws {
        guard !file.isEmpty, !file.hasPrefix("/"), !file.contains("\0"),
              !file.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw GitError.commandFailed(args: [], exitCode: 1, stderr: L10n.t(
                "所选文件路径无效，请刷新后重新选择。", "Invalid file path. Refresh and select again."
            ))
        }
    }

    static func stageFile(at path: String, filePath: String) async throws {
        try await runForSelection(["add"], paths: [filePath], at: path)
    }

    static func unstageFile(at path: String, filePath: String) async throws {
        // With no explicit revision reset uses HEAD, or the empty tree before
        // the first commit. Never turn an unrelated reset failure into a removal.
        try await runForSelection(["reset"], paths: [filePath], at: path)
    }

    static func stageAll(at path: String) async throws {
        try await GitRunner.shared.run(args: ["add", "-A"], in: path)
    }

    static func unstageAll(at path: String) async throws {
        let result = try await GitRunner.shared.run(args: ["reset", "HEAD"], in: path, allowFailure: true)
        if !result.succeeded {
            try await GitRunner.shared.run(args: ["rm", "-r", "--cached", "."], in: path)
        }
    }

    static func discardFile(at path: String, file: GitFileChange) async throws {
        if file.isUntracked {
            try validateSelectionPath(file.path)
            let fullURL = URL(fileURLWithPath: path).appendingPathComponent(file.path)
            if FileManager.default.fileExists(atPath: fullURL.path) {
                try FileManager.default.trashItem(at: fullURL, resultingItemURL: nil)
            }
        } else {
            try await runForSelection(["checkout"], paths: [file.path], at: path)
        }
    }

    static func stageHunk(at path: String, filePath: String, oldPath: String?, hunk: DiffHunk) async throws {
        let patch = DiffParser.buildHunkPatch(filePath: filePath, oldPath: oldPath, hunk: hunk)
        try await GitRunner.shared.run(
            args: ["apply", "--cached", "--unidiff-zero"],
            in: path,
            stdinData: Data(patch.utf8)
        )
    }

    static func unstageHunk(at path: String, filePath: String, oldPath: String?, hunk: DiffHunk) async throws {
        let patch = DiffParser.buildHunkPatch(filePath: filePath, oldPath: oldPath, hunk: hunk)
        try await GitRunner.shared.run(
            args: ["apply", "--cached", "--reverse", "--unidiff-zero"],
            in: path,
            stdinData: Data(patch.utf8)
        )
    }

    static func discardHunk(at path: String, filePath: String, oldPath: String?, hunk: DiffHunk) async throws {
        let patch = DiffParser.buildHunkPatch(filePath: filePath, oldPath: oldPath, hunk: hunk)
        try await GitRunner.shared.run(
            args: ["apply", "--reverse", "--unidiff-zero"],
            in: path,
            stdinData: Data(patch.utf8)
        )
    }

    // MARK: - Commit & Sync

    static func commit(at path: String, message: String, amend: Bool = false) async throws {
        var args = ["commit", "-m", message]
        if amend {
            args.append("--amend")
        }
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func commitSelectedFiles(
        at path: String,
        files: [GitFileChange],
        message: String,
        amend: Bool = false
    ) async throws {
        if amend && files.isEmpty {
            try await GitRunner.shared.run(args: ["commit", "--amend", "--only", "-m", message], in: path)
            return
        }
        guard !files.isEmpty else {
            throw GitError.commandFailed(
                args: ["commit"],
                exitCode: 1,
                stderr: L10n.t("请先勾选至少一个待提交的文件。", "Please check at least one file to commit.")
            )
        }

        // Prevent partial --only commits during an active merge resolution.
        if let gitDir = resolveGitDirectory(at: path) {
            let mergeHeadPath = (gitDir as NSString).appendingPathComponent("MERGE_HEAD")
            if FileManager.default.fileExists(atPath: mergeHeadPath) {
                throw GitError.commandFailed(
                    args: ["commit"],
                    exitCode: 1,
                    stderr: L10n.t(
                        "合并冲突解决阶段不支持按变更列表部分提交，请切换到「暂存区」完整提交。",
                        "Partial changelist commit is not supported during a merge. Please switch to Staging to complete the merge commit."
                    )
                )
            }
        }

        // Git's partial commit also works before HEAD exists. Never unstage or
        // reconstruct other paths from their (possibly newer) working copies.
        let git = GitRunner.shared
        let untrackedPaths = files.filter(\.isUntracked).map(\.path)
        let newPaths: [String]
        if untrackedPaths.isEmpty {
            newPaths = []
        } else {
            // A status row can represent a directory or have become stale.
            // Only own intents for paths which weren't already in the index.
            let untracked = try await git.run(
                args: ["--literal-pathspecs", "ls-files", "-z", "--others", "--exclude-standard", "--"] + untrackedPaths,
                in: path
            )
            newPaths = untracked.stdout.split(separator: "\0").map(String.init)
            let names = Set(newPaths)
            guard !newPaths.contains(where: { $0.hasSuffix("/") }),
                  untrackedPaths.allSatisfy({ item in
                      item.hasSuffix("/") ? newPaths.contains { $0.hasPrefix(item) } : names.contains(item)
                  }) else {
                throw GitError.commandFailed(args: ["commit"], exitCode: 1, stderr: L10n.t(
                    "所选未跟踪文件已变化或无法展开目录，请刷新后重新选择。",
                    "Untracked files changed or a directory could not be expanded. Refresh and select again."
                ))
            }
        }

        // A directory pathspec would also commit unrelated files staged in
        // that directory since selection. Use the exact same leaves for both commands.
        var commitPaths = newPaths
        var seen = Set(newPaths)
        for file in files where !file.isUntracked {
            if file.indexKind == .renamed || file.workTreeKind == .renamed,
               let old = file.oldPath, !old.isEmpty, seen.insert(old).inserted {
                commitPaths.append(old)
            }
            if seen.insert(file.path).inserted { commitPaths.append(file.path) }
        }

        do {
            if !newPaths.isEmpty {
                try await git.run(args: ["--literal-pathspecs", "add", "--intent-to-add", "--"] + newPaths, in: path)
            }
            var args = ["--literal-pathspecs", "commit", "--only"]
            if amend { args.append("--amend") }
            try await git.run(args: args + ["-m", message, "--"] + commitPaths, in: path)
        } catch let failure {
            guard !newPaths.isEmpty else { throw failure }
            do {
                // A cancelled parent task must still be able to undo its own intents.
                try await Task.detached { try await removeCommitIntents(at: path, paths: newPaths) }.value
            } catch {
                let detail = L10n.t("清理待添加条目失败，请检查暂存区。", "Could not clear intent-to-add entries. Check the index.")
                throw GitError.commandFailed(args: ["commit"], exitCode: 1,
                                             stderr: "\(failure.localizedDescription)\n\(detail)\n\(error.localizedDescription)")
            }
            throw failure
        }
    }

    private static func removeCommitIntents(at path: String, paths: [String]) async throws {
        // Only an intent disappears between these two views. A real blob staged
        // by another operation must survive even if the commit was rejected.
        func cachedPaths(_ mode: String) async throws -> [String] {
            let args = ["--literal-pathspecs", "diff", "--cached", "--no-renames", "--name-only", "-z", mode, "--"]
            let result = try await GitRunner.shared.run(args: args + paths, in: path)
            return result.stdout.split(separator: "\0").map(String.init)
        }
        let visible = try await cachedPaths("--ita-visible-in-index")
        let staged = Set(try await cachedPaths("--ita-invisible-in-index"))
        let intents = visible.filter { !staged.contains($0) }
        if !intents.isEmpty {
            try await GitRunner.shared.run(args: ["--literal-pathspecs", "rm", "--cached", "--"] + intents, in: path)
        }
    }

    static func lastCommitMessage(at path: String) async -> (subject: String, body: String) {
        let result = try? await GitRunner.shared.run(
            args: ["log", "-1", "--format=%s%x1f%b"],
            in: path,
            allowFailure: true
        )
        guard let stdout = result?.stdout else { return ("", "") }
        let parts = stdout.split(separator: "\u{1f}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let subject = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (subject, body)
    }

    static func pull(at path: String, rebase: Bool = false) async throws {
        var args = ["pull"]
        if rebase { args.append("--rebase") }
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func fetch(at path: String, prune: Bool = true) async throws {
        var args = ["fetch", "--all"]
        if prune { args.append("--prune") }
        try await GitRunner.shared.run(args: args, in: path)
    }

    // MARK: - History & Commit Details

    struct HistoryPage: Sendable {
        let commits: [GitCommit]
        let nextOffset: Int?
    }

    // Offset counts Git records, not matches. Continue scanning beyond the first
    // visible page without loading the entire repository or rescanning prior hits.
    static func historyPage(
        at path: String, allBranches: Bool, includeRemotes: Bool, topoOrder: Bool,
        search: HistorySearch, limit: Int = 200, offset: Int = 0, runner: GitRunner = .shared
    ) async throws -> HistoryPage {
        let filter = search.normalized
        let batchSize = filter.isEmpty ? limit + 1 : max(2048, limit + 1)
        var cursor = offset
        var matches: [GitCommit] = []
        while true {
            try Task.checkCancellation()
            let batch = try await commitLog(at: path, allBranches: allBranches, includeRemotes: includeRemotes,
                                            topoOrder: topoOrder, limit: batchSize, skip: cursor, runner: runner)
            try Task.checkCancellation()
            for commit in batch {
                try Task.checkCancellation()
                if filter.matches(commit) {
                    if matches.count == limit { return HistoryPage(commits: matches, nextOffset: cursor) }
                    matches.append(commit)
                }
                cursor += 1
            }
            if batch.count < batchSize { return HistoryPage(commits: matches, nextOffset: nil) }
        }
    }

    static func commitLog(
        at path: String,
        allBranches: Bool = true,
        includeRemotes: Bool = true,
        topoOrder: Bool = true,
        limit: Int = 200,
        skip: Int = 0,
        runner: GitRunner = .shared
    ) async throws -> [GitCommit] {
        // %x1e = record separator, %x1f = field separator
        let format = "%H%x1f%h%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b%x1e"
        // Only the full namespace distinguishes a local origin/topic from its remote namesake.
        var args = ["log", "--decorate=full", "--no-color", "--format=\(format)", "-n", "\(limit)", "--skip=\(skip)"]
        if topoOrder {
            args.append("--topo-order")
        } else {
            args.append("--date-order")
        }
        if allBranches {
            args.append("--branches")
            args.append("--tags")
            if includeRemotes {
                args.append("--remotes")
            }
            args.append("HEAD")
        }

        let result = try await runner.run(args: args, in: path, allowFailure: true)
        guard result.succeeded else { return [] }

        var commits: [GitCommit] = []
        let records = result.stdout.split(separator: "\u{1e}", omittingEmptySubsequences: true)
        for record in records {
            let clean = record.trimmingCharacters(in: .newlines)
            let fields = clean.split(separator: "\u{1f}", maxSplits: 8, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8 else { continue }
            let hash = fields[0]
            let shortHash = fields[1]
            let parents = fields[2].split(separator: " ").map(String.init)
            let authorName = fields[3]
            let authorEmail = fields[4]
            let timestamp = TimeInterval(fields[5]) ?? 0
            let refs = parseRefs(fields[6], currentBranch: nil)
            let subject = fields[7]
            let body = fields.count > 8 ? fields[8].trimmingCharacters(in: .whitespacesAndNewlines) : ""

            commits.append(GitCommit(
                hash: hash,
                shortHash: shortHash,
                parents: parents,
                authorName: authorName,
                authorEmail: authorEmail,
                authorDate: Date(timeIntervalSince1970: timestamp),
                subject: subject,
                body: body,
                refs: refs
            ))
        }
        return commits
    }

    // A merge's default combined patch hides files inherited from another parent.
    // Compare both the summary and the patch to the first parent (empty tree at root).
    private static let commitShow = [
        "--literal-pathspecs", "-c", "core.quotePath=false", "show", "--format=",
        "--no-color", "--no-ext-diff", "--no-show-signature", "--root",
        "--diff-merges=first-parent", "--find-renames", "--submodule=short"
    ]

    static func commitFiles(at path: String, hash: String, runner: GitRunner = .shared) async throws -> [CommitFileStat] {
        let result = try await runner.run(
            args: commitShow + ["--raw", "--numstat", "-z", hash, "--"], in: path
        )
        // --raw emits the status and actual paths first. With -z, renames use
        // separate old/new names in both sections, never "dir/{old => new}".
        var records = result.stdout.split(separator: "\0").makeIterator()
        var statusByPath: [String: (status: String, oldPath: String?)] = [:]
        var stats: [CommitFileStat] = []
        while let record = records.next() {
            if record.hasPrefix(":") {
                guard let code = record.split(separator: " ").last?.first,
                      let first = records.next() else { break }
                if code == "R" || code == "C" {
                    guard let destination = records.next() else { break }
                    statusByPath[String(destination)] = (String(code), String(first))
                } else {
                    statusByPath[String(first)] = (String(code), nil)
                }
                continue
            }

            let counts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard counts.count == 3 else { continue }
            let filePath: String
            if counts[2].isEmpty {
                guard records.next() != nil, let destination = records.next() else { break }
                filePath = String(destination)
            } else {
                filePath = String(counts[2])
            }
            let info = statusByPath[filePath]
            stats.append(CommitFileStat(
                path: filePath, oldPath: info?.oldPath, status: info?.status ?? "M",
                additions: Int(counts[0]) ?? 0, deletions: Int(counts[1]) ?? 0
            ))
        }
        return stats
    }

    static func commitFileDiff(
        at path: String, hash: String, filePath: String, oldPath: String? = nil, runner: GitRunner = .shared
    ) async throws -> [DiffFile] {
        // Both sides must survive path filtering for Git to detect a rename.
        let paths = [oldPath, filePath].compactMap { $0 }
        let result = try await runner.run(
            args: commitShow + ["--unified=3", "--full-index", hash, "--"] + paths, in: path
        )
        let files = await DiffPreview.parse(result.stdout, at: path, runner: runner)
        // Prefer the exact -z names for the single-file history preview.
        guard files.count == 1, let file = files.first else { return files }
        return [DiffFile(
            oldPath: oldPath ?? filePath, newPath: filePath, isBinary: file.isBinary,
            isTruncated: file.isTruncated, hunks: file.hunks, rawText: file.rawText,
            contextGaps: file.contextGaps
        )]
    }

    // MARK: - Branches

    static func branches(at path: String, runner: GitRunner = .shared) async throws -> [GitBranch] {
        let format = [
            "%(refname:short)", "%(refname)", "%(HEAD)", "%(upstream:short)", "%(upstream:track)",
            "%(objectname:short)", "%(symref)", "%(committerdate:unix)", "%(objectname)", "%(contents:subject)"
        ].joined(separator: "%00")
        let result = try await runner.run(
            args: ["for-each-ref", "--format=\(format)", "refs/heads", "refs/remotes"],
            in: path
        )

        var list: [GitBranch] = []
        for line in result.stdout.split(separator: "\n") {
            let fields = line.split(separator: "\0", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 10 else { continue }
            let fullRef = fields[1]
            let isRemote = fullRef.utf8.starts(with: "refs/remotes/".utf8)
            guard isRemote || fullRef.utf8.starts(with: "refs/heads/".utf8) else { continue }
            // Git can shorten both the default alias and a real remote team/HEAD to their parent.
            if isRemote && !fields[6].isEmpty && fullRef.hasSuffix("/HEAD") { continue }
            let prefix = isRemote ? "refs/remotes/" : "refs/heads/"
            let shortName = String(decoding: fullRef.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            let isCurrent = fields[2].trimmingCharacters(in: .whitespaces) == "*"
            let upstream = fields[3].isEmpty ? nil : fields[3]
            let track = fields[4]
            let (ahead, behind) = parseTrackCounts(track)
            let ts = TimeInterval(fields[7])
            list.append(GitBranch(
                name: fields[0],
                shortName: shortName,
                isRemote: isRemote,
                isCurrent: isCurrent,
                upstream: upstream,
                ahead: ahead,
                behind: behind,
                lastCommitHash: fields[5],
                lastCommitSubject: fields[9],
                lastCommitDate: ts.map { Date(timeIntervalSince1970: $0) },
                objectID: fields[8]
            ))
        }
        return list.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isRemote != rhs.isRemote { return !lhs.isRemote }
            return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
        }
    }

    private static func parseTrackCounts(_ track: String) -> (Int, Int) {
        var ahead = 0
        var behind = 0
        if let range = track.range(of: #"ahead (\d+)"#, options: .regularExpression) {
            let num = track[range].split(separator: " ").last.flatMap { Int($0) } ?? 0
            ahead = num
        }
        if let range = track.range(of: #"behind (\d+)"#, options: .regularExpression) {
            let num = track[range].split(separator: " ").last.flatMap { Int($0) } ?? 0
            behind = num
        }
        return (ahead, behind)
    }

    struct BranchCheckoutError: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        static func unverified(_ branch: GitBranch) -> Self {
            Self(message: L10n.t(
                "未能确认已切换至 \(branch.name)，请检查当前分支和上游。",
                "Could not verify checkout of \(branch.name). Check the current branch and upstream."
            ))
        }
    }

    /// Read live refs so a stale drawer row cannot select a deleted or retargeted branch.
    private static func trackingBranch(at path: String, remote: String) async throws -> String? {
        let target = "refs/remotes/\(remote)"
        let refs = try await GitRunner.shared.run(
            args: ["for-each-ref", "--format=%(refname)%09%(upstream)%09%(symref)", "refs/heads", target],
            in: path
        )
        var foundRemote = false
        var locals: [String: String] = [:]
        for line in refs.stdout.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, fields[2].isEmpty else { continue } // Exclude symbolic refs.
            if fields[0] == target {
                foundRemote = true
            } else if fields[0].hasPrefix("refs/heads/") {
                locals[String(fields[0].dropFirst("refs/heads/".count))] = String(fields[1])
            }
        }
        guard foundRemote else {
            throw BranchCheckoutError(message: L10n.t(
                "找不到远程分支 \(remote)，请刷新分支列表。", "Remote branch \(remote) is missing. Refresh the branch list."
            ))
        }
        let defaultName = String(remote.split(separator: "/", maxSplits: 1).last ?? "")
        if locals[defaultName] == target { return defaultName }
        let matches = locals.filter { $0.value == target }
        if matches.count == 1 { return matches.first?.key }
        guard matches.isEmpty else {
            throw BranchCheckoutError(message: L10n.t(
                "多个本地分支跟踪 \(remote)，请从本地分支中选择。",
                "Multiple local branches track \(remote). Choose one from Local Branches."
            ))
        }
        guard locals[defaultName] == nil else {
            throw BranchCheckoutError(message: L10n.t(
                "本地分支 \(defaultName) 未跟踪 \(remote)。请从本地分支中选择，或使用其他名称新建分支。",
                "Local branch \(defaultName) does not track \(remote). Select it under Local Branches or create a branch with a different name."
            ))
        }
        return nil
    }

    static func checkoutBranch(at path: String, branch: GitBranch) async throws {
        let git = GitRunner.shared
        var args = ["switch", "--no-guess", "--no-overwrite-ignore"]
        let localName: String?
        if branch.isRemote {
            localName = try await trackingBranch(at: path, remote: branch.shortName)
        } else {
            localName = branch.shortName
        }
        if let localName {
            args += ["--", localName]
        } else {
            // Let Git derive the new branch name from the remote's fetch refspec.
            args += ["--track", "--", "refs/remotes/\(branch.shortName)"]
        }
        try await git.run(args: args, in: path)

        // A detached checkout can have the right commit and exit code. Verify the refs themselves.
        var verify = ["rev-parse", "--symbolic-full-name", "HEAD"]
        if branch.isRemote { verify.append("@{upstream}") }
        let result = try await git.run(args: verify, in: path, allowFailure: true)
        let refs = result.stdout.split(separator: "\n").map(String.init)
        let expectedHead = localName.map { "refs/heads/\($0)" }
        guard result.succeeded, let head = refs.first, head.hasPrefix("refs/heads/"),
              expectedHead == nil || head == expectedHead,
              !branch.isRemote || refs.last == "refs/remotes/\(branch.shortName)" else {
            throw BranchCheckoutError.unverified(branch)
        }
    }

    static func checkoutCommit(at path: String, hash: String) async throws {
        try await GitRunner.shared.run(args: ["switch", "--detach", "--no-overwrite-ignore", "--", hash], in: path)
    }

    static func createBranch(at path: String, name: String, startPoint: String? = nil, checkout: Bool = true) async throws {
        var args = checkout ? ["checkout", "-b", name] : ["branch", name]
        if let startPoint, !startPoint.isEmpty {
            args.append(startPoint)
        }
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func deleteBranch(at path: String, name: String, force: Bool = false) async throws {
        try await GitRunner.shared.run(args: ["branch", force ? "-D" : "-d", "--", name], in: path)
    }

    static func mergeBranch(at path: String, name: String) async throws {
        try await GitRunner.shared.run(args: ["merge", name], in: path)
    }

    // MARK: - Tags

    static func tags(at path: String, runner: GitRunner = .shared) async throws -> [GitTag] {
        let format = "%(refname)%00%(objectname)%00%(objectname:short)%00%(creatordate:unix)%00%(contents:subject)"
        let result = try await runner.run(
            args: ["for-each-ref", "--sort=-creatordate", "--format=\(format)", "refs/tags"],
            in: path
        )
        return result.stdout.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\0", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, fields[0].utf8.starts(with: GitTag.prefix.utf8) else { return nil }
            let ts = TimeInterval(fields[3])
            return GitTag(
                fullRef: fields[0],
                objectID: fields[1],
                targetHash: fields[2],
                message: fields[4],
                date: ts.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    static func createTag(at path: String, name: String, target: String? = nil, message: String? = nil,
                          runner: GitRunner = .shared) async throws {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains("\0"),
              target?.contains("\0") != true, message?.contains("\0") != true else {
            throw GitError.commandFailed(args: ["tag"], exitCode: 1, stderr: L10n.t(
                "标签名称、目标或说明无效。", "Invalid tag name, target or message."
            ))
        }
        var args = ["tag"]
        if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: ["-a", "-m", message])
        }
        // Git validates the complete tag name. Never parse the name or revision as options.
        args.append(contentsOf: ["--", name])
        if let target, !target.isEmpty {
            args.append(target)
        }
        try await runner.run(args: args, in: path)
    }

    private static func verifyTag(_ tag: GitTag, at path: String, runner: GitRunner) async throws {
        guard tag.fullRef.utf8.starts(with: GitTag.prefix.utf8), !tag.fullRef.contains("\0"),
              !tag.fullRef.contains("\u{fffd}"), [40, 64].contains(tag.objectID.utf8.count),
              tag.objectID.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw GitError.commandFailed(args: ["tag"], exitCode: 1, stderr: L10n.t(
                "标签引用无效，请刷新标签列表。", "Invalid tag reference. Refresh the tag list."
            ))
        }
        // A ref filter can also return descendants. Require exactly the selected, direct ref.
        let current = try await runner.run(
            args: ["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)", "--", tag.fullRef],
            in: path
        )
        guard current.stdout.utf8.elementsEqual("\(tag.fullRef)\0\(tag.objectID)\0\n".utf8) else {
            throw GitError.commandFailed(args: ["tag"], exitCode: 1, stderr: L10n.t(
                "标签已变化、已删除或为符号引用，请刷新标签列表。",
                "The tag changed, was deleted or is a symbolic ref. Refresh the tag list."
            ))
        }
    }

    static func deleteTag(at path: String, tag: GitTag, runner: GitRunner = .shared) async throws {
        try await verifyTag(tag, at: path, runner: runner)
        try await runner.run(args: ["update-ref", "--no-deref", "-d", tag.fullRef, tag.objectID], in: path)
    }

    static func pushTag(at path: String, tag: GitTag, runner: GitRunner = .shared) async throws {
        try await verifyTag(tag, at: path, runner: runner)
        // Even a full ref can match a nested name. Pin the object without peeling it, and
        // require an absent destination so Git cannot fast-forward a similarly named branch.
        let refspec = "\(tag.objectID)^{object}:\(tag.fullRef)"
        let result = try await runner.run(
            args: ["push", "--porcelain", "--no-follow-tags", "--force-with-lease=\(tag.fullRef):",
                   "--", "origin", refspec], in: path
        )
        // Git can report "up to date" for a different ref that already has the same object.
        guard result.stdout.split(separator: "\n").contains(where: { line in
            let fields = line.split(separator: "\t", maxSplits: 2)
            return fields.count == 3 && (fields[0] == "*" || fields[0] == "=") && fields[1].utf8.elementsEqual(refspec.utf8)
        }) else {
            throw GitError.commandFailed(args: ["push"], exitCode: 1, stderr: L10n.t(
                "无法确认远程标签 \(tag.fullRef)，请检查远程引用。", "Could not verify remote tag \(tag.fullRef). Check remote refs."
            ))
        }
    }

    // MARK: - Stashes

    static func stashes(at path: String) async throws -> [GitStash] {
        let result = try await GitRunner.shared.run(
            args: ["stash", "list", "--format=%gd%x1f%gs%x1f%ct"],
            in: path
        )
        return result.stdout.split(separator: "\n").enumerated().compactMap { index, line in
            let fields = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3 else { return nil }
            let ts = TimeInterval(fields[2])
            return GitStash(
                index: index,
                ref: fields[0],
                message: fields[1],
                date: ts.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    static func saveStash(at path: String, message: String, includeUntracked: Bool) async throws {
        var args = ["stash", "push"]
        if includeUntracked { args.append("-u") }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            args.append(contentsOf: ["-m", trimmed])
        }
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func stashFiles(
        at path: String,
        filePaths: [String],
        message: String,
        includeUntracked: Bool = true
    ) async throws {
        let uniquePaths = Array(Set(filePaths)).sorted()
        guard !uniquePaths.isEmpty else { return }
        var args = ["stash", "push"]
        if includeUntracked { args.append("-u") }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            args.append(contentsOf: ["-m", trimmed])
        }
        try await runForSelection(args, paths: uniquePaths, at: path)
    }

    static func applyStash(at path: String, ref: String) async throws {
        try await GitRunner.shared.run(args: ["stash", "apply", ref], in: path)
    }

    static func popStash(at path: String, ref: String) async throws {
        try await GitRunner.shared.run(args: ["stash", "pop", ref], in: path)
    }

    static func dropStash(at path: String, ref: String) async throws {
        try await GitRunner.shared.run(args: ["stash", "drop", ref], in: path)
    }

    static func stashDiff(at path: String, ref: String) async throws -> [DiffFile] {
        let result = try await GitRunner.shared.run(
            args: ["stash", "show", "-p", "--no-color", "--full-index", ref],
            in: path,
            allowFailure: true
        )
        return await DiffPreview.parse(result.stdout, at: path)
    }

    // MARK: - Remotes & Local Config

    static func remotes(at path: String) async throws -> [GitRemote] {
        let result = try await GitRunner.shared.run(args: ["remote", "-v"], in: path)
        var map: [String: (fetch: String, push: String)] = [:]
        for line in result.stdout.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard parts.count >= 3 else { continue }
            let name = parts[0]
            let url = parts[1]
            let kind = parts[2]
            var entry = map[name] ?? ("", "")
            if kind.contains("fetch") { entry.fetch = url }
            if kind.contains("push") { entry.push = url }
            map[name] = entry
        }
        return map.keys.sorted().map { name in
            let entry = map[name]!
            return GitRemote(name: name, fetchURL: entry.fetch, pushURL: entry.push)
        }
    }

    static func setRemoteURL(at path: String, name: String, url: String) async throws {
        try await GitRunner.shared.run(args: ["remote", "set-url", name, url], in: path)
    }

    static func readLocalConfig(at path: String, key: String) async -> String {
        let result = try? await GitRunner.shared.run(
            args: ["config", "--local", "--get", key],
            in: path,
            allowFailure: true
        )
        return result?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func writeLocalConfig(at path: String, key: String, value: String) async throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try await GitRunner.shared.run(args: ["config", "--local", "--unset", key], in: path, allowFailure: true)
        } else {
            try await GitRunner.shared.run(args: ["config", "--local", key, trimmed], in: path)
        }
    }

    // MARK: - Commit Actions

    static func cherryPick(at path: String, hash: String) async throws {
        try await GitRunner.shared.run(args: ["cherry-pick", hash], in: path)
    }

    static func revertCommit(at path: String, hash: String) async throws {
        try await GitRunner.shared.run(args: ["revert", "--no-edit", hash], in: path)
    }

    static func resetToCommit(at path: String, hash: String, mode: String) async throws {
        // mode: --soft, --mixed, --hard
        try await GitRunner.shared.run(args: ["reset", mode, hash], in: path)
    }

    // MARK: - Repo Creation & Scanning

    static func initRepository(at path: String) async throws {
        try await GitRunner.shared.run(args: ["init", "-b", "main"], in: path)
    }

    static func cloneRepository(url: String, destinationParent: String, folderName: String?) async throws -> String {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["clone", cleanURL]
        let targetName: String
        if let folderName, !folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            args.append(targetName)
        } else {
            let last = (cleanURL as NSString).lastPathComponent
            targetName = last.hasSuffix(".git") ? String(last.dropLast(4)) : last
        }
        try await GitRunner.shared.run(args: args, in: destinationParent)
        return (destinationParent as NSString).appendingPathComponent(targetName)
    }

    static func scanForRepositories(in rootPath: String, maxDepth: Int = 3) -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        let fm = FileManager.default
        let ignoredNames: Set<String> = ["node_modules", ".Trash", "Library", "DerivedData", "Pods", ".build", ".git"]

        func walk(dir: String, depth: Int) {
            guard depth <= maxDepth else { return }
            if isGitRepository(at: dir) {
                let path = WorktreePathHelper.canonicalPath(dir)
                if seen.insert(path).inserted { found.append(path) }
                return
            }
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for item in items.sorted() {
                if item.hasPrefix(".") || ignoredNames.contains(item) { continue }
                let child = (dir as NSString).appendingPathComponent(item)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: child, isDirectory: &isDir), isDir.boolValue {
                    walk(dir: child, depth: depth + 1)
                }
            }
        }
        walk(dir: rootPath, depth: 0)
        return found
    }

    // MARK: - Worktrees

    static func parseWorktreeListPorcelain(
        _ raw: String,
        currentRepoPath: String,
        existsCheck: ((String) -> Bool)? = nil
    ) -> [GitWorktree] {
        let tokens = raw.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        let canonicalCurrent = WorktreePathHelper.canonicalPath(currentRepoPath)
        var results: [GitWorktree] = []

        var entryPath: String?
        var headHash = ""
        var branch: String?
        var isDetached = false
        var isBare = false
        var isLocked = false
        var lockReason: String?
        var isPrunable = false
        var prunableReason: String?

        func flushCurrent() {
            guard let rawPath = entryPath, !rawPath.isEmpty else { return }
            let standardizedPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            let canonicalEntry = WorktreePathHelper.canonicalPath(rawPath)
            let isMain = results.isEmpty
            let isCurrent = (canonicalEntry == canonicalCurrent)
            let exists = existsCheck?(rawPath) ?? FileManager.default.fileExists(atPath: rawPath)

            results.append(GitWorktree(
                path: standardizedPath,
                headHash: headHash,
                branch: branch,
                isMain: isMain,
                isCurrent: isCurrent,
                isDetached: isDetached,
                isBare: isBare,
                isLocked: isLocked,
                lockReason: lockReason,
                isPrunable: isPrunable,
                prunableReason: prunableReason,
                existsOnDisk: exists
            ))

            entryPath = nil
            headHash = ""
            branch = nil
            isDetached = false
            isBare = false
            isLocked = false
            lockReason = nil
            isPrunable = false
            prunableReason = nil
        }

        for token in tokens {
            if token.isEmpty {
                flushCurrent()
                continue
            }
            if token.hasPrefix("worktree ") {
                if entryPath != nil {
                    flushCurrent()
                }
                entryPath = String(token.dropFirst("worktree ".count))
            } else if token.hasPrefix("HEAD ") {
                let rawHash = String(token.dropFirst("HEAD ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawHash.isEmpty && rawHash.allSatisfy({ $0 == "0" }) {
                    headHash = ""
                } else {
                    headHash = rawHash
                }
            } else if token.hasPrefix("branch ") {
                let fullRef = String(token.dropFirst("branch ".count))
                if fullRef.hasPrefix("refs/heads/") {
                    branch = String(fullRef.dropFirst("refs/heads/".count))
                } else {
                    branch = fullRef
                }
            } else if token == "detached" {
                isDetached = true
            } else if token == "bare" {
                isBare = true
            } else if token == "locked" {
                isLocked = true
                lockReason = nil
            } else if token.hasPrefix("locked ") {
                isLocked = true
                let reason = String(token.dropFirst("locked ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                lockReason = reason.isEmpty ? nil : reason
            } else if token == "prunable" {
                isPrunable = true
                prunableReason = nil
            } else if token.hasPrefix("prunable ") {
                isPrunable = true
                let reason = String(token.dropFirst("prunable ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                prunableReason = reason.isEmpty ? nil : reason
            }
        }
        flushCurrent()

        return results
    }

    static func worktrees(at path: String, runner: GitRunner = .shared) async throws -> [GitWorktree] {
        let result = try await runner.run(
            args: ["worktree", "list", "--porcelain", "-z"],
            in: path
        )
        return parseWorktreeListPorcelain(result.stdout, currentRepoPath: path)
    }

    static func worktreeQuickStatus(at path: String) async -> (dirtyCount: Int, ahead: Int, behind: Int)? {
        guard isGitRepository(at: path) else { return nil }
        guard let result = try? await GitRunner.shared.run(
            args: ["status", "--porcelain=v2", "--branch", "-z"],
            in: path,
            allowFailure: true,
            extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0"]
        ), result.succeeded else {
            return nil
        }
        let parsed = parsePorcelainV2Status(result.stdout)
        return (parsed.changes.count, parsed.ahead, parsed.behind)
    }

    static func addWorktree(at path: String, destinationPath: String, mode: WorktreeBranchMode,
                            runner: GitRunner = .shared) async throws {
        var args = ["worktree", "add"]
        switch mode {
        case .newBranch(let name, let startPoint):
            args.append(contentsOf: ["-b", name, destinationPath])
            if let startPoint, !startPoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                args.append(startPoint.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        case .existingBranch(let name, let isRemote):
            if isRemote {
                let localName: String
                if let slashIndex = name.firstIndex(of: "/") {
                    localName = String(name[name.index(after: slashIndex)...])
                } else {
                    localName = name
                }
                let verify = try await runner.run(
                    args: ["show-ref", "--verify", "--quiet", "refs/heads/\(localName)"],
                    in: path,
                    allowFailure: true
                )
                if verify.succeeded {
                    args.append(contentsOf: [destinationPath, localName])
                } else {
                    args.append(contentsOf: ["--track", "-b", localName, destinationPath, name])
                }
            } else {
                args.append(contentsOf: [destinationPath, name])
            }
        case .detachedHead(let startPoint):
            args.append(contentsOf: ["--detach", "--", destinationPath, startPoint])
        case .detachedTag(let tag):
            try await verifyTag(tag, at: path, runner: runner)
            args.append(contentsOf: ["--detach", "--", destinationPath, "\(tag.objectID)^{commit}"])
        }
        try await runner.run(args: args, in: path)
    }

    static func removeWorktree(at path: String, worktreePath: String, force: Bool = false) async throws {
        let args = force
            ? ["worktree", "remove", "--force", worktreePath]
            : ["worktree", "remove", worktreePath]
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func lockWorktree(at path: String, worktreePath: String, reason: String? = nil) async throws {
        var args = ["worktree", "lock"]
        if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            args.append(contentsOf: ["--reason", reason])
        }
        args.append(worktreePath)
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func unlockWorktree(at path: String, worktreePath: String) async throws {
        try await GitRunner.shared.run(args: ["worktree", "unlock", worktreePath], in: path)
    }

    static func moveWorktree(at path: String, fromPath: String, toPath: String) async throws {
        try await GitRunner.shared.run(args: ["worktree", "move", fromPath, toPath], in: path)
    }

    static func pruneWorktrees(at path: String) async throws {
        try await GitRunner.shared.run(args: ["worktree", "prune"], in: path)
    }

    // MARK: - Conflict Resolution & In-Progress Operations

    static func operationInProgress(at path: String) -> GitOperationInProgress? {
        guard let gitDir = resolveGitDirectory(at: path) else { return nil }
        let fm = FileManager.default

        func readTrimmed(_ relativePath: String) -> String? {
            let filePath = (gitDir as NSString).appendingPathComponent(relativePath)
            guard let text = try? String(contentsOfFile: filePath, encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        let rebaseMerge = (gitDir as NSString).appendingPathComponent("rebase-merge")
        let rebaseApply = (gitDir as NSString).appendingPathComponent("rebase-apply")
        if fm.fileExists(atPath: rebaseMerge) || fm.fileExists(atPath: rebaseApply) {
            let folder = fm.fileExists(atPath: rebaseMerge) ? "rebase-merge" : "rebase-apply"
            let headName = readTrimmed("\(folder)/head-name")?.replacingOccurrences(of: "refs/heads/", with: "")
            let msgNum = readTrimmed("\(folder)/msgnum")
            let endNum = readTrimmed("\(folder)/end")
            let label: String?
            if let headName, let msgNum, let endNum {
                label = "\(headName) (\(msgNum)/\(endNum))"
            } else if let msgNum, let endNum {
                label = "\(msgNum)/\(endNum)"
            } else {
                label = headName
            }
            return GitOperationInProgress(
                kind: .rebase,
                sourceLabel: label,
                defaultCommitMessage: readTrimmed("MERGE_MSG")
            )
        }

        let mergeHead = (gitDir as NSString).appendingPathComponent("MERGE_HEAD")
        if fm.fileExists(atPath: mergeHead) {
            let mergeMsg = readTrimmed("MERGE_MSG")
            let source: String? = mergeMsg.flatMap { msg in
                let firstLine = msg.components(separatedBy: .newlines).first ?? ""
                if let range = firstLine.range(of: "'([^']+)'", options: .regularExpression) {
                    return String(firstLine[range]).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
                }
                return nil
            }
            return GitOperationInProgress(
                kind: .merge,
                sourceLabel: source,
                defaultCommitMessage: mergeMsg
            )
        }

        let cherryPickHead = (gitDir as NSString).appendingPathComponent("CHERRY_PICK_HEAD")
        if fm.fileExists(atPath: cherryPickHead) {
            let hash = readTrimmed("CHERRY_PICK_HEAD").map { String($0.prefix(7)) }
            return GitOperationInProgress(
                kind: .cherryPick,
                sourceLabel: hash,
                defaultCommitMessage: readTrimmed("MERGE_MSG")
            )
        }

        let revertHead = (gitDir as NSString).appendingPathComponent("REVERT_HEAD")
        if fm.fileExists(atPath: revertHead) {
            let hash = readTrimmed("REVERT_HEAD").map { String($0.prefix(7)) }
            return GitOperationInProgress(
                kind: .revert,
                sourceLabel: hash,
                defaultCommitMessage: readTrimmed("MERGE_MSG")
            )
        }

        return nil
    }

    static func resolveConflictUsingOurs(at path: String, filePath: String) async throws {
        try await runForSelection(["checkout", "--ours"], paths: [filePath], at: path)
        try await stageFile(at: path, filePath: filePath)
    }

    static func resolveConflictUsingTheirs(at path: String, filePath: String) async throws {
        try await runForSelection(["checkout", "--theirs"], paths: [filePath], at: path)
        try await stageFile(at: path, filePath: filePath)
    }

    static func resolveConflictByDeleting(at path: String, filePath: String) async throws {
        try await runForSelection(["rm", "-f"], paths: [filePath], at: path)
    }

    static func saveResolvedFileAndStage(at path: String, filePath: String, content: String) async throws {
        try validateSelectionPath(filePath)
        let fullURL = URL(fileURLWithPath: path).appendingPathComponent(filePath)
        let parent = fullURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try Data(content.utf8).write(to: fullURL, options: .atomic)
        try await stageFile(at: path, filePath: filePath)
    }

    static func abortOperation(at path: String, kind: GitOperationKind) async throws {
        let args: [String]
        switch kind {
        case .merge: args = ["merge", "--abort"]
        case .rebase: args = ["rebase", "--abort"]
        case .cherryPick: args = ["cherry-pick", "--abort"]
        case .revert: args = ["revert", "--abort"]
        }
        try await GitRunner.shared.run(args: args, in: path)
    }

    static func continueOperation(at path: String, kind: GitOperationKind) async throws {
        let args: [String]
        switch kind {
        case .merge: args = ["-c", "core.editor=true", "commit", "--no-edit"]
        case .rebase: args = ["-c", "core.editor=true", "rebase", "--continue"]
        case .cherryPick: args = ["-c", "core.editor=true", "cherry-pick", "--continue"]
        case .revert: args = ["-c", "core.editor=true", "revert", "--continue"]
        }
        try await GitRunner.shared.run(
            args: args,
            in: path,
            extraEnvironment: ["GIT_EDITOR": "true", "EDITOR": "true"]
        )
    }
}
