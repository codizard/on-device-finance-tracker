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

/// A balance at the END of a month (all transactions with `date < periodEnd`), or — the last point
/// of a series (`isNow`) — the balance now, which is exactly the headline number (ACC-6).
public struct BalancePoint: Hashable, Sendable, Identifiable {
    /// Start of the month (chart x value). The now point: start of the current month.
    public var month: Date
    /// Exclusive instant the balance is measured at (start of next month); the now point: `now`.
    public var periodEnd: Date
    public var balance: Decimal
    /// The current balance (all recorded rows, `Balances` with no `asOf`), not a month end.
    public var isNow: Bool
    /// The balance comes from a value the user recorded in this point's month (drawn filled; a
    /// derived point is drawn hollow, ACC-8).
    public var isRecorded: Bool
    public var id: Date { month }

    public init(month: Date, periodEnd: Date, balance: Decimal, isNow: Bool = false, isRecorded: Bool = false) {
        self.month = month
        self.periodEnd = periodEnd
        self.balance = balance
        self.isNow = isNow
        self.isRecorded = isRecorded
    }
}

/// When an account counts in a derived series (docs/requirements/ACCOUNTS_NET_WORTH.md §5.5).
public struct AccountActivity: Hashable, Sendable {
    /// Start of the day of the earliest of: first transaction (either side), first recorded value,
    /// `createdAt` (ACC-4). Before it the account contributes nothing.
    public var start: Date
    /// The latest transaction (either side) or recorded value; nil = none.
    public var lastActivity: Date?

    /// Counts in the month-end point of `month` (`[start, end)`): it has started by then, and an
    /// archived account only up to and including the month of its last activity (ACC-5; with no
    /// activity at all, the month it started).
    public func counts(in month: DateInterval, isArchived: Bool) -> Bool {
        guard start < month.end else { return false }
        guard isArchived else { return true }
        return month.start <= (lastActivity ?? start)
    }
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

    /// Per account (input order): the balance at the end of every COMPLETED month (`end <= now`)
    /// covering `interval`, then — when `now` is inside `interval` — a last point "now" (`isNow`).
    /// Month ends include all history before the interval (opening balance + earlier transactions);
    /// an account with recorded points of its family (values of an investment account, balance
    /// updates of any other, A2) uses `Balances`' rule at the month's last instant (its latest point
    /// on or before that day + transactions after the point's day: a step between points).
    /// Derivation rules (ACC-4, ACC-5): an account has points only from the month of its start
    /// (`activity`), an archived one only up to the month of its last activity and no now point.
    /// The now point is `Balances.balances` with no `asOf` — the number every account row shows.
    /// The ONE derivation behind every chart (ACC-GR-18): Reports, the Accounts page, the Dashboard
    /// sparkline and the account detail all call this (or `netWorthOverTime`).
    public static func accountBalancesOverTime(accounts: [Account], transactions: [Transaction],
                                               valuations: [Valuation], in interval: DateInterval, now: Date,
                                               calendar: Calendar) -> [AccountBalanceSeries] {
        let months = periods(covering: interval, component: .month, calendar: calendar).filter { $0.end <= now }
        let sorted = transactions.sorted { $0.date < $1.date }
        let activity = self.activity(accounts: accounts, transactions: transactions, valuations: valuations,
                                     calendar: calendar)
        // Raw month-end balances (every account, every completed month), then the derivation rules.
        var running = Dictionary(accounts.map { ($0.id, $0.openingBalance) }, uniquingKeysWith: { a, _ in a })
        var raw: [[Decimal]] = Array(repeating: [], count: accounts.count)
        var recorded: [[Bool]] = Array(repeating: Array(repeating: false, count: months.count), count: accounts.count)
        var cursor = 0
        for m in months {
            while cursor < sorted.count, sorted[cursor].date < m.end {
                apply(sorted[cursor], to: &running)
                cursor += 1
            }
            for (i, account) in accounts.enumerated() { raw[i].append(running[account.id] ?? 0) }
        }
        // Accounts with points of their own family (values of an investment, balance updates of any
        // other, A2): `Balances`' rule at each month's last instant. Other-family points: never used.
        for (i, account) in accounts.enumerated() {
            let family = account.valuationFamily
            let own = valuations.filter { $0.accountId == account.id && $0.family == family }
            guard !own.isEmpty else { continue }
            let touching = sorted.filter { $0.accountId == account.id || $0.toAccountId == account.id }
            for (mi, m) in months.enumerated() {
                let lastInstant = m.end.addingTimeInterval(-0.001)
                guard let anchor = ValueHistory.anchor(accountId: account.id, family: family, valuations: own,
                                                       asOf: lastInstant, calendar: calendar) else { continue }
                let flows = touching
                    .filter { $0.date >= anchor.nextDayStart && $0.date < m.end }
                    .reduce(Decimal(0)) { $0 + Balances.delta(of: $1, for: account.id) }
                raw[i][mi] = anchor.valuation.value + flows
                recorded[i][mi] = anchor.valuation.date >= m.start
            }
        }
        let includesNow = interval.start <= now && now < interval.end
        let nowMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let current = includesNow
            ? Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            : [:]
        return accounts.enumerated().map { i, account in
            var points: [BalancePoint] = []
            if let span = activity[account.id] {
                for (mi, m) in months.enumerated() where span.counts(in: m, isArchived: account.isArchived) {
                    points.append(BalancePoint(month: m.start, periodEnd: m.end, balance: raw[i][mi],
                                               isRecorded: recorded[i][mi]))
                }
            }
            if includesNow, !account.isArchived {
                let anchor = ValueHistory.anchor(accountId: account.id, family: account.valuationFamily,
                                                 valuations: valuations, asOf: nil, calendar: calendar)
                points.append(BalancePoint(month: nowMonth, periodEnd: now,
                                           balance: current[account.id] ?? account.openingBalance, isNow: true,
                                           isRecorded: anchor.map { $0.valuation.date >= nowMonth } ?? false))
            }
            return AccountBalanceSeries(accountId: account.id, name: account.name, points: points)
        }
    }

    /// Net worth at the end of every completed month covering `interval`, from the month of the
    /// earliest account start (no points before it), then — when `now` is inside `interval` — the
    /// now point, which IS the headline: `Balances.summary(…).total` (non-archived accounts, every
    /// recorded row; ACC-6, ACC-GR-18). Each month end is Σ of the accounts that count in that month
    /// (`AccountActivity`: from its start; an archived account until the month of its last activity).
    /// Empty without accounts.
    public static func netWorthOverTime(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                                        in interval: DateInterval, now: Date, calendar: Calendar) -> [BalancePoint] {
        guard !accounts.isEmpty else { return [] }
        let series = accountBalancesOverTime(accounts: accounts, transactions: transactions, valuations: valuations,
                                             in: interval, now: now, calendar: calendar)
        let activity = self.activity(accounts: accounts, transactions: transactions, valuations: valuations,
                                     calendar: calendar)
        let earliest = activity.values.map(\.start).min() ?? now
        let chartStart = calendar.dateInterval(of: .month, for: earliest)?.start ?? earliest
        var totals: [Date: Decimal] = [:]
        for s in series {
            for p in s.points where !p.isNow { totals[p.month, default: 0] += p.balance }
        }
        var points = periods(covering: interval, component: .month, calendar: calendar)
            .filter { $0.end <= now && $0.start >= chartStart }
            .map { BalancePoint(month: $0.start, periodEnd: $0.end, balance: totals[$0.start] ?? 0) }
        if interval.start <= now && now < interval.end {
            let headline = Balances.summary(accounts: accounts, transactions: transactions, valuations: valuations,
                                            calendar: calendar).total
            points.append(BalancePoint(month: calendar.dateInterval(of: .month, for: now)?.start ?? now,
                                       periodEnd: now, balance: headline, isNow: true))
        }
        return points
    }

    /// The window of the trend charts (Accounts page, Dashboard, account detail): the last
    /// `monthEnds` month ends + now — from the start of the month `monthEnds` months before the
    /// current one to the end of the current month.
    public static func trendInterval(monthEnds: Int = 12, now: Date, calendar: Calendar) -> DateInterval {
        let month = calendar.dateInterval(of: .month, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86_400)
        let start = calendar.date(byAdding: .month, value: -max(monthEnds, 0), to: month.start) ?? month.start
        return DateInterval(start: start, end: month.end)
    }

    /// Start and last activity of every account (ACC-4, ACC-5), one pass over the rows.
    public static func activity(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                                calendar: Calendar) -> [UUID: AccountActivity] {
        var first: [UUID: Date] = [:]
        var last: [UUID: Date] = [:]
        let ids = Set(accounts.map(\.id))
        func note(_ id: UUID, _ date: Date) {
            guard ids.contains(id) else { return }
            if first[id].map({ date < $0 }) ?? true { first[id] = date }
            if last[id].map({ date > $0 }) ?? true { last[id] = date }
        }
        for t in transactions {
            note(t.accountId, t.date)
            if let to = t.toAccountId { note(to, t.date) }
        }
        for v in valuations { note(v.accountId, v.date) }
        var result: [UUID: AccountActivity] = [:]
        for a in accounts {
            let earliest = min(first[a.id] ?? a.createdAt, a.createdAt)
            result[a.id] = AccountActivity(start: calendar.startOfDay(for: earliest), lastActivity: last[a.id])
        }
        return result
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

// MARK: - CHART2: account-balances split into two charts

/// CHART2 item 1: the Account balances report draws two charts so a $492K home and a −$308K
/// mortgage never flatten checking and cash to a line at $0. Each chart gets its own y-scale.
/// The split is by `AccountType`, in FinanceCore so it is tested once and shared.
public enum AccountChartGroup: String, CaseIterable, Sendable, Identifiable {
    /// Everyday money: checking, savings, cash, credit cards and anything uncategorised.
    case cashAndCards
    /// Investment, brokerage and retirement accounts.
    case investments
    /// The biggest balances: property and loans (a home and its mortgage). Apart from investments:
    /// on one scale a $500K home flattens a $40K brokerage line.
    case propertyAndLoans

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cashAndCards: return "Cash & cards"
        case .investments: return "Investments"
        case .propertyAndLoans: return "Property & loans"
        }
    }

    public static func group(for type: AccountType) -> AccountChartGroup {
        switch type {
        case .checking, .savings, .cash, .creditCard, .other: return .cashAndCards
        case .investment: return .investments
        case .loan, .property: return .propertyAndLoans
        }
    }
}

/// One of the two account-balance charts: the group it draws and the series in it. `colorIndex`
/// gives every account a stable Theme.series slot (its position in the full account order), so an
/// account keeps the same colour whichever chart it lands in.
public struct AccountChartSection: Sendable, Identifiable {
    public var group: AccountChartGroup
    public var series: [AccountBalanceSeries]
    public var colorIndex: [UUID: Int]
    public var id: String { group.rawValue }

    public init(group: AccountChartGroup, series: [AccountBalanceSeries], colorIndex: [UUID: Int]) {
        self.group = group
        self.series = series
        self.colorIndex = colorIndex
    }
}

extension Reports {
    /// Split the account-balance series into the chart groups, each in input order, dropping a
    /// group that has no accounts. Order: Cash & cards, Investments, Property & loans.
    public static func accountChartSections(_ series: [AccountBalanceSeries],
                                            accounts: [Account]) -> [AccountChartSection] {
        let typeById = Dictionary(accounts.map { ($0.id, $0.type) }, uniquingKeysWith: { a, _ in a })
        var colorIndex: [UUID: Int] = [:]
        for (i, s) in series.enumerated() { colorIndex[s.accountId] = i }
        var grouped: [AccountChartGroup: [AccountBalanceSeries]] = [:]
        for s in series {
            let g = AccountChartGroup.group(for: typeById[s.accountId] ?? .other)
            grouped[g, default: []].append(s)
        }
        return AccountChartGroup.allCases.compactMap { g in
            guard let ss = grouped[g], !ss.isEmpty else { return nil }
            return AccountChartSection(group: g, series: ss, colorIndex: colorIndex)
        }
    }
}

// MARK: - CHART2: a dominant spending category

extension Reports {
    /// CHART2 items 5+6: the single category that dominates a period's spending — the largest row
    /// when its share is at least `threshold` (default one half). Used to offer "Leave out <name>"
    /// so one huge slice (Housing ~72%) stops squashing the rest. `rows` is the ranked
    /// `spendingByCategory` output (rolled up or not — the grouping the user is looking at). nil when
    /// nothing dominates or there is no spending.
    public static func dominantCategory(_ rows: [CategorySpend], threshold: Decimal = 0.5) -> CategorySpend? {
        guard let top = rows.max(by: { $0.amount < $1.amount }), top.amount > 0 else { return nil }
        return top.fraction >= threshold ? top : nil
    }

    /// The category rows without the one whose `id` matches, fractions recomputed over the remaining
    /// total so the donut re-fills and the shares still read as a percentage of what is shown.
    public static func rows(_ rows: [CategorySpend], excludingId id: String) -> [CategorySpend] {
        let kept = rows.filter { $0.id != id }
        let total = kept.reduce(Decimal(0)) { $0 + $1.amount }
        return kept.map { row in
            var r = row
            r.fraction = total > 0 ? row.amount / total : 0
            return r
        }
    }

    /// Expense transactions with the ones in the rolled-up category `id` dropped (a parent id drops
    /// its children too, matching the roll-up in `spendingByCategory`); income and transfers are kept
    /// untouched. `id == nil` drops the uncategorised expenses. Feed the result back to the report
    /// functions to redraw the trend/lists without that category.
    public static func transactions(_ transactions: [Transaction], excludingRolledUpCategory id: UUID?,
                                     categories: [Category]) -> [Transaction] {
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return transactions.filter { t in
            guard t.type == .expense else { return true }
            var key = t.categoryId
            if let cid = key, byId[cid] == nil { key = nil }
            if let cid = key, let pid = byId[cid]?.parentId, byId[pid] != nil { key = pid }
            return key != id
        }
    }
}
