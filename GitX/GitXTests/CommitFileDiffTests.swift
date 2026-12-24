import Foundation
import Testing
@testable import GitX

struct CommitFileDiffTests {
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
