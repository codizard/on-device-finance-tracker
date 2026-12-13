import Foundation

/// CHART2 "Chart polish": pure helpers for the Reports charts' x-range.
///   • trimming the leading months that have no data (a "Last 12 months" view that only has data
///     from July should start in July, not show Jan–Jun as flat zero),
///   • telling the current, still-running month apart (drawn "so far": faded bars, a dashed last
///     line segment, a "(so far)" readout).
/// The views do no date maths: they ask these and render the answer.
public enum ChartRange {
    /// Drop the leading elements that are empty, keeping everything from the first non-empty one
    /// onward. Never drops anything after the first non-empty element (a zero month inside the range
    /// stays). Keeps at least one element (the last) when every element is empty.
    public static func trimmingLeadingEmpty<T>(_ items: [T], isEmpty: (T) -> Bool) -> [T] {
        guard !items.isEmpty else { return items }
        if let first = items.firstIndex(where: { !isEmpty($0) }) {
            return Array(items[first...])
        }
        return [items[items.count - 1]]
    }

    /// `true` when `monthStart` is in the same calendar month as `now` — the current, partial month
    /// of a trailing-months range, shown "so far".
    public static func isCurrentMonth(_ monthStart: Date, now: Date, calendar: Calendar) -> Bool {
        calendar.isDate(monthStart, equalTo: now, toGranularity: .month)
    }

    /// The account-balance series with their leading all-empty months trimmed. A month is empty when
    /// every account's point in it is a plain zero (balance 0, not a recorded value, not the "now"
    /// point) or the account has no point there yet — i.e. nothing has happened in any account by
    /// then. Trimming stops at the first month with data; later months are never dropped. Keeps at
    /// least the last month.
    public static func trimmingLeadingEmptyMonths(_ series: [AccountBalanceSeries]) -> [AccountBalanceSeries] {
        let months = AccountBalanceSeries.months(series)
        guard months.count > 1 else { return series }
        func hasData(_ month: Date) -> Bool {
            for s in series {
                if let p = s.points.first(where: { $0.month == month }), !isEmptyPoint(p) { return true }
            }
            return false
        }
        let keptStart = months.first(where: hasData) ?? months[months.count - 1]
        guard keptStart != months.first else { return series }
        return series.map {
            AccountBalanceSeries(accountId: $0.accountId, name: $0.name,
                                 points: $0.points.filter { $0.month >= keptStart })
        }
    }

    /// A balance point that carries no information: a plain zero that is neither a recorded value
    /// nor the "now" point.
    static func isEmptyPoint(_ p: BalancePoint) -> Bool {
        p.balance == 0 && !p.isRecorded && !p.isNow
    }
}
