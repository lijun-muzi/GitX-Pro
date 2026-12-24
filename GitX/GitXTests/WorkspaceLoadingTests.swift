import Foundation
import Testing
@testable import GitX

@MainActor
struct WorkspaceLoadingTests {
    private func withDemo(_ test: (RepositoryWorkspaceModel, AppStore) async throws -> Void) async throws {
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
        try await test(model, store)
        withExtendedLifetime(store) {}
    }

    private func waitForPreview(_ model: RepositoryWorkspaceModel, containing line: String) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.activeDiffFiles.first?.rawText.contains(line) != true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.activeDiffFiles.first?.rawText.contains(line) == true)
    }

    @Test func sameFileRefreshKeepsPreviewUntilNewContentsArrive() async throws {
        try await withDemo { model, _ in
            let note = URL(fileURLWithPath: model.repository.path).appendingPathComponent("note.txt")
            try Data("Draft\n".utf8).write(to: note)
            model.selectedTab = .changes
            await model.refreshAll()
            try #require(model.activeDiffFiles.first?.rawText.contains("+Draft") == true)
            try Data("Revised\n".utf8).write(to: note)
            await model.refreshStatusAndChanges()
            #expect(!model.isLoadingDiff)
            #expect(!model.activeDiffFiles.isEmpty)
            try await waitForPreview(model, containing: "+Revised")

            // A new empty diff must replace the existing preview.
            try Data("Example\n".utf8).write(to: note)
            let file = try #require(model.selectedFile)
            model.selectFile(file, staged: false)
            #expect(!model.isLoadingDiff)
            let deadline = ContinuousClock.now + .seconds(5)
            while !model.activeDiffFiles.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(model.activeDiffFiles.isEmpty)
        }
    }

    @Test func changingFileIndexOrModeNeverReusesAnUnrelatedDiff() async throws {
        try await withDemo { model, store in
            let repo = URL(fileURLWithPath: model.repository.path)
            let note = repo.appendingPathComponent("note.txt")
            try Data("Index\n".utf8).write(to: note)
            try await GitRunner.shared.run(args: ["add", "note.txt"], in: repo.path)
            try Data("Working\n".utf8).write(to: note)
            try Data("Other\n".utf8).write(to: repo.appendingPathComponent("other.txt"))
            await model.loadInitialIfNeeded()
            let file = try #require(model.changes.first { $0.path == "note.txt" })
            let other = try #require(model.changes.first { $0.path == "other.txt" })
            model.selectFile(file, staged: false)
            try await waitForPreview(model, containing: "-Example")

            // No visible window is showing this repository yet.
            store.setChangesViewMode(.staging)
            #expect(model.activeDiffFiles.isEmpty)
            #expect(!model.isLoadingDiff)
            store.repositories = [model.repository]
            store.openRepository(model.repository.id)
            await model.loadInitialIfNeeded()
            try await waitForPreview(model, containing: "-Index")

            model.selectFile(file, staged: true)
            #expect(model.activeDiffFiles.isEmpty)
            #expect(model.isLoadingDiff)
            try await waitForPreview(model, containing: "+Index")
            model.selectFile(other, staged: false)
            #expect(model.activeDiffFiles.isEmpty)
            model.selectFile(file, staged: false)
            try await waitForPreview(model, containing: "-Index")
            store.setChangesViewMode(.changelists)
            #expect(model.activeDiffFiles.isEmpty)
            try await waitForPreview(model, containing: "-Example")
        }
    }

    @Test func firstTabVisitReusesDrawerSnapshotAndDefersStashDiff() async throws {
        try await withDemo { model, _ in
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
        try await withDemo { model, _ in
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
        try await withDemo { model, _ in
            await model.loadBranchesAndMeta()
            let refresh = Task { await model.loadBranchesAndMeta(force: true) }
            refresh.cancel()
            await refresh.value
            #expect(model.localBranches.map(\.name) == ["main"])
            #expect(model.tags.map(\.name) == ["sample"])
        }
    }
}
