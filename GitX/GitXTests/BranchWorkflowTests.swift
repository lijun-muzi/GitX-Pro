import Foundation
import Testing
@testable import GitX

struct BranchWorkflowTests {
    private func branch(_ name: String, remote: Bool = false, current: Bool = false) -> GitBranch {
        GitBranch(name: name, shortName: name, isRemote: remote, isCurrent: current, upstream: nil,
                  ahead: 1, behind: 2, lastCommitHash: "", lastCommitSubject: "", lastCommitDate: nil)
    }

    @Test func treeKeepsFullNamesAndGroupsNonAdjacentSiblings() {
        let current = branch("feature/team/支付", current: true)
        let branches = [current, branch("develop"), branch("feature/other/支付"), branch("feature/team/api")]
        let parents = BranchTreeRow.ancestors(of: current.name)
        #expect(parents == ["feature", "feature/team"])
        let rows = BranchTreeRow.visibleRows(branches, expanded: Set(parents))
        #expect(rows.map(\.title) == ["feature", "team", "支付", "api", "other", "develop"])
        #expect(rows.map(\.depth) == [0, 1, 2, 2, 1, 0])
        #expect(rows[2].branch == current)
        #expect(BranchTreeRow.visibleRows(branches, expanded: ["feature/team"]).map(\.title) == ["feature", "develop"])
    }

    @Test func remoteTreeSeparatesRemotesAndDuplicateLeafNames() {
        let refs = ["origin/feature/account", "upstream/feature/account"].map { branch($0, remote: true) }
        let rows = BranchTreeRow.visibleRows(refs, expanded: ["origin", "origin/feature", "upstream", "upstream/feature"])
        #expect(rows.compactMap(\.branch) == refs)
        #expect(Set(rows.map(\.id)).count == 6)
    }

    private func demoRemoteBranch(at path: String, name: String = "hotfix/team/Demo-42") async throws -> GitBranch {
        let git = GitRunner.shared
        let remote = path + "/.git/demo.git"
        try await git.run(args: ["init", "--bare", remote], in: path)
        try await git.run(args: ["remote", "add", "demo", remote], in: path)
        let url = try await git.run(args: ["remote", "get-url", "demo"], in: path)
        try #require(url.stdout == remote + "\n")
        try await git.run(args: ["push", "demo", "HEAD:refs/heads/\(name)"], in: path)
        let branches = try await GitService.branches(at: path)
        let results = RefDrawerResults(query: name, branches: branches, worktrees: [], stashes: [], tags: [])
        return try #require(results.remote.first { $0.name == "demo/\(name)" })
    }

    @MainActor private func demoWorkspace(at path: String) -> (AppStore, RepositoryWorkspaceModel) {
        let storeURL = URL(fileURLWithPath: path).appendingPathComponent(".git/demo-store")
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: storeURL))
        let repo = SavedRepository(name: "Demo", path: path)
        return (store, RepositoryWorkspaceModel(repository: repo, appStore: store))
    }

    @Test(arguments: [false, true]) @MainActor
    func remoteCheckoutFromSearchAttachesHEADAndTracksSelectedBranch(alreadyDetached: Bool) async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let target = try await demoRemoteBranch(at: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "main only"], in: path)
            if alreadyDetached {
                try await git.run(args: ["switch", "--detach", target.name], in: path)
            }
            let (store, model) = demoWorkspace(at: path)

            await model.checkoutBranch(target)

            #expect(model.errorMessage == nil)
            #expect(store.toast?.isError == false)
            #expect(store.toast?.message == L10n.t("已切换至本地分支 hotfix/team/Demo-42", "Switched to local branch hotfix/team/Demo-42"))
            #expect(!model.statusSummary.isDetachedHead)
            #expect(model.statusSummary.currentBranch == "hotfix/team/Demo-42")
            #expect(model.statusSummary.upstream == target.name)
            #expect(model.branches.first(where: \.isCurrent)?.name == "hotfix/team/Demo-42")
            #expect(try await git.run(args: ["symbolic-ref", "HEAD"], in: path).stdout == "refs/heads/hotfix/team/Demo-42\n")
            #expect(try await git.run(args: ["rev-parse", "--symbolic-full-name", "@{u}"], in: path).stdout == "refs/remotes/\(target.name)\n")
            #expect(try await git.run(args: ["rev-list", "--count", "HEAD...\(target.name)"], in: path).stdout == "0\n")
        }
    }

    @Test @MainActor func remoteCheckoutReattachesFromExplicitCommitWithoutLosingLocalCommits() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let target = try await demoRemoteBranch(at: path, name: "topic")
            let (store, model) = demoWorkspace(at: path)
            try await git.run(args: ["switch", "--track", target.name], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "unpushed"], in: path)
            let tip = try await git.run(args: ["rev-parse", "HEAD"], in: path).stdout

            await model.checkoutCommit(target.lastCommitHash)
            #expect(model.statusSummary.isDetachedHead)
            await model.checkoutBranch(target)
            #expect(store.toast?.isError == false)
            #expect(model.statusSummary.currentBranch == "topic")
            #expect(model.statusSummary.upstream == target.name)
            #expect(try await git.run(args: ["rev-parse", "HEAD"], in: path).stdout == tip)
            let main = try #require(model.branches.first { $0.name == "main" })
            await model.checkoutBranch(main)
            #expect(model.statusSummary.currentBranch == "main")
        }
    }

    @Test func remoteCheckoutUsesExactUpstreamEvenWhenRefNamesCollide() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let target = try await demoRemoteBranch(at: path, name: "topic")
            try await git.run(args: ["branch", "--track", "local/alias", target.name], in: path)
            try await git.run(args: ["branch", target.name], in: path)
            let branches = try await GitService.branches(at: path)
            let remote = try #require(branches.first { $0.isRemote })
            try await GitService.checkoutBranch(at: path, branch: remote)
            #expect(try await git.run(args: ["symbolic-ref", "HEAD"], in: path).stdout == "refs/heads/local/alias\n")

            try await git.run(args: ["switch", "main"], in: path)
            try await git.run(args: ["update-ref", "-d", "refs/remotes/\(target.name)"], in: path)
            await #expect(throws: GitService.BranchCheckoutError.self) { try await GitService.checkoutBranch(at: path, branch: remote) }
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "main\n")
        }
    }

    @Test @MainActor func sheetFailureOnlyAppearsInsideTheSheet() async throws {
        try await withRepository { path in
            let (store, model) = demoWorkspace(at: path)
            let details = "Demo failure\nFirst hint\nSecond hint\nLast line"
            var sheetError: String?
            await model.performAction("Demo", onFailure: { sheetError = $0 }) {
                throw GitError.commandFailed(args: ["demo"], exitCode: 1, stderr: details)
            }
            #expect(sheetError == details)
            #expect(model.errorMessage == nil)
            #expect(store.toast == nil)
        }
    }

    @Test @MainActor func remoteCheckoutRejectsWrongUpstreamAndOccupiedWorktree() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let target = try await demoRemoteBranch(at: path, name: "topic")
            let (store, model) = demoWorkspace(at: path)
            try await git.run(args: ["remote", "add", "other", path + "/.git/demo.git"], in: path)
            try await git.run(args: ["update-ref", "refs/remotes/other/topic", "HEAD"], in: path)
            try await git.run(args: ["branch", "--track", "topic", "other/topic"], in: path)
            await model.checkoutBranch(target)
            #expect(model.errorMessage != nil)
            #expect(store.toast == nil)
            #expect(model.statusSummary.currentBranch == "main")
            #expect(try await git.run(args: ["rev-parse", "--symbolic-full-name", "topic@{u}"], in: path).stdout == "refs/remotes/other/topic\n")

            try await git.run(args: ["branch", "--set-upstream-to", target.name, "topic"], in: path)
            try await git.run(args: ["worktree", "add", ".git/occupied", "topic"], in: path)
            await model.checkoutBranch(target)
            #expect(model.errorMessage != nil)
            #expect(store.toast == nil)
            #expect(model.statusSummary.currentBranch == "main")
            #expect(try await git.run(args: ["symbolic-ref", "HEAD"], in: path).stdout == "refs/heads/main\n")
        }
    }

    @Test func remoteCheckoutDoesNotGuessBetweenAliasesOrRepurposeAnUntrackedBranch() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let target = try await demoRemoteBranch(at: path, name: "topic")
            try await git.run(args: ["branch", "--no-track", "topic"], in: path)
            await #expect(throws: GitService.BranchCheckoutError.self) { try await GitService.checkoutBranch(at: path, branch: target) }
            for name in ["alias-a", "alias-b"] {
                try await git.run(args: ["branch", "--track", name, target.name], in: path)
            }
            await #expect(throws: GitService.BranchCheckoutError.self) { try await GitService.checkoutBranch(at: path, branch: target) }
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "main\n")
            #expect(try await git.run(args: ["for-each-ref", "--format=%(upstream)", "refs/heads/topic"], in: path).stdout == "\n")

            try await git.run(args: ["branch", "--set-upstream-to", target.name, "topic"], in: path)
            try await GitService.checkoutBranch(at: path, branch: target)
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "topic\n")
        }
    }

    @Test @MainActor func remoteCheckoutChecksHEADBeforeShowingSuccess() async throws {
        try await withRepository { path in
            let target = try await demoRemoteBranch(at: path, name: "topic")
            let (store, model) = demoWorkspace(at: path)
            // Simulate a successful switch followed by a hook detaching HEAD at the same commit.
            let hooks = URL(fileURLWithPath: path).appendingPathComponent(".git/hooks")
            try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
            let hook = hooks.appendingPathComponent("post-checkout")
            try "#!/bin/sh\ngit update-ref --no-deref HEAD \"$2\"\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)

            await model.checkoutBranch(target)
            #expect(model.statusSummary.isDetachedHead)
            #expect(model.errorMessage != nil)
            #expect(store.toast == nil)
        }
    }

    @Test func remoteCheckoutConflictKeepsLocalEditsAndCreatesNoBranch() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let file = URL(fileURLWithPath: path).appendingPathComponent("demo.txt")
            try "remote".write(to: file, atomically: true, encoding: .utf8)
            try await git.run(args: ["add", "demo.txt"], in: path)
            try await git.run(args: ["commit", "-m", "remote content"], in: path)
            let target = try await demoRemoteBranch(at: path, name: "topic")
            try "main".write(to: file, atomically: true, encoding: .utf8)
            try await git.run(args: ["commit", "-am", "main content"], in: path)
            try "unsaved work".write(to: file, atomically: true, encoding: .utf8)
            await #expect(throws: GitError.self) { try await GitService.checkoutBranch(at: path, branch: target) }
            #expect(try String(contentsOf: file, encoding: .utf8) == "unsaved work")
            #expect(try await git.run(args: ["branch", "--list", "topic"], in: path).stdout.isEmpty)
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "main\n")
        }
    }

    @Test func drawerRespectsAvailableSpace() {
        #expect(WorkspaceLayoutMetrics.clampedRefDrawerWidth(90, workspaceWidth: 1100) == 172)
        #expect(WorkspaceLayoutMetrics.clampedRefDrawerWidth(510, workspaceWidth: 1100) == 510)
        let narrow = WorkspaceLayoutMetrics.clampedRefDrawerWidth(510, workspaceWidth: 720)
        #expect(720 - narrow - WorkspaceLayoutMetrics.refDrawerLeadingPadding >= 461)
    }

    @Test func flowDetectsSavedBaseBranchesInsteadOfDefaults() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let defaults = GitFlowConfiguration(production: "main")
            try await git.run(args: ["branch", "develop"], in: path)
            #expect(try await !GitService.gitFlowState(at: path, defaults: defaults).initialized)
            try await git.run(args: ["config", "gitflow.prefix.feature", "team/"], in: path)
            try await git.run(args: ["config", "gitflow.branch.master", "main"], in: path)
            #expect(try await !GitService.gitFlowState(at: path, defaults: defaults).initialized)
            try await git.run(args: ["config", "gitflow.branch.develop", "develop"], in: path)
            let loaded = try await GitService.gitFlowState(at: path, defaults: .init())
            #expect(loaded.initialized)
            #expect(loaded.config.feature == "team/")
            #expect(GitFlowBranch("feature/a", config: loaded.config) == nil)
            #expect(GitFlowBranch("team/支付", config: loaded.config)?.targets == ["develop"])
        }
    }

    @Test(arguments: GitFlowKind.allCases)
    func flowStartsAndFinishesSelectedLocalBranch(kind: GitFlowKind) async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let config = GitFlowConfiguration(production: "main", development: "dev", feature: "topic/", release: "rel/", hotfix: "fix/", versionTag: "v")
            try await GitService.initializeGitFlow(at: path, config: config)
            try await git.run(args: ["switch", "dev"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "dev only"], in: path)
            let name = kind.prefix(in: config) + "team/1.0"
            try await GitService.startGitFlow(at: path, config: config, kind: kind, name: name)
            let base = kind == .hotfix ? "main" : "dev"
            #expect(try await git.run(args: ["rev-list", "--count", "HEAD...\(base)"], in: path).stdout == "0\n")
            try await git.run(args: ["commit", "--allow-empty", "-m", "feature work"], in: path)
            let source = try await git.run(args: ["rev-parse", "HEAD"], in: path).stdout
            try await git.run(args: ["switch", "main"], in: path)
            try await GitService.finishGitFlow(at: path, config: config, name: name, tagMessage: "Ship it", deleteBranch: true, pushTo: nil)
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "dev\n")
            #expect(try await git.run(args: ["rev-parse", "dev^2"], in: path).stdout == source)
            #expect(try await git.run(args: ["branch", "--list", name], in: path).stdout.isEmpty)
            if kind == .feature {
                #expect(try await git.run(args: ["tag"], in: path).stdout.isEmpty)
                #expect(try await git.run(args: ["rev-list", "--count", "main"], in: path).stdout == "1\n")
            } else {
                #expect(try await git.run(args: ["rev-parse", "main^2"], in: path).stdout == source)
                #expect(try await git.run(args: ["rev-list", "--count", "main...vteam/1.0"], in: path).stdout == "0\n")
                #expect(try await git.run(args: ["tag", "--format=%(subject)"], in: path).stdout == "Ship it\n")
            }
        }
    }

    @Test func flowPushesOnlyChosenRefsToLocalBareRemote() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let config = GitFlowConfiguration(production: "main")
            try await GitService.initializeGitFlow(at: path, config: config)
            try await git.run(args: ["init", "--bare", ".git/test.git"], in: path)
            try await git.run(args: ["remote", "add", "test", ".git/test.git"], in: path)
            try await git.run(args: ["tag", "-a", "unrelated", "-m", "unrelated"], in: path)
            try await git.run(args: ["config", "push.followTags", "true"], in: path)
            try await GitService.startGitFlow(at: path, config: config, kind: .release, name: "release/2")
            try await git.run(args: ["commit", "--allow-empty", "-m", "release"], in: path)
            try await GitService.finishGitFlow(at: path, config: config, name: "release/2", tagMessage: "", deleteBranch: false, pushTo: "test")
            let refs = try await git.run(args: ["--git-dir=.git/test.git", "for-each-ref", "--format=%(refname)"], in: path)
            #expect(refs.stdout == "refs/heads/develop\nrefs/heads/main\nrefs/tags/2\n")
            #expect(try await git.run(args: ["branch", "--list", "release/2"], in: path).stdout.contains("release/2"))
        }
    }

    @Test func flowGuardsDirtyWorktreeOccupiedBranchAndTagCollision() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let config = GitFlowConfiguration(production: "main")
            try await GitService.initializeGitFlow(at: path, config: config)
            let name = "hotfix/2"
            try await GitService.startGitFlow(at: path, config: config, kind: .hotfix, name: name)
            try await git.run(args: ["commit", "--allow-empty", "-m", "fix"], in: path)
            func finish(_ message: String? = nil) async throws {
                try await GitService.finishGitFlow(at: path, config: config, name: name, tagMessage: message, deleteBranch: true, pushTo: nil)
            }
            let dirty = URL(fileURLWithPath: path).appendingPathComponent("change.txt")
            try "keep".write(to: dirty, atomically: true, encoding: .utf8)
            await #expect(throws: GitFlowError.self) { try await finish() }
            #expect(try String(contentsOf: dirty, encoding: .utf8) == "keep")
            try FileManager.default.removeItem(at: dirty)
            try await git.run(args: ["tag", "2"], in: path)
            await #expect(throws: GitFlowError.self) { try await finish("tag") }
            try await git.run(args: ["worktree", "add", ".git/occupied", "develop"], in: path)
            await #expect(throws: GitFlowError.self) { try await finish() }
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "hotfix/2\n")
            #expect(try await git.run(args: ["rev-list", "--count", "main"], in: path).stdout == "1\n")
            try await git.run(args: ["worktree", "remove", ".git/occupied"], in: path)
            try await finish()
            #expect(try await git.run(args: ["rev-list", "--count", "2"], in: path).stdout == "2\n")
        }
    }

    @Test func flowConflictStopsBeforeTagPushAndDelete() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let config = GitFlowConfiguration(production: "main")
            try await GitService.initializeGitFlow(at: path, config: config)
            try await git.run(args: ["init", "--bare", ".git/verify.git"], in: path)
            try await git.run(args: ["remote", "add", "test", ".git/verify.git"], in: path)
            func commit(_ text: String) async throws {
                try text.write(to: URL(fileURLWithPath: path).appendingPathComponent("value"), atomically: true, encoding: .utf8)
                try await git.run(args: ["add", "value"], in: path)
                try await git.run(args: ["commit", "-m", text], in: path)
            }
            try await git.run(args: ["switch", "develop"], in: path)
            try await commit("development")
            try await GitService.startGitFlow(at: path, config: config, kind: .hotfix, name: "hotfix/1")
            try await commit("production fix")
            await #expect(throws: GitFlowError.self) {
                try await GitService.finishGitFlow(at: path, config: config, name: "hotfix/1", tagMessage: "", deleteBranch: true, pushTo: "test")
            }
            #expect(GitService.operationInProgress(at: path) != nil)
            #expect(try await git.run(args: ["branch", "--show-current"], in: path).stdout == "develop\n")
            #expect(try await git.run(args: ["branch", "--list", "hotfix/1"], in: path).stdout.contains("hotfix/1"))
            #expect(try await git.run(args: ["tag"], in: path).stdout.isEmpty)
            #expect(try await git.run(args: ["--git-dir=.git/verify.git", "for-each-ref"], in: path).stdout.isEmpty)
        }
    }

    @Test func flowKeepsSourceAfterRejectedPushAndRejectsStaleConfiguration() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let config = GitFlowConfiguration(production: "main")
            try await GitService.initializeGitFlow(at: path, config: config)
            try await git.run(args: ["remote", "add", "missing", ".git/no-remote.git"], in: path)
            let name = "feature/login"
            try await GitService.startGitFlow(at: path, config: config, kind: .feature, name: name)
            try await git.run(args: ["commit", "--allow-empty", "-m", "change"], in: path)
            await #expect(throws: GitFlowError.self) {
                try await GitService.finishGitFlow(at: path, config: config, name: name, tagMessage: nil, deleteBranch: true, pushTo: "missing")
            }
            #expect(try await git.run(args: ["rev-parse", "develop^2", name], in: path).stdout.split(separator: "\n").count == 2)
            try await git.run(args: ["config", "gitflow.branch.develop", "different"], in: path)
            await #expect(throws: GitFlowError.self) {
                try await GitService.finishGitFlow(at: path, config: config, name: name, tagMessage: nil, deleteBranch: true, pushTo: nil)
            }
            #expect(try await git.run(args: ["branch", "--list", name], in: path).stdout.contains(name))
        }
    }

    @Test func flowCreatesMissingBranchesAndPreservesExistingTipsAndWorktree() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let defaults = GitFlowConfiguration.defaults(for: try await GitService.branches(at: path))
            #expect(defaults.production == "main")
            try await git.run(args: ["config", "gitflow.prefix.support", "maintenance/"], in: path)
            try await git.run(args: ["checkout", "-b", "feature/in-progress"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "work"], in: path)
            let file = URL(fileURLWithPath: path).appendingPathComponent("dirty.txt")
            try "pending".write(to: file, atomically: true, encoding: .utf8)
            let config = try await GitService.gitFlowConfiguration(at: path, defaults: defaults)
            #expect(config.support == "maintenance/")
            try await GitService.initializeGitFlow(at: path, config: config)
            let tag = try await git.run(args: ["config", "--local", "--get", "gitflow.prefix.versiontag"], in: path)
            #expect(tag.stdout == "\n")
            let base = try await git.run(args: ["rev-parse", "main"], in: path)
            let dev = try await git.run(args: ["rev-parse", "develop"], in: path)
            #expect(base.stdout == dev.stdout)
            let current = try await git.run(args: ["branch", "--show-current"], in: path)
            #expect(current.stdout == "feature/in-progress\n")
            #expect(try String(contentsOf: file, encoding: .utf8) == "pending")

            try await git.run(args: ["branch", "-f", "develop", "HEAD"], in: path)
            var custom = config
            custom.feature = "work/team/"
            custom.versionTag = "v"
            try await GitService.initializeGitFlow(at: path, config: custom)
            let saved = try await GitService.gitFlowConfiguration(at: path, defaults: .init())
            #expect(saved == custom)
            let updated = try await git.run(args: ["rev-parse", "develop"], in: path)
            #expect(updated.stdout != base.stdout)
        }
    }

    @Test func flowUsesFetchedRemoteTipAndCreatesCustomProductionBranch() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            try await git.run(args: ["update-ref", "refs/remotes/origin/integration", "HEAD"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "newer"], in: path)
            let config = GitFlowConfiguration(production: "prod", development: "integration")
            try await GitService.initializeGitFlow(at: path, config: config)
            let tips = try await git.run(args: ["rev-parse", "prod", "HEAD", "integration", "HEAD~1"], in: path)
            let hashes = tips.stdout.split(separator: "\n")
            #expect(hashes[0] == hashes[1])
            #expect(hashes[2] == hashes[3])
        }
    }

    @Test func flowRejectsBadInputAndRefConflictsWithoutPartialWrites() async throws {
        try await withRepository { path in
            let file = URL(fileURLWithPath: path).appendingPathComponent(".git/config")
            let original = try Data(contentsOf: file)
            for config in [
                GitFlowConfiguration(production: "same", development: "same"),
                GitFlowConfiguration(development: "bad..ref"),
                GitFlowConfiguration(feature: "bad space/"),
                GitFlowConfiguration(versionTag: "?"),
                GitFlowConfiguration(production: "prod", development: "main/conflict")
            ] {
                await #expect(throws: (any Error).self) {
                    try await GitService.initializeGitFlow(at: path, config: config)
                }
                #expect(try Data(contentsOf: file) == original)
                #expect(!FileManager.default.fileExists(atPath: file.path + ".lock"))
                let branches = try await GitService.branches(at: path)
                #expect(branches.map(\.name) == ["main"])
            }
        }
    }

    @Test func flowRespectsExistingConfigLock() async throws {
        try await withRepository { path in
            let lock = URL(fileURLWithPath: path).appendingPathComponent(".git/config.lock")
            try "another writer".write(to: lock, atomically: true, encoding: .utf8)
            await #expect(throws: (any Error).self) {
                try await GitService.initializeGitFlow(at: path, config: .init(production: "main"))
            }
            #expect(try String(contentsOf: lock, encoding: .utf8) == "another writer")
            let branches = try await GitService.branches(at: path)
            #expect(branches.map(\.name) == ["main"])
        }
    }

    @Test func linkedWorktreeUsesSharedFlowConfig() async throws {
        try await withRepository { path in
            let linked = URL(fileURLWithPath: path).appendingPathComponent("linked").path
            try await GitRunner.shared.run(args: ["worktree", "add", "--detach", linked], in: path)
            let config = GitFlowConfiguration(production: "main", development: "dev", versionTag: "r")
            try await GitService.initializeGitFlow(at: linked, config: config)
            let saved = try await GitService.gitFlowConfiguration(at: path, defaults: .init())
            #expect(saved == config)
        }
    }

    @Test func refFilterSearchesAllKindsWithoutClippingOrChangingActionTargets() {
        let branches = [branch("main"), branch("feature/TEAM/支付"), branch("origin/team/支付", remote: true)]
        let worktree = GitWorktree(path: "/tmp/checkout", headHash: "def", branch: "team/work",
                                   isMain: false, isCurrent: false, isDetached: false, isBare: false,
                                   isLocked: false, lockReason: nil, isPrunable: false, prunableReason: nil)
        func tag(_ name: String) -> GitTag {
            GitTag(fullRef: "refs/tags/\(name)", objectID: String(repeating: "a", count: 40),
                   targetHash: "aaaaaaa", message: "", date: nil)
        }
        let tags = (1...40).map { tag("v\($0)") } + [tag("Team/v1")]
        let stash = GitStash(index: 1, ref: "stash@{1}", message: "On team/test: pending", date: nil)
        func filtered(_ query: String) -> RefDrawerResults {
            RefDrawerResults(query: query, branches: branches, worktrees: [worktree], stashes: [stash], tags: tags)
        }
        let results = filtered(" team ")
        #expect(results.local == [branches[1]])
        #expect(results.remote == [branches[2]])
        #expect(results.worktrees == [worktree])
        #expect(results.stashes == [stash])
        #expect(results.tags.map(\.name) == ["Team/v1"])
        #expect(filtered("missing").isEmpty)
        #expect(filtered("").tags.count == 41)
        #expect(filtered("checkout").worktrees == [worktree])
    }

    @Test func historyMatchesDecorationsHashesMessagesPeopleAndDatesAcrossPages() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            try await git.run(args: ["tag", "unique-tag"], in: path)
            try await git.run(args: ["update-ref", "refs/remotes/origin/topic/支付", "HEAD"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "bug [v2]", "-m", "second line"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "latest"], in: path)
            let log = try await GitService.commitLog(at: path)
            func page(_ query: HistorySearch, _ offset: Int = 0) async throws -> GitService.HistoryPage {
                try await GitService.historyPage(at: path, allBranches: true, includeRemotes: true,
                                                 topoOrder: true, search: query, limit: 1, offset: offset)
            }
            for query in [HistorySearch(message: "initial"), .init(ref: "origin/topic/支付"),
                          .init(ref: "UNIQUE-tag"), .init(hash: String(log[2].hash.prefix(12)))] {
                let result = try await page(query)
                #expect(result.commits == [log[2]])
                #expect(result.nextOffset == nil)
            }
            for query in [HistorySearch(message: "second LINE"), .init(message: "[v2]"), .init(hash: log[1].hash)] {
                let result = try await page(query)
                #expect(result.commits == [log[1]])
            }
            for query in [HistorySearch(ref: "main"), .init(author: "Tester"), .init(email: " @EXAMPLE.com ")] {
                let result = try await page(query)
                #expect(result.commits.first == log[0])
            }
            let first = try await page(.init(author: "Tester"))
            let second = try await page(.init(author: "Tester"), try #require(first.nextOffset))
            let third = try await page(.init(author: "Tester"), try #require(second.nextOffset))
            #expect(first.commits + second.commits + third.commits == log)
            #expect(third.nextOffset == nil)
            #expect(log[2].descriptionHelp.contains("unique-tag"))
            #expect(log[2].descriptionHelp.contains("origin/topic/支付"))
            #expect(log[1].descriptionHelp.contains("second line"))
            #expect(CommitGraphLayout.build(commits: [log[0], log[2]], filtered: true).allSatisfy { $0.lane == 0 })
        }
    }

    @Test func historyFiltersNamesAndEmailsIndependentlyAcrossPages() async throws {
        try await withRepository { path in
            for (author, subject) in [("Morgan <shared@example.org>", "first"),
                                      ("Morgan <other@example.org>", "same name"),
                                      ("Riley <shared@example.org>", "same email"),
                                      ("Morgan <shared@example.org>", "last")] {
                try await GitRunner.shared.run(args: ["commit", "--allow-empty", "--author", author, "-m", subject], in: path)
            }
            func page(_ query: HistorySearch, limit: Int = 10, offset: Int = 0) async throws -> GitService.HistoryPage {
                try await GitService.historyPage(at: path, allBranches: true, includeRemotes: true,
                                                 topoOrder: true, search: query, limit: limit, offset: offset)
            }
            let byName = try await page(.init(author: " mORG "))
            let byEmail = try await page(.init(email: " SHARED@ "))
            #expect(byName.commits.map(\.subject) == ["last", "same name", "first"])
            #expect(byEmail.commits.map(\.subject) == ["last", "same email", "first"])
            let both = HistorySearch(author: "morgan", email: "shared@")
            let first = try await page(both, limit: 1)
            let second = try await page(both, limit: 1, offset: try #require(first.nextOffset))
            #expect(first.commits.map(\.subject) == ["last"])
            #expect(second.commits.map(\.subject) == ["first"])
            #expect(second.nextOffset == nil)
        }
    }

    @Test func historyUsesIndependentFieldsAndRequiresAllConditions() {
        let commit = GitCommit(hash: "1abc239be9", shortHash: "1abc239", parents: [],
                               authorName: "李俊", authorEmail: "dev@example.org",
                               authorDate: Date(timeIntervalSince1970: 1_700_000_000),
                               subject: "支付计划改动", body: "adjust currency",
                               refs: [GitRef(kind: .remoteBranch, name: "origin/topic/支付")])
        for term in ["李俊", "dev@example.org", "1abc239", "origin/topic", DateDisplay.historyString(from: commit.authorDate)] {
            #expect(!HistorySearch(message: term).matches(commit))
        }
        #expect(HistorySearch(message: "CURRENCY").matches(commit))
        #expect(!HistorySearch(email: "@EXAMPLE").normalized.isEmpty)
        #expect(HistorySearch(email: "@EXAMPLE").matches(commit))
        #expect(!HistorySearch(author: "@EXAMPLE").matches(commit))
        #expect(!HistorySearch(email: "李俊").matches(commit))
        #expect(!HistorySearch(author: "支付").matches(commit))
        #expect(!HistorySearch(hash: "李俊").matches(commit))
        #expect(!HistorySearch(ref: "计划").matches(commit))
        var query = HistorySearch(message: " 支付计划改动 ", author: " 李俊 ", email: " DEV@EXAMPLE ",
                                  hash: " 1ABC239 ", ref: " topic ", dates: .recent(1, today: commit.authorDate))
        #expect(query.normalized.matches(commit))
        query.email = "other"
        #expect(!query.normalized.matches(commit))
        query.email = "dev"
        query.author = "李四"
        #expect(!query.normalized.matches(commit))
        query.author = ""
        query.hash = "xxxx"
        #expect(!query.normalized.matches(commit))
        query.hash = ""
        query.ref = "missing"
        #expect(!query.normalized.matches(commit))
        #expect(HistorySearch(message: " ", author: "\n", email: " \t ", hash: " ", ref: "\t").normalized.isEmpty)
    }

    @Test func historyAlwaysShowsLocalCalendarTimeToTheSecond() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 16, minute: 0, second: 0)))
        #expect(DateDisplay.historyString(from: date) == "2026-12-28 16:00:00")
        #expect(DateDisplay.historyString(from: date.addingTimeInterval(7)) == "2026-12-28 16:00:07")
        #expect(HistoryColumns(viewport: 480, lanes: 3, overrides: ["date": 68])[.date] >= 144)
    }

    @Test func dateRangeIncludesBothDaysAndRespectsDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let first = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let next = try #require(calendar.date(byAdding: .day, value: 1, to: first))
        let range = HistoryDateRange.recent(1, today: first.addingTimeInterval(3600), calendar: calendar)
        #expect(next.timeIntervalSince(first) == 23 * 3600)
        #expect(!range.contains(first.addingTimeInterval(-1)))
        #expect(range.contains(first))
        #expect(range.contains(next.addingTimeInterval(-0.1)))
        #expect(!range.contains(next))
        let week = HistoryDateRange.recent(7, today: next, calendar: calendar)
        #expect(calendar.dateComponents([.day], from: week.start, to: week.end).day == 6)
        #expect(week.contains(next))
    }

    @Test func dateOnlyAndCombinedFiltersUseAuthorDateAcrossPages() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            for (day, title) in [(1, "excluded"), (2, "first"), (3, "unrelated"), (4, "last"), (5, "excluded")] {
                let stamp = "2021-02-0\(day)T12:00:00+0000"
                let author = title == "last" ? "Needle <n@example.com>" : "Tester <t@example.com>"
                let message = ["excluded", "first"].contains(title) ? "needle \(title)" : title
                try await git.run(args: ["commit", "--allow-empty", "--author", author, "--date", stamp, "-m", message], in: path)
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
            let first = try #require(calendar.date(from: DateComponents(year: 2021, month: 2, day: 2)))
            let last = try #require(calendar.date(byAdding: .day, value: 2, to: first))
            let days = HistoryDateRange(from: first, through: last, calendar: calendar)
            func page(_ search: HistorySearch, limit: Int = 10, offset: Int = 0) async throws -> GitService.HistoryPage {
                try await GitService.historyPage(at: path, allBranches: true, includeRemotes: true,
                                                 topoOrder: true, search: search, limit: limit, offset: offset)
            }

            var query = HistorySearch(dates: days)
            let byDate = try await page(query)
            #expect(byDate.commits.map(\.subject) == ["last", "unrelated", "needle first"])
            query.message = " needle "
            let byMessage = try await page(query)
            #expect(byMessage.commits.map(\.subject) == ["needle first"])
            query.author = "Needle"
            let none = try await page(query)
            #expect(none.commits.isEmpty)
            query.author = "Tester"
            query.message = ""
            let a = try await page(query, limit: 1)
            let b = try await page(query, limit: 1, offset: try #require(a.nextOffset))
            #expect((a.commits + b.commits).map(\.subject) == ["unrelated", "needle first"])
            #expect(b.nextOffset == nil)
            query.message = "needle"
            query.hash = b.commits[0].shortHash
            let match = try await page(query)
            #expect(match.commits == b.commits)
            query.hash = ""
            query.dates = nil
            let outside = try await page(query)
            #expect(outside.commits.count == 3)
        }
    }

    @Test func denseHistoryPreservesSpacingAndMakesEveryLaneReachable() {
        for lanes in [2, 8, 104, 400] {
            for width: CGFloat in [58, 230, 4096] {
                let columns = HistoryColumns(viewport: 900, lanes: lanes, overrides: ["graph": width])
                #expect(columns[.graph] == width)
                #expect(columns.laneSpacing >= 14)
                #expect(columns.graphPan(for: -10) == 0)
                let end = columns.graphPan(for: columns.scrollWidth - 900)
                #expect(end == columns.graphOverflow)
                #expect(columns.laneX(lanes - 1, pan: end) <= columns.canvasWidth - 5.99)
                for lane in 0..<lanes {
                    let pan = columns.centeredPan(for: lane)
                    #expect(columns.laneX(lane, pan: pan) >= 5.99)
                    #expect(columns.laneX(lane, pan: pan) <= columns.canvasWidth - 5.99)
                }
            }
        }
        let dense = HistoryColumns(viewport: 900, lanes: 104, overrides: [:])
        #expect(dense[.graph] <= 300)
        #expect(dense[.description] >= 220)
        #expect(dense.graphOverflow > 0)
        let sparse = HistoryColumns(viewport: 900, lanes: 3, overrides: [:])
        #expect(sparse.graphOverflow == 0)
        #expect(sparse.scrollWidth == 900)
    }

    @Test func historyEmailFollowsAuthorAndRespectsSavedColumnWidths() {
        #expect(HistoryColumns.Column.allCases == [.graph, .description, .commit, .author, .email, .date])
        let legacy: [String: CGFloat] = ["author": 116, "date": 168]
        let restored = HistoryColumns(viewport: 960, lanes: 3, overrides: legacy)
        #expect(restored[.author] == 116)
        #expect(restored[.email] == 180)
        #expect(restored[.date] == 168)
        let compact = HistoryColumns(viewport: 820, lanes: 8, overrides: [:])
        #expect(compact[.email] >= 120)
        #expect(compact[.description] >= 220)
        #expect(compact.total == 820)
        let narrow = HistoryColumns(viewport: 544, lanes: 3, overrides: [:])
        #expect(narrow.total - narrow[.date] <= 544)
        #expect(narrow.scrollWidth == narrow.total)
        for width in 632...1000 {
            let columns = HistoryColumns(viewport: CGFloat(width), lanes: 3, overrides: [:])
            #expect(columns.total == CGFloat(width))
            #expect(columns[.date] == 154)
        }
        let dense = HistoryColumns(viewport: 820, lanes: 40, overrides: [:])
        #expect(dense.total == 820)
        #expect(dense.graphOverflow > 0)
    }

    @Test func resizingExtendsTableWithoutTakingWidthFromOtherColumns() {
        let original = HistoryColumns(viewport: 820, lanes: 8, overrides: [:])
        #expect(original.total == 820)
        for column in HistoryColumns.Column.allCases {
            let changed = HistoryColumns(viewport: 820, lanes: 8, overrides: [column.rawValue: original[column] + 80])
            #expect(changed.total == 900)
            #expect(changed[column] == original[column] + 80)
        }
        #expect(HistoryColumns(viewport: 460, lanes: 18, overrides: [:]).total > 460)
        for width in 680...1024 {
            let delta = WorkspaceLayoutMetrics.refDrawerWidth(for: CGFloat(width + 1))
                - WorkspaceLayoutMetrics.refDrawerWidth(for: CGFloat(width))
            #expect(delta >= 0 && delta <= 1)
        }
    }

    private func withRepository(_ body: (String) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GitX Flow \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitRunner.shared
        try await git.run(args: ["init", "-b", "main"], in: root.path)
        try await git.run(args: ["config", "user.name", "Tester"], in: root.path)
        try await git.run(args: ["config", "user.email", "tester@example.com"], in: root.path)
        try await git.run(args: ["commit", "--allow-empty", "-m", "initial"], in: root.path)
        try await body(root.path)
    }
}
