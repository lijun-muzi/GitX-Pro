import Foundation
import Testing
@testable import GitX

@MainActor
struct RepositoryImportTests {
    @Test(arguments: [true, false])
    func scanLinksWorktreesRegardlessOfOrderAndReloadsOnce(childFirst: Bool) async throws {
        try await withDemo { demo, store in
            let found = GitService.scanForRepositories(in: demo.projects.path)
            #expect(found.count == 2)
            #expect(Set(found) == [demo.main, demo.child])
            let order = childFirst ? found.sorted() : found.sorted(by: >)
            var items = order.map { demo.item($0) }
            items += [demo.item(demo.alias, group: "Unused"), demo.item(demo.main + "/.")]
            await store.importRepositories(items)
            await store.loadGlobalStats()
            let parent = try #require(store.repositories.first { $0.path == demo.main })
            let child = try #require(store.repositories.first { $0.path == demo.child })
            #expect(store.repositories.count == 2)
            #expect(store.groups.isEmpty)
            #expect(store.count(for: .all) == 1)
            #expect(store.globalStats?.totalCommits == 3)
            #expect(store.childWorktrees(for: parent.id) == [child])
            let sidebar = SidebarIndex(repositories: store.repositories, summaries: store.statusSummaries,
                                       search: "", selection: .repository(child.id))
            #expect(sidebar.ungrouped == [parent])
            #expect(sidebar.worktrees(for: parent.id).visible == [child])
            #expect(sidebar.worktrees(for: parent.id).autoExpand)
            let restored = demo.store()
            #expect(restored.topLevelRepositories.map(\.id) == [parent.id])
            #expect(restored.childWorktrees(for: parent.id).map(\.id) == [child.id])
            await restored.loadGlobalStats()
            #expect(restored.globalStats?.totalCommits == 3)
        }
    }

    @Test func linkedOnlyImportStaysVisibleUntilMainIsAdded() async throws {
        try await withDemo { demo, store in
            await store.addRepository(path: demo.alias, name: "My checkout", selectAfter: true)
            let first = try #require(store.repositories.first)
            #expect(first.path == demo.child)
            #expect(store.topLevelRepositories == [first])
            let other = demo.projects.appendingPathComponent("B-detached").path
            try await demo.git(at: demo.main, "worktree", "add", "--detach", other)
            try await demo.verify(other)
            await store.importRepositories([demo.item(other), demo.item(demo.child)])
            #expect(store.topLevelRepositories == [first])
            let second = try #require(store.childWorktrees(for: first.id).first)
            await store.importRepositories([demo.item(demo.main, group: "Fiction")])
            await store.loadGlobalStats()
            let main = try #require(store.topLevelRepositories.first)
            #expect(main.path == demo.main)
            #expect(store.topLevelRepositories.count == 1)
            #expect(Set(store.childWorktrees(for: main.id).map(\.id)) == [first.id, second.id])
            #expect(store.selectedRepository?.name == "My checkout")
            #expect(store.primarySession.openTabRepoIds == [first.id])
            #expect(store.globalStats?.totalCommits == 3)
        }
    }

    @Test func reopeningOldIndependentRecordsRepairsOnlyTheRelationship() async throws {
        try await withDemo { demo, store in
            let group = store.ensureGroup(named: "Personal")
            let parent = SavedRepository(name: "Root", path: demo.main)
            let old = SavedRepository(name: "My name", path: demo.alias, groupId: group.id,
                                      accentIndex: 7, isPinned: true, iconFileName: "saved.png")
            store.repositories = [old, parent]
            store.openRepository(old.id)
            store.togglePinTab(old.id)
            store.openRepository(parent.id)
            let cached = store.workspaceModel(for: old)
            await store.loadGlobalStats()
            #expect(store.globalStats?.totalCommits == 6)
            let list = try await GitService.worktrees(at: demo.main)
            let linked = try #require(list.first { !$0.isMain })
            let window = await store.openWorktree(linked, from: parent, inNewWindow: true)
            let session = try #require(window)
            #expect(store.windowSessions[session]?.selectedDestination == .repository(old.id))
            store.unregisterSecondarySession(session)
            await store.loadGlobalStats()
            var expected = old
            expected.parentRepositoryId = parent.id
            #expect(store.repositories == [expected, parent])
            #expect(cached.repository == expected)
            #expect(store.globalStats?.totalCommits == 3)
            let restored = demo.store()
            #expect(restored.primarySession.openTabRepoIds == [old.id, parent.id])
            #expect(restored.primarySession.pinnedTabRepoIds == [old.id])
            #expect(restored.childWorktrees(for: parent.id).map(\.id) == [old.id])
            #expect(restored.groups == [group])
            #expect(restored.repositories.first?.groupId == group.id)
            #expect(restored.repositories.first?.iconFileName == old.iconFileName)
        }
    }

    @Test func concurrentImportsKeepIndependentGitPointerAndRepairDuplicateInput() async throws {
        try await withDemo { demo, store in
            // A submodule has a .git pointer too, but its gitdir is not a worktree's commondir.
            let module = demo.projects.appendingPathComponent("Kit").path
            try await demo.initialize(module, separateGitDir: demo.main + "/.git/modules/Kit")
            let pending = Task { await store.importRepositories([demo.item(demo.main), demo.item(demo.child)]) }
            await store.importRepositories([demo.item(demo.alias), demo.item(module), demo.item(demo.main)])
            await pending.value
            await store.loadGlobalStats()
            #expect(store.repositories.count == 3)
            #expect(Set(store.topLevelRepositories.map(\.path)) == [demo.main, module])
            #expect(store.globalStats?.totalCommits == 4)

            let index = try #require(store.repositories.firstIndex { $0.path == demo.child })
            let child = store.repositories[index]
            let moduleID = try #require(store.repositories.first { $0.path == module }?.id)
            store.repositories[index].parentRepositoryId = moduleID
            await store.importRepositories([demo.item(demo.alias, group: "Unused")])
            #expect(store.repositories[index] == child)
            #expect(store.groups.isEmpty)
            #expect(demo.store().repositories[index].parentRepositoryId == child.parentRepositoryId)
        }
    }

    @Test(arguments: [0, 1, 2])
    func removingOnlyImportedRootPromotesASurvivingWorktree(survivors: Int) async throws {
        try await withDemo { demo, store in
            let others = ["B-second", "C-third"].prefix(survivors).map { demo.projects.appendingPathComponent($0).path }
            for path in others {
                try await demo.git(at: demo.main, "worktree", "add", "--detach", path)
                try await demo.verify(path)
            }
            await store.importRepositories(([demo.child] + others.reversed()).map { demo.item($0, group: "Keep") })
            let root = try #require(store.topLevelRepositories.first)
            try #require(root.path == demo.child)
            let kept = store.childWorktrees(for: root.id).sorted { $0.path < $1.path }
            let models = kept.map { store.workspaceModel(for: $0) }
            for repo in kept { store.openRepository(repo.id) }
            if let first = kept.first { store.togglePinTab(first.id) }
            store.openRepository(root.id)
            let tabs = store.primarySession.openTabRepoIds.filter { $0 != root.id }
            let pinned = store.primarySession.pinnedTabRepoIds
            let model = store.workspaceModel(for: root)
            let list = try await GitService.worktrees(at: root.path)
            model.applyWorktreeList(list, readAt: .now)
            let current = try #require(model.worktrees.first { $0.isCurrent && !$0.isMain })
            await store.loadGlobalStats()
            #expect(store.globalStats?.repoActivity.first?.id == root.id)
            await model.removeWorktree(current, force: false, deleteBranch: false)
            try #require(!FileManager.default.fileExists(atPath: demo.child))
            // Observe the automatic refresh without kicking off another scan.
            let deadline = ContinuousClock.now + .seconds(3)
            while store.globalStats?.repoActivity.first?.id == root.id && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(Set(store.repositories.map(\.id)) == Set(kept.map(\.id)))
            #expect(store.topLevelRepositories.map(\.id) == kept.prefix(1).map(\.id))
            #expect(store.selectedRepository?.id == kept.first?.id)
            if kept.isEmpty { #expect(store.primarySession.selectedDestination == .dashboard) }
            #expect(store.globalStats?.totalCommits == (survivors > 0 ? 3 : 0))
            #expect(store.globalStats?.repoActivity.first?.id == kept.first?.id)
            let restored = demo.store()
            #expect(restored.primarySession.openTabRepoIds == tabs)
            #expect(restored.primarySession.pinnedTabRepoIds == pinned)
            #expect(restored.topLevelRepositories.map(\.id) == store.topLevelRepositories.map(\.id))
            for (index, repo) in kept.enumerated() {
                var expected = repo
                expected.parentRepositoryId = index == 0 ? nil : kept.first?.id
                #expect(models[index].repository == expected)
                #expect(restored.repositories.first { $0.id == repo.id }?.parentRepositoryId == expected.parentRepositoryId)
                try await demo.verify(repo.path)
            }
            try await demo.verify(demo.main)
        }
    }

    @Test(arguments: [true, false])
    func changedCheckoutMatchesItsOldSymlinkOnly(move: Bool) async throws {
        try await withDemo { demo, store in
            let main = SavedRepository(name: "Primary", path: demo.main)
            let relative = demo.projects.appendingPathComponent("Relative").path
            try FileManager.default.createSymbolicLink(atPath: relative, withDestinationPath: (demo.child as NSString).lastPathComponent)
            let child = SavedRepository(name: "Checkout", path: move ? relative : demo.alias, parentRepositoryId: main.id)
            store.repositories = [main, child]
            store.openRepository(child.id)
            // A stale callback must not remove a live checkout.
            store.removeLinkedWorktreeRecord(atPath: demo.child, fallbackMainPath: demo.main)
            try #require(store.repositories == [main, child])
            let target = try #require(try await GitService.worktrees(at: demo.main).first { !$0.isMain })
            if move {
                let moved = demo.projects.appendingPathComponent("Moved").path
                try await GitService.moveWorktree(at: demo.main, fromPath: target.path, toPath: moved)
                try await demo.verify(moved)
                store.updateWorktreePath(from: target.path, to: moved)
                #expect(store.selectedRepository?.path == moved)
                #expect(demo.store().childWorktrees(for: main.id).first?.id == child.id)
            } else {
                try await GitService.removeWorktree(at: demo.main, worktreePath: target.path)
                store.removeLinkedWorktreeRecord(atPath: target.path, fallbackMainPath: demo.main)
                #expect(store.repositories == [main])
                #expect(store.selectedRepository?.id == main.id)
            }
            #expect(store.topLevelRepositories == [main])
        }
    }

    private struct Demo {
        let root: URL
        var projects: URL { root.appendingPathComponent("Projects") }
        var main: String { projects.appendingPathComponent("Z-main").path }
        var child: String { projects.appendingPathComponent("A-topic").path }
        var alias: String { projects.appendingPathComponent("Alias").path }

        @MainActor func store() -> AppStore {
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: root.appendingPathComponent("Store")))
            store.settings.autoRefreshEnabled = false
            return store
        }

        func item(_ path: String, group: String? = nil) -> SourcetreeImportItem {
            SourcetreeImportItem(name: (path as NSString).lastPathComponent, path: path,
                                 groupName: group, existsOnDisk: true)
        }

        @discardableResult func git(at path: String, _ args: String...) async throws -> String {
            try #require(WorktreePathHelper.canonicalPath(path).hasPrefix(projects.path + "/"))
            let result = try await GitRunner.shared.run(args: args, in: path)
            return result.stdout.trimmingCharacters(in: .newlines)
        }

        func verify(_ path: String) async throws {
            let top = try await git(at: path, "rev-parse", "--show-toplevel")
            try #require(WorktreePathHelper.canonicalPath(top) == path)
            try #require(try await git(at: path, "remote").isEmpty)
        }

        func initialize(_ path: String, separateGitDir: String? = nil) async throws {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
            if let separateGitDir {
                let parent = (separateGitDir as NSString).deletingLastPathComponent
                try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                try await git(at: path, "init", "--template=", "-b", "main", "--separate-git-dir", separateGitDir, ".")
            } else {
                try await git(at: path, "init", "--template=", "-b", "main", ".")
            }
            try await verify(path)
            try await git(at: path, "config", "user.name", "Demo")
            try await git(at: path, "config", "user.email", "demo@example.invalid")
            try await git(at: path, "config", "commit.gpgsign", "false")
            try await git(at: path, "config", "core.hooksPath", "/dev/null")
            try await git(at: path, "commit", "--allow-empty", "-m", "Seed")
        }
    }

    private func withDemo(_ body: (Demo, AppStore) async throws -> Void) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Import Demo \(UUID())")
        let demo = Demo(root: root)
        try files.createDirectory(at: demo.projects, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try await demo.initialize(demo.main)
        try await demo.git(at: demo.main, "commit", "--allow-empty", "-m", "Main")
        try await demo.git(at: demo.main, "worktree", "add", "-b", "topic", demo.child)
        try await demo.verify(demo.child)
        try await demo.git(at: demo.child, "commit", "--allow-empty", "-m", "Topic")
        try files.createSymbolicLink(atPath: demo.alias, withDestinationPath: demo.child)
        try await body(demo, demo.store())
    }
}
