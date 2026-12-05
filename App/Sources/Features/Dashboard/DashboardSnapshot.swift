import Foundation
import FinanceCore

/// Everything the Dashboard shows, computed once per render from SwiftData records.
/// Thin bridge: maps records to FinanceCore values and calls FinanceCore for every number
/// (`Balances`, `BudgetCalculator`, `RecurrenceEngine`). The only arithmetic here is the bar width
/// ratio for display (spent / largest spent).
struct DashboardSnapshot {
    struct UpcomingItem: Identifiable {
        let rule: RecurringRule
        let date: Date
        var id: String { "\(rule.id.uuidString)-\(date.timeIntervalSinceReferenceDate)" }
    }

    /// One row of "Top spending this month". `category == nil` = Uncategorized (no category, or one
    /// that no longer exists): uncategorized spending counts like any other (F1 bug fix).
    struct CategorySpend: Identifiable {
        let category: CategoryRecord?
        let spent: Decimal
        /// 0...1 relative to the largest category this month (bar width only).
        let barFraction: Double
        var id: String { category?.id.uuidString ?? "uncategorized" }
    }

    /// A "Remind me" rule with occurrences due and not yet marked paid: nothing is recorded (so it is
    /// not in spending) until the user marks it paid.
    struct DueReminder: Identifiable {
        let rule: RecurringRule
        /// The oldest unresolved occurrence (what Mark paid records).
        let date: Date
        /// How many occurrences are due in total.
        let count: Int
        /// "Already saved on Oct 1 in Checking." when a saved transaction looks like the one Mark paid
        /// would add (`DuplicateFinder.markPaidMatch`, every person's transactions like the entry form).
        var alreadySaved: String? = nil
        var id: UUID { rule.id }
    }

    /// One category's month-to-date change vs the same day-range last month (from FinanceCore).
    struct CategoryMover: Identifiable {
        let categoryId: UUID?
        /// nil when uncategorized or the id no longer resolves.
        let category: CategoryRecord?
        let current: Decimal
        let previous: Decimal
        let delta: Decimal
        var id: String { categoryId?.uuidString ?? "uncategorized" }
    }

    /// "Spending vs last month": this month-to-date vs the same period last month.
    struct SpendingComparison {
        let currentExpense: Decimal
        let previousExpense: Decimal
        let delta: Decimal
        /// nil when there was no spending last month to compare against.
        let percentChange: Decimal?
        /// Largest absolute changes first (FinanceCore order), zero changes dropped.
        let movers: [CategoryMover]
    }

    static let upcomingDays = 14
    static let topCategoryCount = 5
    /// SORT1: the Dashboard says "N transactions have no category — sort them" from this many.
    static let sortLineMinimum = 5
    static let topMoverCount = 3

    let month: MonthSummary
    let upcoming: [UpcomingItem]
    /// Remind rules with something due, oldest first.
    let dueReminders: [DueReminder]
    /// Date of each account's latest transaction up to today ("Last transaction Oct 21" on its row).
    let latestTransactionDates: [UUID: Date]
    let topCategories: [CategorySpend]
    let balances: [UUID: Decimal]
    let netWorth: Decimal
    let netWorthSummary: NetWorthSummary
    /// The point each account's balance starts from: an investment's latest value, any other
    /// account's latest balance update (A2); nil = none recorded yet.
    let anchors: [UUID: Valuation]
    /// Net worth of the accounts in view over the last 12 month ends + now (A1, ACC-7; the same
    /// `TrendSeries.netWorth` as the Accounts page). The last point is `netWorth`.
    let netWorthPoints: [BalancePoint]
    /// Transactions flagged `needsReview` (auto-created or imported).
    let reviewCount: Int
    /// SORT1: uncategorized non-transfer transactions in view (the "have no category — sort them" line).
    let uncategorizedCount: Int
    let comparison: SpendingComparison
    /// INSIGHT1 "What changed": FinanceCore `Insights.whatChanged` for the transactions in view.
    let insights: [SpendingInsight]
    /// REVIEW1: last month had income or spending in view (the Dashboard line has something to offer).
    let lastMonthHasActivity: Bool

    /// Gregorian in the device time zone, so "this month" / "today" match what the user sees.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.locale = .current
        return calendar
    }

    /// The Dashboard's snapshot for the person filter: the accounts in view and their transactions
    /// and recurring rules (the filter applies once, here). `DashboardView` and the tests use this.
    static func inView(_ filter: PersonFilter, transactions: [TransactionRecord], accounts: [AccountRecord],
                       categories: [CategoryRecord], rules: [RecurringRuleRecord], valuations: [ValuationRecord],
                       now: Date = Date(), calendar: Calendar = DashboardSnapshot.calendar,
                       currencyCode: String? = nil) -> DashboardSnapshot {
        let ids = accounts.ids(for: filter)
        return DashboardSnapshot(
            transactions: transactions.inView(ids),
            accounts: ids.map { ids in accounts.filter { ids.contains($0.id) } } ?? accounts,
            categories: categories,
            rules: rules.inView(ids),
            valuations: valuations,
            now: now,
            calendar: calendar,
            duplicateHistory: (transactions, accounts),
            currencyCode: currencyCode
        )
    }

    init(
        transactions: [TransactionRecord],
        accounts: [AccountRecord],
        categories: [CategoryRecord],
        rules: [RecurringRuleRecord],
        valuations: [ValuationRecord],
        now: Date = Date(),
        calendar: Calendar = DashboardSnapshot.calendar,
        duplicateHistory: (transactions: [TransactionRecord], accounts: [AccountRecord])? = nil,
        currencyCode: String? = nil
    ) {
        let domainTransactions = transactions.toDomain()
        let domainAccounts = accounts.toDomain()
        let domainCategories = categories.toDomain()

        // Month income / expense / net (transfers excluded by FinanceCore).
        month = Balances.monthSummary(transactions: domainTransactions, month: now, calendar: calendar)

        // Upcoming recurring items in (start of today, +14 days]. Corrupt rules map to nil and are skipped.
        let domainRules = rules.compactMap { $0.toDomain() }
        let ruleById = Dictionary(domainRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let engine = RecurrenceEngine(calendar: calendar)
        let startOfToday = calendar.startOfDay(for: now)
        let upcomingAll = engine.upcoming(domainRules, from: startOfToday, days: Self.upcomingDays).compactMap { (item: DueItem) -> UpcomingItem? in
            guard let rule = ruleById[item.ruleId] else { return nil }
            return UpcomingItem(rule: rule, date: item.date)
        }

        // Remind rules with occurrences due: shown on the Upcoming card until marked paid.
        var dueReminders: [DueReminder] = []
        var dueIndex: [UUID: Int] = [:]
        for item in engine.dueItems(domainRules.filter { $0.mode == .remind }, asOf: now) {
            if let index = dueIndex[item.ruleId] {
                let row = dueReminders[index]
                dueReminders[index] = DueReminder(rule: row.rule, date: row.date, count: row.count + 1)
            } else if let rule = ruleById[item.ruleId] {
                dueIndex[item.ruleId] = dueReminders.count
                dueReminders.append(DueReminder(rule: rule, date: item.date, count: 1))
            }
        }
        if !dueReminders.isEmpty {
            // Mark paid's "Already saved" note: matched against everyone's transactions (a partner's
            // entry counts, as in the entry form), the account named from every account.
            let history = duplicateHistory.map { $0.transactions.toDomain() } ?? domainTransactions
            let names = duplicateHistory?.accounts ?? accounts
            for i in dueReminders.indices {
                if let match = DuplicateFinder.markPaidMatch(rule: dueReminders[i].rule, occurrence: dueReminders[i].date,
                                                             in: history, calendar: calendar) {
                    dueReminders[i].alreadySaved = DuplicateWarning.sentence(match, accounts: names, now: now)
                }
            }
        }
        self.dueReminders = dueReminders
        // An occurrence already due (today, earlier this morning) shows once: as the due reminder.
        let dueKeys = Set(engine.dueItems(domainRules.filter { $0.mode == .remind }, asOf: now)
            .map { "\($0.ruleId)-\($0.date.timeIntervalSinceReferenceDate)" })
        upcoming = upcomingAll.filter { !dueKeys.contains("\($0.rule.id)-\($0.date.timeIntervalSinceReferenceDate)") }

        // Top spending this month, parents with their children rolled up, and uncategorized spending
        // (no category, or a deleted one) as its own row — every expense counts (FinanceCore Reports).
        let categoryIds = Set(categories.map(\.id))
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let monthInterval = calendar.dateInterval(of: .month, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86_400)
        let spends = Reports.spendingByCategory(transactions: domainTransactions, categories: domainCategories,
                                                in: monthInterval, rollUpToParent: true)
            .filter { $0.amount > 0 }
        let top = spends.prefix(Self.topCategoryCount)
        let largest = top.first?.amount ?? 0
        topCategories = top.map { (spend: FinanceCore.CategorySpend) -> CategorySpend in
            let ratio: Decimal = largest > 0 ? spend.amount / largest : 0
            return CategorySpend(
                category: spend.categoryId.flatMap { categoryById[$0] },
                spent: spend.amount,
                barFraction: NSDecimalNumber(decimal: ratio).doubleValue
            )
        }

        reviewCount = transactions.filter { $0.needsReview }.count
        uncategorizedCount = UncategorizedGroups.count(domainTransactions, categories: domainCategories)

        // Month-to-date vs the same day-range last month; FinanceCore does all the math and rolls
        // child categories up to their parents.
        // child id -> parent id, only when the parent still exists (an orphan stays on its own id).
        let parentById: [UUID: UUID] = Dictionary(
            categories.compactMap { (record: CategoryRecord) -> (UUID, UUID)? in
                guard let parentId = record.parentId, categoryIds.contains(parentId) else { return nil }
                return (record.id, parentId)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let monthComparison = MonthComparison.compare(
            transactions: domainTransactions,
            month: now,
            calendar: calendar,
            rollUpTo: { (id: UUID) -> UUID? in parentById[id] }
        )
        // FinanceCore already sorts categoryDeltas by abs(delta) descending.
        let movers = monthComparison.categoryDeltas
            .filter { $0.delta != 0 }
            .prefix(Self.topMoverCount)
            .map { (item: CategoryDelta) -> CategoryMover in
                CategoryMover(
                    categoryId: item.categoryId,
                    category: item.categoryId.flatMap { categoryById[$0] },
                    current: item.current,
                    previous: item.previous,
                    delta: item.delta
                )
            }
        comparison = SpendingComparison(
            currentExpense: monthComparison.currentExpense,
            previousExpense: monthComparison.previousExpense,
            delta: monthComparison.delta,
            percentChange: monthComparison.percentChange,
            movers: Array(movers)
        )

        insights = Insights.whatChanged(transactions: domainTransactions, categories: domainCategories, asOf: now,
                                        calendar: calendar, currencyCode: currencyCode)
        lastMonthHasActivity = MonthReview.hasActivity(in: MonthReview.lastFinishedMonth(now: now, calendar: calendar),
                                                       transactions: domainTransactions, calendar: calendar)

        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        latestTransactionDates = Balances.latestTransactionDates(transactions: domainTransactions,
                                                                 before: startOfTomorrow)

        let domainValuations = valuations.toDomain()
        balances = Balances.balances(accounts: domainAccounts, transactions: domainTransactions,
                                     valuations: domainValuations, calendar: calendar)
        netWorthSummary = Balances.summary(accounts: domainAccounts, transactions: domainTransactions,
                                           valuations: domainValuations, calendar: calendar)
        netWorth = netWorthSummary.total
        netWorthPoints = TrendSeries.netWorth(accounts: domainAccounts, transactions: domainTransactions,
                                              valuations: domainValuations, now: now, calendar: calendar)
        var anchors: [UUID: Valuation] = [:]
        for account in domainAccounts {
            // Its own family only: a value of an investment, a balance update of any other (A2).
            anchors[account.id] = ValueHistory.anchor(accountId: account.id, family: account.valuationFamily,
                                                      valuations: domainValuations, asOf: nil,
                                                      calendar: calendar)?.valuation
        }
        self.anchors = anchors
    }
}
