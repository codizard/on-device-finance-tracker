import Foundation

/// WIDGET1: what the Home Screen / Lock Screen widgets show, written by the app into its App Group
/// container and read by the widget extension (which never opens the store). Display strings and
/// numbers only: no merchants, notes or account names — only the next bill's name. With App Lock on
/// it holds no amounts at all (`locked`).
public struct WidgetSnapshot: Codable, Hashable, Sendable {
    /// Bumped only when a field is removed or re-meant; a newer file is ignored by an older widget.
    public static let currentVersion = 1

    public struct Amount: Codable, Hashable, Sendable {
        public var value: Decimal
        /// Formatted in the user's currency, e.g. "$1,234.56".
        public var text: String

        public init(value: Decimal, text: String) {
            self.value = value
            self.text = text
        }
    }

    public struct Spending: Codable, Hashable, Sendable {
        /// Expenses this month so far (month start through the end of today; transfers never count).
        public var thisMonth: Amount
        /// Expenses in the same day-range of last month.
        public var lastMonthToDate: Amount
        /// "vs $812.40 last month" (always present; "Nothing last month" when last month had none).
        public var comparisonText: String
    }

    public struct BudgetLine: Codable, Hashable, Sendable {
        /// The category name.
        public var name: String
        /// limit − spent; negative when over.
        public var remaining: Amount
        /// "$42.10 left" / "$12.00 over".
        public var remainingText: String
        /// spent / limit, clamped to 0…1 (bar width only).
        public var fraction: Double
        /// `BudgetStatus` raw value: under, approaching, over.
        public var status: String
    }

    public struct Bill: Codable, Hashable, Sendable {
        /// The rule's name (or its merchant when the name is empty).
        public var name: String
        public var amount: Amount
        /// The occurrence's day (the widget formats it, so "today" stays right as days pass).
        public var date: Date
        /// true when the occurrence is already due and not marked paid (a "Remind me" rule).
        public var isDue: Bool
    }

    public var version: Int
    public var generatedAt: Date
    /// App Lock is on: nothing below is filled ("Locked — open My Private Tally").
    public var isLocked: Bool
    /// Sample data is loaded: the widget labels its numbers "Sample".
    public var isSample: Bool
    /// "November".
    public var monthTitle: String
    /// The month the numbers are for; from `validUntil` on (the next month) the widget asks to open
    /// the app instead of showing last month's spending as this month's.
    public var monthStart: Date
    public var validUntil: Date
    public var spending: Spending?
    /// Up to three budgets, closest to (or over) their limit first.
    public var budgets: [BudgetLine]
    public var netWorth: Amount?
    public var reviewCount: Int?
    public var nextBill: Bill?

    public static let lockedText = "Locked — open My Private Tally"
    public static let sampleLabel = "Sample"

    public init(version: Int = WidgetSnapshot.currentVersion, generatedAt: Date, isLocked: Bool, isSample: Bool,
                monthTitle: String, monthStart: Date, validUntil: Date, spending: Spending?, budgets: [BudgetLine],
                netWorth: Amount?, reviewCount: Int?, nextBill: Bill?) {
        self.version = version
        self.generatedAt = generatedAt
        self.isLocked = isLocked
        self.isSample = isSample
        self.monthTitle = monthTitle
        self.monthStart = monthStart
        self.validUntil = validUntil
        self.spending = spending
        self.budgets = budgets
        self.netWorth = netWorth
        self.reviewCount = reviewCount
        self.nextBill = nextBill
    }

    /// true when the snapshot holds any amount or count (never for a locked one).
    public var holdsAmounts: Bool {
        spending != nil || !budgets.isEmpty || netWorth != nil || reviewCount != nil || nextBill != nil
    }

    /// The month changed since the app wrote this: don't show its numbers as this month's.
    public func isStale(at date: Date) -> Bool { date >= validUntil }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// nil for damaged data and for a file of a newer version (the widget then asks to open the app).
    public static func decode(_ data: Data) -> WidgetSnapshot? {
        guard let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              snapshot.version <= currentVersion else { return nil }
        return snapshot
    }
}

/// Builds the widget snapshot from domain values. Pure: every number comes from the same FinanceCore
/// code as the Dashboard (`MonthComparison`, `BudgetCalculator`, `Balances.summary`,
/// `RecurrenceEngine`), for the whole household.
public enum WidgetSnapshotBuilder {
    public static let budgetCount = 3
    /// How far ahead the next bill is looked for.
    public static let billHorizonDays = 45

    public struct Input {
        public var transactions: [Transaction]
        public var accounts: [Account]
        public var categories: [Category]
        public var budgets: [Budget]
        public var rules: [RecurringRule]
        public var valuations: [Valuation]
        public var appLockEnabled: Bool
        public var hasSampleData: Bool
        public var now: Date
        public var calendar: Calendar
        /// Money in the user's currency ("$1,234.56").
        public var format: (Decimal) -> String

        public init(transactions: [Transaction], accounts: [Account], categories: [Category], budgets: [Budget],
                    rules: [RecurringRule], valuations: [Valuation], appLockEnabled: Bool, hasSampleData: Bool,
                    now: Date, calendar: Calendar, format: @escaping (Decimal) -> String) {
            self.transactions = transactions
            self.accounts = accounts
            self.categories = categories
            self.budgets = budgets
            self.rules = rules
            self.valuations = valuations
            self.appLockEnabled = appLockEnabled
            self.hasSampleData = hasSampleData
            self.now = now
            self.calendar = calendar
            self.format = format
        }
    }

    public static func build(_ input: Input) -> WidgetSnapshot {
        let calendar = input.calendar
        let now = input.now
        let month = calendar.dateInterval(of: .month, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86_400)
        let monthTitle = monthName(of: month.start, calendar: calendar)

        // App Lock: no amounts, no counts, no names — not even the sample flag.
        guard !input.appLockEnabled else {
            return WidgetSnapshot(generatedAt: now, isLocked: true, isSample: false, monthTitle: monthTitle,
                                  monthStart: month.start, validUntil: month.end, spending: nil, budgets: [],
                                  netWorth: nil, reviewCount: nil, nextBill: nil)
        }
        let amount = { (value: Decimal) in WidgetSnapshot.Amount(value: value, text: input.format(value)) }

        // Spent this month so far vs the same day-range last month (the Dashboard's comparison card).
        let comparison = MonthComparison.compare(transactions: input.transactions, month: now, calendar: calendar)
        let spending = WidgetSnapshot.Spending(
            thisMonth: amount(comparison.currentExpense),
            lastMonthToDate: amount(comparison.previousExpense),
            comparisonText: comparison.previousExpense > 0
                ? "vs \(input.format(comparison.previousExpense)) last month"
                : "Nothing last month")

        // Budgets of active categories, closest to (or over) their limit first.
        let activeCategories = Dictionary(input.categories.filter { !$0.isArchived }.map { ($0.id, $0) },
                                          uniquingKeysWith: { first, _ in first })
        let calculator = BudgetCalculator(calendar: calendar)
        let progress = input.budgets
            .filter { activeCategories[$0.categoryId] != nil }
            .map { calculator.progress(for: $0, categories: input.categories, transactions: input.transactions, month: now) }
            .sorted { lhs, rhs in
                if lhs.fraction != rhs.fraction { return lhs.fraction > rhs.fraction }
                let l = activeCategories[lhs.budget.categoryId]?.name ?? ""
                let r = activeCategories[rhs.budget.categoryId]?.name ?? ""
                return (l, lhs.budget.id.uuidString) < (r, rhs.budget.id.uuidString)
            }
        let budgets = progress.prefix(budgetCount).map { (p: BudgetProgress) -> WidgetSnapshot.BudgetLine in
            let fraction = min(max(NSDecimalNumber(decimal: p.fraction).doubleValue, 0), 1)
            return WidgetSnapshot.BudgetLine(
                name: activeCategories[p.budget.categoryId]?.name ?? "",
                remaining: amount(p.remaining),
                remainingText: p.remaining < 0 ? "\(input.format(-p.remaining)) over" : "\(input.format(p.remaining)) left",
                fraction: fraction,
                status: p.status.rawValue)
        }

        let netWorth = Balances.summary(accounts: input.accounts, transactions: input.transactions,
                                        valuations: input.valuations, calendar: calendar).total

        return WidgetSnapshot(
            generatedAt: now, isLocked: false, isSample: input.hasSampleData, monthTitle: monthTitle,
            monthStart: month.start, validUntil: month.end, spending: spending, budgets: Array(budgets),
            netWorth: amount(netWorth),
            reviewCount: input.transactions.filter(\.needsReview).count,
            nextBill: nextBill(rules: input.rules, now: now, calendar: calendar, amount: amount))
    }

    /// The next expense bill: a "Remind me" occurrence already due and not marked paid, else the next
    /// occurrence of any active expense rule from today on (within `billHorizonDays`).
    static func nextBill(rules: [RecurringRule], now: Date, calendar: Calendar,
                         amount: (Decimal) -> WidgetSnapshot.Amount) -> WidgetSnapshot.Bill? {
        let expenseRules = rules.filter { $0.type == .expense && $0.isActive }
        let byId = Dictionary(expenseRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let engine = RecurrenceEngine(calendar: calendar)
        let due = engine.dueItems(expenseRules.filter { $0.mode == .remind }, asOf: now).first
        let startOfToday = calendar.startOfDay(for: now)
        let upcoming = engine.upcoming(expenseRules, from: startOfToday, days: billHorizonDays)
            .first { $0.date > now }
        guard let item = due ?? upcoming, let rule = byId[item.ruleId] else { return nil }
        let name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? rule.merchant : rule.name
        return WidgetSnapshot.Bill(name: name, amount: amount(rule.amount), date: item.date, isDue: due != nil)
    }

    static func monthName(of date: Date, calendar: Calendar) -> String {
        let index = calendar.component(.month, from: date) - 1
        let names = calendar.standaloneMonthSymbols
        return names.indices.contains(index) ? names[index] : ""
    }
}

/// The app's deep links from the widgets and reminders (`financetracker://…`), handled by `RootView.onOpenURL`
/// before a file URL is passed to the import flow.
public enum WidgetLink: String, Hashable, Sendable, CaseIterable {
    /// The To review queue.
    case review
    /// Just open the app (Dashboard).
    case open
    /// NOTIFY1: a bill reminder → Recurring, "Due now".
    case due
    /// NOTIFY1: a budget heads-up → Budgets.
    case budgets

    public static let scheme = "financetracker"

    public var url: URL { URL(string: "\(Self.scheme)://\(rawValue)")! }

    /// nil for anything that is not one of the app's links (files from "Open in…" are `file:` URLs).
    public static func parse(_ url: URL) -> WidgetLink? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        return WidgetLink(rawValue: (url.host ?? "").lowercased()) ?? .open
    }
}
