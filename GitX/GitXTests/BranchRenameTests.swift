import Foundation
import Testing
@testable import GitX

@MainActor
struct BranchRenameTests {
    @Test(arguments: [false, true])
    func renamesCurrentBranchWithoutTouchingIndexWorktreeOrUpstream(linked: Bool) async throws {
        try await withDemo { demo in
            let old = "worktree/old", new = "origin/team/新名称"
            try await demo.git("branch", old)
            let repo = linked ? try await demo.linked(branch: old) : demo
            if !linked { try await repo.git("switch", old) }
            let remote = demo.home.appendingPathComponent("server.git")
            try await repo.git("init", "--bare", "--template=", "-b", "trunk", remote.path)
            let actual = try await repo.git("--git-dir=\(remote.path)", "rev-parse", "--absolute-git-dir")
            try #require(WorktreePathHelper.canonicalPath(actual) == remote.path)
            try await repo.git("remote", "add", "origin", remote.path)
            try #require(try await repo.git("remote", "get-url", "--push", "--all", "origin") == remote.path)
            try await repo.git("push", "-u", "origin", "HEAD:refs/heads/upstream/topic")
            try await repo.git("config", "branch.\(old).pushRemote", "origin")
            // Unrelated settings outside the common config must not block a normal rename.
            try await repo.git("config", "extensions.worktreeConfig", "true")
            try await repo.git("config", "--worktree", "branch.\(old).other.remote", "unused")
            try await demo.git("config", "--file", ".git/other settings", "branch.other.merge", "refs/heads/main")
            try await demo.git("config", "include.path", "other settings")
            try await repo.git("tag", old)
            try await repo.git("tag", new)
            try await repo.git("update-ref", "refs/remotes/\(new)", "HEAD")
            try await repo.git("config", "core.abbrev", "8")
            let file = repo.root.appendingPathComponent("note.txt")
            try Data("Staged\n".utf8).write(to: file)
            try await repo.git("add", "--", "note.txt")
            try Data("Edited\n".utf8).write(to: file)
            try Data("Pending\n".utf8).write(to: repo.root.appendingPathComponent("extra.txt"))
            let selected = try await repo.branch(old)
            let tip = try await repo.git("rev-parse", "HEAD")
            let refs = try await repo.refs()
            let server = try await repo.git("--git-dir=\(remote.path)", "show-ref")
            let status = try await repo.git("status", "--porcelain", "-z")
            let index = try await repo.git("ls-files", "-s")
            #expect(selected.isCurrent && selected.objectID == tip && selected.lastCommitHash == String(tip.prefix(8)))
            try await repo.rename(selected, to: new)
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(new)")
            #expect(try await repo.refs() == refs.subtracting(["\(tip) refs/heads/\(old)"]).union(["\(tip) refs/heads/\(new)"]))
            #expect(try await repo.git("config", "branch.\(new).remote") == "origin")
            #expect(try await repo.git("config", "branch.\(new).merge") == "refs/heads/upstream/topic")
            #expect(try await repo.git("config", "branch.\(new).pushRemote") == "origin")
            #expect(try await repo.git("--git-dir=\(remote.path)", "show-ref") == server)
            #expect(try await repo.git("status", "--porcelain", "-z") == status)
            #expect(try await repo.git("ls-files", "-s") == index)
            #expect(try Data(contentsOf: file) == Data("Edited\n".utf8))
            if linked { #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/main") }
        }
    }

    @Test func unoccupiedLocalUsesLiteralNameEvenWithMatchingRemoteAndTag() async throws {
        try await withDemo { demo in
            let name = "origin/team/HEAD"
            try await demo.git("branch", name)
            try await demo.git("update-ref", "refs/remotes/\(name)", "HEAD")
            try await demo.git("tag", name)
            let branch = try await demo.branch(name)
            let before = try await demo.refs()
            let remote = try await demo.branch(name, remote: true)
            await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(remote, to: "unsafe") }
            try await demo.rename(branch, to: "team/topic")
            #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/main")
            let tip = branch.objectID
            #expect(try await demo.refs() == before.subtracting(["\(tip) refs/heads/\(name)"]).union(["\(tip) refs/heads/team/topic"]))
        }
    }

    @Test func rejectsOptionsAliasesInvalidNamesAndOccupiedDestinations() async throws {
        try await withDemo { demo in
            try await demo.git("switch", "-c", "source")
            try await demo.git("branch", "prefix/topic")
            try await demo.git("symbolic-ref", "refs/heads/dangling", "refs/heads/missing")
            try await demo.git("config", "branch.orphan.remote", "old-remote")
            let branch = try await demo.branch("source")
            let before = try await demo.refs()
            for name in ["", "  ", "source", "main", "HEAD", "prefix", "-M", "--force", "-d", "@{-1}", "@{-1}/new",
                         "bad name", "bad..name", "bad\0name", "x.lock", "x/", "dangling", "orphan"] {
                await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(branch, to: name) }
            }
            #expect(try await demo.refs() == before)
            #expect(try await demo.git("symbolic-ref", "refs/heads/dangling") == "refs/heads/missing")
            #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/source")
        }
    }

    @Test func rejectsChangedTipCheckoutSymbolicSourceAndDuplicateCheckouts() async throws {
        try await withDemo { demo in
            try await demo.git("branch", "topic")
            let branch = try await demo.branch("topic")
            try await demo.git("commit", "--allow-empty", "-m", "Other commit")
            try await demo.git("update-ref", "refs/heads/topic", "HEAD")
            await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(branch, to: "unsafe") }
            let moved = try await demo.branch("topic")
            try await demo.git("symbolic-ref", "refs/heads/topic", "refs/heads/main")
            await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(moved, to: "unsafe") }
            try await demo.git("symbolic-ref", "--delete", "refs/heads/topic")
            await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(moved, to: "unsafe") }
            try await demo.git("switch", "-c", "topic")
            await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(moved, to: "unsafe") }
            let current = try await demo.branch("topic")
            let other = try await demo.linked(branch: "topic", duplicate: true)
            let before = try await demo.refs()
            await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(current, to: "unsafe") }
            #expect(try await demo.refs() == before)
            #expect(try await other.git("symbolic-ref", "HEAD") == "refs/heads/topic")
        }
    }

    @Test(arguments: [false, true], ["remote", "merge", "pushRemote"])
    func externalTrackingStaysIntactAndKeepsSheetOpen(linked: Bool, key: String) async throws {
        try await withDemo { demo in
            let old = "team/topic.v2"
            try await demo.git("branch", old)
            let repo = linked ? try await demo.linked(branch: old) : demo
            if !linked { try await repo.git("switch", old) }
            let config = demo.root.appendingPathComponent(".git/config")
            let external: URL
            if linked {
                try await repo.git("config", "extensions.worktreeConfig", "true")
                let dir = try #require(GitService.resolveGitDirectory(at: repo.root.path))
                external = URL(fileURLWithPath: dir).appendingPathComponent("config.worktree")
            } else {
                external = demo.root.appendingPathComponent(".git/private settings")
                try await repo.git("config", "include.path", external.lastPathComponent)
            }
            for (setting, value) in [("remote", "."), ("merge", "refs/heads/main"), ("pushRemote", "demo-push")] {
                let file = setting == key ? external : config
                try await repo.git("config", "--file", file.path, "branch.\(old).\(setting)", value)
            }
            let store = makeStore(demo)
            let model = store.workspaceModel(for: SavedRepository(name: "Demo", path: repo.root.path))
            defer { model.stopWatching() }
            await model.refreshAll()
            let branch = try #require(model.localBranches.first { $0.isCurrent })
            let before = try await repo.refs()
            let sharedData = try Data(contentsOf: config)
            let externalData = try Data(contentsOf: external)
            model.requestBranchRename(branch)
            do {
                try await model.renameBranch(branch, to: "new")
                Issue.record("Expected a refusal for external tracking settings")
            } catch GitService.BranchRenameError.externalTracking {}
            #expect(model.pendingBranchRename == branch && !model.isBusy && model.errorMessage == nil)
            #expect(try await repo.refs() == before)
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(old)")
            #expect(try await repo.git("rev-parse", "--symbolic-full-name", "@{upstream}") == "refs/heads/main")
            #expect(try await repo.git("config", "branch.\(old).pushRemote") == "demo-push")
            #expect(try Data(contentsOf: config) == sharedData)
            #expect(try Data(contentsOf: external) == externalData)
        }
    }

    @Test(arguments: [false, true])
    func otherWorktreeSettingsProtectIdleBranchesAndReservedNames(fromLinked: Bool) async throws {
        try await withDemo { demo in
            try await demo.git("config", "extensions.worktreeConfig", "true")
            let tracked = "team/idle.v2"
            for name in ["child", tracked, "push-only", "unrelated"] { try await demo.git("branch", name) }
            let linked = try await demo.linked(branch: "child")
            let repo = fromLinked ? linked : demo
            let other = fromLinked ? demo : linked
            try await other.git("config", "--worktree", "branch.\(tracked).remote", ".")
            try await other.git("config", "--worktree", "branch.\(tracked).merge", "refs/heads/main")
            try await other.git("config", "--worktree", "branch.push-only.pushRemote", "demo")
            try await other.git("config", "--worktree", "branch.reserved.remote", "stale")
            let ref = "refs/heads/\(tracked)"
            try #require(try await other.git("for-each-ref", "--format=%(upstream)", ref) == "refs/heads/main")
            try #require(try await repo.git("for-each-ref", "--format=%(upstream)", ref).isEmpty)
            let dir = try #require(GitService.resolveGitDirectory(at: other.root.path))
            let settings = URL(fileURLWithPath: dir).appendingPathComponent("config.worktree")
            let shared = demo.root.appendingPathComponent(".git/config")
            let original = try Data(contentsOf: settings)
            let config = try Data(contentsOf: shared)
            let refs = try await repo.refs()

            for name in [tracked, "push-only"] {
                do {
                    try await repo.rename(repo.branch(name), to: "unused")
                    Issue.record("Expected refusal for tracking or push settings in a different worktree")
                } catch GitService.BranchRenameError.externalTracking {}
            }
            let unrelated = try await repo.branch("unrelated")
            do {
                try await repo.rename(unrelated, to: "reserved")
                Issue.record("Expected refusal for existing destination settings in a different worktree")
            } catch GitService.BranchRenameError.configuration {}
            #expect(try await repo.refs() == refs)
            #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/main")
            #expect(try await linked.git("symbolic-ref", "HEAD") == "refs/heads/child")
            #expect(try Data(contentsOf: shared) == config)
            #expect(try Data(contentsOf: settings) == original)

            try await repo.rename(unrelated, to: "safe")
            #expect(try await repo.branch("safe").objectID == unrelated.objectID)
            #expect(try await other.git("for-each-ref", "--format=%(upstream)", ref) == "refs/heads/main")
            #expect(try Data(contentsOf: settings) == original)
        }
    }

    @Test func pathConflictsExcludeTheSelectedBranchAndAllowSiblingPaths() async throws {
        try await withDemo { demo in
            try await demo.git("branch", "taken")
            try await demo.git("branch", "group/child")
            let source = try await demo.branch("main")
            let before = try await demo.refs()
            for target in ["taken/topic", "taken/deeper/topic", "group"] {
                do {
                    try await demo.rename(source, to: target)
                    Issue.record("Expected a branch path conflict")
                } catch GitService.BranchRenameError.pathConflict {}
            }
            #expect(try await demo.refs() == before)
            try await demo.rename(source, to: "main/topic")
            try await demo.rename(demo.branch("main/topic"), to: "main")
            try await demo.rename(demo.branch("main"), to: "group/sibling")
            #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/group/sibling")
        }
    }

    @Test func configAndHeadLocksDoNotLeaveAPartialRename() async throws {
        try await withDemo { demo in
            let current = try await demo.branch("main")
            for path in ["config.lock", "HEAD.lock", "MERGE_HEAD"] {
                let lock = demo.root.appendingPathComponent(".git/\(path)")
                try Data("\(current.objectID)\n".utf8).write(to: lock, options: .withoutOverwriting)
                await #expect(throws: GitService.BranchRenameError.self) { try await demo.rename(current, to: "other") }
                try FileManager.default.removeItem(at: lock)
                #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/main")
                #expect(try await demo.refs() == ["\(current.objectID) refs/heads/main"])
            }
        }
    }

    @Test(arguments: [true, false])
    func linkedSheetRefreshesCachedBranchesHistoryAndDefaultLabel(defaultLabel: Bool) async throws {
        try await withDemo { demo in
            let old = "worktree/topic", new = "worktree/team/支付"
            try await demo.git("branch", old)
            let linked = try await demo.linked(branch: old)
            try await linked.git("commit", "--allow-empty", "-m", "Child commit")
            try await linked.git("tag", old)
            let store = makeStore(demo)
            let main = SavedRepository(name: "Sample", path: demo.root.path)
            let label = defaultLabel ? "Sample · \(old)" : "Saved name"
            let child = SavedRepository(name: label, path: linked.root.path, parentRepositoryId: main.id)
            store.repositories = [main, child]
            let parent = store.workspaceModel(for: main)
            let model = store.workspaceModel(for: child)
            defer {
                parent.stopWatching()
                model.stopWatching()
            }
            await parent.refreshAll()
            await model.refreshAll()
            parent.selectedTab = .branches
            parent.requestBranchRename(try #require(parent.localBranches.first { $0.shortName == old }))
            #expect(parent.pendingBranchRename == nil)
            let branch = try #require(model.localBranches.first { $0.isCurrent })
            let previous = try #require(model.commits.last)
            model.selectCommit(previous)
            model.commitSummary = "Keep this draft"
            model.requestBranchRename(branch)
            await #expect(throws: GitService.BranchRenameError.self) {
                try await model.renameBranch(branch, to: "main")
            }
            #expect(model.pendingBranchRename == branch && model.errorMessage == nil && !model.isBusy)
            try await model.renameBranch(branch, to: new)
            #expect(model.pendingBranchRename == nil && !model.isBusy)
            #expect(model.statusSummary.currentBranch == new && store.statusSummaries[child.id]?.currentBranch == new)
            #expect(model.repository.name == (defaultLabel ? "Sample · \(new)" : label))
            #expect(store.repositories[1].name == model.repository.name && model.repository.path == child.path)
            #expect(model.commitSummary == "Keep this draft" && model.selectedCommit?.hash == previous.hash)
            #expect(model.currentWorktree?.branch == new && parent.worktreeByBranch[new]?.isCurrent == false)
            #expect(model.localBranches.first(where: \.isCurrent)?.shortName == new)
            #expect(model.commits.flatMap(\.refs).contains(GitRef(kind: .head, name: new)))
            #expect(model.tags.map(\.name) == [old])
            let deadline = ContinuousClock.now + .seconds(5)
            while !parent.localBranches.contains(where: { $0.shortName == new }) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(parent.statusSummary.currentBranch == "main")
            #expect(parent.localBranches.contains { $0.shortName == new && !$0.isCurrent })
            #expect(!parent.localBranches.contains { $0.shortName == old })
            #expect(parent.commits.flatMap(\.refs).contains(GitRef(kind: .localBranch, name: new)))
        }
    }

    @Test func sheetRejectsCancellationDoubleSubmitAndCheckoutAfterOpening() async throws {
        try await withDemo { demo in
            try await demo.git("branch", "unused")
            try await demo.git("update-ref", "refs/remotes/origin/unused", "HEAD")
            let store = makeStore(demo)
            let model = store.workspaceModel(for: SavedRepository(name: "Sample", path: demo.root.path))
            defer { model.stopWatching() }
            await model.refreshAll()
            model.requestBranchRename(try #require(model.remoteBranches.first))
            #expect(model.pendingBranchRename == nil)
            let source = try #require(model.localBranches.first { $0.shortName == "unused" })
            model.requestBranchRename(source)
            model.pendingBranchRename = nil
            await #expect(throws: GitService.BranchRenameError.self) {
                try await model.renameBranch(source, to: "cancelled")
            }
            model.requestBranchRename(source)
            let linked = try await demo.linked(branch: "unused")
            await #expect(throws: GitService.BranchRenameError.self) {
                try await model.renameBranch(source, to: "occupied")
            }
            #expect(try await linked.git("symbolic-ref", "HEAD") == "refs/heads/unused")
            model.pendingBranchRename = nil
            let current = try #require(model.localBranches.first { $0.isCurrent })
            model.requestBranchRename(current)
            let first = Task { try await model.renameBranch(current, to: "renamed") }
            let second = Task { try await model.renameBranch(current, to: "renamed") }
            let results = await [first.result, second.result]
            #expect(results.filter { (try? $0.get()) != nil }.count == 1)
            #expect(try await demo.git("symbolic-ref", "HEAD") == "refs/heads/renamed")
            #expect(model.pendingBranchRename == nil && !model.isBusy)
        }
    }

    private func makeStore(_ demo: Demo) -> AppStore {
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: demo.home.appendingPathComponent("Store")))
        store.settings.autoRefreshEnabled = false
        store.settings.autoCheckUpdates = false
        return store
    }

    private struct Demo {
        let home: URL
        let root: URL
        let runner: GitRunner

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await runner.run(args: args, in: root.path).stdout.trimmingCharacters(in: .newlines)
        }

        func refs() async throws -> Set<String> {
            Set(try await git("show-ref").split(separator: "\n").map(String.init))
        }

        func branch(_ name: String, remote: Bool = false) async throws -> GitBranch {
            let branches = try await GitService.branches(at: root.path, runner: runner)
            return try #require(branches.first { $0.shortName == name && $0.isRemote == remote })
        }

        func rename(_ branch: GitBranch, to newName: String) async throws {
            try await GitService.renameBranch(at: root.path, branch: branch, to: newName, runner: runner)
        }

        func linked(branch: String, duplicate: Bool = false) async throws -> Demo {
            let path = home.appendingPathComponent("linked")
            try #require(!FileManager.default.fileExists(atPath: path.path))
            let args = ["worktree", "add"] + (duplicate ? ["--force"] : []) + ["--", path.path, branch]
            try await runner.run(args: args, in: root.path)
            let child = Demo(home: home, root: path, runner: runner)
            try await child.checkPath()
            return child
        }

        func checkPath() async throws {
            let top = try await git("rev-parse", "--show-toplevel")
            try #require(WorktreePathHelper.canonicalPath(top) == root.path)
            try #require(try await git("remote").isEmpty)
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Rename Demo \(UUID())")
        let root = home.appendingPathComponent("main")
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let runner = GitRunner(environment: [
            "HOME": home.path, "TMPDIR": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_ALLOW_PROTOCOL": "file", "GIT_SSH_COMMAND": "/usr/bin/false"
        ])
        let demo = Demo(home: home, root: root, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        try await demo.checkPath()
        try await demo.git("config", "user.name", "Demo")
        try await demo.git("config", "user.email", "demo@example.invalid")
        try Data("Initial\n".utf8).write(to: root.appendingPathComponent("note.txt"))
        try await demo.git("add", "--", "note.txt")
        try await demo.git("commit", "-m", "Demo")
        try await body(demo)
    }
}
