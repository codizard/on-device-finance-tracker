import Foundation

/// ASK1 "Ask My Private Tally": the short spoken / dialog answers of the read-only App Intents (Siri,
/// Shortcuts, Spotlight). Pure: every number comes from the SAME FinanceCore code the screens use —
/// `MonthComparison` (Dashboard "Spending vs last month"), `BudgetCalculator` (Budgets),
/// `Balances.summary` / `Balances.balances` (Dashboard net worth, Accounts), `RecurrenceEngine` (Dashboard
/// Upcoming) and the review flag (To review). Each answer has a value function (tested for equality
/// with the screens) and a sentence builder; the builders apply App Lock (no numbers at all) and say
/// when sample data is included (sample data counts exactly like on the Dashboard).
public enum AskAnswers {
    /// App Lock is on: no amounts, counts or names.
    public static let lockedAnswer = "Open My Private Tally to see that."
    /// A restore / erase / import holds the data gate: never read a half-replaced store.
    public static let busyAnswer = "My Private Tally is busy restoring or importing. Try again in a moment."
    /// Appended when sample data is loaded (its numbers count, as on the Dashboard).
    public static let sampleNote = "This includes sample data."
    /// "This week" for bills: today and the next 6 days.
    public static let billDays = 7
    /// Bills named in the answer; the rest are counted ("and 2 more").
    public static let billsNamed = 3

    public struct Input {
        public var transactions: [Transaction]
        public var accounts: [Account]
        public var categories: [Category]
        public var budgets: [Budget]
        public var rules: [RecurringRule]
        public var valuations: [Valuation]
        public var appLockEnabled: Bool
        public var hasSampleData: Bool
        /// The partner's name from Settings (nil / blank: "Partner").
        public var partnerName: String?
        public var now: Date
        public var calendar: Calendar
        /// Money in the user's currency ("$1,234.56", the app's `Money.format`).
        public var format: (Decimal) -> String

        public init(transactions: [Transaction], accounts: [Account], categories: [Category], budgets: [Budget],
                    rules: [RecurringRule], valuations: [Valuation], appLockEnabled: Bool, hasSampleData: Bool,
                    partnerName: String?, now: Date, calendar: Calendar, format: @escaping (Decimal) -> String) {
            self.transactions = transactions
            self.accounts = accounts
            self.categories = categories
            self.budgets = budgets
            self.rules = rules
            self.valuations = valuations
            self.appLockEnabled = appLockEnabled
            self.hasSampleData = hasSampleData
            self.partnerName = partnerName
            self.now = now
            self.calendar = calendar
            self.format = format
        }
    }

    // MARK: - Spending this month

    /// The filter in effect: only a household has one (as on the Dashboard); a single user is "everyone".
    public static func effectiveFilter(_ person: PersonFilter, accounts: [Account]) -> PersonFilter {
        PersonFilter.isHousehold(accounts) ? person : .everyone
    }

    /// Month-to-date spending vs the same day-range last month — the Dashboard's `MonthComparison` on
    /// the transactions in view for `person`. With a category: that category and its direct children
    /// (the Dashboard's roll-up of a child into its parent, and the Budgets screen's rule).
    public static func spending(_ input: Input, categoryId: UUID?, person: PersonFilter) -> MonthComparison {
        let ids = effectiveFilter(person, accounts: input.accounts).accountIds(input.accounts)
        var transactions = input.transactions.filter { PersonFilter.includes($0, accountIds: ids) }
        if let categoryId {
            let scope = categoryScope(categoryId, categories: input.categories)
            transactions = transactions.filter { $0.categoryId.map(scope.contains) ?? false }
        }
        return MonthComparison.compare(transactions: transactions, month: input.now, calendar: input.calendar)
    }

    /// "You've spent $1,240.00 this month — $180.00 less than this time last month."
    public static func spentSentence(_ input: Input, categoryId: UUID?, person: PersonFilter) -> String {
        guard !input.appLockEnabled else { return lockedAnswer }
        let filter = effectiveFilter(person, accounts: input.accounts)
        let comparison = spending(input, categoryId: categoryId, person: filter)
        let subject = spendingSubject(filter, household: PersonFilter.isHousehold(input.accounts),
                                      partnerName: input.partnerName)
        var what = "\(subject) \(input.format(comparison.currentExpense))"
        if let categoryId {
            what += " on \(categoryName(categoryId, categories: input.categories))"
        }
        let sentence = what + " this month — " + comparisonPhrase(current: comparison.currentExpense,
                                                                   previous: comparison.previousExpense,
                                                                   format: input.format) + "."
        return withSampleNote(sentence, input)
    }

    /// "$180.00 less than this time last month" / "$30.00 more …" / "the same as …" / "nothing by this
    /// time last month".
    public static func comparisonPhrase(current: Decimal, previous: Decimal, format: (Decimal) -> String) -> String {
        if previous == 0 {
            return current == 0 ? "the same as this time last month" : "nothing by this time last month"
        }
        let delta = current - previous
        if delta == 0 { return "the same as this time last month" }
        return delta < 0 ? "\(format(-delta)) less than this time last month"
            : "\(format(delta)) more than this time last month"
    }

    static func spendingSubject(_ filter: PersonFilter, household: Bool, partnerName: String?) -> String {
        switch filter {
        case .everyone: return household ? "Together you've spent" : "You've spent"
        case .me: return "You've spent"
        case .partner: return "\(partnerDisplayName(partnerName)) has spent"
        }
    }

    // MARK: - Budget left

    /// The Budgets screen's progress for this category's budget (its spend includes direct children);
    /// nil when the category has no budget.
    public static func budgetProgress(_ input: Input, categoryId: UUID) -> BudgetProgress? {
        guard let budget = input.budgets.first(where: { $0.categoryId == categoryId }) else { return nil }
        return BudgetCalculator(calendar: input.calendar).progress(for: budget, categories: input.categories,
                                                                   transactions: input.transactions, month: input.now)
    }

    /// "You have $42.00 left in your Groceries budget this month — $258.00 of $300.00 spent."
    public static func budgetSentence(_ input: Input, categoryId: UUID) -> String {
        guard !input.appLockEnabled else { return lockedAnswer }
        let name = categoryName(categoryId, categories: input.categories)
        guard let progress = budgetProgress(input, categoryId: categoryId) else {
            return "You don't have a budget for \(name). Set one in My Private Tally's Budgets."
        }
        let of = "\(input.format(progress.spent)) of \(input.format(progress.budget.monthlyLimit)) spent"
        let sentence: String
        if progress.remaining < 0 {
            sentence = "You're \(input.format(-progress.remaining)) over your \(name) budget this month — \(of)."
        } else if progress.remaining == 0 {
            sentence = "Nothing is left in your \(name) budget this month — \(of)."
        } else {
            sentence = "You have \(input.format(progress.remaining)) left in your \(name) budget this month — \(of)."
        }
        return withSampleNote(sentence, input)
    }

    // MARK: - Net worth

    /// The Dashboard's net worth for everyone (`Balances.summary`: every non-archived account).
    public static func netWorth(_ input: Input) -> Decimal {
        Balances.summary(accounts: input.accounts, transactions: input.transactions, valuations: input.valuations,
                         calendar: input.calendar).total
    }

    /// "Your net worth is $123,456.00." (household: "Your household's net worth …").
    public static func netWorthSentence(_ input: Input) -> String {
        guard !input.appLockEnabled else { return lockedAnswer }
        let whose = PersonFilter.isHousehold(input.accounts) ? "Your household's" : "Your"
        return withSampleNote("\(whose) net worth is \(input.format(netWorth(input))).", input)
    }

    // MARK: - Account balance

    /// The Accounts / Dashboard balance of one account (`Balances.balances`); nil when it is unknown
    /// or archived (archived accounts are not offered).
    public static func balance(_ input: Input, accountId: UUID) -> Decimal? {
        guard let account = input.accounts.first(where: { $0.id == accountId }), !account.isArchived else { return nil }
        return Balances.balances(accounts: input.accounts, transactions: input.transactions,
                                 valuations: input.valuations, calendar: input.calendar)[account.id]
    }

    /// "Your balance in Checking is $2,345.67." / "You owe $420.00 on Chase Card."
    public static func balanceSentence(_ input: Input, accountId: UUID) -> String {
        guard !input.appLockEnabled else { return lockedAnswer }
        guard let account = input.accounts.first(where: { $0.id == accountId }),
              let balance = balance(input, accountId: accountId) else {
            return "That account isn't in My Private Tally anymore."
        }
        let sentence: String
        if account.owesMoney, balance < 0 {
            sentence = "You owe \(input.format(-balance)) on \(account.name)."
        } else {
            sentence = "Your balance in \(account.name) is \(input.format(balance))."
        }
        return withSampleNote(sentence, input)
    }

    // MARK: - Bills this week

    public struct Bill: Hashable, Sendable {
        public var ruleId: UUID
        /// The rule's name, or its merchant when the name is empty.
        public var name: String
        public var amount: Decimal
        public var date: Date
        /// A "Remind me" occurrence already due and not marked paid (the Dashboard's due reminder).
        public var isDue: Bool
    }

    /// Expense bills due now or within `billDays`: the Dashboard's Upcoming logic (`RecurrenceEngine`
    /// due reminders, then `upcoming` from the start of today, an occurrence already due shown once as
    /// due; a rule with several unpaid occurrences once, at its oldest) limited to active expense rules
    /// and this week.
    public static func billsDue(_ input: Input) -> [Bill] {
        let rules = input.rules.filter { $0.type == .expense && $0.isActive }
        let byId = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let engine = RecurrenceEngine(calendar: input.calendar)
        let dueAll = engine.dueItems(rules.filter { $0.mode == .remind }, asOf: input.now)
        let dueKeys = Set(dueAll.map { key($0.ruleId, $0.date) })
        // One per rule, its oldest unpaid occurrence (the Dashboard's due-reminder row).
        var seen: Set<UUID> = []
        let due = dueAll.filter { seen.insert($0.ruleId).inserted }
        let upcoming = engine.upcoming(rules, from: input.calendar.startOfDay(for: input.now), days: billDays)
            .filter { !dueKeys.contains(key($0.ruleId, $0.date)) }
        func bill(_ item: DueItem, isDue: Bool) -> Bill? {
            guard let rule = byId[item.ruleId] else { return nil }
            let name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? rule.merchant : rule.name
            return Bill(ruleId: rule.id, name: name, amount: rule.amount, date: item.date, isDue: isDue)
        }
        return due.compactMap { bill($0, isDue: true) } + upcoming.compactMap { bill($0, isDue: false) }
    }

    /// "2 bills are due this week, $1,520.00 in total: Rent, $1,500.00, today; Spotify, $20.00, on Friday."
    public static func billsSentence(_ input: Input) -> String {
        guard !input.appLockEnabled else { return lockedAnswer }
        let bills = billsDue(input)
        guard !bills.isEmpty else { return withSampleNote("No bills are due this week.", input) }
        let total = bills.reduce(Decimal(0)) { $0 + $1.amount }
        let head = bills.count == 1
            ? "1 bill is due this week: "
            : "\(bills.count) bills are due this week, \(input.format(total)) in total: "
        var parts = bills.prefix(billsNamed).map { bill in
            "\(bill.name), \(input.format(bill.amount)), \(when(bill, now: input.now, calendar: input.calendar))"
        }
        if bills.count > billsNamed { parts.append("and \(bills.count - billsNamed) more") }
        return withSampleNote(head + parts.joined(separator: "; ") + ".", input)
    }

    /// "due now" (a due reminder or earlier today), "today", "tomorrow", else "on Friday".
    static func when(_ bill: Bill, now: Date, calendar: Calendar) -> String {
        if bill.isDue { return "due now" }
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: bill.date)
        let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        switch days {
        case ..<1: return "today"
        case 1: return "tomorrow"
        default:
            let index = calendar.component(.weekday, from: bill.date) - 1
            let names = calendar.weekdaySymbols
            return names.indices.contains(index) ? "on \(names[index])" : "this week"
        }
    }

    // MARK: - To review

    /// The To review queue's count (every transaction flagged `needsReview`, as on the Dashboard card).
    public static func reviewCount(_ input: Input) -> Int {
        input.transactions.filter(\.needsReview).count
    }

    /// "3 transactions are waiting in To review." / "Nothing to review — you're all caught up."
    public static func reviewSentence(_ input: Input) -> String {
        guard !input.appLockEnabled else { return lockedAnswer }
        let count = reviewCount(input)
        let sentence: String
        switch count {
        case 0: sentence = "Nothing to review — you're all caught up."
        case 1: sentence = "1 transaction is waiting in To review."
        default: sentence = "\(count) transactions are waiting in To review."
        }
        return withSampleNote(sentence, input)
    }

    // MARK: - Helpers

    /// A category and its direct children (the Budgets and Dashboard roll-up).
    public static func categoryScope(_ categoryId: UUID, categories: [Category]) -> Set<UUID> {
        var ids: Set<UUID> = [categoryId]
        for c in categories where c.parentId == categoryId { ids.insert(c.id) }
        return ids
    }

    static func categoryName(_ id: UUID, categories: [Category]) -> String {
        let name = categories.first(where: { $0.id == id })?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "that category" : name
    }

    public static func partnerDisplayName(_ stored: String?) -> String {
        let name = stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Partner" : name
    }

    static func withSampleNote(_ sentence: String, _ input: Input) -> String {
        input.hasSampleData ? sentence + " " + sampleNote : sentence
    }

    private static func key(_ ruleId: UUID, _ date: Date) -> String {
        "\(ruleId)-\(date.timeIntervalSinceReferenceDate)"
    }
}
