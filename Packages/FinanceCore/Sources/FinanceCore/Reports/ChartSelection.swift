import Foundation

/// CHART1 "Interactive reports": which point or slice a touch on a chart stands for. Swift Charts
/// hands the app a raw x value (a date) or a raw angle value (a running total); these pure helpers turn
/// it into the report row it lands on, so the views do no maths.
public enum ChartSelection {
    /// The index of the period that `date` falls in (`[start, end)`). A touch left of the first
    /// period picks the first one and right of the last picks the last (a drag past the edge keeps
    /// the end point selected). nil only for no periods.
    public static func periodIndex(for date: Date, in periods: [DateInterval]) -> Int? {
        guard let first = periods.first, let last = periods.last else { return nil }
        if date < first.start { return 0 }
        if date >= last.end { return periods.count - 1 }
        return Reports.index(of: date, in: periods) ?? nearestIndex(for: date, in: periods)
    }

    /// The month (start date) a touch at `date` picks among `months` (each the start of a calendar
    /// month, chronological). nil only for no months.
    public static func month(for date: Date, in months: [Date], calendar: Calendar) -> Date? {
        let periods = months.compactMap { calendar.dateInterval(of: .month, for: $0) }
        guard let i = periodIndex(for: date, in: periods) else { return nil }
        return months[i]
    }

    /// The slice a donut touch lands on: Swift Charts reports the angle as a running total of the
    /// slice values (0 at the top, the sum at the end). Values below 0 count as 0. A value outside
    /// `0...total` picks the nearest end slice; nil for no positive slice.
    public static func sliceIndex(forRunningValue value: Double, amounts: [Double]) -> Int? {
        let sizes = amounts.map { max($0, 0) }
        guard sizes.contains(where: { $0 > 0 }) else { return nil }
        var running = 0.0
        for (i, size) in sizes.enumerated() where size > 0 {
            running += size
            if value < running { return i }
        }
        return sizes.lastIndex(where: { $0 > 0 })
    }

    /// A gap between periods (they are contiguous from `Reports.periods`, so only for hand-made
    /// input): the closest period by distance to its range.
    static func nearestIndex(for date: Date, in periods: [DateInterval]) -> Int? {
        periods.indices.min { a, b in distance(date, periods[a]) < distance(date, periods[b]) }
    }

    private static func distance(_ date: Date, _ period: DateInterval) -> TimeInterval {
        if date < period.start { return period.start.timeIntervalSince(date) }
        if date >= period.end { return date.timeIntervalSince(period.end) }
        return 0
    }
}

/// One category's spend in one period of a stacked trend chart.
public struct CategoryPeriodAmount: Hashable, Sendable, Identifiable {
    public var start: Date
    public var end: Date
    /// `CategoryTrend.Series.id` of the stack this belongs to.
    public var seriesId: String
    public var amount: Decimal
    public var id: String { "\(start.timeIntervalSinceReferenceDate)-\(seriesId)" }
}

/// CHART1: "Spending over time" split into the largest categories of the whole range (parents, as
/// "Group into parent categories") plus one "Other" stack. Each period's stacks add up to exactly
/// `Reports.spendingOverTime` for that period: every expense is counted once.
public struct CategoryTrend: Hashable, Sendable {
    public struct Series: Hashable, Sendable, Identifiable {
        /// The category id, "uncategorized", or `CategoryTrend.otherId`.
        public var id: String
        public var categoryId: UUID?
        public var name: String
        public var colorHex: String
        public var isOther: Bool
    }

    public static let otherId = "other"
    public static let otherName = "Other"
    public static let otherColorHex = "#AEAEB2"

    /// Largest first; "Other" last when there is one.
    public var series: [Series]
    /// Period-major (all series of the first period, then the next), zero amounts included so a
    /// stack's order is the same in every period.
    public var amounts: [CategoryPeriodAmount]
    /// The period totals, the same values as `Reports.spendingOverTime`.
    public var totals: [PeriodAmount]

    /// Legend label per series id. A repeated name gets " (2)", " (3)" so two stacks never merge
    /// into one colour.
    public var legendLabels: [String: String] {
        var seen: [String: Int] = [:]
        var result: [String: String] = [:]
        for item in series {
            let count = (seen[item.name] ?? 0) + 1
            seen[item.name] = count
            result[item.id] = count == 1 ? item.name : "\(item.name) (\(count))"
        }
        return result
    }
}

extension AccountBalanceSeries {
    /// CHART1: every month any account has a point in, chronological (accounts start in
    /// different months, so no single series has them all).
    public static func months(_ series: [AccountBalanceSeries]) -> [Date] {
        Set(series.flatMap { $0.points.map(\.month) }).sorted()
    }
}

extension CategoryTrend {
    /// CHART2 item 4: the trend with its leading all-zero periods trimmed, so a "Last 12 months"
    /// view that only has spending from July starts in July. Periods after the first with any
    /// spending are never dropped; at least one period is kept.
    public func trimmingLeadingEmptyPeriods() -> CategoryTrend {
        guard totals.count > 1 else { return self }
        let keptStart = totals.first(where: { $0.amount != 0 })?.start ?? totals[totals.count - 1].start
        guard keptStart != totals.first?.start else { return self }
        return CategoryTrend(series: series,
                             amounts: amounts.filter { $0.start >= keptStart },
                             totals: totals.filter { $0.start >= keptStart })
    }
}

extension Reports {
    /// The stacked "Spending over time": the `top` largest categories over `interval` (rolled up to
    /// their parent) each get a stack, the rest are "Other". Transfers and income never count; a
    /// dangling category id is uncategorized (as `spendingByCategory`).
    public static func spendingOverTimeByCategory(transactions: [Transaction], categories: [Category],
                                                  in interval: DateInterval, bucket: ReportBucket,
                                                  calendar: Calendar, top: Int = 4) -> CategoryTrend {
        let ranked = spendingByCategory(transactions: transactions, categories: categories, in: interval,
                                        rollUpToParent: true)
        let keep = Array(ranked.prefix(max(top, 0)))
        let hasOther = ranked.count > keep.count
        var series = keep.map {
            CategoryTrend.Series(id: $0.id, categoryId: $0.categoryId, name: $0.name, colorHex: $0.colorHex,
                                 isOther: false)
        }
        if hasOther {
            series.append(CategoryTrend.Series(id: CategoryTrend.otherId, categoryId: nil,
                                               name: CategoryTrend.otherName,
                                               colorHex: CategoryTrend.otherColorHex, isOther: true))
        }
        let seriesIndex = Dictionary(series.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        let ivs = periods(covering: interval, component: bucket.component, calendar: calendar)
        var grid = Array(repeating: Array(repeating: Decimal(0), count: series.count), count: ivs.count)
        for t in transactions where t.type == .expense && contains(interval, t.date) {
            guard let p = index(of: t.date, in: ivs) else { continue }
            var key = t.categoryId
            if let cid = key, byId[cid] == nil { key = nil }
            if let cid = key, let pid = byId[cid]?.parentId, byId[pid] != nil { key = pid }
            let rowId = key?.uuidString ?? "uncategorized"
            guard let s = seriesIndex[rowId] ?? seriesIndex[CategoryTrend.otherId] else { continue }
            grid[p][s] += t.amount
        }
        var amounts: [CategoryPeriodAmount] = []
        var totals: [PeriodAmount] = []
        for (p, iv) in ivs.enumerated() {
            for (s, item) in series.enumerated() {
                amounts.append(CategoryPeriodAmount(start: iv.start, end: iv.end, seriesId: item.id, amount: grid[p][s]))
            }
            totals.append(PeriodAmount(start: iv.start, end: iv.end, amount: grid[p].reduce(0, +)))
        }
        return CategoryTrend(series: series, amounts: amounts, totals: totals)
    }
}
