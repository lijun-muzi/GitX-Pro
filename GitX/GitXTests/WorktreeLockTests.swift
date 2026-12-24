import Foundation
import Testing
@testable import GitX

@MainActor
struct WorktreeLockTests {
    private func withDemo(_ body: (RepositoryWorkspaceModel, RepositoryWorkspaceModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorktreeDemo-\(UUID())")
        let main = root.appendingPathComponent("Main")
        let linked = root.appendingPathComponent("Demo Feature")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitRunner.shared
        try await git.run(args: ["init", "--template=", "-b", "main"], in: main.path)
        let top = try await git.run(args: ["rev-parse", "--show-toplevel"], in: main.path)
        let repoPath = WorktreePathHelper.canonicalPath(top.stdout.trimmingCharacters(in: .newlines))
        try #require(repoPath == WorktreePathHelper.canonicalPath(main.path))
        try #require(try await git.run(args: ["remote"], in: main.path).stdout.isEmpty)
        try await git.run(args: ["-c", "user.name=Demo", "-c", "user.email=demo@example.invalid",
                                 "commit", "--allow-empty", "-m", "Demo"], in: main.path)
        try await GitService.addWorktree(at: main.path, destinationPath: linked.path,
                                         mode: .newBranch(name: "demo", startPoint: nil))
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: root.appendingPathComponent("Store")))
        store.settings.autoRefreshEnabled = false
        store.settings.autoCheckUpdates = false
        let parent = SavedRepository(name: "Main", path: main.path)
        let child = SavedRepository(name: "Demo", path: linked.path, parentRepositoryId: parent.id)
        store.repositories = [parent, child]
        let a = store.workspaceModel(for: parent)
        let b = store.workspaceModel(for: child)
        defer { a.stopWatching(); b.stopWatching() }
        await a.loadInitial()
        await b.loadWorktrees()
        try await body(a, b)
        withExtendedLifetime(store) {}
    }

    private func menu(_ entry: GitWorktree, in model: RepositoryWorkspaceModel) -> GlassContextMenuContent {
        .worktree(entry, model: model, lang: .en) { item, action in
            GlassContextMenuContent(header: GlassMenuHeader(title: item.displayTitle, badgeText: item.isLocked ? "Locked" : nil),
                                    entries: item.isMain ? [] : [.action(action)])
        }
    }

    @Test func menuRechecksExternalUnlockAndUpdatesBothCheckouts() async throws {
        try await withDemo { a, b in
            let child = try #require(b.currentWorktree)
            let oldList = a.worktrees
            let oldTime = ContinuousClock.now
            try await GitService.lockWorktree(at: a.repository.path, worktreePath: child.path, reason: "External")
            await a.syncIfStale(force: true)
            let locked = try #require(b.currentWorktree)
            #expect(locked.lockReason == "External")
            #expect(a.currentWorktree?.isMain == true)
            #expect(menu(try #require(a.currentWorktree), in: a).refresh == nil)
            a.applyWorktreeList(oldList, readAt: oldTime)
            #expect(a.worktrees.first { $0.path == child.path }?.isLocked == true)
            try await GitService.unlockWorktree(at: a.repository.path, worktreePath: child.path)
            let pending = menu(locked, in: a)
            #expect(pending.header?.badgeText == nil)
            guard case .action(let checking) = pending.entries.first else { Issue.record("Missing status"); return }
            #expect(checking.isDisabled)
            let refresh = try #require(pending.refresh)
            let ready = await refresh()
            guard case .action(let lock) = ready.entries.first else { Issue.record("Missing lock"); return }
            #expect(lock.icon == "lock.fill" && !lock.isDisabled)
            lock.action()
            #expect(a.pendingLockWorktree?.isLocked == false)
            #expect(b.currentWorktree?.isLocked == false)
            #expect(b.currentWorktree?.lockReason == nil)
        }
    }

    @Test func staleActionsAreIdempotentAndPreserveOtherClientsLockReason() async throws {
        try await withDemo { a, b in
            let child = try #require(b.currentWorktree)
            await a.lockWorktree(child, reason: "Original")
            let locked = try #require(b.currentWorktree)
            #expect(locked.lockReason == "Original")
            let refresh = try #require(menu(child, in: b).refresh)
            let ready = await refresh()
            guard case .action(let unlock) = ready.entries.first else { Issue.record("Missing unlock"); return }
            #expect(unlock.icon == "lock.open" && !unlock.isDisabled)
            await b.lockWorktree(child, reason: "Duplicate")
            #expect(b.errorMessage == nil)
            #expect(b.currentWorktree?.lockReason == "Original")
            try await GitService.unlockWorktree(at: a.repository.path, worktreePath: child.path)
            await b.unlockWorktree(locked)
            #expect(b.errorMessage == nil)
            #expect(a.worktrees.first { $0.path == child.path }?.isLocked == false)
            await b.lockWorktree(child, reason: nil)
            await a.unlockWorktree(child)
            #expect(b.currentWorktree?.isLocked == false)
        }
    }

    @Test func removedWorktreeDoesNotOfferStaleActions() async throws {
        try await withDemo { a, b in
            let entry = try #require(b.currentWorktree)
            try await GitService.removeWorktree(at: a.repository.path, worktreePath: entry.path, force: false)
            let refresh = try #require(menu(entry, in: a).refresh)
            let ready = await refresh()
            guard case .action(let notice) = ready.entries.first else { Issue.record("Missing notice"); return }
            #expect(notice.isDisabled)
            #expect(a.worktrees.count == 1)
            await a.unlockWorktree(entry)
            #expect(a.errorMessage != nil)
        }
    }
}
