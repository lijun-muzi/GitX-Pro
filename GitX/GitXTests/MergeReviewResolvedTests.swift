import Foundation
import Testing
@testable import GitX

struct MergeReviewResolvedTests {
    @Test(arguments: ["说明.txt", "说明\t[1]\n🌙.txt"])
    func sameBasenameAcrossDirectoriesDoesNotMixUndoStages(_ name: String) async throws {
        try await withDemo { demo in
            let peer = "甲 线/" + name
            let target = "乙 线/" + name
            let pending = "丙 线/" + name
            let repo = try await demo.conflict([peer, target, pending])
            try await repo.stage("甲线手工结果\n", peer)
            try await repo.stage("乙线手工结果\n", target)
            let peerBytes = try repo.read(peer)
            let otherStages = {
                // Query the entire index: even a literal single-file request can
                // return sibling REUC entries on some versions of Git.
                let all = try await repo.git("ls-files", "--stage", "--resolve-undo", "-z")
                return Data(all.utf8).split(separator: 0).filter { row in
                    guard let tab = row.firstIndex(of: 9) else { return true }
                    return !row[(tab + 1)...].elementsEqual(target.utf8)
                }
            }
            for complete in [false, true] {
                if complete { try await repo.stage("丙线手工结果\n", pending) }
                let expected = Set(complete ? [peer, target, pending] : [peer, target])
                let before = try await otherStages()
                let originalIndex = try repo.index()
                #expect(try await Set(repo.paths()) == expected)
                let reopened = try await repo.open(target)
                #expect(reopened.stagedResult == (complete ? reopened.ours : "乙线手工结果\n"))
                #expect(try repo.index() == originalIndex)
                let result = complete ? reopened.theirs : reopened.ours
                try await reopened.saveAndStage(result: result)
                #expect(try await Set(repo.paths()) == expected)
                #expect(try await repo.open(target).stagedResult == result)
                #expect(try await repo.open(peer).stagedResult == "甲线手工结果\n")
                #expect(try await otherStages() == before)
                #expect(try repo.read(peer) == peerBytes)
                #expect(try repo.read(target) == Data(result.utf8))
            }
        }
    }

    @Test func exactPathStillRequiresValidUniqueStages() throws {
        let target = "café/说明.txt"
        let sibling = "cafe\u{301}/说明.txt"
        let id = String(repeating: "a", count: 40)
        func record(_ stage: Int, _ path: String) -> String { "100644 \(id) \(stage)\t\(path)\0" }
        let foreign = (1...3).map { record($0, sibling) }.joined()
        let partial = foreign + (0...2).map { record($0, target) }.joined()
        let valid = partial + record(3, target)
        #expect(try MergeReviewGit.parseStages(Data(valid.utf8), path: target, resolved: true).count == 4)
        for bad in [foreign, partial, valid + record(3, target), valid + record(4, target),
                    partial + "100644 broken 3\t\(target)\0", partial + "120000 \(id) 3\t\(target)\0"] {
            #expect(throws: MergeReviewError.unsupported) {
                _ = try MergeReviewGit.parseStages(Data(bad.utf8), path: target, resolved: true)
            }
        }
    }

    @Test(arguments: [false, true])
    func reopenKeepsManualResultAndOtherEntries(linked: Bool) async throws {
        try await withDemo { demo in
            let path = "航线/纸船\t[1]\n班次.dos"
            let peer = ":(glob)*"
            let repo = try await demo.conflict([path, peer, "pending"], linked: linked, style: linked ? "diff3" : "merge")
            let mainIndex = try demo.index()
            let first = try await repo.first(path)
            #expect(first.stagedResult == nil)
            let manual = "手动改写开头\n🚤 19:15\n另加说明\nend"
            try await first.saveAndStage(result: manual)
            try await repo.stage("staged\n", "elsewhere")
            try repo.write("unstaged\n", "elsewhere")
            let index = try repo.index()
            let disk = try repo.read(path)
            let undo = try await repo.git("ls-files", "--resolve-undo", "-z", "--", path)
            #expect(try await repo.paths() == [path])
            let reopened = try await repo.open(path)
            #expect(reopened.ours == first.ours && reopened.theirs == first.theirs)
            #expect(reopened.oursRanges == first.oursRanges && reopened.theirsRanges == first.theirsRanges)
            #expect(reopened.parsed.blocks == first.parsed.blocks)
            #expect(reopened.parsed.lineEnding == "\r\n")
            #expect(reopened.stagedResult == manual)
            #expect(try repo.index() == index)
            #expect(try repo.read(path) == disk)

            // A different file completed after opening must not invalidate this draft.
            let other = try await repo.first(peer)
            try await other.saveAndStage(result: other.ours)
            let otherIndex = try await repo.git("ls-files", "-s", "--resolve-undo", "-z", "--", peer, "pending", "elsewhere")
            let otherDisk = try repo.read("pending")
            let second = "start\n重新选择\nend\n\n"
            try await reopened.saveAndStage(result: second)
            #expect(try repo.read(path) == Data("start\r\n重新选择\r\nend\r\n\r\n".utf8))
            #expect(try await repo.git("ls-files", "--resolve-undo", "-z", "--", path) == undo)
            #expect(try await repo.git("ls-files", "-s", "--resolve-undo", "-z", "--", peer, "pending", "elsewhere") == otherIndex)
            #expect(try repo.read("pending") == otherDisk)
            #expect(try repo.read("elsewhere") == Data("unstaged\n".utf8))
            #expect(try await Set(repo.paths()) == Set([path, peer]))
            let again = try await repo.open(path)
            #expect(again.stagedResult == second)
            try await again.saveAndStage(result: again.theirs)
            #expect(try await repo.open(path).stagedResult == again.theirs)
            await #expect(throws: MergeReviewError.changed) { try await reopened.saveAndStage(result: "stale") }
            if linked { #expect(try demo.index() == mainIndex) }
        }
    }

    @Test(arguments: [false, true])
    func allResolvedIncludingNoDiffAndAddAdd(abort: Bool) async throws {
        try await withDemo { demo in
            let path = "--稿件.txt"
            let repo = try await demo.conflict([path, "added"])
            try await repo.stage("start\nours\nend\n", path)
            try await repo.stage("", "added")
            #expect(try await repo.git("diff", "--cached", "--name-only", "--", path).isEmpty)
            #expect(try await repo.git("ls-files", "-u").isEmpty)
            #expect(try await Set(repo.paths()) == Set([path, "added"]))
            let added = try await repo.open("added")
            #expect(added.stagedResult == "")
            #expect(added.parsed.blocks.first?.baseLines == nil)
            try await added.saveAndStage(result: "kept both\n")
            let reopened = try await repo.open(path)
            #expect(reopened.stagedResult == reopened.ours)
            try await reopened.saveAndStage(result: reopened.theirs)
            if abort {
                try await repo.git("merge", "--abort")
                #expect(try repo.read(path) == Data(reopened.ours.utf8))
            } else {
                try await repo.git("-c", "core.editor=true", "merge", "--continue")
                #expect(try await repo.git("show", "HEAD:" + path) == reopened.theirs)
            }
            #expect(try await repo.paths().isEmpty)
            await #expect(throws: MergeReviewError.unavailable) { _ = try await repo.open(path) }
            #expect(try await repo.git("status", "--porcelain").isEmpty)
        }
    }

    @Test(arguments: ["disk", "stage", "undo", "head", "incoming", "lock", "abort"])
    func staleOrLockedNeverOverwrites(_ change: String) async throws {
        try await withDemo { demo in
            let repo = try await demo.conflict(["x"])
            try await repo.stage("earlier\n", "x")
            let snapshot = try await repo.open("x")
            switch change {
            case "disk":
                try repo.write("outside\n", "x")
                await #expect(throws: MergeReviewError.unstaged) { _ = try await repo.open("x") }
            case "stage":
                let oid = try await repo.git("rev-parse", "HEAD:x").trimmingCharacters(in: .newlines)
                try await repo.git("update-index", "--cacheinfo", "100644,\(oid),x")
            case "undo":
                try await repo.git("update-index", "--clear-resolve-undo")
            case "head":
                try await repo.git("update-ref", "HEAD", "HEAD^")
            case "incoming":
                let oid = try await repo.git("rev-parse", "HEAD^")
                try repo.write(oid, ".git/MERGE_HEAD")
            case "lock":
                try repo.write("held", ".git/index.lock")
            default:
                try await repo.git("merge", "--abort")
            }
            let index = try repo.index()
            let disk = try repo.read("x")
            if ["head", "incoming", "undo", "abort"].contains(change) {
                #expect(try await repo.paths().isEmpty)
            }
            let expected: MergeReviewError = change == "lock" ? .locked : .changed
            await #expect(throws: expected) { try await snapshot.saveAndStage(result: "overwrite") }
            #expect(try repo.read("x") == disk)
            #expect(try repo.index() == index)
            if change == "lock" { #expect(try repo.read(".git/index.lock") == Data("held".utf8)) }
        }
    }


    @Test func repeatedListingReadsOnlyNewBlobContents() async throws {
        try await withDemo { demo in
            let names = (1...24).map { "f\($0)" }
            let repo = try await demo.conflict(names + ["binary"])
            for name in names { try repo.write("custom \(name)\n", name) }
            try repo.write("resolved binary\n", "binary")
            try repo.write("ordinary\n", "elsewhere")
            try await repo.git("add", "-A", "--", ".")

            let log = repo.root.deletingLastPathComponent().appendingPathComponent("trace")
            let traced = GitRunner(environment: [
                "HOME": log.deletingLastPathComponent().path, "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "",
                "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_TRACE2_EVENT": log.path
            ])
            func reads() throws -> Int {
                try Data(contentsOf: log).split(separator: 10).filter { line in
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          event["event"] as? String == "start", let argv = event["argv"] as? [String] else {
                        return false
                    }
                    return argv.contains("cat-file") && argv.contains("--batch")
                }.count
            }
            func list() async throws -> Set<String> {
                try await Set(MergeReviewSnapshot.resolvedPaths(repoPath: repo.root.path, runner: traced))
            }
            #expect(try await list() == Set(names))
            #expect(try reads() == 1)
            #expect(try await list() == Set(names))
            #expect(try reads() == 1)
            try await repo.stage("custom\0binary", "f1")
            #expect(try await list() == Set(names.dropFirst()))
            #expect(try reads() == 2)
            try await repo.stage("custom f1\n", "f1")
            #expect(try await list() == Set(names))
            #expect(try reads() == 2)
            try await repo.git("merge", "--quit")
            #expect(try await !repo.git("ls-files", "--resolve-undo").isEmpty)
            #expect(try await list().isEmpty)
            #expect(try reads() == 2)
        }
    }

    @Test func preservesCheckoutCRLFAndRejectsLiteralPathsOutsideTheIndex() async throws {
        try await withDemo { demo in
            try demo.write("a.txt text eol=crlf\n", ".git/info/attributes")
            let repo = try await demo.conflict(["a.txt"])
            try await repo.stage("上一版\r\n", "a.txt")
            let snapshot = try await repo.open("a.txt")
            #expect(snapshot.stagedResult == "上一版\n")
            #expect(snapshot.parsed.lineEnding == "\r\n")
            try await snapshot.saveAndStage(result: "终稿\n\n")
            #expect(try repo.read("a.txt") == Data("终稿\r\n\r\n".utf8))
            #expect(try await repo.git("show", ":0:a.txt") == "终稿\n\n")
            for path in ["", "/a.txt", ".git/index", "./a.txt", "../a.txt", "dir//a.txt"] {
                await #expect(throws: MergeReviewError.unsupported) { _ = try await repo.open(path) }
            }
            for path in ["automatic", "elsewhere", "*", ":(glob)*", "a"] {
                await #expect(throws: MergeReviewError.unavailable) { _ = try await repo.open(path) }
            }
        }
    }

    @Test func staleUndoDoesNotTurnACleanAutomaticMergeIntoAConflict() async throws {
        try await withDemo { demo in
            let repo = try await demo.conflict(["x"])
            try await repo.stage("previous\n", "x")
            // Synthesize residual REUC with matching parent blobs, but no original hunk.
            let base = try await repo.git("merge-base", "HEAD", "MERGE_HEAD").trimmingCharacters(in: .newlines)
            var info = "0 " + String(repeating: "0", count: 40) + "\tautomatic\0"
            for (index, revision) in [base, "HEAD", "MERGE_HEAD"].enumerated() {
                let oid = try await repo.git("rev-parse", revision + ":automatic").trimmingCharacters(in: .newlines)
                info += "100644 \(oid) \(index + 1)\tautomatic\0"
            }
            try await repo.runner.run(args: ["update-index", "-z", "--index-info"], in: repo.root.path,
                                      stdinData: Data(info.utf8))
            try await repo.git("add", "--", "automatic")
            #expect(try await !repo.git("ls-files", "--resolve-undo", "--", "automatic").isEmpty)
            #expect(try await repo.paths() == ["x"])
            await #expect(throws: MergeReviewError.unavailable) { _ = try await repo.open("automatic") }
            let path = repo.root.appendingPathComponent("x")
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "elsewhere")
            #expect(try await repo.paths().isEmpty)
            await #expect(throws: MergeReviewError.unsupported) { _ = try await repo.open("x") }
        }
    }

    private struct Demo {
        let root: URL
        let runner: GitRunner

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await runner.run(args: ["--literal-pathspecs"] + args, in: root.path).stdout
        }

        func write(_ value: String, _ path: String) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: file)
        }

        func read(_ path: String) throws -> Data {
            try Data(contentsOf: root.appendingPathComponent(path))
        }

        func index() throws -> Data {
            let dir = try #require(GitService.resolveGitDirectory(at: root.path))
            return try Data(contentsOf: URL(fileURLWithPath: dir + "/index"))
        }

        func paths() async throws -> [String] {
            try await MergeReviewSnapshot.resolvedPaths(repoPath: root.path, runner: runner)
        }

        func open(_ path: String) async throws -> MergeReviewSnapshot {
            try await MergeReviewSnapshot.loadResolved(repoPath: root.path, filePath: path, runner: runner)
        }

        func first(_ path: String) async throws -> MergeReviewSnapshot {
            try await MergeReviewSnapshot.load(repoPath: root.path, filePath: path, runner: runner)
        }

        func stage(_ value: String, _ path: String) async throws {
            try write(value, path)
            try await git("add", "--", path)
        }

        func checkRoot() async throws {
            let top = try await git("rev-parse", "--show-toplevel").trimmingCharacters(in: .newlines)
            try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path)
            try #require(try await git("remote").isEmpty)
        }

        func conflict(_ files: [String], linked: Bool = false, style: String = "merge") async throws -> Demo {
            for side in ["base", "incoming", "ours"] {
                if side == "incoming" { try await git("switch", "-c", "incoming") }
                if side == "ours" { try await git("switch", "main") }
                for path in files {
                    if path == "added", side == "base" { continue }
                    let ending = path.hasSuffix(".dos") ? "\r\n" : "\n"
                    let middle = path == "binary" ? "\0" + side : side
                    try write(["start", middle, "end", ""].joined(separator: ending), path)
                }
                // Two clean, nonoverlapping edits beside the actual conflicts.
                let first = side == "ours" ? "new top" : "top"
                let last = side == "incoming" ? "new bottom" : "bottom"
                try write(first + "\n1\n2\n3\n4\n5\n" + last + "\n", "automatic")
                try write("original\n", "elsewhere")
                try await git("add", "-A", "--", ".")
                try await git("commit", "-m", side)
            }
            let target: Demo
            if linked {
                let url = root.deletingLastPathComponent().appendingPathComponent("linked")
                try await git("worktree", "add", "--detach", url.path, "HEAD")
                target = Demo(root: url, runner: runner)
                try await target.checkRoot()
            } else {
                target = self
            }
            let result = try await runner.run(args: ["-c", "merge.conflictStyle=\(style)", "merge",
                                                     "--no-edit", "--no-commit", "incoming"],
                                              in: target.root.path, allowFailure: true)
            try #require(result.exitCode == 1)
            try #require(try await !target.git("ls-files", "-u").isEmpty)
            return target
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Reopen-\(UUID())")
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("demo")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let runner = GitRunner(environment: [
            "HOME": home.path, "CFFIXED_USER_HOME": home.path, "TMPDIR": home.path, "XDG_CONFIG_HOME": home.path,
            "GIT_CEILING_DIRECTORIES": home.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ATTR_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "", "GIT_SSH_COMMAND": "/usr/bin/false",
            "GIT_AUTHOR_NAME": "Demo", "GIT_COMMITTER_NAME": "Demo",
            "GIT_AUTHOR_EMAIL": "demo@example.invalid", "GIT_COMMITTER_EMAIL": "demo@example.invalid"
        ])
        let demo = Demo(root: root, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        try await demo.checkRoot()
        try await body(demo)
    }
}
