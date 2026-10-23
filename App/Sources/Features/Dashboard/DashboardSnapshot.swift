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

    struct CategorySpend: Identifiable {
        let category: CategoryRecord
        let spent: Decimal
        /// 0...1 relative to the largest category this month (bar width only).
        let barFraction: Double
        var id: UUID { category.id }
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
    static let topMoverCount = 3

    let month: MonthSummary
    let upcoming: [UpcomingItem]
    let topCategories: [CategorySpend]
    let balances: [UUID: Decimal]
    let netWorth: Decimal
    let netWorthSummary: NetWorthSummary
    /// Value each investment account's balance starts from (nil = none recorded yet).
    let anchors: [UUID: Valuation]
    /// Transactions flagged `needsReview` (auto-created or imported).
    let reviewCount: Int
    let comparison: SpendingComparison

    /// Gregorian in the device time zone, so "this month" / "today" match what the user sees.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.locale = .current
        return calendar
    }

    init(
        transactions: [TransactionRecord],
        accounts: [AccountRecord],
        categories: [CategoryRecord],
        rules: [RecurringRuleRecord],
        valuations: [ValuationRecord],
        now: Date = Date(),
        calendar: Calendar = DashboardSnapshot.calendar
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
        upcoming = engine.upcoming(domainRules, from: startOfToday, days: Self.upcomingDays).compactMap { (item: DueItem) -> UpcomingItem? in
            guard let rule = ruleById[item.ruleId] else { return nil }
            return UpcomingItem(rule: rule, date: item.date)
        }

        // Top spending parents this month; a parent's spend includes its children (FinanceCore).
        let budgetCalculator = BudgetCalculator(calendar: calendar)
        let categoryIds = Set(categories.map(\.id))
        let parents = categories.filter { record in
            guard !record.isArchived else { return false }
            guard let parentId = record.parentId else { return true }
            return !categoryIds.contains(parentId)
        }
        let spends: [(CategoryRecord, Decimal)] = parents.compactMap { (parent: CategoryRecord) -> (CategoryRecord, Decimal)? in
            let spent = budgetCalculator.spent(
                categoryId: parent.id,
                categories: domainCategories,
                transactions: domainTransactions,
                month: now
            )
            return spent > 0 ? (parent, spent) : nil
        }
        let top = spends.sorted { $0.1 > $1.1 }.prefix(Self.topCategoryCount)
        let largest = top.first?.1 ?? 0
        topCategories = top.map { (pair: (CategoryRecord, Decimal)) -> CategorySpend in
            let ratio: Decimal = largest > 0 ? pair.1 / largest : 0
            return CategorySpend(
                category: pair.0,
                spent: pair.1,
                barFraction: NSDecimalNumber(decimal: ratio).doubleValue
            )
        }

        reviewCount = transactions.filter { $0.needsReview }.count

        // Month-to-date vs the same day-range last month; FinanceCore does all the math and rolls
        // child categories up to their parents.
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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

        let domainValuations = valuations.toDomain()
        balances = Balances.balances(accounts: domainAccounts, transactions: domainTransactions,
                                     valuations: domainValuations, calendar: calendar)
        netWorthSummary = Balances.summary(accounts: domainAccounts, transactions: domainTransactions,
                                           valuations: domainValuations, calendar: calendar)
        netWorth = netWorthSummary.total
        var anchors: [UUID: Valuation] = [:]
        for account in domainAccounts where account.isValueTracked {
            anchors[account.id] = ValueHistory.anchor(accountId: account.id, valuations: domainValuations, asOf: nil,
                                                      calendar: calendar)?.valuation
        }
        self.anchors = anchors
    }
}
