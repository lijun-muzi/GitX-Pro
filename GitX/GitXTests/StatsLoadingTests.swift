import Foundation
import Testing
@testable import GitX

@MainActor
struct StatsLoadingTests {
    @Test func equalNamesStaySeparateAcrossGlobalDailyAndSingleRepositoryStats() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OrchardDemo-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let git = GitRunner(environment: [
            "HOME": root.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ALLOW_PROTOCOL": "", "GIT_SSH_COMMAND": "/usr/bin/false"
        ])
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let date = formatter.string(from: Date())
        func seed(_ region: String, commits: Int) async throws -> SavedRepository {
            let url = root.appendingPathComponent("\(region)/Farm/Orchard")
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            try #require(url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"))
            try await git.run(args: ["init", "--template=", "-b", "main", "."], in: url.path)
            let top = try await git.run(args: ["rev-parse", "--show-toplevel"], in: url.path)
            let actual = URL(fileURLWithPath: top.stdout.trimmingCharacters(in: .newlines))
            try #require(actual.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path)
            try #require(try await git.run(args: ["remote"], in: url.path).stdout.isEmpty)
            for index in 0..<commits {
                try await git.run(args: ["-c", "user.name=Demo", "-c", "user.email=demo@example.invalid",
                                         "commit", "--allow-empty", "--date=\(date)", "-m", "\(region) \(index)"],
                                  in: url.path)
            }
            return SavedRepository(name: "Orchard", path: url.path)
        }

        let north = try await seed("North", commits: 3)
        let south = try await seed("South", commits: 1)
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: root.appendingPathComponent("Store")))
        store.settings.autoRefreshEnabled = false
        store.settings.autoCheckUpdates = false
        store.repositories = [south, north]
        await store.loadGlobalStats()
        let stats = try #require(store.globalStats)
        #expect(stats.totalCommits == 4)
        #expect(stats.activeRepoCount == 2)
        #expect(stats.repoActivity.map(\.id) == [north.id, south.id])
        #expect(stats.repoActivity.map(\.name) == ["Orchard", "Orchard"])
        #expect(stats.repoActivity.map(\.displayName) == ["Orchard · North/Farm", "Orchard · South/Farm"])
        #expect(stats.repoActivity.map(\.commitCount) == [3, 1])
        #expect(stats.repoActivity.map(\.share) == [0.75, 0.25])
        let day = try #require(stats.weeks.flatMap(\.days).compactMap { $0 }.first { $0.count > 0 })
        #expect(day.repoBreakdown == [north.id: 3, south.id: 1])
        #expect(stats.contributions(on: day).map(\.repo.id) == [north.id, south.id])
        #expect(stats.contributions(on: day).map(\.count) == [3, 1])
        await store.loadGlobalStats()
        #expect(store.globalStats == stats)

        store.repositories[0].name = "Grove"
        await store.loadGlobalStats()
        let renamed = try #require(store.globalStats)
        #expect(renamed.repoActivity.map(\.displayName) == ["Orchard", "Grove"])
        #expect(renamed.day(withID: day.id)?.repoBreakdown == day.repoBreakdown)
        let single = await StatsService.loadSingleRepoStats(for: north)
        #expect(single.totalCommits == 3)
        #expect(single.repoActivity.first?.displayName == "Orchard")
        #expect(single.day(withID: day.id)?.repoBreakdown == [north.id: 3])
    }

    @Test func rankingOnlyCountsDatesIncludedInTheHeatmap() {
        let repo = SavedRepository(name: "Orchard", path: "Demo/Orchard")
        let today = Calendar.current.date(from: DateComponents(year: 2031, month: 1, day: 2))!
        let stats = StatsService.buildStatsSnapshot(
            dailyRepoCounts: ["2029-12-01": [repo.id: 9], "2031-01-01": [repo.id: 2], "2031-01-03": [repo.id: 7]],
            repositories: [repo], today: today
        )
        #expect(stats.totalCommits == 2)
        #expect(stats.repoActivity.first?.commitCount == 2)
        #expect(stats.repoActivity.first?.share == 1)
    }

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
        let repo = SavedRepository(name: "Demo", path: "Demo")
        let stats = StatsService.buildStatsSnapshot(
            dailyRepoCounts: ["2026-05-30": [repo.id: 2], "2026-05-31": [repo.id: 1]],
            repositories: [repo],
            today: today
        )
        #expect(stats.todayCommits == 0)
        #expect(stats.currentStreak == 2)
        #expect(stats.longestStreak == 2)
        #expect(stats.weekCommits == 3)
    }
}
