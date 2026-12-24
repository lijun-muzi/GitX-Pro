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
    var message = ""
    var author = ""
    var email = ""
    var hash = ""
    var ref = ""
    var dates: HistoryDateRange?

    var normalized: Self {
        Self(message: message.trimmingCharacters(in: .whitespacesAndNewlines),
             author: author.trimmingCharacters(in: .whitespacesAndNewlines),
             email: email.trimmingCharacters(in: .whitespacesAndNewlines),
             hash: hash.trimmingCharacters(in: .whitespacesAndNewlines),
             ref: ref.trimmingCharacters(in: .whitespacesAndNewlines),
             dates: dates)
    }

    var isEmpty: Bool {
        message.isEmpty && author.isEmpty && email.isEmpty && hash.isEmpty && ref.isEmpty && dates == nil
    }

    /// All nonempty fields must match the same commit. Dates use the displayed author time.
    func matches(_ commit: GitCommit) -> Bool {
        if let dates, !dates.contains(commit.authorDate) { return false }
        if !hash.isEmpty && !commit.hash.localizedCaseInsensitiveContains(hash) { return false }
        if !author.isEmpty && !commit.authorName.localizedCaseInsensitiveContains(author) { return false }
        if !email.isEmpty && !commit.authorEmail.localizedCaseInsensitiveContains(email) { return false }
        if !ref.isEmpty && !commit.refs.contains(where: { $0.name.localizedCaseInsensitiveContains(ref) }) { return false }
        return message.isEmpty || commit.subject.localizedCaseInsensitiveContains(message)
            || commit.body.localizedCaseInsensitiveContains(message)
    }
}
