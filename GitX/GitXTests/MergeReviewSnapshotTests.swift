import Foundation
import Testing
@testable import GitX

struct MergeReviewSnapshotTests {
    @Test(arguments: ["merge", "diff3", "zdiff3"])
    func realIndexVersionsRepeatedBlocksAndAutomaticEdits(style: String) async throws {
        let path = "目录/纸船 🛶\t[1].txt"
        let a = "头\n一\n二\n三\n四\n"
        let b = "\n五\n六\n七\n八\n"
        let c = "\n九\n十\n十一\n十二\n尾"
        let ours = "🚤\n同一行\n" + a + "同一行" + b + "同一行" + c
        let theirs = a + "对方\n补充" + b + "对方\n补充" + c + "\n传入的末行"
        try await withDemo { demo in
            try await demo.merge([path: .init(a + "旧一" + b + "旧二" + c, ours, theirs)], style: style)
            let snapshot = try await demo.load(path)
            #expect(snapshot.parsed.path == path)
            #expect(snapshot.ours == ours)
            #expect(snapshot.theirs == theirs)
            #expect(snapshot.parsed.blocks.map(\.baseLines) == [["旧一"], ["旧二"]])
            let prefix = "🚤\n同一行\n" + a
            #expect(snapshot.oursRanges[1] == NSRange(location: prefix.utf16.count, length: 3))
            #expect(snapshot.oursRanges[2] == NSRange(location: (prefix + "同一行" + b).utf16.count, length: 3))
            #expect(snapshot.theirsRanges[1] == NSRange(location: a.utf16.count, length: 5))
            #expect(snapshot.theirsRanges[2] == NSRange(location: (a + "对方\n补充" + b).utf16.count, length: 5))
            var parsed = snapshot.parsed
            for i in parsed.segments.indices {
                guard case .conflict(var block) = parsed.segments[i] else { continue }
                block.choice = .ours
                parsed.segments[i] = .conflict(block)
            }
            #expect(ConflictParser.render(file: parsed) == ours + "\n传入的末行")
        }
    }

    @Test(arguments: [false, true], [false, true])
    func canAbortImmediatelyAfterOneSaveOrContinueAfterBoth(linked: Bool, abort: Bool) async throws {
        try await withDemo { demo in
            let eol = linked ? "\r\n" : "\n"
            let conflict = Versions("旧" + eol, "当前" + eol, "传入" + eol)
            try await demo.merge(["a.txt": conflict, "b.txt": conflict])
            let repo = linked ? try await demo.linked() : demo
            if linked {
                try await repo.git("config", "core.fileMode", "false")
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.file("a.txt").path)
            }
            let first = try await repo.load("a.txt")
            let second = try await repo.load("b.txt")
            try await first.saveAndStage(result: first.theirs)
            // No status, diff, refresh or other opportunity to repair a stat-less index.
            if abort {
                try await repo.git("merge", "--abort")
                #expect(try repo.read("a.txt") == Data(("当前" + eol).utf8))
                #expect(try repo.read("b.txt") == Data(("当前" + eol).utf8))
            } else {
                try await second.saveAndStage(result: "手动合并\n")
                try await repo.git("-c", "core.editor=true", "merge", "--continue")
                #expect(try await repo.git("show", "HEAD:a.txt") == "传入" + eol)
                #expect(try await repo.git("show", "HEAD:b.txt") == "手动合并" + eol)
            }
            #expect(try await repo.git("ls-files", "-u").isEmpty)
            #expect(try await repo.git("status", "--porcelain").isEmpty)
        }
    }

    @Test func privateIndexSkipsHooksAndStillFiltersOnlyTheSelectedFileOnce() async throws {
        try await withDemo { demo in
            let conflict = Versions("base\n", "ours\n", "theirs\n")
            try await demo.merge(["a.txt": conflict, "b.txt": .init("B", "B", "B"), "c.txt": conflict])
            try demo.write("staged B", "b.txt")
            try await demo.git("add", "--", "b.txt")
            try demo.write("edited B", "b.txt")
            let before = try await demo.git("ls-files", "-s", "-z", "--", "b.txt", "c.txt")
            try demo.write("""
                #!/bin/sh
                test -e .git/hook-ran && exit 0
                echo called > .git/hook-ran
                git add -- b.txt
                """, ".git/demo-hooks/post-index-change")
            try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                  ofItemAtPath: demo.file(".git/demo-hooks/post-index-change").path)
            try await demo.git("config", "core.hooksPath", ".git/demo-hooks")
            try demo.write("a.txt filter=demo text eol=crlf\n", ".git/info/attributes")
            try await demo.git("config", "filter.demo.clean", "echo called >> .git/clean-ran; tr 'a-z' 'A-Z'")
            try await demo.git("config", "filter.demo.required", "true")
            let draft = String(decoding: try demo.read("a.txt"), as: UTF8.self)
            try demo.write(draft.replacingOccurrences(of: "\n", with: "\r\n"), "a.txt")
            let snapshot = try await demo.load("a.txt")
            try await snapshot.saveAndStage(result: "merged\n")
            #expect(try demo.read(".git/clean-ran") == Data("called\n".utf8))
            #expect(try demo.read("a.txt") == Data("merged\r\n".utf8))
            #expect(try await demo.git("show", ":a.txt") == "MERGED\n")
            #expect(try await demo.git("ls-files", "-s", "-z", "--", "b.txt", "c.txt") == before)
            #expect(try demo.read("b.txt") == Data("edited B".utf8))
            #expect(!FileManager.default.fileExists(atPath: demo.file(".git/hook-ran").path))
            #expect(try await demo.git("config", "core.hooksPath") == ".git/demo-hooks\n")
            // An ordinary write to the real index still calls the original hook.
            try demo.write("new", "d.txt")
            try await demo.git("add", "--", "d.txt")
            #expect(try demo.read(".git/hook-ran") == Data("called\n".utf8))
            #expect(try await demo.git("show", ":b.txt") == "edited B")
        }
    }

    @Test func acceptsEmptySidesAndAddAddWithoutInventingAnAncestor() async throws {
        try await withDemo { demo in
            try await demo.merge([
                "deleted": .init("start\nold\nend\n", "start\nend\n", "start\nnew\nend\n"),
                "eof": .init("🛶\nold\n", "🛶\nnew\n", "🛶\n"),
                "add": .init(nil, "A", "B")
            ])
            let empty = try await demo.load("deleted")
            #expect(empty.oursRanges[1] == NSRange(location: 6, length: 0))
            #expect(empty.parsed.blocks.first?.baseLines == ["old"])
            let eof = try await demo.load("eof")
            #expect(eof.theirsRanges[1] == NSRange(location: 3, length: 0))
            let added = try await demo.load("add")
            #expect(added.parsed.blocks.first?.baseLines == nil)
            #expect(added.ours == "A" && added.theirs == "B")
            try await added.saveAndStage(result: "")
            #expect(try demo.read("add").isEmpty)
            #expect(try await demo.git("show", ":add") == "")
        }
    }

    @Test(arguments: ["", "\n", "\n\n"])
    func literalStagingPreservesModeCRLFAndUnrelatedIndexEntries(ending: String) async throws {
        let path = ":(glob)*.txt"
        try await withDemo { demo in
            let conflict = Versions("old\r\n", "local\r\n", "other\r\n")
            try await demo.merge([path: conflict, "other.txt": conflict, "pending.txt": .init("A", "A", "A")])
            try demo.write("staged", "pending.txt")
            try await demo.git("add", "--", "pending.txt")
            try demo.write("unstaged", "pending.txt")
            try FileManager.default.setAttributes([.posixPermissions: 0o751], ofItemAtPath: demo.file(path).path)
            let before = try await demo.git("ls-files", "-s", "-z", "--", "other.txt", "pending.txt")
            let other = try demo.read("other.txt")
            let snapshot = try await demo.load(path)
            #expect(snapshot.parsed.lineEnding == "\r\n")
            #expect(snapshot.ours == "local\n")
            let result = "第一行\n第二行" + ending
            let expected = result.replacingOccurrences(of: "\n", with: "\r\n")
            try await snapshot.saveAndStage(result: result)
            #expect(try demo.read(path) == Data(expected.utf8))
            #expect(try await demo.git("show", ":0:\(path)") == expected)
            #expect(try await demo.git("ls-files", "-s", "--", path).hasPrefix("100755 "))
            #expect(try await demo.git("ls-files", "-u", "--", path).isEmpty)
            #expect(try await demo.git("ls-files", "-s", "-z", "--", "other.txt", "pending.txt") == before)
            #expect(try demo.read("pending.txt") == Data("unstaged".utf8))
            #expect(try demo.read("other.txt") == other)
            let attrs = try FileManager.default.attributesOfItem(atPath: demo.file(path).path)
            #expect(attrs[.posixPermissions] as? Int == 0o751)
            #expect(FileManager.default.fileExists(atPath: demo.file(".git/MERGE_HEAD").path))
            await #expect(throws: MergeReviewError.changed) { try await snapshot.saveAndStage(result: "second") }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func respectsIgnoredFileModeLikeGitAdd(linked: Bool, executable: Bool) async throws {
        let path = "目录/--文件\t名.txt"
        try await withDemo { demo in
            try await demo.merge([path: .init("old\n", "ours\n", "theirs\n")])
            let repo = linked ? try await demo.linked() : demo
            let mainIndex = try demo.read(".git/index")
            try await repo.git("config", "core.fileMode", "false")
            if executable {
                let ours = try await repo.git("rev-parse", ":2:\(path)").trimmingCharacters(in: .newlines)
                try await repo.runner.run(args: ["update-index", "-z", "--index-info"], in: repo.root.path,
                                          stdinData: Data("100755 \(ours) 2\t\(path)\0".utf8))
            }
            let diskMode = executable ? 0o644 : 0o755
            try FileManager.default.setAttributes([.posixPermissions: diskMode], ofItemAtPath: repo.file(path).path)
            let dir = try #require(GitService.resolveGitDirectory(at: repo.root.path))
            let alternate = repo.root.deletingLastPathComponent().appendingPathComponent("alternate")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: dir + "/index"), to: alternate)
            let env = ["GIT_INDEX_FILE": alternate.path]
            try await repo.runner.run(args: ["--literal-pathspecs", "add", "--", path], in: repo.root.path, extraEnvironment: env)
            let reference = try await repo.runner.run(args: ["ls-files", "-s", "-z", "--", path],
                                                      in: repo.root.path, extraEnvironment: env).stdout
            let expected = executable ? "100755" : "100644"
            #expect(reference.hasPrefix(expected))
            let snapshot = try await repo.load(path)
            try await snapshot.saveAndStage(result: "合并\n")
            #expect(try await repo.git("ls-files", "-s", "-z", "--", path).hasPrefix(expected))
            #expect(try await repo.git("show", ":0:\(path)") == "合并\n")
            let attrs = try FileManager.default.attributesOfItem(atPath: repo.file(path).path)
            #expect(attrs[.posixPermissions] as? Int == diskMode)
            if linked { #expect(try demo.read(".git/index") == mainIndex) }
        }
    }

    @Test func overlappingChangesKeepTheWholeOriginalRegion() async throws {
        try await withDemo { demo in
            try await demo.merge(["a": .init("top\n1\n2\n3\nend", "top\nA\nB\n3\nend", "top\n1\nY\nZ\nend")])
            let snapshot = try await demo.load("a")
            #expect(snapshot.parsed.blocks.first?.baseLines == ["1", "2", "3"])
            #expect(snapshot.oursRanges[1] == NSRange(location: 4, length: 5))
            #expect(snapshot.theirsRanges[1] == NSRange(location: 4, length: 5))
        }
    }

    @Test(arguments: ["raw", "index", "operation", "resolved", "locked", "filter", "link", "parent"])
    func rejectsStaleSnapshotsWithoutClobberingExternalChanges(change: String) async throws {
        let path = "folder/file"
        try await withDemo { demo in
            try await demo.merge([path: .init("old\n", "café\n", "new\n")])
            let snapshot = try await demo.load(path)
            let files = FileManager.default
            switch change {
            case "raw":
                let disk = String(decoding: try demo.read(path), as: UTF8.self)
                try demo.write(disk.decomposedStringWithCanonicalMapping, path)
            case "index":
                let oid = try await demo.git("rev-parse", ":1:\(path)").trimmingCharacters(in: .newlines)
                try await demo.runner.run(args: ["update-index", "-z", "--index-info"], in: demo.root.path,
                                          stdinData: Data("100644 \(oid) 2\t\(path)\0".utf8))
            case "operation":
                try await demo.git("merge", "--quit")
            case "resolved":
                try await demo.git("add", "--", path)
            case "locked":
                try demo.write("someone else", ".git/index.lock")
            case "filter":
                try demo.write("folder/file filter=demo\n", ".git/info/attributes")
                try await demo.git("config", "filter.demo.clean", "/usr/bin/false")
                try await demo.git("config", "filter.demo.required", "true")
            case "link", "parent":
                let target = demo.file(change == "link" ? path : "folder")
                let other = demo.root.deletingLastPathComponent().appendingPathComponent("other")
                try files.moveItem(at: target, to: other)
                try files.createSymbolicLink(at: target, withDestinationURL: other)
                await #expect(throws: MergeReviewError.unsupported) { try await demo.load(path) }
            default: break
            }
            let disk = try demo.read(path)
            let index = try demo.read(".git/index")
            await #expect(throws: MergeReviewError.self) { try await snapshot.saveAndStage(result: "ignored") }
            #expect(try demo.read(path) == disk)
            #expect(try demo.read(".git/index") == index)
            if change == "locked" {
                #expect(try demo.read(".git/index.lock") == Data("someone else".utf8))
            } else {
                #expect(!files.fileExists(atPath: demo.file(".git/index.lock").path))
            }
        }
    }

    @Test(arguments: ["lost", "replaced", "externalIndex", "externalFile"])
    func cleanFilterCannotStealLockOrDiscardAnotherStagedChange(event: String) async throws {
        try await withDemo { demo in
            try await demo.merge(["a": .init("base\n", "ours\n", "other\n"), "b": .init("b", "b", "b")])
            try demo.write("keep", "b")
            try await demo.git("add", "--", "b")
            try demo.write("external", "b")
            let snapshot = try await demo.load("a")
            let original = try demo.read("a")
            let before = try demo.read(".git/index")
            let action: String
            switch event {
            case "lost": action = "mv .git/index.lock .git/moved"
            case "replaced": action = "mv .git/index.lock .git/moved && printf other > .git/index.lock"
            case "externalIndex":
                let alternate = demo.file(".git/external")
                try before.write(to: alternate)
                try await demo.runner.run(args: ["add", "--", "b"], in: demo.root.path,
                                          extraEnvironment: ["GIT_INDEX_FILE": alternate.path])
                action = "cp .git/external .git/index"
            default: action = "printf edited > a"
            }
            try demo.write("a filter=demo\n", ".git/info/attributes")
            try await demo.git("config", "filter.demo.clean", "test -f .git/index.lock && \(action) && cat")
            try await demo.git("config", "filter.demo.required", "true")
            let error: MergeReviewError = event == "externalFile" ? .interrupted : .changed
            await #expect(throws: error) { try await snapshot.saveAndStage(result: "merged\n") }
            let expectedIndex = event == "externalIndex" ? try demo.read(".git/external") : before
            #expect(try demo.read(".git/index") == expectedIndex)
            #expect(try demo.read("a") == (event == "externalFile" ? Data("edited".utf8) : original))
            if event == "externalFile" {
                let names = try FileManager.default.contentsOfDirectory(atPath: demo.root.path)
                let backup = try #require(names.first { $0.hasPrefix(".gitx-merge-") })
                #expect(try demo.read(backup) == original)
            }
            #expect(try await demo.git("show", ":b") == (event == "externalIndex" ? "external" : "keep"))
            if event == "replaced" {
                #expect(try demo.read(".git/index.lock") == Data("other".utf8))
            } else {
                #expect(!FileManager.default.fileExists(atPath: demo.file(".git/index.lock").path))
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: demo.file(".git").path)
            #expect(!names.contains { $0.hasPrefix("gitx-merge-index-") })
        }
    }

    @Test(arguments: ["\n", "\r\n"])
    func distinguishesMarkerEndingsFromMixedBody(bodyEnd: String) async throws {
        try await withDemo { demo in
            try await demo.merge(["a": .init("old\n", "ours\n", "other\n")], style: "diff3")
            let marker = bodyEnd == "\n" ? "\r\n" : "\n"
            let working = "<<<<<<< HEAD\(marker)ours\(bodyEnd)||||||| base\(marker)old\(bodyEnd)=======\(marker)other\(bodyEnd)>>>>>>> incoming\(marker)"
            let mixed = working.replacingOccurrences(of: "ours" + bodyEnd, with: "ours" + marker)
            try demo.write(mixed, "a")
            await #expect(throws: MergeReviewError.mixedEndings) { try await demo.load("a") }
            #expect(try demo.read("a") == Data(mixed.utf8))
            try demo.write(working, "a")
            let snapshot = try await demo.load("a")
            #expect(snapshot.parsed.lineEnding == bodyEnd)
            try await snapshot.saveAndStage(result: "A\nB\n")
            #expect(try demo.read("a") == Data("A\(bodyEnd)B\(bodyEnd)".utf8))
        }
    }

    @Test func inlineEditorKeepsLargeTextAndStaleChecksWithoutRaisingReviewLimits() async throws {
        try await withDemo { demo in
            let path = "目录/纸船.txt"
            let line = String(repeating: "纸船", count: 250) + "\r\n"
            let prefix = String(repeating: line, count: 1500)
            let incoming = prefix + "传入\r\n"
            try await demo.merge([path: .init(prefix + "原文\r\n", prefix + "当前\r\n", incoming),
                                  "small": .init("base", "ours", "theirs")])
            func loadInline() async throws -> MergeReviewSource {
                try await MergeReviewSource(repoPath: demo.root.path, path: path,
                                            runner: demo.runner, forInlineEditor: true)
            }
            let source = try await loadInline()
            let original = try demo.read(path)
            try #require(original.count > 2 * 1024 * 1024)
            #expect(source.original.bytes == original)
            await #expect(throws: MergeReviewError.tooLarge) { try await demo.load(path) }
            await #expect(throws: MergeReviewError.tooLarge) { try await source.snapshot() }
            let small = try await demo.load("small")
            await #expect(throws: MergeReviewError.tooLarge) { try await small.saveAndStage(result: incoming) }

            var parsed = ConflictParser.parse(text: String(decoding: original, as: UTF8.self), path: path)
            try #require(parsed.totalConflictCount == 1)
            for id in parsed.segments.indices {
                guard case .conflict(var block) = parsed.segments[id] else { continue }
                block.choice = .theirs
                parsed.segments[id] = .conflict(block)
            }
            let result = try #require(ConflictParser.render(file: parsed))
            try #require(result.utf8.elementsEqual(incoming.utf8))
            let bytes = Data(result.utf8)
            let index = try demo.read(".git/index")
            try demo.write("held", ".git/index.lock")
            await #expect(throws: MergeReviewError.locked) { try await source.save(bytes) }
            #expect(try demo.read(".git/index.lock") == Data("held".utf8))
            try FileManager.default.removeItem(at: demo.file(".git/index.lock"))

            // Same inode and size, with just one byte changed beyond 2 MiB.
            let writer = try FileHandle(forWritingTo: demo.file(path))
            try writer.seek(toOffset: UInt64(original.count - 1))
            try writer.write(contentsOf: Data([33]))
            try writer.close()
            await #expect(throws: MergeReviewError.changed) { try await source.save(bytes) }
            #expect(try demo.read(path).last == 33)
            #expect(try demo.read(".git/index") == index)

            try original.write(to: demo.file(path))
            let reloaded = try await loadInline()
            try await reloaded.save(bytes)
            #expect(try demo.read(path) == bytes)
            let diskOID = try await demo.git("hash-object", "--", path)
            #expect(try await demo.git("rev-parse", ":0:\(path)") == diskOID)
            #expect(try await !demo.git("ls-files", "-u", "--", "small").isEmpty)
            try await demo.git("merge", "--abort")
            #expect(try demo.read(path) == Data((prefix + "当前\r\n").utf8))
        }
    }

    @Test func refusesUnsafeInputsAndRemainingMarkers() async throws {
        try await withDemo { demo in
            try await demo.merge(["normal": .init("old", "a", "b"), "binary": .init("a\0", "b\0", "c\0"),
                                  "missing": .init("old", nil, "incoming")])
            for path in ["", "/normal", "dir/../normal", ".git/index", "binary", "missing"] {
                await #expect(throws: MergeReviewError.unsupported) { try await demo.load(path) }
            }
            let snapshot = try await demo.load("normal")
            let disk = try demo.read("normal")
            for marker in ["<<<<<<< HEAD", "||||||| ancestor", "=======", ">>>>>>> incoming"] {
                await #expect(throws: MergeReviewError.markers) { try await snapshot.saveAndStage(result: "a\n\(marker)\nb") }
            }
            #expect(try demo.read("normal") == disk)
            try demo.write(String(repeating: "x", count: 2 * 1024 * 1024 + 1), "normal")
            await #expect(throws: MergeReviewError.tooLarge) { try await demo.load("normal") }
        }
    }

    private struct Versions {
        let base: String?
        let ours: String?
        let theirs: String?
        init(_ base: String?, _ ours: String?, _ theirs: String?) {
            self.base = base
            self.ours = ours
            self.theirs = theirs
        }
    }

    private struct Demo {
        let root: URL
        let runner: GitRunner

        func load(_ path: String) async throws -> MergeReviewSnapshot {
            try await MergeReviewSnapshot.load(repoPath: root.path, filePath: path, runner: runner)
        }

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await runner.run(args: ["--literal-pathspecs"] + args, in: root.path).stdout
        }

        func file(_ path: String) -> URL { root.appendingPathComponent(path) }
        func read(_ path: String) throws -> Data { try Data(contentsOf: file(path)) }
        func write(_ text: String, _ path: String) throws {
            let url = file(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func linked() async throws -> Demo {
            let dir = root.deletingLastPathComponent().appendingPathComponent("linked")
            try await git("worktree", "add", "--detach", dir.path, "HEAD")
            let linked = Demo(root: dir, runner: runner)
            let top = try await linked.git("rev-parse", "--show-toplevel").trimmingCharacters(in: .newlines)
            try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == dir.path)
            try #require(try await linked.git("remote").isEmpty)
            let result = try await runner.run(args: ["merge", "--no-edit", "incoming"], in: dir.path, allowFailure: true)
            try #require(result.exitCode == 1)
            return linked
        }

        func merge(_ fixtures: [String: Versions], style: String = "merge") async throws {
            for (name, side) in [("base", \Versions.base), ("incoming", \.theirs), ("current", \.ours)] {
                if name == "incoming" { try await git("switch", "-c", "incoming") }
                if name == "current" { try await git("switch", "main") }
                for (path, versions) in fixtures {
                    if let text = versions[keyPath: side] {
                        try write(text, path)
                    } else if FileManager.default.fileExists(atPath: file(path).path) {
                        try FileManager.default.removeItem(at: file(path))
                    }
                }
                try await git("add", "-A", "--", ".")
                try await git("commit", "--allow-empty", "-m", name)
            }
            let result = try await runner.run(args: ["-c", "merge.conflictStyle=\(style)", "merge", "--no-edit", "incoming"],
                                              in: root.path, allowFailure: true)
            try #require(result.exitCode == 1)
            try #require(try await !git("ls-files", "-u").isEmpty)
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Merge Demo \(UUID())")
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("repo")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let runner = GitRunner(environment: [
            "HOME": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Demo", "GIT_COMMITTER_NAME": "Demo",
            "GIT_AUTHOR_EMAIL": "demo@example.invalid", "GIT_COMMITTER_EMAIL": "demo@example.invalid",
            "GIT_ALLOW_PROTOCOL": "", "GIT_SSH_COMMAND": "/usr/bin/false"
        ])
        let demo = Demo(root: root, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel").trimmingCharacters(in: .newlines)
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path)
        try #require(try await demo.git("remote").isEmpty)
        try await body(demo)
    }
}
