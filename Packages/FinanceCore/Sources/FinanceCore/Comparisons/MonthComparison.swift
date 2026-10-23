import Foundation

/// Expense change for one category between the two comparison windows. `categoryId == nil` = uncategorized.
public struct CategoryDelta: Hashable, Sendable {
    public var categoryId: UUID?
    public var current: Decimal
    public var previous: Decimal
    /// current - previous (positive = spending more).
    public var delta: Decimal

    public init(categoryId: UUID?, current: Decimal, previous: Decimal, delta: Decimal) {
        self.categoryId = categoryId
        self.current = current
        self.previous = previous
        self.delta = delta
    }
}

/// "This month vs last month / vs average" spending comparison. Expenses only; income and transfers
/// are excluded.
///
/// Month-to-date fairness: `month` is the AS-OF instant, not just a month key. The current window is
/// `[start of month(month), start of the day after month)`; the previous window covers the SAME
/// number of days from the start of the previous month, clamped to that month's end. So on Oct 10
/// you compare Oct 1–10 with Sep 1–10, and passing the last day of a month (e.g. Mar 31) compares
/// whole months (all of Mar vs all of Feb). Pass `Date()` for the dashboard; pass the last day of a
/// past month for a full-month report.
public struct MonthComparison: Hashable, Sendable {
    /// Expense in the current (month-to-date) window.
    public var currentExpense: Decimal
    /// Expense in the matching day-range of the previous month.
    public var previousExpense: Decimal
    /// Average expense of the 3 full calendar months before the current month, rounded to cents.
    /// Months before the earliest expense in `transactions` are not counted (a new user's empty
    /// history does not drag the average down); 0 when there is no prior data.
    public var trailingAverageExpense: Decimal
    /// currentExpense - previousExpense.
    public var delta: Decimal
    /// delta / previousExpense as a FRACTION (0.25 = +25%), rounded to 4 places; nil when previous == 0.
    public var percentChange: Decimal?
    /// Sorted by abs(delta) desc, then current desc, then category id. Categories with zero spend in
    /// both windows are omitted.
    public var categoryDeltas: [CategoryDelta]

    public init(currentExpense: Decimal, previousExpense: Decimal, trailingAverageExpense: Decimal, delta: Decimal,
                percentChange: Decimal?, categoryDeltas: [CategoryDelta]) {
        self.currentExpense = currentExpense
        self.previousExpense = previousExpense
        self.trailingAverageExpense = trailingAverageExpense
        self.delta = delta
        self.percentChange = percentChange
        self.categoryDeltas = categoryDeltas
    }

    /// - Parameter parentOf: optional roll-up (e.g. child -> parent id). When it returns a non-nil id the
    ///   spend is attributed to that id; nil keeps the transaction's own category.
    public static func compare(transactions: [Transaction], month: Date, calendar: Calendar,
                               rollUpTo parentOf: ((UUID) -> UUID?)? = nil) -> MonthComparison {
        let windows = comparisonWindows(asOf: month, calendar: calendar)
        let expenses = transactions.filter { $0.type == .expense }

        func bucket(_ t: Transaction) -> UUID? {
            guard let id = t.categoryId else { return nil }
            return parentOf?(id) ?? id
        }
        func inWindow(_ t: Transaction, _ w: DateInterval) -> Bool { t.date >= w.start && t.date < w.end }

        var current: Decimal = 0, previous: Decimal = 0
        var perCategory: [UUID?: (current: Decimal, previous: Decimal)] = [:]
        for t in expenses {
            if inWindow(t, windows.current) {
                current += t.amount
                perCategory[bucket(t), default: (0, 0)].current += t.amount
            } else if inWindow(t, windows.previous) {
                previous += t.amount
                perCategory[bucket(t), default: (0, 0)].previous += t.amount
            }
        }

        let deltas = perCategory
            .map { CategoryDelta(categoryId: $0.key, current: $0.value.current, previous: $0.value.previous,
                                 delta: $0.value.current - $0.value.previous) }
            .filter { $0.current != 0 || $0.previous != 0 }
            .sorted { a, b in
                let da = abs(a.delta), db = abs(b.delta)
                if da != db { return da > db }
                if a.current != b.current { return a.current > b.current }
                return (a.categoryId?.uuidString ?? "") < (b.categoryId?.uuidString ?? "")
            }

        let delta = current - previous
        let percent: Decimal? = previous == 0 ? nil : round(delta / previous, scale: 4)

        return MonthComparison(currentExpense: current, previousExpense: previous,
                               trailingAverageExpense: trailingAverage(expenses, before: windows.currentMonthStart,
                                                                       calendar: calendar),
                               delta: delta, percentChange: percent, categoryDeltas: deltas)
    }

    // MARK: - Internals

    struct Windows {
        var currentMonthStart: Date
        var current: DateInterval
        var previous: DateInterval
    }

    static func comparisonWindows(asOf: Date, calendar: Calendar) -> Windows {
        let monthStart = calendar.dateInterval(of: .month, for: asOf)?.start ?? calendar.startOfDay(for: asOf)
        let dayStart = calendar.startOfDay(for: asOf)
        let currentEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? asOf
        let dayCount = (calendar.dateComponents([.day], from: monthStart, to: dayStart).day ?? 0) + 1

        let prevStart = calendar.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
        let prevSameDays = calendar.date(byAdding: .day, value: dayCount, to: prevStart) ?? monthStart
        let prevEnd = min(prevSameDays, monthStart)
        return Windows(currentMonthStart: monthStart,
                       current: DateInterval(start: monthStart, end: currentEnd),
                       previous: DateInterval(start: prevStart, end: prevEnd))
    }

    static func trailingAverage(_ expenses: [Transaction], before monthStart: Date, calendar: Calendar) -> Decimal {
        guard let earliest = expenses.map(\.date).min(),
              let earliestMonth = calendar.dateInterval(of: .month, for: earliest)?.start else { return 0 }
        var total: Decimal = 0
        var months = 0
        for back in 1...3 {
            guard let start = calendar.date(byAdding: .month, value: -back, to: monthStart),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { continue }
            if start < earliestMonth { continue }
            months += 1
            total += expenses.filter { $0.date >= start && $0.date < end }.reduce(Decimal(0)) { $0 + $1.amount }
        }
        guard months > 0 else { return 0 }
        return round(total / Decimal(months), scale: 2)
    }

    static func round(_ value: Decimal, scale: Int) -> Decimal {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, scale, .plain)
        return out
    }
}
