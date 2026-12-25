import SwiftUI
import Testing
@testable import GitX

@MainActor
struct BranchDeletionTests {
    private struct Demo {
        let root: URL
        var path: String { root.path }
        var bare: String { path + "/.git/demo.git" }
        let local = "local/演示"
        let remote = "feature/team/sample"

        @discardableResult
        func git(_ args: String...) async throws -> String {
            let result = try await GitRunner.shared.run(args: args, in: path)
            return result.stdout.trimmingCharacters(in: .newlines)
        }

        func branch(_ name: String) async throws -> GitBranch {
            let refs = try await GitService.branches(at: path)
            return try #require(refs.first { !$0.isRemote && $0.shortName == name })
        }

        func plan() async throws -> BranchDeletionPlan {
            try await GitService.branchDeletionPlan(at: path, for: .branch(branch(local)))
        }

        func exists(_ name: String, onServer: Bool = false) async throws -> Bool {
            let args = (onServer ? ["--git-dir=\(bare)"] : []) + ["show-ref", "--verify", "--quiet", name]
            return try await GitRunner.shared.run(args: args, in: path, allowFailure: true).succeeded
        }
    }

    private func withDemo(_ action: (Demo) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("GitX Delete Demo \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let demo = Demo(root: root)
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel")
        let actual = URL(fileURLWithPath: top).resolvingSymlinksInPath().path
        let expected = root.resolvingSymlinksInPath().path
        try #require(actual == expected)
        try #require(try await demo.git("remote").isEmpty)
        try await demo.git("config", "user.name", "Demo")
        try await demo.git("config", "user.email", "demo@example.invalid")
        try await demo.git("commit", "--allow-empty", "-m", "Demo base")
        try await demo.git("init", "--bare", "--template=", "-b", "main", demo.bare)
        try await demo.git("remote", "add", "team", demo.bare)
        try #require(try await demo.git("remote", "get-url", "--push", "--all", "team") == demo.bare)
        try #require(try await demo.git("remote", "get-url", "team") == demo.bare)
        try await demo.git("push", "team", "HEAD:refs/heads/\(demo.remote)", "HEAD:refs/heads/\(demo.local)")
        try await demo.git("branch", "--track", demo.local, "team/\(demo.remote)")
        try await action(demo)
    }

    @Test func previewCancelAndLocalConfirmationNeverTouchServer() async throws {
        try await withDemo { demo in
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: demo.root.appendingPathComponent(".git/store")))
            let model = RepositoryWorkspaceModel(repository: SavedRepository(name: "Demo", path: demo.path), appStore: store)
            let branch = try await demo.branch(demo.local)
            await model.requestBranchDeletion(.branch(branch))
            let cancelled = try #require(model.pendingBranchDeletion)
            #expect(cancelled.remoteName == "team/\(demo.remote)")
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            for transparency in [0, GlassTransparency.standard] {
                let host = NSHostingView(rootView: BranchDeletionSheet(model: model, plan: cancelled)
                    .environment(store).glassInterface(transparency: transparency))
                #expect(host.fittingSize.height > 200)
                #expect(host.fittingSize.height < 550)
            }
            model.pendingBranchDeletion = nil
            await model.confirmBranchDeletion(cancelled, scope: .localAndRemote)
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            await model.requestBranchDeletion(.branch(branch))
            let plan = try #require(model.pendingBranchDeletion)
            #expect(plan.id != cancelled.id)
            await model.confirmBranchDeletion(plan, scope: .local)
            #expect(model.pendingBranchDeletion == nil)
            #expect(store.toast?.isError == false)
            #expect(!model.localBranches.contains { $0.shortName == demo.local })
            #expect(try await !demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func bothDeletesOnlyTheConfiguredRemoteBranchAndPreservesTheTag() async throws {
        try await withDemo { demo in
            try await demo.git("push", "team", "HEAD:refs/tags/\(demo.remote)")
            let plan = try await demo.plan()
            try await GitService.deleteBranches(plan, scope: .localAndRemote)
            #expect(try await !demo.exists("refs/heads/\(demo.local)"))
            #expect(try await !demo.exists("refs/remotes/team/\(demo.remote)"))
            #expect(try await !demo.exists("refs/heads/\(demo.remote)", onServer: true))
            #expect(try await demo.exists("refs/heads/\(demo.local)", onServer: true))
            #expect(try await demo.exists("refs/tags/\(demo.remote)", onServer: true))
        }
    }

    @Test func missingOrAmbiguousUpstreamNeverGuessesByName() async throws {
        try await withDemo { demo in
            try await demo.git("branch", "--unset-upstream", demo.local)
            let plan = try await demo.plan()
            #expect(plan.remoteName == nil)
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .localAndRemote)
            }
            try await demo.git("branch", "--set-upstream-to=main", demo.local)
            #expect(try await demo.plan().remoteName == nil)
            try await demo.git("branch", "--set-upstream-to=team/\(demo.remote)", demo.local)
            try await demo.git("config", "--add", "branch.\(demo.local).merge", "refs/heads/other")
            #expect(try await demo.plan().remoteName == nil)
            try await demo.git("config", "--replace-all", "branch.\(demo.local).merge", "refs/heads/\(demo.remote)")
            try await demo.git("update-ref", "-d", "refs/remotes/team/\(demo.remote)")
            #expect(try await demo.plan().remoteName == nil)
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.local)", onServer: true))
        }
    }

    @Test func changedOrMultiplePushDestinationsBlockRemoteDeletion() async throws {
        try await withDemo { demo in
            let plan = try await demo.plan()
            let other = demo.path + "/.git/other.git"
            try await demo.git("init", "--bare", "--template=", other)
            try await demo.git("remote", "set-url", "--push", "team", other)
            #expect(try await demo.plan().remoteName == nil)
            try await demo.git("remote", "set-url", "--add", "--push", "team", demo.bare)
            #expect(try await demo.plan().remoteName == nil)
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .localAndRemote)
            }
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func serverRejectionKeepsLocalBranch() async throws {
        try await withDemo { demo in
            try await demo.git("--git-dir=\(demo.bare)", "config", "receive.denyDeletes", "true")
            let plan = try await demo.plan()
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .localAndRemote)
            }
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func localLockAfterRemoteDeletionShowsPartialFailureAndRefreshesBranches() async throws {
        try await withDemo { demo in
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: demo.root.appendingPathComponent(".git/store")))
            let model = RepositoryWorkspaceModel(repository: SavedRepository(name: "Demo", path: demo.path), appStore: store)
            let branch = try await demo.branch(demo.local)
            await model.requestBranchDeletion(.branch(branch))
            let plan = try #require(model.pendingBranchDeletion)
            let lock = demo.root.appendingPathComponent(".git/refs/heads/\(demo.local).lock")
            try Data().write(to: lock)
            await model.confirmBranchDeletion(plan, scope: .localAndRemote)
            #expect(store.toast == nil)
            #expect(model.errorMessage?.contains(demo.local) == true)
            #expect(model.localBranches.contains { $0.shortName == demo.local })
            #expect(!model.remoteBranches.contains { $0.shortName == plan.remoteName })
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await !demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func unmergedLocalDeletionKeepsBranchAndShowsOnlyTheFullInlineError() async throws {
        try await withDemo { demo in
            try await demo.git("switch", demo.local)
            try await demo.git("commit", "--allow-empty", "-m", "Unmerged demo work")
            try await demo.git("switch", "main")
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: demo.root.appendingPathComponent(".git/store")))
            let model = RepositoryWorkspaceModel(repository: SavedRepository(name: "Demo", path: demo.path), appStore: store)
            let branch = try await demo.branch(demo.local)
            await model.requestBranchDeletion(.branch(branch))
            let plan = try #require(model.pendingBranchDeletion)
            await model.confirmBranchDeletion(plan, scope: .local)

            let message = try #require(model.errorMessage)
            #expect(message.contains(demo.local))
            #expect(store.toast == nil)
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            let result = try await GitRunner.shared.run(args: ["branch", "-d", "--", demo.local], in: demo.path, allowFailure: true)
            #expect(!result.succeeded)
            #expect(message == result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test(arguments: [true, false])
    func forceRequiresFreshConfirmationAndOnlyDeletesLocalBranch(tracking: Bool) async throws {
        try await withDemo { demo in
            if !tracking { try await demo.git("branch", "--unset-upstream", demo.local) }
            try await demo.git("switch", demo.local)
            try await demo.git("commit", "--allow-empty", "-m", "Only on the demo branch")
            try await demo.git("switch", "main")
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: demo.root.appendingPathComponent(".git/store")))
            let model = RepositoryWorkspaceModel(repository: SavedRepository(name: "Demo", path: demo.path), appStore: store)
            let branch = try await demo.branch(demo.local)
            await model.requestBranchDeletion(.branch(branch))
            let safe = try #require(model.pendingBranchDeletion)
            #expect((safe.remoteName != nil) == tracking)
            await model.confirmBranchDeletion(safe, scope: .local)
            #expect(model.errorMessage != nil)
            #expect(try await demo.exists("refs/heads/\(demo.local)"))

            await model.requestBranchDeletion(.branch(branch))
            let retry = try #require(model.pendingBranchDeletion)
            await model.confirmBranchDeletion(safe, scope: .local, force: true)
            #expect(model.pendingBranchDeletion?.id == retry.id)
            #expect(try await demo.exists("refs/heads/\(demo.local)"))

            await model.confirmBranchDeletion(retry, scope: .local, force: true)
            #expect(model.pendingBranchDeletion == nil)
            #expect(model.errorMessage == nil)
            #expect(store.toast?.isError == false)
            #expect(!model.localBranches.contains { $0.shortName == demo.local })
            #expect(try await !demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
            #expect(try await demo.exists("refs/heads/\(demo.local)", onServer: true))
        }
    }

    @Test func forceRejectsRemoteDeletionAndEvenSingleItemCleanup() async throws {
        try await withDemo { demo in
            let plan = try await demo.plan()
            let cleanup = try await GitService.branchDeletionPlan(at: demo.path, for: .merged)
            #expect(cleanup.names == [demo.local])
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .localAndRemote, force: true)
            }
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(cleanup, scope: .local, force: true)
            }
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func inlineErrorGrowsPastTwoLinesButKeepsLongOutputScrollable() {
        func height(lines: Int) -> CGFloat {
            let message = Array(repeating: "Demo error", count: lines).joined(separator: "\n")
            let view = InlineErrorBanner(message: message) {}.frame(width: 420)
            return NSHostingView(rootView: view).fittingSize.height
        }
        #expect(height(lines: 3) > height(lines: 2))
        #expect(height(lines: 50) > height(lines: 3))
        #expect(height(lines: 50) == height(lines: 100))
    }

    @Test func staleRemoteLeaseAndRefreshedTrackingTipBothStopDeletion() async throws {
        try await withDemo { demo in
            let plan = try await demo.plan()
            try await demo.git("commit", "--allow-empty", "-m", "Another contributor")
            try await demo.git("push", demo.bare, "HEAD:refs/heads/\(demo.remote)")
            for refresh in [false, true] {
                if refresh { try await demo.git("fetch", "team") }
                await #expect(throws: GitService.BranchDeletionError.self) {
                    try await GitService.deleteBranches(plan, scope: .localAndRemote)
                }
                #expect(try await demo.exists("refs/heads/\(demo.local)"))
                #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
            }
        }
    }

    @Test func detachedHeadIsNotAMergeTargetForDeletingBothBranches() async throws {
        try await withDemo { demo in
            let plan = try await demo.plan()
            try await demo.git("switch", "--detach", "HEAD")
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .localAndRemote)
            }
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func protectsCheckedOutMovedAndUnmergedBranches() async throws {
        try await withDemo { demo in
            let plan = try await demo.plan()
            try await demo.git("worktree", "add", ".git/occupied", demo.local)
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .local, force: true)
            }
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .localAndRemote)
            }
            try await demo.git("worktree", "remove", ".git/occupied")
            try await demo.git("switch", demo.local)
            await #expect(throws: GitService.BranchDeletionError.self) { try await demo.plan() }
            try await demo.git("commit", "--allow-empty", "-m", "Still in progress")
            try await demo.git("switch", "main")
            await #expect(throws: GitService.BranchDeletionError.self) { try await GitService.deleteBranches(plan, scope: .local) }
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(plan, scope: .local, force: true)
            }
            let updated = try await demo.plan()
            await #expect(throws: GitError.self) { try await GitService.deleteBranches(updated, scope: .local) }
            try await demo.git("push", "team", "\(demo.local):refs/heads/\(demo.remote)")
            let pushed = try await demo.plan()
            await #expect(throws: GitService.BranchDeletionError.self) {
                try await GitService.deleteBranches(pushed, scope: .localAndRemote)
            }
            #expect(try await demo.exists("refs/heads/\(demo.local)"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }

    @Test func cleanupPreviewsOnlyMergedUnoccupiedLocalBranchesAndRejectsChangedLists() async throws {
        try await withDemo { demo in
            try await demo.git("branch", "develop")
            try await demo.git("worktree", "add", "-b", "busy", ".git/occupied")
            let plan = try await GitService.branchDeletionPlan(at: demo.path, for: .merged)
            #expect(plan.names == [demo.local])
            #expect(plan.remoteName == nil)
            try await demo.git("branch", "another")
            await #expect(throws: GitService.BranchDeletionError.self) { try await GitService.deleteBranches(plan, scope: .local) }
            let newPlan = try await GitService.branchDeletionPlan(at: demo.path, for: .merged)
            try await GitService.deleteBranches(newPlan, scope: .local)
            #expect(try await !demo.exists("refs/heads/\(demo.local)"))
            #expect(try await !demo.exists("refs/heads/another"))
            #expect(try await demo.exists("refs/heads/develop"))
            #expect(try await demo.exists("refs/heads/busy"))
            #expect(try await demo.exists("refs/heads/\(demo.remote)", onServer: true))
        }
    }
}
