import Foundation

enum StatsService {
    private static let isoFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt
    }()

    private static let shortDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M/d"
        return fmt
    }()

    private static let monthFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月"
        return fmt
    }()

    /// Pure calculation helper (fully unit-testable).
    static func buildStatsSnapshot(
        dailyRepoCounts: [String: [UUID: Int]],
        repositories: [SavedRepository],
        authors: [AuthorStat] = [],
        hotFiles: [HotFileStat] = [],
        today: Date = Date()
    ) -> StatsSnapshot {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: today)

        // Start 52 full weeks prior aligned to Sunday
        let weekday = calendar.component(.weekday, from: todayStart) // 1 = Sun ... 7 = Sat
        let daysFromSunday = weekday - 1
        let thisWeekSunday = calendar.date(byAdding: .day, value: -daysFromSunday, to: todayStart) ?? todayStart
        let gridStart = calendar.date(byAdding: .day, value: -(52 * 7), to: thisWeekSunday) ?? todayStart

        var weeks: [HeatmapWeek] = []
        var lastMonthLabel: String?
        var activeDays = 0
        var totalCommits = 0
        var todayCommits = 0
        var weekCommits = 0
        var currentStreak = 0
        var longestStreak = 0
        var repoTotals: [UUID: Int] = [:]

        let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        var weeklyTrend: [WeeklyTrendPoint] = []

        for weekIndex in 0..<53 {
            guard let weekStart = calendar.date(byAdding: .day, value: weekIndex * 7, to: gridStart) else {
                continue
            }
            var days: [DailyContribution?] = []
            var weekSum = 0

            let currentMonth = monthFormatter.string(from: weekStart)
            let monthLabel: String?
            if currentMonth != lastMonthLabel {
                monthLabel = currentMonth
                lastMonthLabel = currentMonth
            } else {
                monthLabel = nil
            }

            for dayOffset in 0..<7 {
                guard let day = calendar.date(byAdding: .day, value: dayOffset, to: weekStart) else {
                    days.append(nil)
                    continue
                }
                if day > todayStart {
                    days.append(nil)
                    continue
                }
                let key = isoFormatter.string(from: day)
                let breakdown = dailyRepoCounts[key] ?? [:]
                var count = 0
                // Only include the same days as the heatmap and total, including the partial current week.
                for (id, commits) in breakdown {
                    repoTotals[id, default: 0] += commits
                    count += commits
                }
                totalCommits += count
                weekSum += count
                if day == todayStart { todayCommits = count }
                if day >= sevenDaysAgo { weekCommits += count }
                if count > 0 {
                    activeDays += 1
                    currentStreak += 1
                    longestStreak = max(longestStreak, currentStreak)
                } else if day < todayStart {
                    // An empty today still counts the streak ending yesterday.
                    currentStreak = 0
                }

                days.append(DailyContribution(
                    id: key,
                    date: day,
                    count: count,
                    repoBreakdown: breakdown
                ))
            }

            weeks.append(HeatmapWeek(
                id: weekIndex,
                startDate: weekStart,
                days: days,
                monthLabel: monthLabel
            ))

            if weekIndex >= 41 {
                weeklyTrend.append(WeeklyTrendPoint(
                    weekStart: weekStart,
                    label: shortDateFormatter.string(from: weekStart),
                    count: weekSum
                ))
            }
        }

        let grandTotal = max(1, totalCommits)
        let namesakes = Dictionary(grouping: repositories, by: \.name)
        let repoActivity = repositories
            .compactMap { repo -> RepoActivityStat? in
                guard let count = repoTotals[repo.id], count > 0 else { return nil }
                return RepoActivityStat(
                    id: repo.id,
                    name: repo.name,
                    displayName: displayName(for: repo, among: namesakes[repo.name] ?? []),
                    path: repo.abbreviatedPath,
                    accentIndex: repo.accentIndex,
                    commitCount: count,
                    share: Double(count) / Double(grandTotal)
                )
            }
            .sorted { $0.commitCount > $1.commitCount }

        return StatsSnapshot(
            totalCommits: totalCommits,
            todayCommits: todayCommits,
            weekCommits: weekCommits,
            activeDays: activeDays,
            activeRepoCount: repoActivity.count,
            currentStreak: currentStreak,
            longestStreak: longestStreak,
            weeks: weeks,
            weeklyTrend: weeklyTrend,
            repoActivity: repoActivity,
            authors: authors,
            hotFiles: hotFiles,
            generatedAt: Date()
        )
    }

    // Use the shortest distinguishing directory suffix without changing the saved name.
    private static func displayName(for repo: SavedRepository, among namesakes: [SavedRepository]) -> String {
        guard namesakes.count > 1 else { return repo.name }
        func context(_ item: SavedRepository) -> [Substring] {
            var parts = item.path.split(separator: "/")
            if let leaf = parts.last, leaf == item.name { parts.removeLast() }
            return parts
        }
        let parts = context(repo)
        let others = namesakes.filter { $0.id != repo.id }.map(context)
        for length in parts.indices {
            let suffix = parts.suffix(length + 1)
            if !others.contains(where: { $0.suffix(length + 1).elementsEqual(suffix) }) {
                return "\(repo.name) · \(suffix.joined(separator: "/"))"
            }
        }
        return "\(repo.name) · \(repo.abbreviatedPath)"
    }

    static func loadGlobalStats(for repositories: [SavedRepository]) async -> StatsSnapshot {
        guard !Task.isCancelled, !repositories.isEmpty else { return .empty }

        let maxConcurrency = 6
        var dailyRepoCounts: [String: [UUID: Int]] = [:]
        var validIDs = Set<UUID>()

        await withTaskGroup(of: (SavedRepository, [String: Int])?.self) { group in
            var iterator = repositories.makeIterator()

            func enqueueNext() {
                guard !group.isCancelled, let repo = iterator.next() else { return }
                group.addTask {
                    guard !Task.isCancelled, GitService.isGitRepository(at: repo.path) else { return nil }
                    return (repo, await fetchDailyCounts(at: repo.path))
                }
            }

            for _ in 0..<min(maxConcurrency, repositories.count) { enqueueNext() }
            for await result in group {
                guard !Task.isCancelled else { break }
                enqueueNext()
                guard let (repo, counts) = result else { continue }
                validIDs.insert(repo.id)
                for (dateKey, count) in counts {
                    dailyRepoCounts[dateKey, default: [:]][repo.id] = count
                }
            }
        }

        guard !Task.isCancelled, !validIDs.isEmpty else { return .empty }
        let validRepositories = repositories.filter { validIDs.contains($0.id) }
        return buildStatsSnapshot(dailyRepoCounts: dailyRepoCounts, repositories: validRepositories)
    }

    static func loadSingleRepoStats(for repo: SavedRepository) async -> StatsSnapshot {
        guard GitService.isGitRepository(at: repo.path) else { return .empty }

        async let countsTask = fetchDailyCounts(at: repo.path)
        async let authorsTask = fetchAuthors(at: repo.path)
        async let hotFilesTask = fetchHotFiles(at: repo.path)

        let counts = await countsTask
        let authors = await authorsTask
        let hotFiles = await hotFilesTask

        return buildStatsSnapshot(
            dailyRepoCounts: counts.mapValues { [repo.id: $0] },
            repositories: [repo],
            authors: authors,
            hotFiles: hotFiles
        )
    }

    private static func fetchDailyCounts(at path: String) async -> [String: Int] {
        guard !Task.isCancelled, let result = try? await GitRunner.shared.run(
            args: ["log", "--all", "--since=375 days ago", "--format=%ad", "--date=short", "--no-show-signature"],
            in: path,
            allowFailure: true
        ), result.succeeded else {
            return [:]
        }

        var counts: [String: Int] = [:]
        // --date=short emits a fixed-width ASCII date. Avoid trimming and
        // materializing a collection of every commit line in large histories.
        var bytes = result.stdout.utf8[...]
        while !bytes.isEmpty {
            guard !Task.isCancelled else { return [:] }
            let end = bytes.firstIndex(of: 10) ?? bytes.endIndex
            let line = bytes[..<end]
            if line.count == 10 {
                counts[String(decoding: line, as: UTF8.self), default: 0] += 1
            }
            guard end != bytes.endIndex else { break }
            bytes = bytes[bytes.index(after: end)...]
        }
        return counts
    }

    private static func fetchAuthors(at path: String) async -> [AuthorStat] {
        guard let result = try? await GitRunner.shared.run(
            args: ["shortlog", "-sn", "--all", "--no-merges"],
            in: path,
            allowFailure: true
        ), result.succeeded else {
            return []
        }

        var entries: [(String, Int)] = []
        for line in result.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, let count = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            entries.append((parts[1], count))
        }
        let total = max(1, entries.reduce(0) { $0 + $1.1 })
        return entries.prefix(8).map { name, count in
            AuthorStat(name: name, commitCount: count, share: Double(count) / Double(total))
        }
    }

    private static func fetchHotFiles(at path: String) async -> [HotFileStat] {
        guard let result = try? await GitRunner.shared.run(
            args: ["log", "-n", "300", "--name-only", "-z", "--format=", "--no-show-signature"],
            in: path,
            allowFailure: true
        ), result.succeeded else {
            return []
        }

        var counts: [String: Int] = [:]
        // -z emits literal paths. Whitespace and newlines may be part of the filename.
        for path in result.stdout.split(separator: "\0") {
            counts[String(path), default: 0] += 1
        }
        return counts
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map { HotFileStat(path: $0.key, changeCount: $0.value) }
    }
}
