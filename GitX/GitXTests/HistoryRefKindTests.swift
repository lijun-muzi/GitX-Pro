import Foundation
import Testing
@testable import GitX

struct HistoryRefKindTests {
    @Test func fullNamesDistinguishNamespacesWithoutSplittingCommas() {
        let refs = GitService.parseRefs(
            "HEAD -> refs/heads/feature/a,b, refs/heads/origin/topic, refs/remotes/origin/topic, " +
            "tag: refs/tags/release/v1,2, refs/tags/other, refs/heads/,leading, refs/heads/trailing,, refs/stash",
            currentBranch: nil
        )
        #expect(refs == [
            GitRef(kind: .head, name: "feature/a,b"),
            GitRef(kind: .localBranch, name: "origin/topic"),
            GitRef(kind: .remoteBranch, name: "origin/topic"),
            GitRef(kind: .tag, name: "release/v1,2"),
            GitRef(kind: .tag, name: "other"),
            GitRef(kind: .localBranch, name: ",leading"),
            GitRef(kind: .localBranch, name: "trailing,")
        ])
        #expect(Set(refs.map(\.id)).count == refs.count)
        #expect(GitService.parseRefs("", currentBranch: nil).isEmpty)
        #expect(GitService.parseRefs("refs/stash", currentBranch: nil).isEmpty)
    }

    @Test func reachableStashOnlyShowsRealBranchesAndTagsInHistory() async throws {
        try await withDemo { demo in
            let file = URL(fileURLWithPath: demo.path).appendingPathComponent("demo.txt")
            try Data("Demo changes\n".utf8).write(to: file)
            try await demo.git("add", "--", "demo.txt")
            try await demo.git("stash", "push", "-m", "Demo changes")
            let oid = try await demo.git("show-ref", "--verify", "--hash", "--", "refs/stash")
            try await demo.git("branch", "keep/stash", oid)
            let log = try await GitService.commitLog(at: demo.path, runner: demo.runner)
            let commit = try #require(log.first { $0.hash == oid })
            #expect(commit.refs == [GitRef(kind: .localBranch, name: "keep/stash")])
            func page() async throws -> GitService.HistoryPage {
                try await GitService.historyPage(at: demo.path, allBranches: true, includeRemotes: true,
                    topoOrder: true, search: HistorySearch(ref: "refs/stash"), runner: demo.runner)
            }
            #expect(try await page().commits.isEmpty)

            try await demo.git("branch", "stash", oid)
            try await demo.git("branch", "refs/stash", oid)
            try await demo.git("tag", "refs/stash", oid)
            let matches = try await page().commits
            #expect(matches.map(\.hash) == [oid])
            let expected = [
                GitRef(kind: .localBranch, name: "keep/stash"),
                GitRef(kind: .localBranch, name: "stash"),
                GitRef(kind: .localBranch, name: "refs/stash"),
                GitRef(kind: .tag, name: "refs/stash")
            ]
            let refs = try #require(matches.first?.refs)
            #expect(refs.count == expected.count && Set(refs) == Set(expected))
            #expect(try await demo.git("stash", "list", "--format=%gd %H") == "stash@{0} \(oid)")
        }
    }

    @Test func shortDecorationsKeepTheirNamesWithoutGuessingRemotes() {
        let raw = "HEAD -> team/release, tag: v1,2, codex/topic, origin/also-local, grafted"
        let refs = GitService.parseRefs(raw, currentBranch: "team/release")
        #expect(refs.map(\.name) == ["team/release", "v1,2", "codex/topic", "origin/also-local", "grafted"])
        #expect(refs.map(\.kind) == [.head, .tag, .localBranch, .localBranch, .localBranch])
        #expect(GitService.parseRefs("HEAD", currentBranch: nil) == [GitRef(kind: .head, name: "HEAD")])
    }

    @Test func actualLogKeepsLocalRemoteAndTagNamesWithOneGitInvocation() async throws {
        try await withDemo { demo in
            try await demo.git("config", "log.decorate", "short")
            try await demo.git("config", "color.ui", "always")
            let local = "codex/very-long-branch-name-支付,蓝"
            try await demo.git("branch", local)
            try await demo.git("branch", "origin/topic")
            try await demo.git("update-ref", "refs/remotes/origin/topic", "HEAD")
            try await demo.git("update-ref", "refs/remotes/backup/team/topic,blue", "HEAD")
            try await demo.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/topic")
            try await demo.git("tag", "release/v1,2")
            try await demo.git("tag", "-a", "refs/tags/nested", "-m", "Annotated")
            try await demo.git("switch", "-c", "feature/current,red")

            let trace = demo.home.appendingPathComponent("history.jsonl")
            let runner = GitRunner(environment: demo.environment.merging(["GIT_TRACE2_EVENT": trace.path]) { _, new in new })
            let log = try await GitService.commitLog(at: demo.path, runner: runner)
            let commit = try #require(log.first)
            let expected = [
                GitRef(kind: .head, name: "feature/current,red"),
                GitRef(kind: .localBranch, name: "main"),
                GitRef(kind: .localBranch, name: local),
                GitRef(kind: .localBranch, name: "origin/topic"),
                GitRef(kind: .remoteBranch, name: "origin/topic"),
                GitRef(kind: .remoteBranch, name: "origin/HEAD"),
                GitRef(kind: .remoteBranch, name: "backup/team/topic,blue"),
                GitRef(kind: .tag, name: "release/v1,2"),
                GitRef(kind: .tag, name: "refs/tags/nested")
            ]
            #expect(commit.refs.count == expected.count && Set(commit.refs) == Set(expected))
            #expect(commit.descriptionHelp.contains(local))
            #expect(commit.descriptionHelp.contains("backup/team/topic,blue"))
            #expect(commit.subject == "Demo initial" && commit.body == "Example details")

            let events = try Data(contentsOf: trace).split(separator: 10)
            let commands = try events.compactMap { event -> [String]? in
                let json = try JSONSerialization.jsonObject(with: event) as? [String: Any]
                guard json?["event"] as? String == "start" else { return nil }
                return json?["argv"] as? [String]
            }
            try #require(commands.count == 1)
            #expect(commands[0].contains("log") && commands[0].contains("--decorate=full"))
        }
    }

    @Test func detachedHeadAndFilteredPagesKeepTheSameDecorations() async throws {
        try await withDemo { demo in
            try await demo.git("branch", "team/topic,blue")
            try await demo.git("commit", "--allow-empty", "-m", "Unrelated")
            try await demo.git("commit", "--allow-empty", "-m", "Latest")
            try await demo.git("update-ref", "refs/remotes/backup/team/topic,blue", "HEAD")
            try await demo.git("switch", "--detach", "HEAD")
            let log = try await GitService.commitLog(at: demo.path, runner: demo.runner)
            try #require(log.count == 3)
            #expect(log[0].refs.contains(GitRef(kind: .head, name: "HEAD")))
            #expect(log[0].refs.contains(GitRef(kind: .remoteBranch, name: "backup/team/topic,blue")))
            #expect(log[2].refs.contains(GitRef(kind: .localBranch, name: "team/topic,blue")))
            func page(_ offset: Int) async throws -> GitService.HistoryPage {
                try await GitService.historyPage(at: demo.path, allBranches: true, includeRemotes: true,
                    topoOrder: true, search: HistorySearch(ref: "topic,blue"), limit: 1,
                    offset: offset, runner: demo.runner)
            }
            let first = try await page(0)
            let second = try await page(try #require(first.nextOffset))
            #expect(first.commits == [log[0]])
            #expect(second.commits == [log[2]] && second.nextOffset == nil)
        }
    }

    private struct Demo {
        let home: URL
        let path: String
        let environment: [String: String]
        let runner: GitRunner

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await runner.run(args: args, in: path).stdout.trimmingCharacters(in: .newlines)
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("GitX History Demo \(UUID())", isDirectory: true)
        let root = home.appendingPathComponent("repo", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let environment = [
            "HOME": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_ALLOW_PROTOCOL": "", "GIT_AUTHOR_NAME": "Demo", "GIT_COMMITTER_NAME": "Demo",
            "GIT_AUTHOR_EMAIL": "demo@example.invalid", "GIT_COMMITTER_EMAIL": "demo@example.invalid"
        ]
        let demo = Demo(home: home, path: root.path, environment: environment, runner: GitRunner(environment: environment))
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel")
        let remotes = try await demo.git("remote")
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path && remotes.isEmpty)
        try await demo.git("commit", "--allow-empty", "-m", "Demo initial", "-m", "Example details")
        try await body(demo)
    }
}
