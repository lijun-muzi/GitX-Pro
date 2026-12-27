import Foundation
import Testing
@testable import GitX

struct WeeklyTrendChartTests {
    private let calendar = Calendar(identifier: .gregorian)

    @Test func weekEndsAtLastRecordedDayEvenWhenTheSnapshotIsOpenedLater() throws {
        let today = try #require(calendar.date(from: DateComponents(year: 2031, month: 1, day: 2, hour: 16)))
        let repo = SavedRepository(name: "Garden", path: "Demo/Garden")
        let stats = StatsService.buildStatsSnapshot(
            dailyRepoCounts: ["2030-12-28": [repo.id: 5], "2030-12-29": [repo.id: 1]],
            repositories: [repo], today: today
        )
        let series = WeeklyTrendSeries(stats: stats, repositoryID: nil)
        try #require(series.points.count == 12)
        for (index, week) in stats.weeks.suffix(12).enumerated() {
            let days = week.days.compactMap { $0 }
            let dates = series.interval(at: index)
            #expect(dates.lowerBound == days.first?.date)
            #expect(dates.upperBound == days.last?.date)
            #expect(series.points[index].count == days.reduce(0) { $0 + $1.count })
        }
        #expect(series.interval(at: 11).upperBound == calendar.startOfDay(for: today))
        #expect(series.detail(at: 10, language: .en).hasSuffix("5 commits"))
        #expect(series.detail(at: 11, language: .en).hasSuffix("1 commit"))
        for language in AppLanguage.allCases {
            let text = series.detail(at: 11, language: language)
            #expect(text.contains("2030") && text.contains("2031"))
            let value = series.readout(at: 11, language: language)
            #expect(value.commits == language.t("1 次提交", "1 commit"))
            #expect(text == "\(value.dates)  ·  \(value.commits)")
        }
        #expect(series.detail(at: 11, language: .zhHans).hasSuffix("1 次提交"))
        #expect(series.hint(language: .en).contains("Hover"))
        #expect(series.hint(language: .en, keyboard: true).contains("Space"))
        #expect(series.hint(language: .zhHans, keyboard: true).contains("方向键"))
    }

    @Test func sundayAndEmptyWeeksStayInspectableWithoutInventingCommits() throws {
        let sunday = try #require(calendar.date(from: DateComponents(year: 2030, month: 12, day: 29)))
        let stats = StatsService.buildStatsSnapshot(dailyRepoCounts: [:], repositories: [], today: sunday)
        let series = WeeklyTrendSeries(stats: stats, repositoryID: nil)
        try #require(series.points.count == 12)
        #expect(series.points.allSatisfy { $0.count == 0 })
        #expect(series.interval(at: 11).lowerBound == sunday)
        #expect(series.interval(at: 11).upperBound == sunday)
        #expect(series.detail(at: 11, language: .en).contains("Dec 29"))
        #expect(series.detail(at: 11, language: .zhHans).contains("12月29日"))
        #expect(series.detail(at: 0, language: .en).hasSuffix("0 commits"))
        #expect(series.detail(at: 11, language: .zhHans).hasSuffix("0 次提交"))
        #expect(series.hint(language: .zhHans) == "近 12 周暂无提交")
        #expect(series.hint(language: .en) == "No commits in the last 12 weeks")
        #expect(series.hint(language: .en, keyboard: true) == series.hint(language: .en))
        #expect(WeeklyTrendSeries(stats: .empty, repositoryID: nil).points.isEmpty)
    }

    @Test func narrowAxisSpacesItsTicksEvenlyWithoutDroppingWeeks() {
        let stats = StatsService.buildStatsSnapshot(dailyRepoCounts: [:], repositories: [])
        let series = WeeklyTrendSeries(stats: stats, repositoryID: nil)
        #expect(series.labelStride(width: 522) == 1)
        #expect(series.labelStride(width: 332) == 2)
        #expect(series.labelStride(width: 220) == 3)
        #expect(series.labelStride(width: 0) == 12)
        #expect(series.points.count == 12)
    }

    @Test func snapshotAndRepositoryChangesResetChartIdentity() {
        let initial = StatsService.buildStatsSnapshot(dailyRepoCounts: [:], repositories: [])
        let repo = UUID()
        let chart = WeeklyTrendSeries(stats: initial, repositoryID: repo)
        #expect(chart == WeeklyTrendSeries(stats: initial, repositoryID: repo))
        #expect(chart != WeeklyTrendSeries(stats: initial, repositoryID: nil))
        #expect(chart != WeeklyTrendSeries(stats: initial, repositoryID: UUID()))
        let refreshed = StatsService.buildStatsSnapshot(dailyRepoCounts: [:], repositories: [],
                                                       today: initial.generatedAt.addingTimeInterval(-14 * 86400))
        #expect(chart != WeeklyTrendSeries(stats: refreshed, repositoryID: repo))
    }

    @Test(arguments: [231.5, 390, 672.25])
    func wholePlotIncludesFirstLastAndEmptyColumnsButExcludesAxes(width: CGFloat) {
        let size = CGSize(width: width, height: 210)
        func hit(_ x: CGFloat, _ y: CGFloat) -> Int? {
            WeeklyTrendSelection.index(at: CGPoint(x: x, y: y), size: size, count: 12)
        }
        for column in 0..<12 {
            let x = (CGFloat(column) + 0.5) * width / 12
            #expect(hit(x, 0) == column)
            #expect(hit(x, 209.9) == column)
        }
        #expect(hit(0, 0) == 0)
        #expect(hit(width - 0.01, 0) == 11)
        #expect(hit(-0.01, 0) == nil)
        #expect(hit(width, 0) == nil)
        #expect(hit(0, -0.01) == nil)
        #expect(hit(0, 210) == nil)
        #expect(WeeklyTrendSelection.index(at: .zero, size: .zero, count: 12) == nil)
        #expect(WeeklyTrendSelection.index(at: .zero, size: size, count: 0) == nil)
    }

    @Test func previewTemporarilyOverridesPinAndClickSwitchesOrCancelsIt() {
        var state = WeeklyTrendSelection()
        state.preview = 0
        state.toggle(0)
        state.preview = 11
        #expect(state.active == 11)
        #expect(state.pinned == 0)
        state.preview = nil
        #expect(state.active == 0)
        state.preview = 7
        state.toggle(7)
        state.preview = nil
        #expect(state.active == 7)
        state.toggle(7)
        #expect(state.active == nil)
    }

    @Test func onlyTheInspectedWeekIsEmphasizedAndBlurRestoresThePin() {
        var state = WeeklyTrendSelection()
        #expect((0..<12).allSatisfy { state.highlight(at: $0) == .none })
        state.move(by: 1, count: 12)
        #expect(state.highlight(at: 0) == .preview)
        state.toggle(0)
        #expect(state.highlight(at: 0) == .pinned)
        state.move(by: 1, count: 12)
        #expect(state.highlight(at: 0) == .none)
        #expect(state.highlight(at: 1) == .preview)
        state.preview = nil
        #expect(state.highlight(at: 0) == .pinned)
        #expect(state.highlight(at: 1) == .none)
        state.preview = 0
        state.toggle(0)
        #expect(state.highlight(at: 0) == .preview)
    }

    @Test func keyboardNavigationStaysWithinBoundsAndCanGiveWayToThePointer() {
        var state = WeeklyTrendSelection()
        state.move(by: 1, count: 0)
        #expect(state.active == nil)
        state.move(by: -1, count: 12)
        #expect(state.active == 11)
        state.move(by: 1, count: 12)
        #expect(state.active == 11)
        state.move(by: -1, count: 12)
        #expect(state.active == 10)
        state.toggle(0)
        #expect(state.active == 0)
        state.move(by: -1, count: 12)
        #expect(state.active == 0)
        state.preview = nil
        #expect(state.pinned == 0)
    }
}
