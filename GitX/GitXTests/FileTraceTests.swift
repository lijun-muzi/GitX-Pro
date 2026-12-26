import Foundation
import Testing
@testable import GitX

struct FileTraceTests {
    @Test func historyAndBlameUseTheNameAtEachRevision() async throws {
        try await withDemo { demo in
            let first = "旧\t名\n[12].txt", second = "中间 名.txt", last = ":(glob)*.txt"
            let base = "alpha\nbeta\ngamma\ndelta\nepsilon\n"
            try demo.write(base, to: first)
            let root = try await demo.commit("Create a story")
            try await demo.git("mv", "--", first, second)
            let rename = try await demo.commit("Move only")
            try await demo.git("mv", "--", second, last)
            try demo.write(base + "new\n", to: last)
            let edit = try await demo.commit("Move and edit")
            try demo.write(base + "latest\n", to: last)
            let tip = try await demo.commit("Later changes")
            try demo.write("unrelated local text\n", to: first)

            let page = try await demo.service.history(.commit(path: last, hash: edit))
            #expect(!page.hasMore)
            #expect(page.entries.map(\.hash) == [edit, rename, root])
            #expect(page.entries.map(\.path) == [last, second, first])
            #expect(page.entries.map(\.oldPath) == [second, first, nil])
            #expect(page.entries.map(\.status) == ["R", "R", "A"])
            #expect(page.entries.first?.subject == "Move and edit")
            let edited = try #require(page.entries.first)
            let patch = try await demo.service.diff(edited)
            #expect(patch.first?.oldPath == second && patch.first?.newPath == last)
            #expect(patch.first?.additionsCount == 1 && patch.first?.deletionsCount == 0)
            let moved = try #require(page.entries.first { $0.hash == rename })
            let movedPatch = try await demo.service.diff(moved)
            #expect(movedPatch.first?.rawText.contains("\nrename from ") == true)
            let original = try #require(page.entries.last)
            let originalPatch = try await demo.service.diff(original)
            #expect(originalPatch.first?.newPath == first && originalPatch.first?.additionsCount == 5)
            let before = try await demo.service.blame(original.origin)
            #expect(before.map(\.code) == ["alpha", "beta", "gamma", "delta", "epsilon"])
            #expect(before.allSatisfy { $0.hash == root && $0.author == "Demo" })
            let after = try await demo.service.blame(edited.origin)
            #expect(after.first?.hash == root && after.last?.hash == edit)
            #expect(after.last?.code == "new")
            let limited = try await demo.service.history(.workingTree(path: last, headPath: last), limit: 2)
            #expect(limited.hasMore && limited.entries.map(\.hash) == [tip, edit])
        }
    }

    @Test func mergedBranchKeepsTheRenameAndSubsequentEdits() async throws {
        try await withDemo { demo in
            try demo.write("content\n", to: "from")
            let root = try await demo.commit("Base")
            try await demo.git("checkout", "-b", "topic")
            try await demo.git("mv", "--", "from", "to")
            let move = try await demo.commit("Move file")
            try demo.write("content\nmore\n", to: "to")
            let edit = try await demo.commit("Edit after move")
            try await demo.git("checkout", "main")
            try demo.write("other\n", to: "other")
            try await demo.commit("Unrelated work")
            try await demo.git("merge", "--no-ff", "-m", "Merge topic", "topic")
            let merge = try await demo.git("rev-parse", "HEAD")
            let history = try await demo.service.history(.commit(path: "to", hash: merge))
            #expect(history.entries.map(\.hash) == [edit, move, root])
            #expect(history.entries.map(\.path) == ["to", "to", "from"])
        }
    }

    @Test func workingTreeUsesCurrentContentsAgainstPreRenamePath() async throws {
        try await withDemo { demo in
            let old = "old.txt", new = "-new file.txt"
            try demo.write("first\r\n\r\n\tthird\r\nlast", to: old)
            let root = try await demo.commit("Seed")
            try await demo.git("mv", "--", old, new)
            try demo.write("first\r\n\r\n\tthird\r\nlocal", to: new)
            let origin = try await demo.workingOrigin(new)
            #expect(origin.path == new && origin.historyPath == old)
            let history = try await demo.service.history(origin)
            #expect(history.entries.first?.path == old)
            let lines = try await demo.service.blame(origin)
            #expect(lines.map(\.number) == [1, 2, 3, 4])
            #expect(lines.map(\.code) == ["first", "", "\tthird", "local"])
            #expect(lines.map(\.hash) == [root, root, root, nil])
        }
    }

    @Test func pathspecsNeverMatchNeighboringFiles() async throws {
        try await withDemo { demo in
            let paths = [":(glob)*.txt", "item[12].txt", "item2.txt", "-bad-option", " 前后 空格 "]
            for path in paths { try demo.write("before\n", to: path) }
            let root = try await demo.commit("Add examples")
            try demo.write("neighbor\n", to: "item2.txt")
            let tip = try await demo.commit("Neighbor only")
            for path in paths where path != "item2.txt" {
                let source = FileTraceOrigin.commit(path: path, hash: tip)
                let history = try await demo.service.history(source)
                #expect(history.entries.map(\.hash) == [root])
                let entry = try #require(history.entries.first)
                let files = try await demo.service.diff(entry)
                #expect(files.map(\.newPath) == [path])
                let lines = try await demo.service.blame(source)
                #expect(lines.first?.code == "before")
            }
        }
    }

    @Test func fileReplacingDirectoryExcludesOldChildren() async throws {
        try await withDemo { demo in
            try demo.write("before\n", to: "example/child")
            try await demo.commit("Directory")
            try await demo.git("rm", "--", "example/child")
            try demo.write("different file\n", to: "example")
            let hash = try await demo.commit("File")
            let page = try await demo.service.history(.commit(path: "example", hash: hash))
            #expect(page.entries.map(\.hash) == [hash])
            let entry = try #require(page.entries.first)
            let files = try await demo.service.diff(entry)
            #expect(files.map(\.newPath) == ["example"])
        }
    }

    @Test func deletionHasADiffButDoesNotBlameAReplacement() async throws {
        try await withDemo { demo in
            let path = "lost.txt"
            try demo.write("original\n", to: path)
            let root = try await demo.commit("Create")
            try await demo.git("rm", "--", path)
            let deleted = try await demo.workingOrigin(path)
            await #expect(throws: FileTraceError.missing) { try await demo.service.blame(deleted) }
            let removal = try await demo.commit("Remove")
            try demo.write("new unrelated file\n", to: path)
            let source = FileTraceOrigin.commit(path: path, hash: removal)
            let page = try await demo.service.history(source)
            #expect(page.entries.map(\.hash) == [removal, root])
            let entry = try #require(page.entries.first)
            #expect(entry.status == "D")
            let patch = try await demo.service.diff(entry)
            #expect(patch.first?.deletionsCount == 1)
            await #expect(throws: FileTraceError.missing) { try await demo.service.blame(source) }
            for staged in [false, true] {
                if staged { try await demo.git("add", "--", path) }
                let fresh = try await demo.workingOrigin(path)
                let history = try await demo.service.history(fresh)
                #expect(history.entries.isEmpty)
                await #expect(throws: FileTraceError.noHistory) { try await demo.service.blame(fresh) }
            }
        }
    }

    @Test func emptyBinaryAndLargeFilesAreBounded() async throws {
        try await withDemo { demo in
            try demo.write("", to: "empty")
            try demo.write("data\u{0}binary", to: "binary")
            try demo.write(String(repeating: "\n", count: FileTraceService.lineLimit + 1), to: "many")
            try demo.write(String(repeating: "a", count: FileTraceService.byteLimit + 1), to: "large")
            try demo.write("small\n", to: "working")
            let root = try await demo.commit("Add files")
            let lines = try await demo.service.blame(.commit(path: "empty", hash: root))
            #expect(lines.isEmpty)
            let binary = FileTraceOrigin.commit(path: "binary", hash: root)
            await #expect(throws: FileTraceError.binary) { try await demo.service.blame(binary) }
            let page = try await demo.service.history(binary)
            let entry = try #require(page.entries.first)
            let diff = try await demo.service.diff(entry)
            #expect(diff.first?.isBinary == true)
            for path in ["many", "large"] {
                await #expect(throws: FileTraceError.tooLarge) {
                    try await demo.service.blame(.commit(path: path, hash: root))
                }
            }
            let working = FileTraceOrigin.workingTree(path: "working", headPath: "working")
            try demo.write("not\u{0}text", to: "working")
            await #expect(throws: FileTraceError.binary) { try await demo.service.blame(working) }
            try demo.write(String(repeating: "X", count: FileTraceService.byteLimit * 2 + 1), to: "working")
            await #expect(throws: FileTraceError.tooLarge) { try await demo.service.blame(working) }
            let tip = try await demo.commit("Over budget")
            let changes = try await demo.service.history(.commit(path: "working", hash: tip))
            let oversized = try #require(changes.entries.first)
            await #expect(throws: FileTraceError.outputLimit) { try await demo.service.diff(oversized) }
        }
    }

    @Test func longSingleLinePreviewIsBoundedWithoutSplittingUTF8() async throws {
        try await withDemo { demo in
            let path = "data.json"
            let json = "{\"demo\":\"" + String(repeating: "文", count: 300 * 1024) + "\"}"
            try demo.write(json, to: path)
            let hash = try await demo.commit("One long JSON record")
            let lines = try await demo.service.blame(.commit(path: path, hash: hash))
            let line = try #require(lines.first)
            #expect(lines.count == 1 && line.number == 1)
            #expect(line.author == "Demo" && line.hash == hash)
            #expect(line.isTruncated)
            #expect(line.code.utf8.count <= FileTraceService.previewByteLimit)
            #expect(line.code.utf8.count > FileTraceService.previewByteLimit - 3)
            #expect(json.hasPrefix(line.code) && !line.code.contains("\u{FFFD}"))

            try demo.write("before\n" + json + "\nafter\n", to: path)
            let current = try await demo.service.blame(.workingTree(path: path, headPath: path))
            #expect(current.map(\.number) == [1, 2, 3])
            #expect(current.map(\.isTruncated) == [false, true, false])
            #expect(current.map(\.code) == ["before", line.code, "after"])
        }
    }

    @Test func rejectsInvalidInputsAndSymlinks() async throws {
        try await withDemo { demo in
            try demo.write("safe\n", to: "dir/file")
            let root = try await demo.commit("Tracked file")
            for path in ["", "/file", ".", "../file", "dir/../file", "dir//file", ".git/config", "a\u{0}b"] {
                await #expect(throws: FileTraceError.invalidTarget) {
                    try await demo.service.history(.commit(path: path, hash: root))
                }
            }
            for hash in ["HEAD", "-p", root + ":dir/file", String(repeating: "z", count: 40)] {
                await #expect(throws: FileTraceError.invalidTarget) {
                    try await demo.service.blame(.commit(path: "dir/file", hash: hash))
                }
            }
            try FileManager.default.createSymbolicLink(atPath: demo.root.path + "/alias", withDestinationPath: "dir")
            try FileManager.default.createSymbolicLink(atPath: demo.root.path + "/link", withDestinationPath: "dir/file")
            for path in ["alias/file", "link"] {
                await #expect(throws: FileTraceError.unsupported) {
                    try await demo.service.blame(.workingTree(path: path, headPath: "dir/file"))
                }
            }
        }
    }

    @Test func gitExitingBeforeReadingLargeInputKeepsTheRunnerUsable() async throws {
        try await withDemo { demo in
            // Deterministically close the reader before a working-file snapshot can drain.
            let result = try await demo.service.runner.run(
                args: ["rev-parse", "--verify", "--quiet", "refs/heads/absent"], in: demo.root.path,
                stdinData: Data(repeating: 65, count: FileTraceService.byteLimit), allowFailure: true
            )
            #expect(!result.succeeded)
            let check = try await demo.git("rev-parse", "--is-inside-work-tree")
            #expect(check == "true")
        }
    }

    @Test func cancellationAndConcurrentQueriesAreIndependent() async throws {
        try await withDemo { demo in
            try demo.write("a\n", to: "one")
            try demo.write("b\n", to: "two")
            let hash = try await demo.commit("Two files")
            let source = FileTraceOrigin.commit(path: "one", hash: hash)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await demo.service.history(source)
            }
            await #expect(throws: CancellationError.self) { try await cancelled.value }
            async let a = demo.service.blame(source)
            async let b = demo.service.blame(.commit(path: "two", hash: hash))
            let (first, second) = try await (a, b)
            #expect(first.map(\.code) == ["a"])
            #expect(second.map(\.code) == ["b"])
        }
    }

    @Test func menusKeepCopyActionsAndBothTraceModes() async throws {
        try await withDemo { demo in
            await MainActor.run {
                for language in AppLanguage.allCases {
                    var tabs: [FileTraceTab] = []
                    var copies: [String] = []
                    let menu = FileCopyMenu(path: "file.txt", repositoryPath: demo.root.path, lang: language,
                                            showTrace: { tabs.append($0) }, copy: { text, _ in copies.append(text) })
                    for entry in menu.glassEntries {
                        if case let .action(item) = entry { item.action() }
                    }
                    #expect(copies == ["file.txt", "file.txt", demo.root.path + "/file.txt"])
                    #expect(tabs == [.history, .blame])
                    #expect(menu.actions.last?.title == language.t("逐行归属…", "Blame…"))
                }
            }
        }
    }

    private struct Demo {
        let root: URL
        let service: FileTraceService

        @discardableResult
        func git(_ args: String...) async throws -> String {
            let result = try await service.runner.run(args: ["--literal-pathspecs"] + args, in: root.path)
            return result.stdout.trimmingCharacters(in: .newlines)
        }

        func write(_ text: String, to path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        @discardableResult
        func commit(_ subject: String) async throws -> String {
            try await git("add", "-A", "--", ".")
            try await git("commit", "-m", subject)
            return try await git("rev-parse", "HEAD")
        }

        func workingOrigin(_ path: String) async throws -> FileTraceOrigin {
            let status = GitService.parsePorcelainV2Status(try await git("status", "--porcelain=v2", "-z"))
            let file = try #require(status.changes.first { $0.path == path })
            return FileTraceOrigin(file: file)
        }
    }

    private func withDemo(_ test: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("File Trace Demo \(UUID())", isDirectory: true)
        let root = home.appendingPathComponent("repo", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let runner = GitRunner(environment: [
            "HOME": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Demo", "GIT_COMMITTER_NAME": "Demo",
            "GIT_AUTHOR_EMAIL": "demo@example.invalid", "GIT_COMMITTER_EMAIL": "demo@example.invalid",
            "GIT_ALLOW_PROTOCOL": ""
        ])
        let demo = Demo(root: root, service: FileTraceService(repositoryPath: root.path, runner: runner))
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel")
        let remotes = try await demo.git("remote")
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path)
        try #require(remotes.isEmpty)
        try await test(demo)
    }
}
