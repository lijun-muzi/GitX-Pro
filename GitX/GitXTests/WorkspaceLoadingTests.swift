import Foundation
import Testing
@testable import GitX

@MainActor
struct WorkspaceLoadingTests {
    private func withDemo(_ test: (RepositoryWorkspaceModel) async throws -> Void) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("WorkspaceDemo-\(UUID())")
        let repo = root.appendingPathComponent("Sample")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let git = GitRunner.shared
        try await git.run(args: ["init", "--template=", "-b", "main", "."], in: repo.path)
        let top = try await git.run(args: ["rev-parse", "--show-toplevel"], in: repo.path)
        let actual = URL(fileURLWithPath: top.stdout.trimmingCharacters(in: .newlines))
        try #require(actual.resolvingSymlinksInPath().path == repo.resolvingSymlinksInPath().path)
        let remotes = try await git.run(args: ["remote"], in: repo.path)
        try #require(remotes.stdout.isEmpty)
        try await git.run(args: ["config", "user.name", "Demo"], in: repo.path)
        try await git.run(args: ["config", "user.email", "demo@example.invalid"], in: repo.path)
        let file = repo.appendingPathComponent("note.txt")
        try Data("Example\n".utf8).write(to: file)
        try await git.run(args: ["add", "note.txt"], in: repo.path)
        try await git.run(args: ["commit", "-m", "Demo"], in: repo.path)
        try await git.run(args: ["tag", "sample"], in: repo.path)
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: root.appendingPathComponent("Store")))
        store.settings.autoRefreshEnabled = false
        store.settings.autoCheckUpdates = false
        let model = store.workspaceModel(for: SavedRepository(name: "Sample", path: repo.path))
        defer { model.stopWatching() }
        try await test(model)
        withExtendedLifetime(store) {}
    }

    @Test func firstTabVisitReusesDrawerSnapshotAndDefersStashDiff() async throws {
        try await withDemo { model in
            let path = model.repository.path
            try Data("Draft\n".utf8).write(to: URL(fileURLWithPath: path).appendingPathComponent("note.txt"))
            try await GitRunner.shared.run(args: ["stash", "push", "-m", "Draft"], in: path)
            await model.loadInitialIfNeeded()
            #expect(model.tags.map(\.name) == ["sample"])
            let stash = try #require(model.stashes.first)
            try await GitRunner.shared.run(args: ["branch", "later"], in: path)
            model.selectedTab = .branches
            await model.loadBranchesAndMeta()
            #expect(model.localBranches.map(\.name) == ["main"])
            #expect(model.selectedStash == nil)
            #expect(model.selectedStashDiffFiles.isEmpty)
            await model.loadBranchesAndMeta(force: true)
            #expect(model.localBranches.contains { $0.name == "later" })
            await model.selectStash(stash)
            #expect(!model.selectedStashDiffFiles.isEmpty)
        }
    }

    @Test func cancellingStatsViewDoesNotCacheAnEmptyResult() async throws {
        try await withDemo { model in
            model.selectedTab = .stats
            let first = Task { await model.loadStats() }
            let deadline = ContinuousClock.now + .seconds(2)
            while !model.isLoadingStats && model.repoStats == nil && ContinuousClock.now < deadline {
                await Task.yield()
            }
            model.selectedTab = .history
            first.cancel()
            model.selectedTab = .stats
            await model.loadStats()
            let snapshot = try #require(model.repoStats)
            await first.value
            #expect(snapshot.totalCommits == 1)
            #expect(snapshot.hotFiles.first?.path == "note.txt")
            #expect(model.repoStats == snapshot)
            #expect(!model.isLoadingStats)
        }
    }

    @Test func cancelledRefreshPreservesExistingBranchData() async throws {
        try await withDemo { model in
            await model.loadBranchesAndMeta()
            let refresh = Task { await model.loadBranchesAndMeta(force: true) }
            refresh.cancel()
            await refresh.value
            #expect(model.localBranches.map(\.name) == ["main"])
            #expect(model.tags.map(\.name) == ["sample"])
        }
    }
}
