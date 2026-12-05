import Foundation

// DESKTOP1.1 "Reports in the browser": the read-only JSON of the desktop page's report views
// (DATA_FORMAT.md "Open on desktop JSON" — internal and unstable). Every number is the result of
// the SAME FinanceCore function the phone's screen calls (one derivation): Reports.netWorthOverTime,
// Reports.spendingByCategory, CashForecast.make, SubscriptionFinder.find, Insights.whatChanged,
// MonthReview.make, YearSummary.make, HouseholdReport.make, Performance.summary / allocation. This
// file only maps those results to JSON. Pure; nothing here writes anything.
//
// The desktop page has no person filter: every report is for everyone (the phone's "Everyone").

/// What the report builders read: the base input plus the rows only reports need, and the phone's
/// own device settings (read, never written).
public struct DesktopReportInput {
    public var base: DesktopViews.Input
    public var rules: [RecurringRule]
    public var holdings: [Holding]
    /// The phone's "Not a subscription" list (`hiddenSubscriptionIds`), read only.
    public var hiddenSubscriptions: Set<String>
    /// The phone's Cash ahead floor (`cashAheadFloor`), read only.
    public var cashFloor: Decimal?
    /// The partner's name when set (Settings); nil → no "Me & partner".
    public var partnerName: String?
    /// The phone's words for a frequency ("Monthly", "Every 3 weeks").
    public var frequencyLabel: (Frequency) -> String

    public init(base: DesktopViews.Input, rules: [RecurringRule], holdings: [Holding], hiddenSubscriptions: Set<String>,
                cashFloor: Decimal?, partnerName: String?, frequencyLabel: @escaping (Frequency) -> String) {
        self.base = base
        self.rules = rules
        self.holdings = holdings
        self.hiddenSubscriptions = hiddenSubscriptions
        self.cashFloor = cashFloor
        let name = partnerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.partnerName = name.isEmpty ? nil : name
        self.frequencyLabel = frequencyLabel
    }
}

// MARK: - JSON

public struct DesktopReportIndex: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public var id: String
        public var title: String
    }
    public var reports: [Item]
}

public struct DesktopNetWorthReport: Codable, Hashable, Sendable {
    public struct Point: Codable, Hashable, Sendable {
        /// "2026-10".
        public var month: String
        /// "Oct 2026" (the month end) or "Now".
        public var label: String
        /// The day the balance is for ("2026-10-31", or today for the now point).
        public var day: String
        public var balance: DesktopMoney
        public var isNow: Bool
    }
    public var points: [Point]
    /// "Up $12,400.00 since Oct 2025"; nil with fewer than two points.
    public var changeText: String?
    public var current: DesktopMoney?
}

public struct DesktopSpendingReport: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        public var name: String
        /// "#RRGGBB" (the category's colour; the page shows the name and amount too).
        public var colorHex: String
        public var amount: DesktopMoney
        public var previous: DesktopMoney
        /// amount − previous.
        public var change: DesktopMoney
        /// "$12.00 more than October" / "$3.00 less than October" / "Same as October".
        public var changeText: String
        /// Share of this month's spending, 0…1.
        public var fraction: Double
    }
    public var month: String
    public var monthTitle: String
    public var previousMonth: String
    public var previousMonthTitle: String
    public var parents: Bool
    public var total: DesktopMoney
    public var previousTotal: DesktopMoney
    public var totalChangeText: String
    /// This month's categories (largest first), then categories spent only last month.
    public var rows: [Row]
}

public struct DesktopCashReport: Codable, Hashable, Sendable {
    public struct Day: Codable, Hashable, Sendable {
        public var day: String
        public var balance: DesktopMoney
        public var withTypical: DesktopMoney?
    }
    public struct Event: Codable, Hashable, Sendable {
        public var day: String
        public var name: String
        public var type: String
        public var amount: DesktopMoney
        public var isOverdue: Bool
        public var balanceAfter: DesktopMoney
    }
    public struct Warning: Codable, Hashable, Sendable {
        public var text: String
        public var belowZero: Bool
    }
    /// false when no cash account is in the forecast (the rest is empty).
    public var available: Bool
    public var horizon: Int
    public var accounts: [String]
    public var startBalance: DesktopMoney?
    public var days: [Day]
    public var events: [Event]
    public var lowestText: String
    public var lowest: DesktopMoney?
    public var lowestDay: String?
    public var lowestWithTypicalText: String?
    public var warnings: [Warning]
    public var typicalWarnings: [Warning]
    public var typicalPerDay: DesktopMoney?
    public var floor: DesktopMoney?
}

public struct DesktopSubscriptionsReport: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var amount: DesktopMoney
        public var frequency: String
        public var monthly: DesktopMoney
        public var yearly: DesktopMoney
        public var category: String?
        public var account: String
        public var lastCharged: String?
        public var nextExpected: String?
        public var isRule: Bool
        /// "Price went up from $15.49 to $17.99 on Oct 3"; nil without a change.
        public var priceChangeText: String?
        public var looksCancelled: Bool
    }
    public var items: [Item]
    public var monthlyTotal: DesktopMoney
    public var yearlyTotal: DesktopMoney
    public var cancelledCount: Int
    public var hiddenCount: Int
}

public struct DesktopChangesReport: Codable, Hashable, Sendable {
    public struct Line: Codable, Hashable, Sendable {
        /// above, below, onTrack, newMerchant.
        public var kind: String
        public var name: String
        public var text: String
        public var current: DesktopMoney
        public var usual: DesktopMoney
    }
    public var month: String
    public var monthTitle: String
    public var lines: [Line]
}

public struct DesktopMonthReviewReport: Codable, Hashable, Sendable {
    public struct Category: Codable, Hashable, Sendable {
        public var name: String
        public var colorHex: String
        public var spent: DesktopMoney
        public var budget: DesktopMoney?
        /// under, approaching, over; nil without a budget.
        public var status: String?
    }
    public struct Expense: Codable, Hashable, Sendable {
        public var day: String
        public var merchant: String
        public var category: String?
        public var account: String
        public var amount: DesktopMoney
    }
    public var month: String
    public var monthTitle: String
    public var hasActivity: Bool
    public var income: DesktopMoney
    public var spending: DesktopMoney
    public var saved: DesktopMoney
    /// "32%" when something was saved; nil otherwise.
    public var savingRateText: String?
    public var categories: [Category]
    public var categoryTotal: Int
    public var biggestExpenses: [Expense]
    public var netWorthStart: DesktopMoney?
    public var netWorthEnd: DesktopMoney?
    public var netWorthChange: DesktopMoney?
}

public struct DesktopYearReport: Codable, Hashable, Sendable {
    public struct Month: Codable, Hashable, Sendable {
        public var month: String
        public var title: String
        public var income: DesktopMoney
        public var spending: DesktopMoney
        public var net: DesktopMoney
    }
    public struct Category: Codable, Hashable, Sendable {
        public var name: String
        public var amount: DesktopMoney
        public var fraction: Double
    }
    public var year: Int
    public var years: [Int]
    public var months: [Month]
    public var income: DesktopMoney
    public var spending: DesktopMoney
    public var saved: DesktopMoney
    public var categories: [Category]
}

public struct DesktopHouseholdReport: Codable, Hashable, Sendable {
    public struct Column: Codable, Hashable, Sendable {
        /// me, partner, joint.
        public var owner: String
        public var title: String
        public var income: DesktopMoney
        public var spending: DesktopMoney
        public var saved: DesktopMoney
        public var categories: [Category]
    }
    public struct Category: Codable, Hashable, Sendable {
        public var name: String
        public var amount: DesktopMoney
    }
    public struct Move: Codable, Hashable, Sendable {
        public var from: String
        public var to: String
        public var amount: DesktopMoney
        public var count: Int
    }
    public struct Shared: Codable, Hashable, Sendable {
        public var month: String
        public var me: DesktopMoney
        public var partner: DesktopMoney
        public var text: String
    }
    /// "2026-11", "3m" or "year".
    public var period: String
    public var periodTitle: String
    public var partnerName: String
    public var hasActivity: Bool
    public var columns: [Column]
    public var totalIncome: DesktopMoney
    public var totalSpending: DesktopMoney
    public var totalSaved: DesktopMoney
    public var jointHalfMe: DesktopMoney
    public var jointHalfPartner: DesktopMoney
    public var moves: [Move]
    public var shared: [Shared]
    public var sharedFromJoint: DesktopMoney
}

public struct DesktopInvestmentsReport: Codable, Hashable, Sendable {
    public struct Slice: Codable, Hashable, Sendable {
        public var assetClass: String
        public var title: String
        public var value: DesktopMoney
        /// "62.5%"; nil when the total is not positive.
        public var shareText: String?
        public var fraction: Double
        public var holdings: Int
    }
    public var hasHoldings: Bool
    public var value: DesktopMoney
    public var hasGain: Bool
    public var costBasis: DesktopMoney
    public var gain: DesktopMoney
    /// "+12.3%"; nil without a cost basis.
    public var gainPercentText: String?
    public var coverageText: String
    public var slices: [Slice]
    public var allocationTotal: DesktopMoney
    public var oldestDay: String?
    public var newestDay: String?
    public var accountsCovered: Int
    public var accountsWithoutHoldings: Int
}

/// One report's answer (the router encodes the case's value).
public enum DesktopReport: Encodable {
    case index(DesktopReportIndex)
    case netWorth(DesktopNetWorthReport)
    case spending(DesktopSpendingReport)
    case cash(DesktopCashReport)
    case subscriptions(DesktopSubscriptionsReport)
    case changes(DesktopChangesReport)
    case month(DesktopMonthReviewReport)
    case year(DesktopYearReport)
    case household(DesktopHouseholdReport)
    case investments(DesktopInvestmentsReport)

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .index(let v): try c.encode(v)
        case .netWorth(let v): try c.encode(v)
        case .spending(let v): try c.encode(v)
        case .cash(let v): try c.encode(v)
        case .subscriptions(let v): try c.encode(v)
        case .changes(let v): try c.encode(v)
        case .month(let v): try c.encode(v)
        case .year(let v): try c.encode(v)
        case .household(let v): try c.encode(v)
        case .investments(let v): try c.encode(v)
        }
    }
}

// MARK: - Builders

public enum DesktopReports {
    /// The report paths, in the page's order (all GET, all behind the session; `DesktopRouter`).
    public enum Kind: String, CaseIterable, Sendable {
        case netWorth = "net-worth"
        case spending
        case cash
        case subscriptions
        case changes
        case month
        case year
        case household
        case investments

        public var path: String { "/api/reports/" + rawValue }

        public var title: String {
            switch self {
            case .netWorth: return "Net worth"
            case .spending: return "Spending"
            case .cash: return "Cash ahead"
            case .subscriptions: return "Subscriptions"
            case .changes: return "What changed"
            case .month: return "Month in review"
            case .year: return "Year at a glance"
            case .household: return "Me & partner"
            case .investments: return "Investments"
            }
        }
    }

    public static let indexPath = "/api/reports"

    /// The report for `kind`, or nil when it doesn't exist for this store (Me & partner without a
    /// partner name) — the router answers 404 then.
    public static func report(_ kind: Kind, input: DesktopReportInput, query: [String: String]) -> DesktopReport? {
        switch kind {
        case .netWorth: return .netWorth(netWorth(input))
        case .spending: return .spending(spending(input, month: month(query, input), parents: query["parents"] != "0"))
        case .cash: return .cash(cash(input, horizon: horizon(query)))
        case .subscriptions: return .subscriptions(subscriptions(input))
        case .changes: return .changes(changes(input))
        case .month:
            let month = query["month"].flatMap { DesktopViews.parseMonth($0, calendar: input.base.calendar) }
                ?? MonthReview.lastFinishedMonth(now: input.base.now, calendar: input.base.calendar)
            return .month(monthReview(input, month: month))
        case .year: return .year(year(input, year: query["year"].flatMap { Int($0) }))
        case .household: return household(input, period: query["period"]).map { .household($0) }
        case .investments: return .investments(investments(input))
        }
    }

    public static func index(_ input: DesktopReportInput) -> DesktopReportIndex {
        DesktopReportIndex(reports: Kind.allCases.filter { $0 != .household || input.partnerName != nil }.map { k in
            .init(id: k.rawValue, title: k == .household ? "Me & \(input.partnerName ?? "partner")" : k.title)
        })
    }

    static func month(_ query: [String: String], _ input: DesktopReportInput) -> Date {
        query["month"].flatMap { DesktopViews.parseMonth($0, calendar: input.base.calendar) } ?? input.base.now
    }

    /// 30, 60 or 90 (anything else is 30, the phone's default).
    public static func horizon(_ query: [String: String]) -> Int {
        query["days"].flatMap { Int($0) }.flatMap { CashForecast.Horizon(rawValue: $0)?.rawValue } ?? CashForecast.Horizon.days30.rawValue
    }

    static func money(_ value: Decimal, _ input: DesktopReportInput) -> DesktopMoney {
        DesktopMoney(value, format: input.base.format)
    }

    static func double(_ value: Decimal) -> Double {
        min(max(NSDecimalNumber(decimal: value).doubleValue, 0), 1)
    }

    static func day(_ date: Date, _ input: DesktopReportInput) -> String {
        DesktopViews.dayKey(date, calendar: input.base.calendar)
    }

    // Net worth over time: the trend window of the phone's charts (last 12 month ends + now).
    public static func netWorth(_ input: DesktopReportInput) -> DesktopNetWorthReport {
        let b = input.base
        let points = Reports.netWorthOverTime(accounts: b.accounts, transactions: b.transactions, valuations: b.valuations,
                                              in: Reports.trendInterval(now: b.now, calendar: b.calendar), now: b.now,
                                              calendar: b.calendar)
        let rows = points.map { p in
            DesktopNetWorthReport.Point(month: DesktopViews.monthKey(p.month, calendar: b.calendar),
                                        label: p.isNow ? "Now" : BalanceTrend.monthYear(p.month, calendar: b.calendar, wide: false),
                                        day: day(p.isNow ? b.now : p.periodEnd.addingTimeInterval(-1), input),
                                        balance: money(p.balance, input), isNow: p.isNow)
        }
        return DesktopNetWorthReport(points: rows,
                                     changeText: BalanceTrend(points: points)?.text(money: b.format, calendar: b.calendar),
                                     current: points.last.map { money($0.balance, input) })
    }

    // Spending by category for a month, with last month beside it.
    public static func spending(_ input: DesktopReportInput, month: Date, parents: Bool) -> DesktopSpendingReport {
        let b = input.base
        let interval = DesktopViews.monthInterval(containing: month, calendar: b.calendar)
        let previousStart = b.calendar.date(byAdding: .month, value: -1, to: interval.start) ?? interval.start
        let previous = DesktopViews.monthInterval(containing: previousStart, calendar: b.calendar)
        let now = Reports.spendingByCategory(transactions: b.transactions, categories: b.categories, in: interval,
                                             rollUpToParent: parents)
        let before = Reports.spendingByCategory(transactions: b.transactions, categories: b.categories, in: previous,
                                                rollUpToParent: parents)
        let previousName = b.calendar.standaloneMonthSymbols[(b.calendar.component(.month, from: previous.start) - 1) % 12]
        func changeText(_ change: Decimal) -> String {
            if change == 0 { return "Same as \(previousName)" }
            return change > 0 ? "\(b.format(change)) more than \(previousName)" : "\(b.format(-change)) less than \(previousName)"
        }
        let beforeById = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nowIds = Set(now.map(\.id))
        var rows = now.map { s -> DesktopSpendingReport.Row in
            let prev = beforeById[s.id]?.amount ?? 0
            return .init(name: s.name, colorHex: s.colorHex, amount: money(s.amount, input), previous: money(prev, input),
                         change: money(s.amount - prev, input), changeText: changeText(s.amount - prev), fraction: double(s.fraction))
        }
        rows += before.filter { !nowIds.contains($0.id) }.map { s in
            .init(name: s.name, colorHex: s.colorHex, amount: money(0, input), previous: money(s.amount, input),
                  change: money(-s.amount, input), changeText: changeText(-s.amount), fraction: 0)
        }
        let total = now.reduce(Decimal(0)) { $0 + $1.amount }
        let previousTotal = before.reduce(Decimal(0)) { $0 + $1.amount }
        return DesktopSpendingReport(month: DesktopViews.monthKey(interval.start, calendar: b.calendar),
                                     monthTitle: DesktopViews.monthTitle(interval.start, calendar: b.calendar),
                                     previousMonth: DesktopViews.monthKey(previous.start, calendar: b.calendar),
                                     previousMonthTitle: DesktopViews.monthTitle(previous.start, calendar: b.calendar),
                                     parents: parents, total: money(total, input), previousTotal: money(previousTotal, input),
                                     totalChangeText: changeText(total - previousTotal), rows: rows)
    }

    // Cash ahead (FORECAST1): everyone's cash accounts, the phone's floor.
    public static func cash(_ input: DesktopReportInput, horizon: Int) -> DesktopCashReport {
        let b = input.base
        guard let f = CashForecast.make(accounts: b.accounts, transactions: b.transactions, valuations: b.valuations,
                                        rules: input.rules, filter: .everyone, now: b.now, horizon: horizon,
                                        floor: input.cashFloor, calendar: b.calendar) else {
            return DesktopCashReport(available: false, horizon: horizon, accounts: [], startBalance: nil, days: [], events: [],
                                     lowestText: "No checking, savings or cash account to forecast.", lowest: nil, lowestDay: nil,
                                     lowestWithTypicalText: nil, warnings: [], typicalWarnings: [], typicalPerDay: nil,
                                     floor: input.cashFloor.map { money($0, input) })
        }
        let names = Dictionary(b.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func warnings(_ typical: Bool) -> [DesktopCashReport.Warning] {
            f.warnings(typical: typical, money: b.format, calendar: b.calendar).map { .init(text: $0.text, belowZero: $0.belowZero) }
        }
        return DesktopCashReport(
            available: true, horizon: f.horizon, accounts: f.accountIds.compactMap { names[$0] },
            startBalance: money(f.startBalance, input),
            days: f.days.map { .init(day: day($0.date, input), balance: money($0.balance, input),
                                     withTypical: $0.withTypical.map { money($0, input) }) },
            events: f.events.map { .init(day: day($0.day, input), name: $0.name, type: $0.type.rawValue, amount: money($0.amount, input),
                                         isOverdue: $0.isOverdue, balanceAfter: money($0.balanceAfter, input)) },
            lowestText: f.lowestText(money: b.format, calendar: b.calendar), lowest: money(f.lowest.balance, input),
            lowestDay: day(f.lowest.date, input),
            lowestWithTypicalText: f.lowestWithTypicalText(money: b.format, calendar: b.calendar),
            warnings: warnings(false), typicalWarnings: f.typical == nil ? [] : warnings(true),
            typicalPerDay: f.typical.map { money($0.perDay, input) }, floor: f.floor.map { money($0, input) })
    }

    // Subscriptions (SUBS1): everyone's, without the ones the phone hid.
    public static func subscriptions(_ input: DesktopReportInput) -> DesktopSubscriptionsReport {
        let b = input.base
        let list = SubscriptionFinder.find(transactions: b.transactions, rules: input.rules, hidden: input.hiddenSubscriptions,
                                           asOf: b.now, calendar: b.calendar)
        let accounts = Dictionary(b.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let categories = Dictionary(b.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let items = list.items.map { s -> DesktopSubscriptionsReport.Item in
            var change: String?
            if let p = s.priceChange {
                change = "Price went \(p.to > p.from ? "up" : "down") from \(b.format(p.from)) to \(b.format(p.to)) on "
                    + CashForecast.shortDate(p.date, calendar: b.calendar)
            }
            return .init(id: s.id, name: s.name, amount: money(s.amount, input), frequency: input.frequencyLabel(s.frequency),
                         monthly: money(s.monthlyCostRounded, input), yearly: money(RecurringDetector.roundCents(s.yearlyCost), input),
                         category: s.categoryId.flatMap { categories[$0] }, account: accounts[s.accountId] ?? "",
                         lastCharged: s.lastCharged.map { day($0, input) }, nextExpected: s.nextExpected.map { day($0, input) },
                         isRule: s.ruleId != nil, priceChangeText: change, looksCancelled: s.looksCancelled)
        }
        return DesktopSubscriptionsReport(items: items, monthlyTotal: money(list.monthlyTotal, input),
                                          yearlyTotal: money(list.yearlyTotal, input), cancelledCount: list.cancelledCount,
                                          hiddenCount: list.hidden.count)
    }

    // What changed this month (INSIGHT1), month to date.
    public static func changes(_ input: DesktopReportInput) -> DesktopChangesReport {
        let b = input.base
        let lines = Insights.whatChanged(transactions: b.transactions, categories: b.categories, asOf: b.now, calendar: b.calendar,
                                         currencyCode: b.currencyCode)
        let start = DesktopViews.monthInterval(containing: b.now, calendar: b.calendar).start
        return DesktopChangesReport(
            month: DesktopViews.monthKey(start, calendar: b.calendar), monthTitle: DesktopViews.monthTitle(start, calendar: b.calendar),
            lines: lines.map { i in
                let kind: String
                switch i.kind {
                case .above: kind = "above"
                case .below: kind = "below"
                case .onTrack: kind = "onTrack"
                case .newMerchant: kind = "newMerchant"
                }
                return .init(kind: kind, name: i.name, text: i.text(money: b.format), current: money(i.current, input),
                             usual: money(i.usual, input))
            })
    }

    // Month in review (REVIEW1).
    public static func monthReview(_ input: DesktopReportInput, month: Date) -> DesktopMonthReviewReport {
        let b = input.base
        let r = MonthReview.make(month: month, transactions: b.transactions, categories: b.categories, budgets: b.budgets,
                                 accounts: b.accounts, valuations: b.valuations, now: b.now, calendar: b.calendar)
        let accounts = Dictionary(b.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let categories = Dictionary(b.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var rate: String?
        if let s = r.savingRate, r.saved >= 0 { rate = Performance.shareText(s, digits: 0) }
        return DesktopMonthReviewReport(
            month: DesktopViews.monthKey(r.month.start, calendar: b.calendar),
            monthTitle: DesktopViews.monthTitle(r.month.start, calendar: b.calendar), hasActivity: r.hasActivity,
            income: money(r.income, input), spending: money(r.spending, input), saved: money(r.saved, input), savingRateText: rate,
            categories: r.categories.map { .init(name: $0.name, colorHex: $0.colorHex, spent: money($0.spent, input),
                                                 budget: $0.budget.map { money($0, input) }, status: $0.status?.rawValue) },
            categoryTotal: r.categoryTotal,
            biggestExpenses: r.biggestExpenses.map { t in
                .init(day: day(t.date, input), merchant: t.merchant, category: t.categoryId.flatMap { categories[$0] },
                      account: accounts[t.accountId] ?? "", amount: money(t.amount, input))
            },
            netWorthStart: r.netWorthStart.map { money($0, input) }, netWorthEnd: r.netWorthEnd.map { money($0, input) },
            netWorthChange: r.netWorthChange.map { money($0, input) })
    }

    // Year at a glance (YEAR1) — the table only (the phone's CSV export is not offered here).
    public static func year(_ input: DesktopReportInput, year: Int?) -> DesktopYearReport {
        let b = input.base
        let years = YearSummary.years(transactions: b.transactions, now: b.now, calendar: b.calendar)
        let chosen = year.flatMap { years.contains($0) ? $0 : nil } ?? years.first ?? b.calendar.component(.year, from: b.now)
        let s = YearSummary.make(year: chosen, transactions: b.transactions, categories: b.categories, now: b.now, calendar: b.calendar)
        return DesktopYearReport(
            year: chosen, years: years,
            months: s.months.map { p in
                .init(month: DesktopViews.monthKey(p.month, calendar: b.calendar),
                      title: DesktopViews.monthTitle(p.month, calendar: b.calendar),
                      income: money(p.income, input), spending: money(p.expense, input), net: money(p.net, input))
            },
            income: money(s.income, input), spending: money(s.spending, input), saved: money(s.saved, input),
            categories: s.categories.map { .init(name: $0.name, amount: money($0.amount, input), fraction: double($0.fraction)) })
    }

    /// "2026-11" (a month), "3m" (the last three months) or "year" (this year); anything else is
    /// this month. nil without a partner name.
    public static func household(_ input: DesktopReportInput, period raw: String?) -> DesktopHouseholdReport? {
        guard let partner = input.partnerName else { return nil }
        let b = input.base
        let period: HouseholdPeriod
        let key: String
        let title: String
        switch raw {
        case "3m":
            period = .lastThreeMonths; key = "3m"; title = "Last 3 months"
        case "year":
            period = .thisYear; key = "year"; title = "This year"
        default:
            let m = raw.flatMap { DesktopViews.parseMonth($0, calendar: b.calendar) } ?? b.now
            period = .month(m)
            key = DesktopViews.monthKey(m, calendar: b.calendar)
            title = DesktopViews.monthTitle(m, calendar: b.calendar)
        }
        let r = HouseholdReport.make(accounts: b.accounts, transactions: b.transactions, categories: b.categories, period: period,
                                     now: b.now, calendar: b.calendar)
        func name(_ owner: AccountOwner) -> String {
            switch owner {
            case .me: return "Me"
            case .partner: return partner
            case .joint: return "Joint"
            }
        }
        let half = r.jointHalf
        return DesktopHouseholdReport(
            period: key, periodTitle: title, partnerName: partner, hasActivity: r.hasActivity,
            columns: r.columns.map { c in
                .init(owner: c.owner.rawValue, title: name(c.owner), income: money(c.income, input), spending: money(c.spending, input),
                      saved: money(c.saved, input), categories: c.categories.map { .init(name: $0.name, amount: money($0.amount, input)) })
            },
            totalIncome: money(r.totalIncome, input), totalSpending: money(r.totalSpending, input), totalSaved: money(r.totalSaved, input),
            jointHalfMe: money(half.me, input), jointHalfPartner: money(half.partner, input),
            moves: r.moves.map { .init(from: name($0.from), to: name($0.to), amount: money($0.amount, input), count: $0.count) },
            shared: r.shared.map { s in
                .init(month: DesktopViews.monthKey(s.month, calendar: b.calendar), me: money(s.me, input), partner: money(s.partner, input),
                      text: s.text(partnerName: partner, money: b.format))
            },
            sharedFromJoint: money(r.sharedFromJoint, input))
    }

    // Investments (PERF1): gain and allocation across every investment account.
    public static func investments(_ input: DesktopReportInput) -> DesktopInvestmentsReport {
        let b = input.base
        let summary = Performance.summary(accounts: b.accounts, valuations: b.valuations, holdings: input.holdings, calendar: b.calendar)
        let allocation = Performance.allocation(accounts: b.accounts, valuations: b.valuations, holdings: input.holdings,
                                                calendar: b.calendar)
        return DesktopInvestmentsReport(
            hasHoldings: !allocation.isEmpty, value: money(summary.value, input), hasGain: summary.hasGain,
            costBasis: money(summary.costBasis, input), gain: money(summary.gain, input),
            gainPercentText: summary.hasGain ? summary.gainFraction.map { Performance.percentText($0) } : nil,
            coverageText: summary.coverageText,
            slices: allocation.slices.map { s in
                .init(assetClass: s.assetClass.rawValue, title: s.assetClass.title, value: money(s.value, input),
                      shareText: s.fraction.map { Performance.shareText($0) }, fraction: s.fraction.map(double) ?? 0, holdings: s.holdings)
            },
            allocationTotal: money(allocation.total, input), oldestDay: allocation.oldestDate.map { day($0, input) },
            newestDay: allocation.newestDate.map { day($0, input) }, accountsCovered: allocation.accountsCovered,
            accountsWithoutHoldings: allocation.accountsWithoutHoldings)
    }
}
