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

    @Test func mountsOnlyVisitedPanesAndReleasesExtraPanesWhenParked() {
        let history = WorkspacePaneHistory()
        history.record(.history, active: true)
        #expect(history.mounted(.history, active: true) == [.history])
        history.record(.changes, active: true)
        #expect(history.mounted(.history, active: true) == [.changes, .history])
        history.record(.stats, active: true)
        #expect(history.mounted(.changes, active: true) == [.stats, .history, .changes])
        history.record(.stats, active: false)
        #expect(history.mounted(.stats, active: true) == [.stats])
    }

    @Test(arguments: [WorkspaceTab.changes, .branches, .stats])
    func refreshFromAnotherPaneUpdatesHistoryAndStatsWithoutLosingDraft(tab: WorkspaceTab) async throws {
        try await withDemo { model, _ in
            let path = model.repository.path
            await model.loadInitialIfNeeded()
            await model.loadStats()
            let selected = try #require(model.selectedCommit)
            model.selectedTab = tab
            model.commitSummary = "Draft"
            try Data("External\n".utf8).write(to: URL(fileURLWithPath: path).appendingPathComponent("note.txt"))
            try await GitRunner.shared.run(args: ["commit", "-am", "External"], in: path)
            await model.refreshAll()
            model.selectedTab = .history
            await model.loadHistoryIfNeeded()
            #expect(model.commits.first?.subject == "External")
            #expect(model.selectedCommit?.hash == selected.hash)
            #expect(model.commitSummary == "Draft")
            model.selectedTab = .stats
            await model.loadStats()
            #expect(model.repoStats?.totalCommits == 2)
        }
    }

    @Test func currentWorktreeCountsPartiallyStagedFileOnlyOnce() async throws {
        try await withDemo { model, _ in
            let path = model.repository.path
            let file = URL(fileURLWithPath: path).appendingPathComponent("note.txt")
            try Data("Stage\n".utf8).write(to: file)
            try await GitRunner.shared.run(args: ["add", "--", "note.txt"], in: path)
            try Data("More\n".utf8).write(to: file)
            await model.loadInitialIfNeeded()
            #expect(model.statusSummary.stagedCount == 1)
            #expect(model.statusSummary.unstagedCount == 1)
            #expect(model.currentWorktree?.dirtyCount == 1)
            try Data("New\n".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent("new.txt"))
            await model.refreshStatusAndChanges()
            #expect(model.currentWorktree?.dirtyCount == 2)
            #expect(model.addedChangesCount == 1)
            #expect(model.modifiedChangesCount == 1)
        }
    }

    @Test func filteringTreeUsesOriginalGitPaths() {
        let raw = "? docs/New Folder/\0? other/\0" + "1 .M N... 100644 100644 100644 abc abc  report.txt\0"
        let changes = GitService.parsePorcelainV2Status(raw).changes
        #expect(changes.map(\.path) == ["docs/New Folder/", "other/", " report.txt"])
        let rows = FlatFileTreeRow.flatten(changes: changes, staged: false)
        let filter = WorkspaceFileFilter("new folder", changes: changes)
        let filtered = filter.rows(rows)
        #expect(filtered.compactMap(\.change) == filter.files(changes))
        #expect(filtered.first?.descendantFilePaths == ["docs/New Folder/"])
    }

    @Test func filteringCollapsedTreesPreservesFullHistoryAndManualSelection() async throws {
        try await withDemo { model, store in
            let repo = URL(fileURLWithPath: model.repository.path)
            let folder = repo.appendingPathComponent("src")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["A 10.txt", "A 2.txt", "Other.txt"] {
                try Data("Demo".utf8).write(to: folder.appendingPathComponent(name))
            }
            try await GitRunner.shared.run(args: ["add", "--", "src"], in: repo.path)
            store.settings.useChangesTreeView = true
            await model.loadInitialIfNeeded()
            let all = try #require(model.changeListSections.first)
            let key = try #require(all.treeRows.first?.collapseKey)
            model.toggleTreeDirectoryCollapsed(key)
            model.toggleFilesCommitSelection(["src/A 2.txt"])
            let selected = model.selectedCommitPaths
            model.commitSummary = "Draft"
            model.fileFilterText = " a "
            let filtered = try #require(model.changeListSections.first)
            #expect(filtered.treeRows.count == 1)
            #expect(filtered.treeRows.first?.descendantFilePaths == ["src/A 2.txt", "src/A 10.txt"])
            #expect(filtered.allTreeRows.first?.descendantFilePaths.count == 3)
            #expect(model.stagedTreeRows.filter { !$0.isDirectory }.count == 2)
            #expect(model.allStagedTreeRows.filter { !$0.isDirectory }.count == 3)
            #expect(model.selectedCommitPaths == selected)
            model.fileFilterText = "none"
            #expect(model.changeListSections.first?.treeRows.isEmpty == true)
            model.fileFilterText = ""
            model.toggleTreeDirectoryCollapsed(key)
            #expect(model.changeListSections.first?.treeRows == all.treeRows)
            #expect(model.selectedCommitPaths == selected)
            #expect(model.commitSummary == "Draft")
        }
    }

    @Test func staleStatusDoesNotOverwriteNewerResultsOrRestoreRemovedRepositories() async throws {
        try await withDemo { model, store in
            let repo = model.repository
            store.repositories = [repo]
            let older = ContinuousClock.now
            let latest = RepositoryStatusSummary(currentBranch: "demo", aheadCount: 1)
            store.applyStatus(latest, for: repo, readAt: older + .seconds(1))
            store.applyStatus(.missing, for: repo, readAt: older)
            #expect(store.statusSummaries[repo.id] == latest)
            store.repositories = []
            store.statusSummaries = [:]
            store.applyStatus(latest, for: repo, readAt: older + .seconds(2))
            #expect(store.statusSummaries.isEmpty)
        }
    }

    @Test func remoteScopeOnlyAddsCommitsAndKeepsSharedBadgesSearchable() async throws {
        try await withDemo { model, _ in
            let path = model.repository.path
            let git = GitRunner.shared
            try await git.run(args: ["branch", "origin/twin"], in: path)
            for name in ["twin", "shared"] {
                try await git.run(args: ["update-ref", "refs/remotes/origin/\(name)", "HEAD"], in: path)
            }
            let result = try await git.run(args: ["commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "Remote demo"], in: path)
            let remoteOnly = result.stdout.trimmingCharacters(in: .newlines)
            try await git.run(args: ["update-ref", "refs/remotes/origin/extra", remoteOnly], in: path)

            for all in [true, false] {
                for include in [true, false] {
                    model.historyAllBranches = all
                    model.historyIncludeRemotes = include
                    model.historySearch = HistorySearch()
                    await model.loadHistory(reset: true)
                    #expect(model.commits.count == (all && include ? 2 : 1))
                    #expect(model.commits.contains { $0.hash == remoteOnly } == (all && include))
                    model.historySearch = HistorySearch(ref: "origin/shared")
                    await model.loadHistory(reset: true)
                    try #require(model.commits.count == 1)
                    let refs = model.commits[0].refs
                    #expect(refs.contains(GitRef(kind: .localBranch, name: "origin/twin")))
                    #expect(refs.contains(GitRef(kind: .remoteBranch, name: "origin/twin")))
                    model.historySearch = HistorySearch(ref: "origin/extra")
                    await model.loadHistory(reset: true)
                    #expect(model.commits.map(\.hash) == (all && include ? [remoteOnly] : []))
                }
            }
        }
    }

    @Test func dashboardTotalsIgnoreSearchAndExcludeLinkedWorktrees() {
        let repo = SavedRepository(name: "Demo", path: "/demo/one")
        let child = SavedRepository(name: "Child", path: "/demo/child", parentRepositoryId: repo.id)
        let missing = SavedRepository(name: "Gone", path: "/demo/gone")
        let summary = RepositoryStatusSummary(currentBranch: "demo", stagedCount: 1, aheadCount: 2)
        let overview = RepositoryOverview(repositories: [repo, child, missing],
                                          summaries: [child.id: summary, repo.id: summary, missing.id: .missing],
                                          filter: .dirty, search: " OnE ")
        #expect(overview.visible == [repo])
        #expect(overview.total == 2)
        #expect(overview.dirty == 1)
        #expect(overview.unpushed == 1)
        #expect(overview.unpushedCommits == 2)
        #expect(overview.missing == 1)
    }

    @Test func unpushedTileSumsCommitsWhileFilterCountsOnlyEligibleRepositories() {
        let north = SavedRepository(name: "North", path: "Demo/North")
        let south = SavedRepository(name: "South", path: "Demo/South")
        let linked = SavedRepository(name: "Worktree", path: "Demo/Extra", parentRepositoryId: north.id)
        let missing = SavedRepository(name: "Missing", path: "Demo/Missing")
        let synced = SavedRepository(name: "Synced", path: "Demo/Synced")
        let overview = RepositoryOverview(repositories: [north, south, linked, missing, synced], summaries: [
            north.id: RepositoryStatusSummary(aheadCount: 3, behindCount: 1),
            south.id: RepositoryStatusSummary(aheadCount: 2),
            linked.id: RepositoryStatusSummary(aheadCount: 4),
            missing.id: RepositoryStatusSummary(aheadCount: 5, isMissing: true),
            synced.id: RepositoryStatusSummary()
        ], filter: .unpushed, search: "South")
        #expect(overview.unpushedCommits == 5)
        #expect(overview.count(for: .unpushed) == 2)
        #expect(overview.visible == [south])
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
