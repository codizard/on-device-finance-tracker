import XCTest
@testable import FinanceCore

/// ASK1 "Ask My Private Tally": the sentence builders (table tests) and that every number is the
/// screens' own FinanceCore result (MonthComparison, BudgetCalculator, Balances, RecurrenceEngine).
final class AskAnswersTests: XCTestCase {
    private let cal: Calendar = {
        var c = TestSupport.calendar
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()
    private let now = TestSupport.date(2026, 11, 10, 12) // a Tuesday
    private let checking = Account(name: "Checking", type: .checking, openingBalance: 1000)
    private let card = Account(name: "Chase Card", type: .creditCard, openingBalance: 0)
    private let samChecking = Account(name: "Sam Checking", type: .checking, openingBalance: 500, owner: .partner)
    private let archived = Account(name: "Old", type: .savings, openingBalance: 9999, isArchived: true)
    private let food = Category(name: "Food")
    private lazy var groceries = Category(name: "Groceries", parentId: food.id)
    private let fun = Category(name: "Fun")

    private func format(_ d: Decimal) -> String { "$\(d)" }

    private func expense(_ amount: String, _ date: Date, _ category: Category? = nil, account: Account? = nil,
                         review: Bool = false) -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: .expense, categoryId: category?.id,
                    merchant: "Shop", accountId: (account ?? checking).id, needsReview: review)
    }

    private func input(_ transactions: [Transaction] = [], accounts: [Account]? = nil, budgets: [Budget] = [],
                       rules: [RecurringRule] = [], locked: Bool = false, sample: Bool = false,
                       partner: String? = "Sam") -> AskAnswers.Input {
        AskAnswers.Input(transactions: transactions, accounts: accounts ?? [checking, card, archived],
                         categories: [food, groceries, fun], budgets: budgets, rules: rules, valuations: [],
                         appLockEnabled: locked, hasSampleData: sample, partnerName: partner, now: now,
                         calendar: cal, format: format)
    }

    private var history: [Transaction] {
        [expense("100", TestSupport.date(2026, 11, 2), food),
         expense("40", TestSupport.date(2026, 11, 5), groceries, review: true),
         expense("25", TestSupport.date(2026, 11, 8), fun, account: card),
         expense("200", TestSupport.date(2026, 10, 4), food),        // last month, same day-range
         expense("999", TestSupport.date(2026, 10, 20), food),       // last month, after the day-range
         expense("7", TestSupport.date(2026, 11, 20), fun)]          // future: not this month-to-date
    }

    // MARK: - Spending

    func testSpentSentences() {
        let rows: [(categoryId: UUID?, expected: String)] = [
            (nil, "You've spent $165 this month — $35 less than this time last month."),
            (food.id, "You've spent $140 on Food this month — $60 less than this time last month."),
            (groceries.id, "You've spent $40 on Groceries this month — nothing by this time last month."),
            (fun.id, "You've spent $25 on Fun this month — nothing by this time last month."),
        ]
        for row in rows {
            XCTAssertEqual(AskAnswers.spentSentence(input(history), categoryId: row.categoryId, person: .everyone),
                           row.expected)
        }
    }

    func testComparisonPhrases() {
        let rows: [(String, String, String)] = [
            ("10", "0", "nothing by this time last month"),
            ("0", "0", "the same as this time last month"),
            ("50", "50", "the same as this time last month"),
            ("80", "50", "$30 more than this time last month"),
            ("20", "50", "$30 less than this time last month"),
            ("0", "50", "$50 less than this time last month"),
        ]
        for (current, previous, expected) in rows {
            XCTAssertEqual(AskAnswers.comparisonPhrase(current: TestSupport.dec(current), previous: TestSupport.dec(previous),
                                                       format: format), expected)
        }
    }

    func testSpendingIsTheDashboardsMonthComparison() {
        let all = AskAnswers.spending(input(history), categoryId: nil, person: .everyone)
        XCTAssertEqual(all, MonthComparison.compare(transactions: history, month: now, calendar: cal))
        // A parent's figure is the Dashboard's rolled-up category delta.
        let rolled = MonthComparison.compare(transactions: history, month: now, calendar: cal,
                                             rollUpTo: { [groceries, food] id in id == groceries.id ? food.id : nil })
        let foodDelta = rolled.categoryDeltas.first { $0.categoryId == food.id }
        let foodAnswer = AskAnswers.spending(input(history), categoryId: food.id, person: .everyone)
        XCTAssertEqual(foodAnswer.currentExpense, foodDelta?.current)
        XCTAssertEqual(foodAnswer.previousExpense, foodDelta?.previous)
    }

    func testPersonFilter() {
        let accounts = [checking, card, samChecking]
        let txs = history + [expense("60", TestSupport.date(2026, 11, 3), food, account: samChecking)]
        let household = input(txs, accounts: accounts)
        XCTAssertEqual(AskAnswers.spentSentence(household, categoryId: nil, person: .everyone),
                       "Together you've spent $225 this month — $25 more than this time last month.")
        XCTAssertEqual(AskAnswers.spentSentence(household, categoryId: nil, person: .me),
                       "You've spent $165 this month — $35 less than this time last month.")
        XCTAssertEqual(AskAnswers.spentSentence(household, categoryId: nil, person: .partner),
                       "Sam has spent $60 this month — nothing by this time last month.")
        XCTAssertEqual(AskAnswers.spentSentence(input(txs, accounts: accounts, partner: "  "), categoryId: nil, person: .partner),
                       "Partner has spent $60 this month — nothing by this time last month.")
        // Not a household: the filter has no effect (as on the Dashboard).
        XCTAssertEqual(AskAnswers.spending(input(history), categoryId: nil, person: .partner).currentExpense, 165)
    }

    // MARK: - Budgets

    func testBudgetSentences() {
        let budgets = [Budget(categoryId: food.id, monthlyLimit: 300), Budget(categoryId: fun.id, monthlyLimit: 20),
                       Budget(categoryId: groceries.id, monthlyLimit: 40)]
        let i = input(history, budgets: budgets)
        XCTAssertEqual(AskAnswers.budgetSentence(i, categoryId: food.id),
                       "You have $160 left in your Food budget this month — $140 of $300 spent.")
        XCTAssertEqual(AskAnswers.budgetSentence(i, categoryId: fun.id),
                       "You're $12 over your Fun budget this month — $32 of $20 spent.")
        XCTAssertEqual(AskAnswers.budgetSentence(i, categoryId: groceries.id),
                       "Nothing is left in your Groceries budget this month — $40 of $40 spent.")
        XCTAssertEqual(AskAnswers.budgetSentence(input(history), categoryId: food.id),
                       "You don't have a budget for Food. Set one in My Private Tally's Budgets.")
        // The Budgets screen's numbers (whole month, incl. the 20th's $7 Fun).
        let progress = AskAnswers.budgetProgress(i, categoryId: food.id)
        XCTAssertEqual(progress, BudgetCalculator(calendar: cal).progress(for: budgets[0], categories: [food, groceries, fun],
                                                                         transactions: history, month: now))
    }

    // MARK: - Net worth and balances

    func testNetWorthAndBalances() {
        let i = input(history)
        // Archived account not counted (Balances.summary), as on the Dashboard.
        XCTAssertEqual(AskAnswers.netWorth(i), Balances.summary(accounts: i.accounts, transactions: history,
                                                                valuations: [], calendar: cal).total)
        XCTAssertEqual(AskAnswers.netWorthSentence(i), "Your net worth is $-371.")
        XCTAssertEqual(AskAnswers.netWorthSentence(input(history, accounts: [checking, samChecking])),
                       "Your household's net worth is $154.")
        XCTAssertEqual(AskAnswers.balanceSentence(i, accountId: checking.id), "Your balance in Checking is $-346.")
        XCTAssertEqual(AskAnswers.balanceSentence(i, accountId: card.id), "You owe $25 on Chase Card.")
        XCTAssertEqual(AskAnswers.balanceSentence(i, accountId: archived.id), "That account isn't in My Private Tally anymore.")
        XCTAssertEqual(AskAnswers.balanceSentence(i, accountId: UUID()), "That account isn't in My Private Tally anymore.")
        XCTAssertEqual(AskAnswers.balance(i, accountId: checking.id),
                       Balances.balances(accounts: i.accounts, transactions: history, valuations: [], calendar: cal)[checking.id])
    }

    // MARK: - Bills

    private func rule(_ name: String, _ amount: Decimal, start: Date, frequency: Frequency = .monthly,
                      mode: RecurrenceMode = .autoCreate, type: TransactionType = .expense, active: Bool = true,
                      lastProcessed: Date? = nil) -> RecurringRule {
        RecurringRule(name: name, amount: amount, type: type, accountId: checking.id, merchant: name.isEmpty ? "Gym Co" : "M \(name)",
                      frequency: frequency, startDate: start, mode: mode, lastProcessedDate: lastProcessed, isActive: active)
    }

    func testBillsSentences() {
        XCTAssertEqual(AskAnswers.billsSentence(input()), "No bills are due this week.")
        let rent = rule("Rent", 1500, start: TestSupport.date(2026, 1, 10, 9), mode: .remind,
                        lastProcessed: TestSupport.date(2026, 10, 10, 9))                     // due now (Nov 10, 9:00)
        let gym = rule("", 30, start: TestSupport.date(2026, 1, 11, 9))                         // tomorrow, merchant name
        let phone = rule("Phone", 50, start: TestSupport.date(2026, 1, 14, 9))                  // Saturday
        let water = rule("Water", 20, start: TestSupport.date(2026, 1, 16, 9))                  // Monday (day 6)
        let late = rule("Late", 99, start: TestSupport.date(2026, 1, 18, 9))                    // day 8: not this week
        let salary = rule("Salary", 4000, start: TestSupport.date(2026, 1, 12, 9), type: .income)
        let paused = rule("Paused", 10, start: TestSupport.date(2026, 1, 12, 9), active: false)
        XCTAssertEqual(AskAnswers.billsSentence(input(rules: [rent])), "1 bill is due this week: Rent, $1500, due now.")
        XCTAssertEqual(AskAnswers.billsSentence(input(rules: [gym, phone, salary, paused, late])),
                       "2 bills are due this week, $80 in total: Gym Co, $30, tomorrow; Phone, $50, on Saturday.")
        XCTAssertEqual(AskAnswers.billsSentence(input(rules: [rent, gym, phone, water, late])),
                       "4 bills are due this week, $1600 in total: Rent, $1500, due now; Gym Co, $30, tomorrow; "
                       + "Phone, $50, on Saturday; and 1 more.")
        // The Dashboard's engine: upcoming from the start of today, the due one not listed twice.
        let bills = AskAnswers.billsDue(input(rules: [rent, gym]))
        XCTAssertEqual(bills.map(\.name), ["Rent", "Gym Co"])
        XCTAssertEqual(bills.map(\.isDue), [true, false])
        // Two unpaid months of a reminder are one bill (the Dashboard's one row), at the oldest.
        let twoDue = rule("Rent", 1500, start: TestSupport.date(2026, 1, 10, 9), mode: .remind,
                          lastProcessed: TestSupport.date(2026, 9, 10, 9))
        let dueBills = AskAnswers.billsDue(input(rules: [twoDue]))
        XCTAssertEqual(dueBills.count, 1)
        XCTAssertEqual(dueBills.first?.date, TestSupport.date(2026, 10, 10, 9))
    }

    // MARK: - Review

    func testReviewSentences() {
        XCTAssertEqual(AskAnswers.reviewSentence(input()), "Nothing to review — you're all caught up.")
        XCTAssertEqual(AskAnswers.reviewSentence(input(history)), "1 transaction is waiting in To review.")
        let two = history + [expense("1", now, review: true)]
        XCTAssertEqual(AskAnswers.reviewSentence(input(two)), "2 transactions are waiting in To review.")
        XCTAssertEqual(AskAnswers.reviewCount(input(two)), two.filter(\.needsReview).count)
    }

    // MARK: - Lock and sample

    func testAppLockAnswersHoldNoNumbersOrNames() {
        let budgets = [Budget(categoryId: food.id, monthlyLimit: 300)]
        let rent = rule("Rent", 1500, start: TestSupport.date(2026, 1, 11, 9))
        let i = input(history, budgets: budgets, rules: [rent], locked: true, sample: true)
        let answers = [AskAnswers.spentSentence(i, categoryId: nil, person: .everyone),
                       AskAnswers.spentSentence(i, categoryId: food.id, person: .partner),
                       AskAnswers.budgetSentence(i, categoryId: food.id),
                       AskAnswers.budgetSentence(i, categoryId: fun.id),
                       AskAnswers.netWorthSentence(i),
                       AskAnswers.balanceSentence(i, accountId: checking.id),
                       AskAnswers.billsSentence(i),
                       AskAnswers.reviewSentence(i)]
        for answer in answers {
            XCTAssertEqual(answer, AskAnswers.lockedAnswer)
            XCTAssertNil(answer.rangeOfCharacter(from: .decimalDigits))
        }
        // Unlocked, the same questions do carry numbers (not vacuous).
        XCTAssertNotEqual(AskAnswers.netWorthSentence(input(history)), AskAnswers.lockedAnswer)
    }

    func testSampleDataIsCountedAndSaid() {
        let i = input(history, sample: true)
        XCTAssertEqual(AskAnswers.reviewSentence(i), "1 transaction is waiting in To review. This includes sample data.")
        XCTAssertTrue(AskAnswers.spentSentence(i, categoryId: nil, person: .everyone).hasPrefix("You've spent $165 "))
        XCTAssertTrue(AskAnswers.netWorthSentence(i).hasSuffix(AskAnswers.sampleNote))
        XCTAssertTrue(AskAnswers.billsSentence(i).hasSuffix(AskAnswers.sampleNote))
    }
}
