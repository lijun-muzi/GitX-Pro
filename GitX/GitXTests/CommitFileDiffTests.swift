import AppKit
import Foundation
import Testing
@testable import GitX

struct CommitFileDiffTests {
    @Test func contextGapsKeepBothLineNumbersAndTheOriginalHunks() async throws {
        try await withDemo { demo in
            let path = "源 文件.swift"
            let original = (1...140).map { "示例 \($0)" }
            try demo.write(original.joined(separator: "\n"), to: path)
            try await demo.commit("Base")
            var edited = original
            edited.removeSubrange(95...96)
            edited.insert("插入", at: 16)
            try demo.write(edited.joined(separator: "\n"), to: path)
            let root = demo.root.path
            let changes = try await GitService.workingChanges(at: root)
            let file = try #require(changes.changes.first)
            let diff = try await GitService.diff(at: root, file: file, staged: false)
            let preview = try #require(diff.first)
            try #require(preview.hunks.count == 2)
            #expect(preview.additionsCount == 1 && preview.deletionsCount == 2)
            #expect(preview.contextGaps[0]?.lines.count == 13)
            let middle = try #require(preview.contextGaps[1])
            #expect(middle.oldStart == 20 && middle.newStart == 21)
            #expect(middle.lines == Array(original[19..<92]))
            #expect(preview.contextGaps[2]?.lines.last == original.last)

            var rows: [DiffLine] = []
            for index in 0...preview.hunks.count {
                if let gap = preview.contextGaps[index] {
                    rows += gap.lines.indices.map { gap.line(at: $0) }
                }
                if index < preview.hunks.count { rows += preview.hunks[index].lines }
            }
            #expect(rows.compactMap(\.oldLineNumber) == Array(1...original.count))
            #expect(rows.compactMap(\.newLineNumber) == Array(1...edited.count))
            #expect(rows.filter { $0.oldLineNumber != nil }.map(\.content) == original)
            #expect(rows.filter { $0.newLineNumber != nil }.map(\.content) == edited)

            let first = preview.hunks[0]
            try await GitService.stageHunk(at: root, filePath: path, oldPath: path, hunk: first)
            let staged = try await GitService.diff(at: root, file: file, staged: true)
            #expect(staged.first?.deletionsCount == 0)
            let stagedHunk = try #require(staged.first?.hunks.first)
            try await GitService.unstageHunk(at: root, filePath: path, oldPath: path, hunk: stagedHunk)
            try await GitService.discardHunk(at: root, filePath: path, oldPath: path, hunk: first)
            let remaining = try await GitService.diffAgainstHead(at: root, file: file)
            #expect(remaining.first?.additionsCount == 0 && remaining.first?.deletionsCount == 2)
        }
    }

    @Test func contextFollowsEachGitSnapshotEvenWhenTheWorkingFileDiffers() async throws {
        try await withDemo { demo in
            let path = "演示 文档.md"
            let second = "notes.md"
            let base = (1...90).map { "行 \($0)\n" }
            try demo.write(base.joined(), to: path)
            try demo.write(base.joined().replacingOccurrences(of: "行 ", with: "Note "), to: second)
            try await demo.commit("Baseline")
            var index = base
            index[44] = "已暂存\n"
            try demo.write(index.joined(), to: path)
            try await demo.git("add", "--", path)
            var working = index
            working[9] = "工作区\n"
            try demo.write(working.joined(), to: path)
            let root = demo.root.path
            let status = try await GitService.workingChanges(at: root)
            let file = try #require(status.changes.first)
            let staged = try await GitService.diff(at: root, file: file, staged: true)
            let unstaged = try await GitService.diff(at: root, file: file, staged: false)
            #expect(staged.first?.contextGaps[0]?.lines.contains("行 10") == true)
            #expect(unstaged.first?.contextGaps[1]?.lines.contains("已暂存") == true)

            try await demo.git("commit", "-m", "Index only")
            let hash = try await demo.git("rev-parse", "HEAD")
            try demo.write("edited\n" + base.dropFirst().joined().replacingOccurrences(of: "行 ", with: "Note "), to: second)
            try await demo.git("stash", "push", "-m", "Demo stash")
            try demo.write("subsequent change\n", to: path)
            let history = try await GitService.commitFileDiff(at: root, hash: hash, filePath: path, runner: demo.runner)
            #expect(history.first?.contextGaps[0]?.lines.contains("行 10") == true)
            let stash = try await GitService.stashDiff(at: root, ref: "stash@{0}")
            #expect(stash.first { $0.newPath == path }?.contextGaps[1]?.lines.contains("已暂存") == true)
            #expect(stash.first { $0.newPath == second }?.contextGaps[1]?.lines.last == "Note 90")
        }
    }

    @Test func contextHandlesCRLFEmptyLinesAndTruncatedPreviews() async throws {
        try await withDemo { demo in
            let path = "line endings.txt"
            let original = "a\r\n\r\nc\r\nd\r\ne\r\nf\r\ng\r\nh\r\ni\r\nj\r\n"
            try await demo.git("config", "--local", "core.autocrlf", "false")
            try demo.write(original, to: path)
            try await demo.commit("CRLF")
            try demo.write(original.replacingOccurrences(of: "f", with: "changed"), to: path)
            let status = try await GitService.workingChanges(at: demo.root.path)
            let file = try #require(status.changes.first)
            let diff = try await GitService.diffAgainstHead(at: demo.root.path, file: file)
            let preview = try #require(diff.first)
            #expect(preview.contextGaps[0]?.lines == ["a\r", "\r"])
            #expect(preview.contextGaps[1]?.lines == ["j\r"])
            #expect(DiffPreview.contextGaps(for: preview, original: "wrong version").isEmpty)
            let truncated = try #require(DiffParser.parse(diffText: preview.rawText, maxLines: 2).first)
            #expect(truncated.isTruncated)
            #expect(DiffPreview.contextGaps(for: truncated, original: original).isEmpty)
        }
    }

    @Test func longPathSelectionKeepsTheClickedEndAndCopiesOriginalText() async throws {
        try await withDemo { demo in
            let path = "文档/演示 目录/very/long/path/to/example/SelectedFile.swift"
            try demo.write("example\n", to: path)
            await MainActor.run {
                let viewport = SelectableFilePath.Viewport(frame: NSRect(x: 0, y: 0, width: 220, height: 16))
                let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
                viewport.configure(path, font: font, color: .labelColor)
                let text = viewport.text
                #expect(text.isSelectable && !text.isEditable)
                #expect(text.frame.width == viewport.bounds.width)
                #expect(viewport.intrinsicContentSize.width > text.frame.width)

                text.revealPath(at: NSPoint(x: 215, y: 8))
                #expect(viewport.bounds.minX > 0)
                #expect(viewport.bounds.maxX == text.frame.maxX)
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                for fragment in ["SelectedFile", "演示 目录", path] {
                    text.setSelectedRange((path as NSString).range(of: fragment))
                    // A refresh of the same diff must not clear the user's selection.
                    viewport.configure(path, font: font, color: .labelColor)
                    #expect(text.writeSelection(to: board, types: text.writablePasteboardTypes))
                    #expect(board.string(forType: .string) == fragment)
                }

                text.collapse()
                text.revealPath(at: NSPoint(x: 5, y: 8))
                #expect(viewport.bounds.minX == 0)
                text.selectAll(nil)
                viewport.configure("Other.md", font: font, color: .labelColor)
                #expect(text.selectedRange().length == 0)
                #expect(text.string == "Other.md")
            }
        }
    }

    @Test(arguments: [true, false])
    func hotFilesKeepExactNamesAndCounts(quotePath: Bool) async throws {
        try await withDemo { demo in
            try await demo.git("config", "--local", "core.quotePath", String(quotePath))
            let paths = ["文档/中文 说明.md", "README.md", "前后.md", " 前后.md ",
                         "目录/换\n行\t表.md", "目录/\"原文\"\\344.md"]
            for path in paths { try demo.write("start\n", to: path) }
            try await demo.commit("Add examples")
            try demo.write("edited\n", to: paths[0])
            try await demo.commit("Update one file")

            let stats = await StatsService.loadSingleRepoStats(for: SavedRepository(name: "Demo", path: demo.root.path))
            #expect(stats.hotFiles.map(\.path).sorted() == paths.sorted())
            #expect(stats.hotFiles.first == HotFileStat(path: paths[0], changeCount: 2))
            #expect(stats.hotFiles.dropFirst().allSatisfy { $0.changeCount == 1 })
        }
    }

    @Test(arguments: [true, false])
    func workingAndStashedPathsSurvivePatchRoundTrip(quotePath: Bool) async throws {
        try await withDemo { demo in
            try await demo.git("config", "--local", "core.quotePath", String(quotePath))
            let path = "文档/中文 \"说明\"\\344\t一\n二.md"
            try demo.write("before\n", to: path)
            try await demo.commit("Add file")
            try demo.write("after\n", to: path)
            let root = demo.root.path
            let status = try await GitService.workingChanges(at: root)
            let change = try #require(status.changes.first)
            #expect(change.path == path)
            let diff = try await GitService.diff(at: root, file: change, staged: false)
            let file = try #require(diff.first)
            #expect(file.oldPath == path && file.newPath == path)
            let hunk = try #require(file.hunks.first)
            try await GitService.stageHunk(at: root, filePath: file.newPath, oldPath: file.oldPath, hunk: hunk)
            let staged = try await GitService.diff(at: root, file: change, staged: true)
            #expect(staged.first?.newPath == path)
            try await demo.git("stash", "push", "-m", "Demo")
            let stash = try await GitService.stashDiff(at: root, ref: "stash@{0}")
            #expect(stash.first?.newPath == path)
        }
    }

    @Test func exportedAndPromptDiffsKeepChinesePathsAndLiteralContent() async throws {
        try await withDemo { demo in
            let root = demo.root.path
            let tracked = "说明/中文 版本.md"
            let added = "说明/新增\"示例\"\n记录.md"
            let content = #"literal \344\270\255"#
            try demo.write("before\n", to: tracked)
            try await demo.commit("Initial document")
            try demo.write(content + "\n", to: tracked)
            try demo.write("new\n", to: added)
            let changes = try await GitService.workingChanges(at: root).changes
            let patch = try await GitService.generatePatch(at: root, files: changes)
            let prompt = try await GitService.diffRawForFiles(at: root, files: changes)
            for text in [patch, prompt] {
                #expect(text.contains(tracked))
                let files = DiffParser.parse(diffText: text)
                #expect(files.map(\.newPath).sorted() == [tracked, added].sorted())
                #expect(files.first?.hunks.first?.lines.last?.content == content)
            }
            // Check against the clean Demo index without changing it.
            try await demo.runner.run(args: ["apply", "--cached", "--check"], in: root, stdinData: Data(patch.utf8))
        }
    }

    @Test func quotedAndUnquotedHeadersWithoutHunks() async throws {
        try await withDemo { demo in
            let old = "旧 文件.md", new = "新 文件.md", binary = "文档/图片 示例.bin"
            try demo.write("body\n", to: old)
            try demo.write("binary\0before", to: binary)
            try await demo.commit("Add manual and image")
            try await demo.git("mv", "--", old, new)
            try demo.write("binary\0after", to: binary)
            for value in ["true", "false"] {
                let raw = try await demo.git("-c", "core.quotePath=\(value)", "diff", "--find-renames", "HEAD")
                let files = DiffParser.parse(diffText: raw)
                #expect(files.contains { $0.oldPath == old && $0.newPath == new })
                #expect(files.contains { $0.newPath == binary && $0.isBinary })
            }
        }
    }

    @Test func sourceFileActionsUseTheClickedWorkingTreePath() async throws {
        try await withDemo { demo in
            let old = "示例/旧名称.swift"
            let renamed = "示例/新 名称.swift"
            let untracked = "示例/未跟踪 文件.swift"
            try demo.write("// Demo\n", to: old)
            try await demo.commit("Add example")
            try await demo.git("mv", "--", old, renamed)
            try demo.write("// New file\n", to: untracked)

            let changes = try await GitService.workingChanges(at: demo.root.path).changes
            let first = try #require(changes.first { $0.isStaged && $0.path == renamed })
            let second = try #require(changes.first { $0.isUntracked && $0.path == untracked })
            try await MainActor.run {
                var opened: [String] = []
                var revealed: [String] = []
                for file in [second, first] {
                    let menu = SourceFileMenu(file: file, lang: .zhHans,
                                              open: { opened.append($0.path) },
                                              reveal: { revealed.append($0.path) })
                    let actions = menu.glassEntries.compactMap { entry -> GlassMenuAction? in
                        guard case .action(let action) = entry else { return nil }
                        return action
                    }
                    try #require(actions.map(\.title) == ["打开源文件", "在 Finder 中显示"])
                    actions[0].action()
                    #expect(opened.last == file.path && revealed.last != file.path)
                    actions[1].action()
                    #expect(revealed.last == file.path)
                }
            }
        }
    }

    @Test func copyActionsUseTheClickedPathEvenWhenTheFileIsGone() async throws {
        try await withDemo { demo in
            await MainActor.run {
                let path = "文档/旧 版本 [1].md"
                var copied: [String] = []
                let menu = FileCopyMenu(path: path, repositoryPath: demo.root.path, lang: .zhHans) { text, _ in
                    copied.append(text)
                }
                for entry in menu.glassEntries {
                    if case let .action(item) = entry { item.action() }
                }
                #expect(copied == ["旧 版本 [1].md", path, demo.root.path + "/" + path])
            }
        }
    }

    @Test func binaryContentKeepsItsBinaryNotice() async throws {
        try await withDemo { demo in
            try demo.write("data\0payload", to: "asset.bin")
            let hash = try await demo.commit("Add binary")
            let files = try await GitService.commitFileDiff(
                at: demo.root.path, hash: hash, filePath: "asset.bin", runner: demo.runner
            )
            #expect(files.first?.isBinary == true)
        }
    }

    @Test func rootCommitShowsAllLinesAgainstEmptyTree() async throws {
        try await withDemo { demo in
            try demo.write("first\nsecond\n", to: "story.txt")
            let root = try await demo.commit("Create story")
            try demo.write("later revision\n", to: "story.txt")
            try await demo.commit("Replace story")

            try await demo.check(root, [
                Change(path: "story.txt", status: "A", added: ["first", "second"])
            ])
        }
    }

    @Test func ordinaryCommitShowsEditsAndDeletionsAtRequestedRevision() async throws {
        try await withDemo { demo in
            try demo.write("context\noriginal\n", to: "story.txt")
            try demo.write("obsolete\n", to: "obsolete.txt")
            try await demo.commit("Initial files")
            try demo.write("context\nrevised\nextra\n", to: "story.txt")
            try await demo.git("rm", "--", "obsolete.txt")
            let edit = try await demo.commit("Revise story and remove obsolete file")
            try demo.write("unrelated later text\n", to: "story.txt")
            try await demo.commit("Advance main")

            try await demo.check(edit, [
                Change(path: "story.txt", status: "M", added: ["revised", "extra"], deleted: ["original"]),
                Change(path: "obsolete.txt", status: "D", deleted: ["obsolete"])
            ])
        }
    }

    @Test func mergeShowsOnlyChangesRelativeToFirstParent() async throws {
        try await withDemo { demo in
            try demo.write("base\n", to: "story.txt")
            try await demo.commit("Common ancestor")
            try await demo.git("checkout", "-b", "topic")
            try demo.write("from topic\n", to: "story.txt")
            let additions = (1...90).map { "Topic line \($0)" }
            try demo.write(additions.joined(separator: "\n") + "\n", to: "topic.txt")
            let topic = try await demo.commit("Topic edits")
            try await demo.git("checkout", "main")
            try demo.write("only on main\n", to: "main-only.txt")
            let main = try await demo.commit("Mainline work")
            try await demo.git("merge", "--no-ff", "-m", "Merge topic", "topic")
            let merge = try await demo.git("rev-parse", "HEAD")
            let parents = try await demo.git("show", "-s", "--format=%P", merge)
            try #require(parents == "\(main) \(topic)")

            try await demo.check(merge, [
                Change(path: "story.txt", status: "M", added: ["from topic"], deleted: ["base"]),
                Change(path: "topic.txt", status: "A", added: additions)
            ])
            let mainOnly = try await GitService.commitFileDiff(
                at: demo.root.path, hash: merge, filePath: "main-only.txt", runner: demo.runner
            )
            #expect(mainOnly.isEmpty)
        }
    }

    @Test func literalPathsMatchOnlyTheSelectedFile() async throws {
        try await withDemo { demo in
            // A wildcard or pathspec interpretation would also select the neighboring files.
            let paths = [
                "文档/更新 说明.md", "文档/名字\t带换行\n.txt",
                "item[12].txt", "item1.txt", ":(glob)report*.txt", "report-final.txt"
            ]
            for path in paths {
                try demo.write("before\n", to: path)
            }
            try await demo.commit("Create literal paths")
            var changes: [Change] = []
            for (index, path) in paths.enumerated() {
                let line = "第 \(index) 项"
                try demo.write("\(line)\n", to: path)
                changes.append(Change(path: path, status: "M", added: [line], deleted: ["before"]))
            }
            let edit = try await demo.commit("Change every file independently")
            try await demo.check(edit, changes)
        }
    }

    @Test(arguments: [false, true])
    func renameKeepsBothPathsAndOnlyTheActualEdits(editContent: Bool) async throws {
        try await withDemo { demo in
            let old = "手册/旧 名称.md"
            let new = "手册/新 名称.md"
            let context = (1...12).map { "unchanged line \($0)\n" }.joined()
            try demo.write(context + "before\n", to: old)
            try await demo.commit("Initial manual")
            try await demo.git("mv", "--", old, new)
            if editContent {
                try demo.write(context + "after\n", to: new)
            }
            let rename = try await demo.commit("Rename manual")
            try await demo.check(rename, [
                Change(path: new, status: "R", oldPath: old,
                       added: editContent ? ["after"] : [], deleted: editContent ? ["before"] : [])
            ])
        }
    }

    private struct Change {
        let path: String
        let status: String
        var oldPath: String? = nil
        var added: [String] = []
        var deleted: [String] = []
    }

    private struct Demo {
        let root: URL
        let runner: GitRunner

        func check(_ hash: String, _ changes: [Change]) async throws {
            let stats = try await GitService.commitFiles(at: root.path, hash: hash, runner: runner)
            #expect(stats.map(\.path).sorted() == changes.map(\.path).sorted())
            for change in changes {
                let stat = try #require(stats.first { $0.path == change.path })
                #expect(stat == CommitFileStat(
                    path: change.path, oldPath: change.oldPath, status: change.status,
                    additions: change.added.count, deletions: change.deleted.count
                ))
                let files = try await GitService.commitFileDiff(
                    at: root.path, hash: hash, filePath: stat.path, oldPath: stat.oldPath, runner: runner
                )
                #expect(files.count == 1)
                let file = try #require(files.first)
                #expect(file.newPath == change.path)
                #expect(!file.isBinary)
                #expect(!file.isTruncated)
                if let oldPath = change.oldPath {
                    #expect(file.oldPath == oldPath)
                    #expect(file.rawText.contains("rename from "))
                    #expect(file.rawText.contains("rename to "))
                }
                let lines = file.hunks.flatMap(\.lines)
                #expect(lines.filter { $0.kind == .addition }.map(\.content) == change.added)
                #expect(lines.filter { $0.kind == .deletion }.map(\.content) == change.deleted)
            }
        }

        func write(_ text: String, to path: String) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        @discardableResult
        func commit(_ subject: String) async throws -> String {
            try await git("add", "-A", "--", ".")
            try await git("commit", "-m", subject)
            return try await git("rev-parse", "HEAD")
        }

        @discardableResult
        func git(_ args: String...) async throws -> String {
            let result = try await runner.run(args: args, in: root.path)
            return result.stdout.trimmingCharacters(in: .newlines)
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("GitX Diff Demo \(UUID())", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        // Both fixture setup and the service under test use this environment.
        // Never inherit repository overrides or change the test process's own environment.
        let runner = GitRunner(environment: [
            "HOME": root.path, "XDG_CONFIG_HOME": root.path,
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Demo", "GIT_AUTHOR_EMAIL": "demo@example.invalid",
            "GIT_COMMITTER_NAME": "Demo", "GIT_COMMITTER_EMAIL": "demo@example.invalid",
            "GIT_CEILING_DIRECTORIES": root.deletingLastPathComponent().path,
            "GIT_ATTR_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": ""
        ])
        let demo = Demo(root: root, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel")
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path)
        let remotes = try await demo.git("remote")
        try #require(remotes.isEmpty)
        try await demo.git("config", "--local", "core.attributesFile", "/dev/null")
        try await demo.git("config", "--local", "core.excludesFile", "/dev/null")
        try await body(demo)
    }
}
