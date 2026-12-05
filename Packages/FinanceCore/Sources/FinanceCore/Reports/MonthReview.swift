import Foundation

/// "Month in review" (REVIEW1): a one-screen summary of a finished month. Read-only. Every number
/// comes from the same functions as Reports (one number for one thing): income and spending from
/// `Reports.incomeVsExpense`, the categories from `Reports.spendingByCategory` (children rolled up
/// to their parent, as the Dashboard's Top spending), the budget status from `BudgetCalculator`,
/// net worth from `Reports.netWorthOverTime`'s month-end points.
public struct MonthReview: Hashable, Sendable {
    /// One category of the month, with today's monthly limit when it has a budget.
    public struct CategoryLine: Hashable, Sendable, Identifiable {
        public var categoryId: UUID?
        public var name: String
        public var colorHex: String
        public var spent: Decimal
        /// The category's monthly limit (budgets have no history: today's limit); nil = no budget.
        public var budget: Decimal?
        public var status: BudgetStatus?
        public var id: String { categoryId?.uuidString ?? "uncategorized" }
    }

    public static let categoryCount = 5
    public static let expenseCount = 5
    /// The Dashboard line shows on these days of the month (REVIEW1: "on the 1st–5th").
    public static let lineDays = 1...5

    /// `[start, end)` of the month.
    public var month: DateInterval
    public var income: Decimal
    public var spending: Decimal
    public var saved: Decimal { income - spending }
    /// saved / income as a fraction (0.18 = 18 %), rounded to 4 places; nil without income.
    public var savingRate: Decimal?
    /// Largest first, at most `categoryCount`.
    public var categories: [CategoryLine]
    /// Number of categories with spending in the month (the screen says "Top 5 of 9").
    public var categoryTotal: Int
    /// The month's largest expenses, largest first (ties: earlier first), at most `expenseCount`.
    public var biggestExpenses: [Transaction]
    /// Net worth at the end of the month before / of this month; nil when the chart has no point
    /// there (no account had started yet).
    public var netWorthStart: Decimal?
    public var netWorthEnd: Decimal?
    public var netWorthChange: Decimal? {
        guard let netWorthStart, let netWorthEnd else { return nil }
        return netWorthEnd - netWorthStart
    }
    /// Any income or expense in the month (a month with none has nothing to review).
    public var hasActivity: Bool { income != 0 || spending != 0 }

    public init(month: DateInterval, income: Decimal, spending: Decimal, savingRate: Decimal?,
                categories: [CategoryLine], categoryTotal: Int, biggestExpenses: [Transaction],
                netWorthStart: Decimal?, netWorthEnd: Decimal?) {
        self.month = month
        self.income = income
        self.spending = spending
        self.savingRate = savingRate
        self.categories = categories
        self.categoryTotal = categoryTotal
        self.biggestExpenses = biggestExpenses
        self.netWorthStart = netWorthStart
        self.netWorthEnd = netWorthEnd
    }

    /// The review of the month containing `month`. `now` is used only for the net worth series
    /// (a month that hasn't ended has no month-end point). Pass the rows in view (person filter).
    public static func make(month: Date, transactions: [Transaction], categories: [Category], budgets: [Budget],
                            accounts: [Account], valuations: [Valuation], now: Date, calendar: Calendar) -> MonthReview {
        let interval = calendar.dateInterval(of: .month, for: month)
            ?? DateInterval(start: calendar.startOfDay(for: month), duration: 86_400)
        let point = Reports.incomeVsExpense(transactions: transactions, in: interval, calendar: calendar).first
        let income = point?.income ?? 0
        let spending = point?.expense ?? 0
        let saved = income - spending
        let rate: Decimal? = income > 0 ? round(saved / income, scale: 4) : nil

        let spends = Reports.spendingByCategory(transactions: transactions, categories: categories, in: interval,
                                                rollUpToParent: true).filter { $0.amount > 0 }
        let limits = Dictionary(budgets.map { ($0.categoryId, $0) }, uniquingKeysWith: { a, _ in a })
        let lines = spends.prefix(categoryCount).map { s -> CategoryLine in
            let budget = s.categoryId.flatMap { limits[$0] }
            return CategoryLine(categoryId: s.categoryId, name: s.name, colorHex: s.colorHex, spent: s.amount,
                                budget: budget?.monthlyLimit,
                                status: budget.map { BudgetCalculator.status(spent: s.amount, limit: $0.monthlyLimit) })
        }

        let biggest = transactions.enumerated()
            .filter { $0.element.type == .expense && Reports.contains(interval, $0.element.date) }
            .sorted { a, b in
                if a.element.amount != b.element.amount { return a.element.amount > b.element.amount }
                if a.element.date != b.element.date { return a.element.date < b.element.date }
                return a.offset < b.offset
            }
            .prefix(expenseCount).map(\.element)

        var start: Decimal?
        var end: Decimal?
        if let before = calendar.date(byAdding: .month, value: -1, to: interval.start) {
            let points = Reports.netWorthOverTime(accounts: accounts, transactions: transactions, valuations: valuations,
                                                  in: DateInterval(start: before, end: interval.end), now: now,
                                                  calendar: calendar)
            start = points.first { !$0.isNow && $0.month == before }?.balance
            end = points.first { !$0.isNow && $0.month == interval.start }?.balance
        }
        return MonthReview(month: interval, income: income, spending: spending, savingRate: rate,
                           categories: Array(lines), categoryTotal: spends.count, biggestExpenses: Array(biggest),
                           netWorthStart: start, netWorthEnd: end)
    }

    /// Any date in the last finished month (its start).
    public static func lastFinishedMonth(now: Date, calendar: Calendar) -> Date {
        let current = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        return calendar.date(byAdding: .month, value: -1, to: current) ?? current
    }

    /// The stored "seen" value for a month: "2026-10" (Gregorian year and month of `month`).
    public static func seenValue(for month: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: month)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// The month whose review the Dashboard line offers ("October in review is ready"), or nil:
    /// only on the 1st–5th, only when last month had income or spending, and only until that
    /// month's review was opened (`seen` is the stored value; anything else — nil, an older month,
    /// a value this build can't read — counts as not seen).
    public static func readyLineMonth(now: Date, calendar: Calendar, seen: String?, lastMonthHasActivity: Bool) -> Date? {
        let day = calendar.component(.day, from: now)
        guard lineDays.contains(day), lastMonthHasActivity else { return nil }
        let month = lastFinishedMonth(now: now, calendar: calendar)
        return seen == seenValue(for: month, calendar: calendar) ? nil : month
    }

    /// Income or expense (not a transfer) dated in the month containing `month`.
    public static func hasActivity(in month: Date, transactions: [Transaction], calendar: Calendar) -> Bool {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return false }
        return transactions.contains { $0.type != .transfer && Reports.contains(interval, $0.date) }
    }

    static func round(_ value: Decimal, scale: Int) -> Decimal {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, scale, .plain)
        return out
    }
}
