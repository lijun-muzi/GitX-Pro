import Foundation
import Testing
@testable import GitX

@MainActor
struct StatsLoadingTests {
    @Test func cancelledViewSharesCompleteStatsAndRefreshReadsAllRefs() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("StatsDemo-\(UUID())")
        let repo = root.appendingPathComponent("Sample")
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let git = GitRunner(environment: ["HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1"])
        try await git.run(args: ["init", "--template=", "-b", "main", "."], in: repo.path)
        let top = try await git.run(args: ["rev-parse", "--show-toplevel"], in: repo.path)
        let actual = URL(fileURLWithPath: top.stdout.trimmingCharacters(in: .newlines))
        try #require(actual.resolvingSymlinksInPath().path == repo.resolvingSymlinksInPath().path)
        try #require(try await git.run(args: ["remote"], in: repo.path).stdout.isEmpty)
        let commit = ["-c", "user.name=Demo", "-c", "user.email=demo@example.invalid",
                      "commit", "--allow-empty", "-m", "Demo"]
        try await git.run(args: commit, in: repo.path)
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: root.appendingPathComponent("Store")))
        store.settings.autoRefreshEnabled = false
        store.settings.autoCheckUpdates = false
        let source = SavedRepository(name: "Sample", path: repo.path)
        store.repositories = [source]

        let view = Task { await store.loadGlobalStats() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !store.isLoadingGlobalStats && store.globalStats == nil && ContinuousClock.now < deadline {
            await Task.yield()
        }
        view.cancel()
        await store.loadGlobalStats()
        let first = try #require(store.globalStats)
        #expect(first.totalCommits == 1)
        #expect(!store.isLoadingGlobalStats)
        await view.value

        // The selected branch stays unchanged. A forced scan must still see the new commit.
        try await git.run(args: ["checkout", "-b", "feature"], in: repo.path)
        try await git.run(args: commit, in: repo.path)
        try await git.run(args: ["checkout", "main"], in: repo.path)
        await store.loadGlobalStats()
        #expect(store.globalStats == first)
        await store.loadGlobalStats(force: true)
        #expect(store.globalStats?.totalCommits == 2)

        store.repositories[0].name = "Renamed"
        await store.loadGlobalStats()
        #expect(store.globalStats?.repoActivity.first?.name == "Renamed")
        store.repositories = []
        await store.loadGlobalStats()
        #expect(store.globalStats == .empty)
    }

    @Test func emptyTodayPreservesYesterdayStreak() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))
        let stats = StatsService.buildStatsSnapshot(
            dailyRepoCounts: ["2026-05-30": ["Demo": 2], "2026-05-31": ["Demo": 1]],
            repoMeta: [(UUID(), "Demo", 0)],
            today: today
        )
        #expect(stats.todayCommits == 0)
        #expect(stats.currentStreak == 2)
        #expect(stats.longestStreak == 2)
        #expect(stats.weekCommits == 3)
    }
}
