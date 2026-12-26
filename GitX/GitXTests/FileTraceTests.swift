import AppKit
import Foundation
import SwiftUI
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
            #expect(movedPatch.first?.contextGaps.isEmpty == true)
            let original = try #require(page.entries.last)
            let originalPatch = try await demo.service.diff(original)
            #expect(originalPatch.first?.newPath == first && originalPatch.first?.additionsCount == 5)
            #expect(originalPatch.first?.contextGaps.isEmpty == true)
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

    @Test func historicalRenameSharesAllThreeGapsWithCommitHistory() async throws {
        try await withDemo { demo in
            let old = "old\t名字.txt", path = ":(glob)新 名[123].txt"
            var original = (1...920).map { "第 \($0) 行" }
            original[25] = ""
            original[401] = "\t" + String(repeating: "🌈", count: 1600)
            try demo.write(original.joined(separator: "\r\n"), to: old)
            try await demo.commit("Base")
            try await demo.git("mv", "--", old, path)
            var edited = original
            edited.removeSubrange(630...631)
            edited.insert("inserted", at: 270)
            try demo.write(edited.joined(separator: "\r\n"), to: path)
            let revision = try await demo.commit("Move and edit")
            try demo.write("later change\n", to: path)
            try await demo.commit("Advance HEAD")
            try demo.write("local edits\n", to: old)
            try demo.write("local edits\n", to: path)

            let page = try await demo.service.history(.commit(path: path, hash: revision))
            let entry = try #require(page.entries.first)
            try #require(entry.oldPath == old)
            let files = try await demo.service.diff(entry)
            let file = try #require(files.first)
            let branch = try await GitService.commitFileDiff(at: demo.root.path, hash: revision,
                filePath: path, oldPath: old, runner: demo.service.runner)
            #expect(file.oldPath == old && file.newPath == path)
            #expect(file.hunks == branch.first?.hunks)
            #expect(file.contextGaps == branch.first?.contextGaps)
            #expect(file.additionsCount == 1 && file.deletionsCount == 2)
            try #require(file.hunks.count == 2 && file.contextGaps.count == 3)
            #expect(file.contextGaps.values.allSatisfy { $0.lines.count > 200 })
            #expect(file.contextGaps[0]?.lines.first == original[0] + "\r")
            #expect(file.contextGaps[0]?.lines[25] == "\r")
            #expect(file.contextGaps[1]?.lines.contains(original[401] + "\r") == true)
            #expect(file.contextGaps[2]?.lines.last == original.last)
            for (i, offset) in [0, 1, -1].enumerated() {
                let gap = try #require(file.contextGaps[i])
                #expect(gap.oldStart + offset == gap.newStart)
                #expect(gap.line(at: 49).oldLineNumber == gap.oldStart + 49)
                #expect(gap.line(at: 49).newLineNumber == gap.newStart + 49)
            }
        }
    }

    @Test func historicalMergeUsesFirstParentForHiddenLines() async throws {
        try await withDemo { demo in
            let path = "merge.txt"
            let base = (1...60).map { "line \($0)\n" }.joined()
            try demo.write(base, to: path)
            try await demo.commit("Start")
            try await demo.git("checkout", "-b", "topic")
            try demo.write(base.replacingOccurrences(of: "line 30\n", with: "topic\n"), to: path)
            try await demo.commit("Topic edit")
            try await demo.git("checkout", "main")
            try demo.write("parent\n" + base, to: path)
            try await demo.commit("First parent edit")
            try await demo.git("merge", "--no-ff", "-m", "Merge topic", "topic")
            let hash = try await demo.git("rev-parse", "HEAD")
            let entry = FileHistoryEntry(hash: hash, author: "Demo", date: Date(), subject: "Merge topic",
                                         status: "M", path: path, oldPath: nil)
            let files = try await demo.service.diff(entry)
            let file = try #require(files.first)
            #expect(file.contextGaps[0]?.lines.first == "parent")
            #expect(file.contextGaps[1]?.lines.last == "line 60")
            #expect(file.hunks.first?.lines.first { $0.kind == .addition }?.content == "topic")
            #expect(file.additionsCount == 1 && file.deletionsCount == 1)
        }
    }

    @Test func smallPatchCanExpandALargeBaseButKeepsLineAndByteLimits() async throws {
        try await withDemo { demo in
            let path = "example.txt"
            let tail = String(repeating: "x", count: 2 * FileTraceService.byteLimit)
            let original = "first\n2\n3\n4\n5\n" + tail
            try demo.write(original, to: path)
            try await demo.commit("Large base")
            try demo.write("edited\n" + original, to: path)
            let hash = try await demo.commit("Small insertion")
            let page = try await demo.service.history(.commit(path: path, hash: hash))
            let entry = try #require(page.entries.first)
            let files = try await demo.service.diff(entry)
            let file = try #require(files.first)
            #expect(file.contextGaps[1]?.lines.last?.utf8.count == tail.utf8.count)
            #expect(DiffPreview.contextGaps(for: file, original: original + String(repeating: "\n", count: 200_001)).isEmpty)

            // A missing/over-budget object must preserve the loaded patch, without a content request.
            let parsed = DiffParser.parse(diffText: file.rawText)
            for record in ["missing", "blob 16777217"] {
                let fallback = await DiffPreview.addingContext(to: parsed) { args, input, _ in
                    try #require(args == ["cat-file", "--batch-check"])
                    let id = String(decoding: input, as: UTF8.self).trimmingCharacters(in: .newlines)
                    return "\(id) \(record)\n"
                }
                #expect(fallback == parsed)
            }
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await demo.service.diff(entry)
            }
            await #expect(throws: CancellationError.self) { try await cancelled.value }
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
            #expect(patch.first?.contextGaps.isEmpty == true)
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
            #expect(diff.first?.contextGaps.isEmpty == true)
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

extension FileTraceTests {
    @Test func wrappedFragmentsRespectGlyphsAndDoNotTruncateSource() async throws {
        try await withDemo { _ in
            for text in [String(repeating: "abcdefghij", count: 600),
                         String(repeating: "\t👩🏽‍💻中文 e\u{301}  ", count: 100)] {
                let narrow = try #require(DiffLineWrap.layout(text, width: 95))
                let wide = try #require(DiffLineWrap.layout(text, width: 318))
                #expect(narrow.count > wide.count)
                for (layout, width) in [(narrow, CGFloat(95)), (wide, CGFloat(318))] {
                    var rebuilt = ""
                    for i in 0..<layout.count {
                        let range = try #require(Range(layout.range(at: i), in: text))
                        let fragment = String(text[range])
                        let size = (fragment as NSString).size(withAttributes: [.font: DiffLineWrap.font])
                        #expect(size.width <= width + 0.5)
                        rebuilt += fragment
                    }
                    #expect(rebuilt.utf8.elementsEqual(text.utf8))
                }
            }
            #expect(DiffLineWrap.layout("", width: 95) == nil)
            #expect(DiffLineWrap.layout("short", width: 95) == nil)
        }
    }

    @Test(arguments: [250, 7200])
    func wrapAndResizePreserveDisclosureSelectionAndSourceText(repeats: Int) async throws {
        try await withDemo { @MainActor demo in
            let path = "demo.txt"
            var lines = (1...900).map { "line \($0)" }
            let expandedLine = String(repeating: "\t演示 e\u{301} 👩🏽‍💻 ", count: 15)
            lines[0] = expandedLine
            try demo.write(lines.joined(separator: "\n"), to: path)
            try await demo.commit("Three long gaps")
            let longLine = String(repeating: "abcdefghij", count: repeats) + "end"
            lines[299] = longLine
            lines[599] = "second change"
            try demo.write(lines.joined(separator: "\n"), to: path)
            let hash = try await demo.commit("Edit two lines")
            let history = try await demo.service.history(.commit(path: path, hash: hash))
            let entry = try #require(history.entries.first)
            let files = try await demo.service.diff(entry)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 420),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let language: AppLanguage = repeats > 1000 ? .en : .zhHans
            @MainActor func preview(_ wraps: Bool) -> some View {
                DiffView(files: files, mode: .readOnly, wrapsLines: wraps)
                    .environment(\.appLanguage, language)
                    .environment(\.colorScheme, language == .en ? .dark : .light)
            }
            let host = NSHostingView(rootView: preview(false))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            @MainActor func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(descendants)
            }
            let table = try #require(descendants(host).compactMap { $0 as? DiffTableView }.first)
            let scroll = try #require(table.enclosingScrollView)
            @MainActor func click(_ row: Int, show count: Int) throws {
                table.scrollRowToVisible(row)
                host.layoutSubtreeIfNeeded()
                let view = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
                let button = try #require(descendants(view).compactMap { $0 as? NSButton }
                    .first { !$0.isHidden && $0.tag == count })
                button.performClick(nil)
                host.layoutSubtreeIfNeeded()
            }
            @MainActor func waitForLayout() async throws {
                let width = floor(scroll.contentView.bounds.width) - 128
                let wrap = try #require(DiffLineWrap.layout(longLine, width: width))
                let expected = 22 + CGFloat(wrap.count - 1) * DiffLineWrap.lineHeight
                for _ in 0..<100 {
                    if table.rect(ofRow: 56).height == expected { return }
                    try await Task.sleep(for: .milliseconds(10))
                    host.layoutSubtreeIfNeeded()
                }
                try #require(table.rect(ofRow: 56).height == expected)
            }

            // Each hunk contributes its header, six context rows and two changed rows.
            try #require(table.numberOfRows == 21)
            let oldHeight = table.rect(ofRow: 6).height
            #expect(scroll.hasHorizontalScroller)
            table.selectRowIndexes(IndexSet(integer: 6), byExtendingSelection: false)
            try click(0, show: 50)
            try #require(table.numberOfRows == 71 && table.selectedRow == 56)
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: true)
            scroll.contentView.scroll(to: NSPoint(x: 100, y: 0))
            host.rootView = preview(true)
            host.layoutSubtreeIfNeeded()
            #expect(!scroll.hasHorizontalScroller)
            #expect(abs(table.tableColumns[0].width - scroll.contentView.bounds.width) < 1)
            #expect(table.numberOfRows == 71)
            #expect(table.selectedSourceText == expandedLine + "\n" + longLine)
            try await waitForLayout()
            #expect(table.rect(ofRow: 1).height > oldHeight)
            #expect(scroll.contentView.bounds.minX == 0)
            #expect(scroll.contentView.documentRect.width <= scroll.contentView.bounds.width + 1)
            let firstGap = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
            firstGap.layoutSubtreeIfNeeded()
            let buttons = descendants(firstGap).compactMap { $0 as? NSButton }.filter { !$0.isHidden }
            #expect(buttons.count == 3)
            #expect(buttons.allSatisfy { $0.frame.width > 0 && $0.frame.maxX <= firstGap.bounds.width })
            let narrowHeight = table.rect(ofRow: 56).height
            #expect(narrowHeight > oldHeight)

            window.setContentSize(NSSize(width: 860, height: 420))
            host.layoutSubtreeIfNeeded()
            try await waitForLayout()
            let wideHeight = table.rect(ofRow: 56).height
            #expect(wideHeight < narrowHeight && wideHeight > oldHeight)
            #expect(table.selectedSourceText == expandedLine + "\n" + longLine)
            table.scrollRowToVisible(60)
            host.layoutSubtreeIfNeeded()
            let position = table.rect(ofRow: 60).minY - scroll.contentView.bounds.minY
            let total = try #require(files.first?.contextGaps[1]?.lines.count)
            for count in [50, 100, total, 0, 50] {
                try click(60, show: count)
                try await waitForLayout()
                let current = table.rect(ofRow: 60).minY - scroll.contentView.bounds.minY
                #expect(abs(current - position) <= 1)
                #expect(table.selectedSourceText == expandedLine + "\n" + longLine)
            }
            try click(120, show: 50)
            try click(0, show: 100)
            #expect(table.numberOfRows == 221)
            try click(0, show: 0)
            #expect(table.selectedSourceText == longLine)
            try click(10, show: 0)
            try click(20, show: 0)
            host.rootView = preview(false)
            host.layoutSubtreeIfNeeded()
            #expect(table.numberOfRows == 21 && table.selectedRow == 6)
            #expect(table.rect(ofRow: 6).height == oldHeight)
            #expect(scroll.hasHorizontalScroller)
            #expect(table.selectedSourceText == longLine)
        }
    }
}
