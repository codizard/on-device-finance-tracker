import Foundation

/// "Year at a glance" (YEAR1): one calendar year's income, spending and saved per month and its
/// category totals. Read-only; the same functions as Reports (`incomeVsExpense`,
/// `spendingByCategory`), so a month here equals Reports → Cash Flow's month.
public struct YearSummary: Hashable, Sendable {
    public var year: Int
    /// `[start, end)` of the calendar year.
    public var interval: DateInterval
    /// January through December; for the current year only through the current month (a month that
    /// hasn't started is not a zero).
    public var months: [IncomeExpensePoint]
    public var income: Decimal { months.reduce(0) { $0 + $1.income } }
    public var spending: Decimal { months.reduce(0) { $0 + $1.expense } }
    public var saved: Decimal { income - spending }
    /// `months` from the first month with any income or spending onward, so a year's chart and
    /// "By month" list start where its money does. The leading run of all-zero months (before any
    /// data) is dropped; a $0 month that falls *after* data starts is kept (it is a real gap, not
    /// "before the data"). Empty when the year has no activity at all.
    public var activeMonths: [IncomeExpensePoint] { Self.trimmingLeadingEmpty(months) }
    /// The year's spending per category, children rolled up to their parent, largest first.
    public var categories: [CategorySpend]

    public static func make(year: Int, transactions: [Transaction], categories: [Category], now: Date,
                            calendar: Calendar) -> YearSummary {
        let interval = yearInterval(year, calendar: calendar)
        let currentMonthStart = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let months = Reports.incomeVsExpense(transactions: transactions, in: interval, calendar: calendar)
            .filter { $0.month <= currentMonthStart }
        let spends = Reports.spendingByCategory(transactions: transactions, categories: categories, in: interval,
                                                rollUpToParent: true).filter { $0.amount > 0 }
        return YearSummary(year: year, interval: interval, months: months, categories: spends)
    }

    /// Drops the leading run of months with neither income nor spending, keeping everything from
    /// the first month with any activity onward (so a $0 month after data starts stays). Returns
    /// an empty array when no month has any activity.
    public static func trimmingLeadingEmpty(_ months: [IncomeExpensePoint]) -> [IncomeExpensePoint] {
        guard let first = months.firstIndex(where: { $0.income != 0 || $0.expense != 0 }) else { return [] }
        return Array(months[first...])
    }

    /// `[Jan 1, next Jan 1)` of `year` in `calendar`.
    public static func yearInterval(_ year: Int, calendar: Calendar) -> DateInterval {
        let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? Date(timeIntervalSince1970: 0)
        let end = calendar.date(byAdding: .year, value: 1, to: start) ?? start.addingTimeInterval(365 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// The years to choose from, newest first: every year with a transaction, and the current one.
    /// A transaction dated after this year (a typo like 2062) adds no year.
    public static func years(transactions: [Transaction], now: Date, calendar: Calendar) -> [Int] {
        let current = calendar.component(.year, from: now)
        var years: Set<Int> = [current]
        for t in transactions {
            let y = calendar.component(.year, from: t.date)
            if y <= current { years.insert(y) }
        }
        return years.sorted(by: >)
    }

    /// The tags on the year's transactions (not transfers' too: every type), each once — case
    /// ignored, the most used spelling (ties: the first in A–Z) — sorted A–Z.
    public static func tags(transactions: [Transaction], year: Int, calendar: Calendar) -> [String] {
        let interval = yearInterval(year, calendar: calendar)
        var spellings: [String: [String: Int]] = [:]
        for t in transactions where Reports.contains(interval, t.date) {
            for tag in t.tags {
                let trimmed = tag.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                spellings[trimmed.lowercased(), default: [:]][trimmed, default: 0] += 1
            }
        }
        return spellings.values.compactMap { counts in
            counts.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
        }.sorted { $0.lowercased() < $1.lowercased() }
    }

    /// True when `transaction` carries `tag` (case and surrounding spaces ignored).
    public static func hasTag(_ transaction: Transaction, _ tag: String) -> Bool {
        let wanted = tag.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return false }
        return transaction.tags.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == wanted }
    }
}
