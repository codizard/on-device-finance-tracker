import Foundation

/// Expense total for one category in a period. `categoryId == nil` = uncategorized.
public struct CategorySpend: Hashable, Sendable, Identifiable {
    public var categoryId: UUID?
    public var name: String
    public var colorHex: String
    public var amount: Decimal
    /// Share of the period's total expense (0...1).
    public var fraction: Decimal

    public var id: String { categoryId?.uuidString ?? "uncategorized" }
}

public enum ReportBucket: String, Hashable, Sendable, CaseIterable {
    case week
    case month

    var component: Calendar.Component { self == .week ? .weekOfYear : .month }
}

/// One `[start, end)` period with an amount.
public struct PeriodAmount: Hashable, Sendable, Identifiable {
    public var start: Date
    public var end: Date
    public var amount: Decimal
    public var id: Date { start }
}

public struct IncomeExpensePoint: Hashable, Sendable, Identifiable {
    /// Start of the month.
    public var month: Date
    public var income: Decimal
    public var expense: Decimal
    public var net: Decimal { income - expense }
    public var id: Date { month }
}

/// Balance at the END of a period (all transactions with `date < periodEnd`).
public struct BalancePoint: Hashable, Sendable, Identifiable {
    /// Start of the month (chart x value).
    public var month: Date
    /// Exclusive instant the balance is measured at (start of next month).
    public var periodEnd: Date
    public var balance: Decimal
    public var id: Date { month }
}

public struct AccountBalanceSeries: Hashable, Sendable, Identifiable {
    public var accountId: UUID
    public var name: String
    public var points: [BalancePoint]
    public var id: UUID { accountId }
}

public enum Reports {
    public static let uncategorizedName = "Uncategorized"
    public static let uncategorizedColorHex = "#8E8E93"

    /// Expense spend per category in `[interval.start, interval.end)`, largest first.
    /// With `rollUpToParent`, child spend is added to its parent (unknown parent ids stay as-is).
    /// Transfers and income are excluded.
    public static func spendingByCategory(transactions: [Transaction], categories: [Category],
                                          in interval: DateInterval, rollUpToParent: Bool = false) -> [CategorySpend] {
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var totals: [UUID?: Decimal] = [:]
        var grand: Decimal = 0
        for t in transactions where t.type == .expense && contains(interval, t.date) {
            var key = t.categoryId
            if let cid = key, byId[cid] == nil { key = nil } // dangling id -> uncategorized
            if rollUpToParent, let cid = key, let pid = byId[cid]?.parentId, byId[pid] != nil { key = pid }
            totals[key, default: 0] += t.amount
            grand += t.amount
        }
        let rows = totals.map { key, amount -> CategorySpend in
            let c = key.flatMap { byId[$0] }
            return CategorySpend(categoryId: key, name: c?.name ?? uncategorizedName,
                                 colorHex: c?.colorHex ?? uncategorizedColorHex, amount: amount,
                                 fraction: grand > 0 ? amount / grand : 0)
        }
        return rows.sorted {
            if $0.amount != $1.amount { return $0.amount > $1.amount }
            return $0.name.lowercased() < $1.name.lowercased()
        }
    }

    /// Expense spend per week/month bucket covering `interval` (zero-filled, chronological).
    /// `categoryIds` restricts to those categories (pass a parent AND its children to include both).
    public static func spendingOverTime(transactions: [Transaction], in interval: DateInterval, bucket: ReportBucket,
                                        calendar: Calendar, categoryIds: Set<UUID>? = nil) -> [PeriodAmount] {
        let ivs = periods(covering: interval, component: bucket.component, calendar: calendar)
        var buckets = ivs.map { PeriodAmount(start: $0.start, end: $0.end, amount: 0) }
        for t in transactions where t.type == .expense && contains(interval, t.date) {
            if let ids = categoryIds { guard let c = t.categoryId, ids.contains(c) else { continue } }
            if let i = index(of: t.date, in: ivs) {
                buckets[i].amount += t.amount
            }
        }
        return buckets
    }

    /// Monthly income vs expense covering `interval` (zero-filled). Transfers excluded.
    public static func incomeVsExpense(transactions: [Transaction], in interval: DateInterval,
                                       calendar: Calendar) -> [IncomeExpensePoint] {
        let months = periods(covering: interval, component: .month, calendar: calendar)
        var points = months.map { IncomeExpensePoint(month: $0.start, income: 0, expense: 0) }
        for t in transactions where t.type != .transfer && contains(interval, t.date) {
            guard let i = index(of: t.date, in: months) else { continue }
            if t.type == .income { points[i].income += t.amount } else { points[i].expense += t.amount }
        }
        return points
    }

    /// End-of-month balance for each account (input order) for every month covering `interval`.
    /// Includes all history before the interval (opening balance + earlier transactions). A
    /// value-tracked account uses `Balances`' rule at the month's last instant: its latest value on
    /// or before that day + transactions after the value's day (a step between values).
    public static func accountBalancesOverTime(accounts: [Account], transactions: [Transaction],
                                               valuations: [Valuation],
                                               in interval: DateInterval, calendar: Calendar) -> [AccountBalanceSeries] {
        let months = periods(covering: interval, component: .month, calendar: calendar)
        let sorted = transactions.sorted { $0.date < $1.date }
        var running = Dictionary(accounts.map { ($0.id, $0.openingBalance) }, uniquingKeysWith: { a, _ in a })
        var series = accounts.map { AccountBalanceSeries(accountId: $0.id, name: $0.name, points: []) }
        var cursor = 0
        for m in months {
            while cursor < sorted.count, sorted[cursor].date < m.end {
                apply(sorted[cursor], to: &running)
                cursor += 1
            }
            for i in series.indices {
                series[i].points.append(BalancePoint(month: m.start, periodEnd: m.end,
                                                     balance: running[series[i].accountId] ?? 0))
            }
        }
        for (i, account) in accounts.enumerated() where account.isValueTracked {
            let own = valuations.filter { $0.accountId == account.id }
            guard !own.isEmpty else { continue }
            let touching = sorted.filter { $0.accountId == account.id || $0.toAccountId == account.id }
            for (mi, m) in months.enumerated() {
                let lastInstant = m.end.addingTimeInterval(-0.001)
                guard let anchor = ValueHistory.anchor(accountId: account.id, valuations: own, asOf: lastInstant,
                                                       calendar: calendar) else { continue }
                let flows = touching
                    .filter { $0.date >= anchor.nextDayStart && $0.date < m.end }
                    .reduce(Decimal(0)) { $0 + Balances.delta(of: $1, for: account.id) }
                series[i].points[mi].balance = anchor.valuation.value + flows
            }
        }
        return series
    }

    /// End-of-month net worth (Σ non-archived account balances) for every month covering `interval`.
    public static func netWorthOverTime(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                                        in interval: DateInterval, calendar: Calendar) -> [BalancePoint] {
        let active = accounts.filter { !$0.isArchived }
        let series = accountBalancesOverTime(accounts: active, transactions: transactions, valuations: valuations,
                                             in: interval, calendar: calendar)
        let months = periods(covering: interval, component: .month, calendar: calendar)
        return months.enumerated().map { i, m in
            BalancePoint(month: m.start, periodEnd: m.end,
                         balance: series.reduce(Decimal(0)) { $0 + $1.points[i].balance })
        }
    }

    // MARK: - Helpers

    /// Calendar periods from the one containing `interval.start` through the one containing the
    /// last instant of `interval` (end is exclusive). Empty for an empty interval.
    public static func periods(covering interval: DateInterval, component: Calendar.Component,
                               calendar: Calendar) -> [DateInterval] {
        guard interval.duration > 0, var current = calendar.dateInterval(of: component, for: interval.start) else { return [] }
        var result: [DateInterval] = []
        while current.start < interval.end, result.count < 10_000 {
            result.append(current)
            guard let next = calendar.dateInterval(of: component, for: current.end) else { break }
            current = next
        }
        return result
    }

    static func contains(_ interval: DateInterval, _ date: Date) -> Bool {
        date >= interval.start && date < interval.end
    }

    static func index(of date: Date, in periods: [DateInterval]) -> Int? {
        // Periods are chronological and contiguous: binary search.
        var lo = 0, hi = periods.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if date < periods[mid].start { hi = mid - 1 } else if date >= periods[mid].end { lo = mid + 1 } else { return mid }
        }
        return nil
    }

    static func apply(_ t: Transaction, to balances: inout [UUID: Decimal]) {
        switch t.type {
        case .income:
            if balances[t.accountId] != nil { balances[t.accountId]! += t.amount }
        case .expense:
            if balances[t.accountId] != nil { balances[t.accountId]! -= t.amount }
        case .transfer:
            if balances[t.accountId] != nil { balances[t.accountId]! -= t.amount }
            if let to = t.toAccountId, balances[to] != nil { balances[to]! += t.amount }
        }
    }
}
