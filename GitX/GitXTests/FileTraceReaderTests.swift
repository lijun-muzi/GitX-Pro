import Foundation
import Testing
@testable import GitX

struct FileTraceReaderTests {
    private let renamed = FileHistoryEntry(
        hash: "0123abcdef" + String(repeating: "1", count: 30), author: "River Demo", date: .distantPast,
        subject: "整理花园 Summer Notes", status: "R", path: "Leaf/新图.txt", oldPath: "Old Map/春天.txt"
    )
    private let added = FileHistoryEntry(
        hash: String(repeating: "f", count: 40), author: "Cloud Demo", date: .distantPast,
        subject: "Plant bulbs", status: "A", path: "Old Map/春天.txt", oldPath: nil
    )

    @Test func sheetUsesAvailableScreenAndLeavesTitleBarRoom() {
        let target = CGSize(width: 1120, height: 760)
        #expect(FileTraceReaderLayout.sheetSize(for: nil) == target)
        #expect(FileTraceReaderLayout.sheetSize(for: CGSize(width: 1728, height: 1012)) == target)
        #expect(FileTraceReaderLayout.sheetSize(for: CGSize(width: 1024, height: 720)) == CGSize(width: 976, height: 640))
        #expect(FileTraceReaderLayout.sheetSize(for: CGSize(width: 800, height: 600)) == CGSize(width: 752, height: 520))
    }

    @Test func widthAllowsWideHistoryWithoutSqueezingOutCode() {
        let total: CGFloat = 1080
        #expect(FileTraceReaderLayout.listWidth(.nan, in: total) == FileTraceReaderLayout.defaultWidth)
        #expect(FileTraceReaderLayout.listWidth(FileTraceReaderLayout.defaultWidth, in: total) == 340)
        #expect(FileTraceReaderLayout.listWidth(531, in: total) == 531)
        #expect(FileTraceReaderLayout.listWidth(-50, in: total) == 252)
        #expect(FileTraceReaderLayout.listWidth(10_000, in: total) == 620)
        for total: CGFloat in [0, 12, 12.5, 512, 712, 936, 1080] {
            let available = max(0, total - FileTraceReaderLayout.dividerWidth)
            let width = FileTraceReaderLayout.listWidth(620, in: total)
            #expect(width >= 0)
            #expect(available - width >= min(440, available * 0.54))
        }
    }

    @Test func filtersOnlyLoadedEntriesBySubjectAuthorHashAndBothPaths() {
        let page = FileHistory(entries: [renamed, added], hasMore: true)
        var state = FileTraceHistoryState()
        for query in ["花园", "sUMMER nOTES", "  river  ", "0123ABCD", "leaf/新图", renamed.hash] {
            state.query = query
            #expect(state.results(in: page) == [renamed])
        }
        for query in ["春天", "old map/", "DEMO", "\n\t  "] {
            state.query = query
            #expect(state.results(in: page) == page.entries)
        }
        #expect(!state.isFiltering)
        state.query = "unloaded"
        #expect(state.results(in: page).isEmpty)
        #expect(state.isFiltering)
    }

    @Test func hiddenSelectionCannotDriveDiffOrBlameButClearingSearchRestoresIt() {
        var state = FileTraceHistoryState()
        state.select(renamed)
        state.query = "春天"
        #expect(state.visibleSelection == renamed)
        state.query = "bulbs"
        state.select(nil) // List removed the filtered row.
        #expect(state.visibleSelection == nil)
        #expect(state.selection == renamed)
        state.query = ""
        #expect(state.visibleSelection?.origin == renamed.origin)
    }

    @Test func choosingAnotherMatchOrReturningToStartDiscardsPreviousDiff() {
        var state = FileTraceHistoryState()
        state.select(renamed)
        state.query = "bulbs"
        state.select(added)
        state.select(renamed) // A stale event for a row no longer in the list.
        state.query = ""
        #expect(state.visibleSelection == added)
        state.query = "river"
        state.backToStart()
        state.query = ""
        #expect(state.visibleSelection == nil)
        #expect(state.selection == nil)
    }
}
