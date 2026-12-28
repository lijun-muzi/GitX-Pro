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

    // MARK: - Optional upstream rename

    private let local = "worktree/old"
    private let upstream = "team/remote.old"
    private let destination = "team/新名称"

    private func withUpstream(linked: Bool = false, _ body: (Demo, String, GitBranch) async throws -> Void) async throws {
        try await withDemo { demo in
            let server = demo.home.appendingPathComponent("Demo Remote.git").path
            try await demo.git("init", "--bare", "--template=", "-b", "main", server)
            let actual = try await demo.git("--git-dir=\(server)", "rev-parse", "--absolute-git-dir")
            try #require(WorktreePathHelper.canonicalPath(actual) == server)
            try #require(try await demo.git("--git-dir=\(server)", "remote").isEmpty)
            try await demo.git("branch", local)
            let repo = linked ? try await demo.linked(branch: local) : demo
            if !linked { try await repo.git("switch", local) }
            try await repo.git("remote", "add", "studio", server)
            try #require(try await repo.git("remote", "get-url", "--all", "studio") == server)
            try #require(try await repo.git("remote", "get-url", "--push", "--all", "studio") == server)
            try await repo.git("push", "studio", "main")
            try await repo.git("commit", "--allow-empty", "-m", "Remote tip")
            try await repo.git("push", "-u", "studio", "HEAD:refs/heads/\(upstream)")
            try await repo.git("tag", "-a", "unpublished", "-m", "Stay local")
            try await repo.git("config", "push.followTags", "true")
            try await repo.git("commit", "--allow-empty", "-m", "Local only")
            try await body(repo, server, repo.branch(local))
        }
    }

    private func installHook(_ repo: Demo, script: String) async throws -> URL {
        let directory = repo.home.appendingPathComponent("custom hooks")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let hook = directory.appendingPathComponent("pre-push")
        try Data(("#!/bin/sh\nset -eu\n" + script + "\n").utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        try await repo.git("config", "core.hooksPath", directory.path)
        return hook
    }

    @Test(arguments: [false, true])
    func syncMovesTheExactUpstreamAndPreservesLocalOnlyCommits(linked: Bool) async throws {
        try await withUpstream(linked: linked) { repo, server, branch in
            let original = try await installHook(repo, script: #"""
            test "$1" = studio
            test "$2" = "$HOME/Demo Remote.git"
            test "$(git config --get core.hooksPath)" = "$HOME/custom hooks"
            cat > "$HOME/updates"
            """#)
            let hook = try Data(contentsOf: original)
            let old = try await repo.git("--git-dir=\(server)", "rev-parse", "refs/heads/\(upstream)")
            let before = try await repo.git("--git-dir=\(server)", "show-ref")
            let file = repo.root.appendingPathComponent("note.txt")
            try Data("staged".utf8).write(to: file)
            try await repo.git("add", "--", "note.txt")
            try Data("edited".utf8).write(to: file)
            let index = try await repo.git("ls-files", "-s")
            let plan = try #require(try await repo.plan(branch))
            #expect(plan.remoteName == "studio" && plan.oldName == upstream && plan.remoteTip == old)
            #expect(branch.objectID != old)
            try await repo.rename(branch, to: destination, syncRemote: plan)
            let after = try await repo.git("--git-dir=\(server)", "show-ref")
            let expected = before.replacingOccurrences(of: "refs/heads/" + upstream, with: "refs/heads/" + destination)
            #expect(after == expected)
            #expect(try await repo.git("rev-parse", "HEAD") == branch.objectID)
            #expect(try await repo.git("rev-parse", "--symbolic-full-name", "@{upstream}") == "refs/remotes/studio/\(destination)")
            #expect(try await repo.git("rev-parse", "@{upstream}") == old)
            #expect(try await repo.git("ls-files", "-s") == index)
            #expect(try Data(contentsOf: file) == Data("edited".utf8))
            #expect(try Data(contentsOf: original) == hook)
            let updates = try String(contentsOf: repo.home.appendingPathComponent("updates"), encoding: .utf8)
            #expect(updates.split(separator: "\n").count == 2)
            #expect(updates.contains("refs/heads/\(upstream) \(old)") && updates.contains("\(old) \(old) refs/heads/\(destination) "))
        }
    }

    @Test(arguments: [false, true])
    func previewAndLocalOnlyPathsWorkWithServerOffline(keepRemoteName: Bool) async throws {
        try await withUpstream { repo, server, branch in
            try FileManager.default.moveItem(at: URL(fileURLWithPath: server), to: repo.home.appendingPathComponent("offline.git"))
            #expect(try await repo.plan(repo.branch("main")) == nil)
            let plan = try #require(try await repo.plan(branch))
            let name = keepRemoteName ? upstream : destination
            try await repo.rename(branch, to: name, syncRemote: keepRemoteName ? plan : nil)
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(name)")
            #expect(try await repo.git("config", "branch.\(name).merge") == "refs/heads/\(upstream)")
        }
    }

    @Test func unsafeOrChangedRoutingCannotReuseAConfirmation() async throws {
        try await withUpstream { repo, server, branch in
            let plan = try #require(try await repo.plan(branch))
            let before = try await repo.git("--git-dir=\(server)", "show-ref")
            let refs = try await repo.refs()
            for (key, value) in [("remote.studio.mirror", "true"), ("remote.studio.push", "refs/heads/main"),
                                 ("branch.\(local).pushRemote", "other"), ("branch.\(local).merge", "refs/heads/main"),
                                 ("branch.\(local).remote", "studio"), ("remote.studio.pushurl", server + ".different")] {
                try await repo.git("config", "--add", key, value)
                await #expect(throws: GitService.RenameRemoteError.self) {
                    try await repo.rename(branch, to: destination, syncRemote: plan)
                }
                try await repo.git("config", "--fixed-value", "--unset-all", key, value)
                if key == "branch.\(local).remote" { try await repo.git("config", key, "studio") }
            }
            try await repo.git("config", "--add", "remote.studio.pushurl", server)
            try await repo.git("config", "--add", "remote.studio.pushurl", server)
            await #expect(throws: GitService.RenameRemoteError.self) { try await repo.plan(branch) }
            try await repo.git("config", "--unset-all", "remote.studio.pushurl")
            try await repo.git("branch", "--track", "also-tracks", "studio/\(upstream)")
            await #expect(throws: GitService.RenameRemoteError.self) {
                try await repo.rename(branch, to: destination, syncRemote: plan)
            }
            #expect(try await repo.refs() == refs.union(["\(plan.remoteTip) refs/heads/also-tracks"]))
            #expect(try await repo.git("--git-dir=\(server)", "show-ref") == before)
        }
    }

    @Test(arguments: ["pre-push", "pre-receive", "update", "no-atomic"])
    func hooksAndAtomicSupportCanRefuseWithoutChangingEitherSide(_ refusal: String) async throws {
        try await withUpstream { repo, server, branch in
            let marker = "hook-ran"
            let original: URL?
            if refusal == "pre-push" {
                original = try await installHook(repo, script: #"""
                test "$(git config --get core.hooksPath)" = "../custom hooks"
                cat > hook-ran
                echo "demo-secret" >&2
                exit 1
                """#)
                try await repo.git("config", "core.hooksPath", "../custom hooks")
            } else if refusal == "no-atomic" {
                original = nil
                try await repo.git("--git-dir=\(server)", "config", "receive.advertiseAtomic", "false")
            } else {
                let hooks = URL(fileURLWithPath: server).appendingPathComponent("hooks")
                try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
                let hook = hooks.appendingPathComponent(refusal)
                let check = refusal == "pre-receive"
                    ? #"while read -r old new ref; do if [ "$ref" = "refs/heads/team/remote.old" ]; then : > hook-ran; exit 1; fi; done"#
                    : #"if [ "$1" = "refs/heads/team/remote.old" ]; then : > hook-ran; exit 1; fi"#
                try Data(("#!/bin/sh\n" + check + "\nexit 0\n").utf8).write(to: hook)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
                original = hook
            }
            let before = try await repo.git("--git-dir=\(server)", "show-ref")
            let refs = try await repo.refs()
            let plan = try #require(try await repo.plan(branch))
            do {
                try await repo.rename(branch, to: destination, syncRemote: plan)
                Issue.record("Expected refusal")
            } catch let error as GitService.RenameRemoteError {
                #expect(!error.localizedDescription.contains("demo-secret"))
                #expect(!error.localizedDescription.contains(server))
            }
            if let original {
                let folder = refusal == "pre-push" ? repo.root.path : server
                #expect(FileManager.default.fileExists(atPath: folder + "/" + marker))
                #expect(FileManager.default.isExecutableFile(atPath: original.path))
            }
            #expect(try await repo.refs() == refs)
            #expect(try await repo.git("--git-dir=\(server)", "show-ref") == before)
        }
    }

    @Test(arguments: ["same-tip", "missing", "advanced", "default"])
    func staleRemoteStateCannotTurnAnAtomicRenameIntoOneUpdate(_ change: String) async throws {
        try await withUpstream { repo, server, branch in
            let plan = try #require(try await repo.plan(branch))
            let gitDir = "--git-dir=\(server)"
            switch change {
            case "same-tip":
                try await repo.git(gitDir, "update-ref", "refs/heads/\(destination)", plan.remoteTip)
            case "missing":
                try await repo.git(gitDir, "update-ref", "-d", plan.oldRef, plan.remoteTip)
            case "advanced":
                try await repo.git(gitDir, "update-ref", plan.oldRef, "refs/heads/main", plan.remoteTip)
            default:
                try await repo.git(gitDir, "symbolic-ref", "HEAD", plan.oldRef)
            }
            let before = try await repo.git(gitDir, "show-ref")
            let refs = try await repo.refs()
            await #expect(throws: GitService.RenameRemoteError.self) {
                try await repo.rename(branch, to: destination, syncRemote: plan)
            }
            if change != "default" {
                // Simulate a concurrent change *after* ls-remote by exercising the actual push phase directly.
                await #expect(throws: GitService.RenameRemoteError.self) {
                    try await GitService.pushRemoteRename(at: repo.root.path, plan: plan, to: destination, runner: repo.runner)
                }
            }
            #expect(try await repo.git(gitDir, "show-ref") == before)
            #expect(try await repo.refs() == refs)
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(local)")
        }
    }

    @Test func remoteSuccessLocalLockRefreshesAndBlocksRetriesInTheSameSheet() async throws {
        try await withUpstream { repo, server, branch in
            _ = try await installHook(repo, script: "cat >/dev/null\n: > .git/config.lock")
            let store = makeStore(repo)
            let model = store.workspaceModel(for: SavedRepository(name: "Demo", path: repo.root.path))
            defer { model.stopWatching() }
            await model.refreshAll()
            model.requestBranchRename(branch)
            let plan = try #require(try await model.branchRenameRemotePlan(for: branch))
            do {
                try await model.renameBranch(branch, to: destination, syncRemote: plan)
                Issue.record("Expected remote-only success")
            } catch BranchRenameRecoveryError.remoteOnly {}
            #expect(model.pendingBranchRename == branch && !model.isBusy)
            #expect(model.localBranches.contains { $0.shortName == local })
            #expect(model.remoteBranches.contains { $0.shortName == "studio/\(destination)" })
            #expect(!model.remoteBranches.contains { $0.shortName == "studio/\(upstream)" })
            let remote = try await repo.git("--git-dir=\(server)", "show-ref")
            #expect(remote.contains("\(plan.remoteTip) refs/heads/\(destination)"))
            try FileManager.default.removeItem(at: repo.root.appendingPathComponent(".git/config.lock"))
            await #expect(throws: BranchRenameRecoveryError.self) {
                try await model.renameBranch(branch, to: "retry")
            }
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(local)")
            #expect(try await repo.git("--git-dir=\(server)", "show-ref") == remote)
        }
    }

    @Test func missingOrPartialPorcelainReportsCannotAuthorizeRetry() {
        func refused(_ first: String, _ second: String? = nil) -> Bool {
            let lines = "!\t:refs/heads/old\t\(first)\n" + (second.map { "!\ttip:refs/heads/new\t\($0)\n" } ?? "")
            return GitService.confirmedRenameRefusal(.init(stdout: lines, stderr: "", exitCode: 1))
        }
        let failed = "[remote failure] (remote failed to report status)"
        let rejected = "[remote rejected] (atomic push failure)"
        #expect(!refused(failed, failed))
        #expect(!refused(rejected, failed))
        #expect(!refused(rejected))
        #expect(refused("[rejected] (stale info)", rejected))
    }

    @Test(arguments: [false, true], ["changed", "append", "prepend", "duplicate", "already-sent"])
    func lateURLChangesRejectFanoutAndProtectMixedOutcomes(linked: Bool, change: String) async throws {
        try await withUpstream(linked: linked) { repo, server, branch in
            let other = repo.home.appendingPathComponent("Other Demo.git").path
            try await repo.git("init", "--bare", "--template=", "-b", "main", other)
            let actual = try await repo.git("--git-dir=\(other)", "rev-parse", "--absolute-git-dir")
            try #require(WorktreePathHelper.canonicalPath(actual) == other)
            try #require(try await repo.git("--git-dir=\(other)", "remote").isEmpty)
            try await repo.git("remote", "add", "second", other)
            try #require(try await repo.git("remote", "get-url", "--push", "--all", "second") == other)
            try await repo.git("push", "--no-follow-tags", "second", "main", "refs/remotes/studio/\(upstream):refs/heads/\(upstream)")
            let before = try await repo.git("--git-dir=\(server)", "show-ref")
            try #require(try await repo.git("--git-dir=\(other)", "show-ref") == before)
            let plan = try #require(try await repo.plan(branch))
            // Simulate the push URL changing between the final config read and Git's transport setup.
            let urls: [String]
            switch change {
            case "changed": urls = [other]
            case "prepend": urls = [other, server]
            case "duplicate": urls = [server, server]
            default: urls = [server, other]
            }
            for url in urls { try await repo.git("config", "--add", "remote.studio.pushurl", url) }
            let configured = try await repo.git("remote", "get-url", "--push", "--all", "studio")
            try #require(configured == urls.joined(separator: "\n"))
            if change == "already-sent" {
                // Git already captured two URLs. Restore a single URL before the first
                // hook so it accepts the original push, then refuses the second.
                let receive = repo.root.appendingPathComponent("demo-receive")
                let script = #"""
                #!/bin/sh
                set -eu
                case "$1" in "$HOME/Demo Remote.git"|"$HOME/Other Demo.git") ;; *) exit 1 ;; esac
                git config --file "$HOME/main/.git/config" --replace-all remote.studio.pushurl "$HOME/Demo Remote.git"
                exec git receive-pack "$1"
                """#
                try Data(script.utf8).write(to: receive)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: receive.path)
                try await repo.git("config", "remote.studio.receivepack", "./demo-receive")
            }
            do {
                try await GitService.pushRemoteRename(at: repo.root.path, plan: plan, to: destination, runner: repo.runner)
                Issue.record("A change in the number of destinations must not be accepted")
            } catch GitService.RenameRemoteError.rejected {
                #expect(change != "already-sent")
            } catch BranchRenameRecoveryError.unknown {
                #expect(change == "already-sent")
            }
            let moved = before.replacingOccurrences(of: "refs/heads/" + upstream, with: "refs/heads/" + destination)
            #expect(try await repo.git("--git-dir=\(server)", "show-ref") == (change == "already-sent" ? moved : before))
            #expect(try await repo.git("--git-dir=\(other)", "show-ref") == before)
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(local)")
        }
    }

    @Test(arguments: [false, true])
    func otherWorktreeSharingAnUpstreamBlocksPreviewAndConfirmation(linked: Bool) async throws {
        try await withUpstream(linked: linked) { repo, server, branch in
            try await repo.git("config", "extensions.worktreeConfig", "true")
            let peer = Demo(home: repo.home, root: repo.home.appendingPathComponent(linked ? "main" : "linked"), runner: repo.runner)
            if !linked { try await repo.git("worktree", "add", "--", peer.root.path, "main") }
            let top = try await peer.git("rev-parse", "--show-toplevel")
            try #require(WorktreePathHelper.canonicalPath(top) == peer.root.path)
            try #require(try await peer.git("remote", "get-url", "--push", "--all", "studio") == server)
            try await peer.git("config", "--worktree", "branch.missing.remote", "studio")
            try await peer.git("config", "--worktree", "branch.missing.merge", "refs/heads/\(upstream)")
            try await peer.git("config", "--worktree", "branch.main.remote", "studio")
            try await peer.git("config", "--worktree", "branch.main.merge", "refs/heads/main")
            let plan = try #require(try await repo.plan(branch))
            let before = try await repo.git("--git-dir=\(server)", "show-ref")
            try await peer.git("config", "--worktree", "branch.main.merge", plan.oldRef)
            do {
                _ = try await repo.plan(branch)
                Issue.record("A shared upstream must be unavailable at preview")
            } catch GitService.RenameRemoteError.shared {}
            do {
                try await repo.rename(branch, to: destination, syncRemote: plan)
                Issue.record("A late shared upstream must invalidate the original plan")
            } catch GitService.RenameRemoteError.shared {}
            #expect(try await peer.git("rev-parse", "--symbolic-full-name", "@{upstream}") == "refs/remotes/studio/\(upstream)")
            #expect(try await repo.git("--git-dir=\(server)", "show-ref") == before)
            try await peer.git("config", "--worktree", "branch.main.merge", "refs/heads/main")
            try await repo.rename(branch, to: destination, syncRemote: plan)
            #expect(try await peer.git("rev-parse", "--symbolic-full-name", "@{upstream}") == "refs/remotes/studio/main")
        }
    }

    @Test(arguments: [false, true])
    func unicodeRenameRequiresExactBytesThroughGit(sync: Bool) async throws {
        try await withUpstream { repo, server, branch in
            let composed = "orchard/caf\u{e9}"
            let decomposed = "orchard/cafe\u{301}"
            let plan = sync ? try await repo.plan(branch) : nil
            if sync { try #require(plan != nil) }
            let before = try await repo.refs()
            let serverRefs = try await repo.git("--git-dir=\(server)", "show-ref")
            for (precompose, input) in [("false", composed), ("true", decomposed)] {
                try await repo.git("config", "core.precomposeUnicode", precompose)
                do {
                    try await repo.rename(branch, to: input, syncRemote: plan)
                    Issue.record("Git cannot retain this spelling with the selected precomposition setting")
                } catch GitService.BranchRenameError.nameEncoding {}
                #expect(try await repo.refs() == before)
                #expect(try await repo.git("--git-dir=\(server)", "show-ref") == serverRefs)
                #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(local)")
            }
            try await repo.rename(branch, to: composed, syncRemote: plan)
            let head = try await repo.git("symbolic-ref", "HEAD")
            #expect(head.utf8.elementsEqual("refs/heads/\(composed)".utf8))
            let expected = sync ? composed : upstream
            let actual = try await repo.git("rev-parse", "--symbolic-full-name", "@{upstream}")
            #expect(actual.utf8.elementsEqual("refs/remotes/studio/\(expected)".utf8))
            let expectedRefs = serverRefs.replacingOccurrences(of: "refs/heads/" + upstream, with: "refs/heads/" + expected)
            let after = try await repo.git("--git-dir=\(server)", "show-ref")
            #expect(after.utf8.elementsEqual(expectedRefs.utf8))
        }
    }

    @Test(arguments: [false, true], [false, true])
    func localPrecompositionOverridesTheOppositeGlobalSetting(linked: Bool, localMode: Bool) async throws {
        try await withDemo(globalPrecompose: !localMode) { demo in
            try await demo.git("branch", "topic")
            let repo = linked ? try await demo.linked(branch: "topic") : demo
            try await repo.git("config", "--local", "core.precomposeUnicode", String(localMode))
            try #require(try await repo.git("config", "--global", "--bool", "--get", "core.precomposeUnicode") == String(!localMode))
            try #require(try await repo.git("config", "--bool", "--get", "core.precomposeUnicode") == String(localMode))
            let composed = "orchard/caf\u{e9}", decomposed = "orchard/cafe\u{301}"
            let source = try await repo.branch(linked ? "topic" : "main")
            let before = try await repo.refs()
            do {
                try await repo.rename(source, to: localMode ? decomposed : composed)
                Issue.record("The effective repository setting cannot retain the requested bytes")
            } catch GitService.BranchRenameError.nameEncoding {}
            #expect(try await repo.refs() == before)
            #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/" + source.shortName)

            let supported = localMode ? composed : decomposed
            try await repo.rename(source, to: supported)
            let head = try await repo.git("symbolic-ref", "HEAD")
            #expect(head.utf8.elementsEqual("refs/heads/\(supported)".utf8))
            #expect(try await repo.git("rev-parse", "HEAD") == source.objectID)
        }
    }

    @Test(arguments: [false, true])
    func decomposedNamesRemainLocalUnlessAlreadyTrackedExactly(alreadyTracked: Bool) async throws {
        try await withUpstream { repo, server, _ in
            let name = "orchard/cafe\u{301}"
            try await repo.git("config", "core.precomposeUnicode", "false")
            try await repo.git("--git-dir=\(server)", "config", "core.precomposeUnicode", String(!alreadyTracked))
            if alreadyTracked {
                try await repo.git("push", "--no-follow-tags", "-u", "studio", "HEAD:refs/heads/\(name)")
            }
            let selected = try await repo.branch(local)
            let plan = try #require(try await repo.plan(selected))
            let original = try await repo.git("--git-dir=\(server)", "show-ref")
            let before = try await repo.refs()
            let expected = alreadyTracked ? name : upstream
            #expect(plan.oldName.utf8.elementsEqual(expected.utf8))
            // The decision must be local, before even ls-remote. No implicit retry or fallback.
            let offline = repo.home.appendingPathComponent("offline.git")
            try FileManager.default.moveItem(at: URL(fileURLWithPath: server), to: offline)
            if !alreadyTracked {
                do {
                    try await repo.rename(selected, to: name, syncRemote: plan)
                    Issue.record("A new remote name in decomposed form risks losing tracking")
                } catch GitService.RenameRemoteError.nameEncoding {}
                #expect(try await repo.refs() == before)
                #expect(try await repo.git("symbolic-ref", "HEAD") == "refs/heads/\(local)")
            }
            try await repo.rename(selected, to: name, syncRemote: alreadyTracked ? plan : nil)
            let head = try await repo.git("symbolic-ref", "HEAD")
            #expect(head.utf8.elementsEqual("refs/heads/\(name)".utf8))
            try FileManager.default.moveItem(at: offline, to: URL(fileURLWithPath: server))
            try #require(try await repo.git("remote", "get-url", "--all", "studio") == server)
            #expect(try await repo.git("--git-dir=\(server)", "show-ref") == original)
            try await repo.git("fetch", "--prune", "studio")
            try await repo.git("pack-refs", "--all")
            let tracked = try await repo.git("rev-parse", "--symbolic-full-name", "@{upstream}")
            #expect(tracked.utf8.elementsEqual("refs/remotes/studio/\(expected)".utf8))
            #expect(try await repo.git("rev-parse", "@{upstream}") == plan.remoteTip)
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

        func plan(_ branch: GitBranch) async throws -> BranchRenameRemotePlan? {
            try await GitService.branchRenameRemotePlan(at: root.path, for: branch, runner: runner)
        }

        func rename(_ branch: GitBranch, to newName: String, syncRemote: BranchRenameRemotePlan? = nil) async throws {
            try await GitService.renameBranch(at: root.path, branch: branch, to: newName, syncRemote: syncRemote, runner: runner)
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

    private func withDemo(globalPrecompose: Bool? = nil, _ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Rename Demo \(UUID())")
        let root = home.appendingPathComponent("main")
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let global = home.appendingPathComponent("demo.global").path
        let runner = GitRunner(environment: [
            "HOME": home.path, "TMPDIR": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": globalPrecompose == nil ? "/dev/null" : global, "GIT_ATTR_NOSYSTEM": "1",
            "GIT_ALLOW_PROTOCOL": "file", "GIT_SSH_COMMAND": "/usr/bin/false"
        ])
        let demo = Demo(home: home, root: root, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        try await demo.checkPath()
        if let globalPrecompose {
            try await demo.git("config", "--file", global, "core.precomposeUnicode", String(globalPrecompose))
        }
        try await demo.git("config", "user.name", "Demo")
        try await demo.git("config", "user.email", "demo@example.invalid")
        try Data("Initial\n".utf8).write(to: root.appendingPathComponent("note.txt"))
        try await demo.git("add", "--", "note.txt")
        try await demo.git("commit", "-m", "Demo")
        try await body(demo)
    }
}
