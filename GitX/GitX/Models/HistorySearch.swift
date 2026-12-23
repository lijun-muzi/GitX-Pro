import Foundation

/// Both selected days are inclusive. Use the next local midnight rather than
/// assuming a day is 24 hours or rounding the last timestamp to the second.
struct HistoryDateRange: Hashable, Sendable {
    let start: Date
    let end: Date
    private let endExclusive: Date

    init(from first: Date, through last: Date, calendar: Calendar = .current) {
        start = calendar.startOfDay(for: min(first, last))
        end = calendar.startOfDay(for: max(first, last))
        endExclusive = calendar.dateInterval(of: .day, for: end)?.end ?? end
    }

    static func recent(_ days: Int, today: Date = Date(), calendar: Calendar = .current) -> Self {
        let first = calendar.date(byAdding: .day, value: 1 - max(1, days), to: today) ?? today
        return Self(from: first, through: today, calendar: calendar)
    }

    func contains(_ date: Date) -> Bool { date >= start && date < endExclusive }
}

struct HistorySearch: Hashable, Sendable {
    enum Field: CaseIterable, Sendable {
        case description, commit, author, time
    }

    var text = ""
    // An empty selection represents "All", so the first click selects just one field.
    private(set) var fields: Set<Field> = []
    var dates: HistoryDateRange?

    init(text: String = "", dates: HistoryDateRange? = nil) {
        self.text = text
        self.dates = dates
    }

    mutating func toggle(_ field: Field) {
        if !fields.insert(field).inserted { fields.remove(field) }
        if fields.count == Field.allCases.count { fields.removeAll() }
    }

    mutating func selectAll() { fields.removeAll() }

    var isEmpty: Bool { text.isEmpty && dates == nil }

    /// Scope changes alone have no effect until a keyword is entered.
    var normalized: Self {
        var filter = self
        filter.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter.text.isEmpty { filter.selectAll() }
        return filter
    }

    func matches(_ commit: GitCommit, language: AppLanguage) -> Bool {
        if let dates, !dates.contains(commit.authorDate) { return false }
        guard !text.isEmpty else { return true }
        func includes(_ field: Field) -> Bool { fields.isEmpty || fields.contains(field) }
        func contains(_ value: String) -> Bool { value.localizedCaseInsensitiveContains(text) }

        if includes(.commit), contains(commit.hash) { return true }
        if includes(.description), contains(commit.subject) || contains(commit.body)
            || commit.refs.contains(where: { contains($0.name) }) {
            return true
        }
        if includes(.author), contains(commit.authorName) || contains(commit.authorEmail) { return true }
        guard includes(.time) else { return false }
        if text.allSatisfy({ $0.isNumber || "-: /".contains($0) }) {
            let date = DateDisplay.compactDateTimeString(from: commit.authorDate, language: language)
            if date.contains(text.replacingOccurrences(of: "/", with: "-")) { return true }
        }
        return contains(DateDisplay.relativeString(from: commit.authorDate, language: language))
    }
}
