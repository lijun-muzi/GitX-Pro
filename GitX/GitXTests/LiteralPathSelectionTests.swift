import Foundation
import Testing
@testable import GitX

struct LiteralPathSelectionTests {
    @Test(arguments: [
        ["report*.txt", "report-Q2.txt"], ["item?.md", "item3.md"],
        ["note[12]", "note1"], [":(glob)*.txt", "other.txt"], [":", "other"],
        ["-汉 字\t?\n", "-汉 字\t1\n"], ["ordinary", "neighbor"]
    ])
    func selectedFileAloneIsStagedUnstagedAndDiscarded(_ pair: [String]) async throws {
        try await withDemo { demo in
            let file = pair[0], other = pair[1]
            try await demo.seed([file, other])
            try demo.write(file, "selected")
            try demo.write(other, "index")
            try await demo.git("add", "--", other)
            try demo.write(other, "working")
            let outside = try await demo.index(other)

            try await GitService.stageFile(at: demo.path, filePath: file)
            #expect(try await demo.staged() == Set(pair))
            #expect(try await demo.index(other) == outside)
            try await GitService.unstageFile(at: demo.path, filePath: file)
            #expect(try await demo.staged() == [other])
            #expect(try await demo.index(other) == outside)
            #expect(try demo.read(file) == "selected")
            let status = try await GitService.workingChanges(at: demo.path)
            let row = try #require(status.changes.first { $0.path == file })
            try await GitService.discardFile(at: demo.path, file: row)
            #expect(try demo.read(file) == "base")
            #expect(try demo.read(other) == "working")
            #expect(try await demo.index(other) == outside)
        }
    }

    @Test func unbornIndexAndEmptySelectionsStayScoped() async throws {
        try await withDemo { demo in
            try demo.write("new*", "one")
            try demo.write("new2", "two")
            try await GitService.stageFile(at: demo.path, filePath: "new*")
            #expect(try await demo.staged() == ["new*"])
            try await GitService.stageFile(at: demo.path, filePath: "new2")
            try await GitService.unstageFile(at: demo.path, filePath: "new*")
            #expect(try await demo.staged() == ["new2"])
            try await demo.git("commit", "-m", "First")
            try demo.write("new2", "changed")
            try await GitService.stashFiles(at: demo.path, filePaths: [], message: "")
            for invalid in ["", ".", "../"] {
                await #expect(throws: GitError.self) {
                    try await GitService.stashFiles(at: demo.path, filePaths: ["new2", invalid], message: "")
                }
            }
            #expect(try await demo.git("stash", "list").isEmpty)
            #expect(try demo.read("new2") == "changed")
        }
    }

    @Test(arguments: [true, false])
    func stashLimitsTrackedDeletedAndUntrackedPaths(includeUntracked: Bool) async throws {
        try await withDemo { demo in
            let selected = ["report*.txt", "drop?.txt", ":(glob)*.txt"]
            let neighbors = ["report-Q2.txt", "drop1.txt", "other.txt"]
            try await demo.seed(selected + neighbors)
            for name in selected + neighbors + ["new[12]", "new1"] { try demo.write(name, "edited") }
            try FileManager.default.removeItem(at: demo.root.appendingPathComponent("drop?.txt"))
            var paths = selected + [selected[0]]
            if includeUntracked { paths.append("new[12]") }
            try await GitService.stashFiles(at: demo.path, filePaths: paths, message: "Demo",
                                            includeUntracked: includeUntracked)
            let names = try await demo.git("stash", "show", "--include-untracked", "--name-only", "-z")
            #expect(Set(names.split(separator: "\0").map(String.init)) == Set(paths))
            for name in selected { #expect(try demo.read(name) == "base") }
            for name in neighbors + ["new1"] { #expect(try demo.read(name) == "edited") }
            try await GitService.popStash(at: demo.path, ref: "stash@{0}")
            #expect(try demo.read("report*.txt") == "edited")
            #expect(try demo.read("new[12]") == "edited")
            #expect(!FileManager.default.fileExists(atPath: demo.path + "/drop?.txt"))
        }
    }

    @Test func renamedAndDeletedSelectionsLeaveOutsideIndexIntact() async throws {
        try await withDemo { demo in
            try await demo.seed(["old*", "new2", "drop[12]", "drop1"])
            try await demo.git("mv", "--", "old*", "new?")
            try demo.write("new2", "index")
            try demo.write("drop1", "index")
            try await demo.git("add", "--", "new2", "drop1")
            try demo.write("new2", "working")
            let outside = try await demo.index("new2")
            try demo.write("new?", "edit after rename")
            try await GitService.stageFile(at: demo.path, filePath: "new?")
            try FileManager.default.removeItem(at: demo.root.appendingPathComponent("drop[12]"))
            try await GitService.stageFile(at: demo.path, filePath: "drop[12]")
            #expect(try await demo.staged() == ["old*", "new?", "drop[12]", "new2", "drop1"])
            try await GitService.unstageFile(at: demo.path, filePath: "drop[12]")
            #expect(try await demo.staged() == ["old*", "new?", "new2", "drop1"])
            #expect(try await demo.index("new2") == outside)
            #expect(try demo.read("new2") == "working")
            try await GitService.stashFiles(at: demo.path, filePaths: ["drop[12]"], message: "Deletion")
            #expect(try demo.read("drop[12]") == "base")
            #expect(try await demo.index("new2") == outside)
            #expect(try await demo.staged() == ["old*", "new?", "new2", "drop1"])
        }
    }

    @Test(arguments: ["ours", "theirs", "delete", "save"])
    func resolvingOneConflictLeavesTheOtherUnmerged(_ action: String) async throws {
        try await withDemo { demo in
            let file = "conflict*", other = "conflict2"
            try await demo.seed([file, other])
            try await demo.git("switch", "-c", "topic")
            for (branch, content) in [("topic", "theirs"), ("main", "ours")] {
                if branch == "main" { try await demo.git("switch", branch) }
                for name in [file, other] { try demo.write(name, content) }
                try await demo.git("commit", "-am", content)
            }
            await #expect(throws: GitError.self) { try await demo.git("merge", "topic") }
            let unmerged = try await demo.index(other)
            let working = try demo.read(other)
            switch action {
            case "ours": try await GitService.resolveConflictUsingOurs(at: demo.path, filePath: file)
            case "theirs": try await GitService.resolveConflictUsingTheirs(at: demo.path, filePath: file)
            case "delete": try await GitService.resolveConflictByDeleting(at: demo.path, filePath: file)
            default: try await GitService.saveResolvedFileAndStage(at: demo.path, filePath: file, content: action)
            }
            #expect(try await demo.git("diff", "--name-only", "--diff-filter=U") == other)
            #expect(try await demo.index(other) == unmerged)
            #expect(try demo.read(other) == working)
            if action != "delete" { #expect(try demo.read(file) == action) }
        }
    }

    private struct Demo {
        let root: URL
        var path: String { root.path }

        @discardableResult
        func git(_ args: String...) async throws -> String {
            let result = try await GitRunner.shared.run(args: ["--literal-pathspecs"] + args, in: path)
            return result.stdout.trimmingCharacters(in: .newlines)
        }

        func index(_ name: String) async throws -> String {
            try await git("ls-files", "--stage", "-z", "--", name)
        }

        func staged() async throws -> Set<String> {
            let names = try await git("diff", "--cached", "--name-only", "--no-renames", "-z")
            return Set(names.split(separator: "\0").map(String.init))
        }

        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }

        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
        }

        func seed(_ names: [String]) async throws {
            for name in names { try write(name, "base") }
            try await git("add", "-A")
            try await git("commit", "-m", "Seed")
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Literal Selection Demo \(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let demo = Demo(root: root)
        try await demo.git("init", "--template=", "-b", "main", ".")
        let actual = try await demo.git("rev-parse", "--show-toplevel")
        try #require(URL(fileURLWithPath: actual).resolvingSymlinksInPath().path == root.path)
        try #require(try await demo.git("remote").isEmpty)
        try await demo.git("config", "user.name", "Demo")
        try await demo.git("config", "user.email", "demo@example.invalid")
        try await demo.git("config", "commit.gpgsign", "false")
        try await demo.git("config", "core.hooksPath", "/dev/null")
        try await body(demo)
    }
}
