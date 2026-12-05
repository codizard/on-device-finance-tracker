import XCTest
@testable import FinanceCore

final class SampleDataTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let asOf = TestSupport.date(2026, 10, 17, 15)

    /// The app's seeded default categories (spec §5 + Income).
    static func defaultCategories() -> [Category] {
        let tree: [(String, [String])] = [
            ("Housing", ["Mortgage", "HOA", "Utilities"]),
            ("Food", ["Groceries", "Restaurants", "Coffee"]),
            ("Transportation", ["Gas", "Parking", "Car Maintenance"]),
            ("Shopping", []), ("Entertainment", []), ("Healthcare", []), ("Travel", []), ("Subscriptions", []),
            ("Income", ["Salary", "Other Income"]),
        ]
        var result: [Category] = []
        for (i, (parent, children)) in tree.enumerated() {
            let p = Category(name: parent, sortOrder: i)
            result.append(p)
            for (j, c) in children.enumerated() { result.append(Category(name: c, parentId: p.id, sortOrder: j)) }
        }
        return result
    }

    private let categories = SampleDataTests.defaultCategories()

    private func generate(seed: UInt64 = 42) -> SampleDataSet {
        SampleData.generate(asOf: asOf, calendar: cal, categories: categories, seed: seed)
    }

    func testDeterministicForSameSeedAndDifferentForOtherSeed() {
        let a = generate(), b = generate()
        XCTAssertEqual(a.accounts, b.accounts)
        XCTAssertEqual(a.transactions, b.transactions)
        XCTAssertEqual(a.recurringRules, b.recurringRules)
        XCTAssertEqual(a.budgets, b.budgets)
        XCTAssertNotEqual(generate(seed: 7).transactions, a.transactions)
    }

    func testSplitMixMatchesReferenceSequence() {
        // Reference values for SplitMix64 seeded with 0 (Vigna's splitmix64.c).
        var r = SplitMix64(seed: 0)
        XCTAssertEqual(r.next(), 0xE220_A839_7B1D_CDAF)
        XCTAssertEqual(r.next(), 0x6E78_9E6A_A1B9_65F4)
        XCTAssertEqual(r.next(), 0x06C4_5D18_8009_454F)
    }

    func testAccountsAndShape() {
        let s = generate()
        XCTAssertEqual(s.accounts.map(\.name), ["Checking", "Savings", "Credit Card", "Cash", "Brokerage", "401(k)",
                                                "Rocket Mortgage", "Home"])
        XCTAssertEqual(s.accounts.map(\.openingBalance), [2400, 8000, 0, 60, 0, 0, 0, 0])
        XCTAssertEqual(s.accounts.map(\.type), [.checking, .savings, .creditCard, .cash, .investment, .investment, .loan, .property])
        XCTAssertEqual(s.accounts.map(\.investmentKindRaw), ["", "", "", "", "brokerage", "retirement401k", "mortgage", "home"])
        XCTAssertEqual(s.accounts.map(\.institution), ["", "", "", "", "", "", "Rocket Mortgage", ""])
        XCTAssertGreaterThan(s.transactions.count, 250)
        XCTAssertEqual(Set(s.transactions.map(\.id)).count, s.transactions.count)

        let first = s.transactions.map(\.date).min()!
        XCTAssertEqual(TestSupport.ymd(first), "2026-05-01")    // current month + 5 before
        XCTAssertLessThanOrEqual(s.transactions.map(\.date).max()!, asOf)
    }

    /// A3 (ACC-26): the sample mortgage owes $312,400 at the start and $710 less at each monthly
    /// statement (balance updates, stored negative); the home has two estimates; the monthly mortgage
    /// payment stays an expense from checking (D-2) — nothing is transferred into either account.
    func testSampleMortgageAndHome() {
        let s = generate()
        XCTAssertEqual(generate().valuations, s.valuations, "deterministic")
        let mortgage = s.accounts.first { $0.type == .loan }!
        let home = s.accounts.first { $0.type == .property }!
        let owed = s.valuations.filter { $0.accountId == mortgage.id }.sorted { $0.date < $1.date }
        XCTAssertEqual(owed.count, 6)
        XCTAssertTrue(owed.allSatisfy { $0.family == .balance })
        XCTAssertEqual(owed.map(\.value), (0..<6).map { -312_400 + Decimal($0) * 710 })
        let estimates = s.valuations.filter { $0.accountId == home.id }
        XCTAssertEqual(estimates.map(\.value), [485_000, 492_500])
        XCTAssertTrue(s.transactions.allSatisfy { ![mortgage.id, home.id].contains($0.accountId) && ![mortgage.id, home.id].contains($0.toAccountId) })
        XCTAssertTrue(s.transactions.contains { $0.merchant == "Rocket Mortgage" && $0.type == .expense })
        let summary = Balances.summary(accounts: s.accounts, transactions: s.transactions, valuations: s.valuations,
                                       calendar: TestSupport.calendar, asOf: asOf)
        XCTAssertEqual(summary.loans, owed.last!.value)
        XCTAssertEqual(summary.property, 492_500)
        XCTAssertEqual(summary.assets + summary.debts, summary.total)
    }

    func testAllTransactionsValidTwoDecimalAndCategoriesExist() {
        let s = generate()
        let catIds = Set(categories.map(\.id))
        let accountIds = Set(s.accounts.map(\.id))
        for t in s.transactions {
            XCTAssertTrue(Validation.isValid(t), "\(t)")
            XCTAssertTrue(accountIds.contains(t.accountId))
            if let to = t.toAccountId { XCTAssertTrue(accountIds.contains(to)) }
            if let c = t.categoryId { XCTAssertTrue(catIds.contains(c), t.merchant) }
            if t.type != .transfer { XCTAssertNotNil(t.categoryId, "default names should all match: \(t.merchant)") }
            var a = t.amount, r = Decimal()
            NSDecimalRound(&r, &a, 2, .plain)
            XCTAssertEqual(r, t.amount, "not 2-decimal: \(t.amount)")
            XCTAssertFalse(t.needsReview)
        }
        for b in s.budgets { XCTAssertTrue(catIds.contains(b.categoryId)) }
        for r in s.recurringRules {
            XCTAssertTrue(Validation.isValid(r))
            if let c = r.categoryId { XCTAssertTrue(catIds.contains(c)) }
        }
    }

    func testCoversExpectedMerchantsAndCategoryNames() {
        let s = generate()
        let merchants = Set(s.transactions.map(\.merchant))
        for m in ["Acme Corp Payroll", "Rocket Mortgage", "Oak Ridge HOA", "PG&E", "Verizon Wireless", "Comcast Xfinity",
                  "Netflix", "Spotify", "Planet Fitness", "Whole Foods", "Costco", "Trader Joe's", "Starbucks",
                  "Credit Card Payment", "Transfer to Savings", "Delta Air Lines"] {
            XCTAssertTrue(merchants.contains(m), m)
        }
        let byName = Dictionary(uniqueKeysWithValues: categories.map { ($0.name, $0.id) })
        let netflix = s.transactions.first { $0.merchant == "Netflix" }!
        XCTAssertEqual(netflix.categoryId, byName["Subscriptions"])
        let pay = s.transactions.first { $0.merchant == "Acme Corp Payroll" }!
        XCTAssertEqual(pay.categoryId, byName["Salary"])
        XCTAssertEqual(pay.type, .income)
    }

    func testBalancesPositiveAndCardPaidOffMonthly() {
        let s = generate()
        let balances = Balances.balances(accounts: s.accounts, transactions: s.transactions, valuations: [], calendar: TestSupport.calendar)
        let byName = Dictionary(uniqueKeysWithValues: s.accounts.map { ($0.name, balances[$0.id]!) })
        XCTAssertGreaterThan(byName["Checking"]!, 0)
        XCTAssertGreaterThan(byName["Savings"]!, 8000)
        XCTAssertGreaterThan(byName["Cash"]!, 0)
        XCTAssertLessThanOrEqual(byName["Credit Card"]!, 0)       // owed, not credit
        XCTAssertGreaterThan(byName["Credit Card"]!, -3000)       // never runs away: paid every 25th
        // Checking never goes negative on any day.
        let checking = s.accounts[0]
        var day = cal.startOfDay(for: s.transactions.map(\.date).min()!)
        while day <= asOf {
            let end = cal.date(byAdding: .day, value: 1, to: day)!
            XCTAssertGreaterThanOrEqual(Balances.balance(of: checking, transactions: s.transactions.filter { $0.date < end }, valuations: [], calendar: TestSupport.calendar), 0)
            day = end
        }
        XCTAssertGreaterThan(Balances.netWorth(accounts: s.accounts, transactions: s.transactions, valuations: [], calendar: TestSupport.calendar), 0)
    }

    func testRulesAreSalaryAutoAndMortgageRemindAndEngineGeneratesNothingNew() {
        let s = generate()
        XCTAssertEqual(s.recurringRules.map(\.name), ["Salary", "Mortgage", "Invest"])
        XCTAssertEqual(s.recurringRules.map(\.mode), [.autoCreate, .remind, .autoCreate])
        XCTAssertEqual(s.recurringRules[2].type, .transfer)
        XCTAssertEqual(s.recurringRules[0].frequency, .biweekly)
        XCTAssertEqual(s.recurringRules[1].frequency, .monthly)
        let engine = RecurrenceEngine(calendar: cal)
        XCTAssertTrue(engine.dueItems(s.recurringRules, asOf: asOf).isEmpty)
        XCTAssertTrue(engine.transactionsToGenerate(s.recurringRules, existing: s.transactions, asOf: asOf).isEmpty)
        // Rule-linked transactions line up with the engine's schedule (same calendar day).
        let salaryDays = Set(s.transactions.filter { $0.recurringRuleId == s.recurringRules[0].id }.map { TestSupport.ymd($0.date) })
        let interval = DateInterval(start: s.recurringRules[0].startDate, end: asOf)
        XCTAssertEqual(salaryDays, Set(engine.occurrences(of: s.recurringRules[0], in: interval).map(TestSupport.ymd)))
    }

    func testDetectorFindsOtherRecurringButNotRuleCovered() {
        let s = generate()
        let found = RecurringDetector.detect(transactions: s.transactions, existingRules: s.recurringRules, asOf: asOf,
                                             calendar: cal)
        XCTAssertGreaterThanOrEqual(found.count, 3)
        let ids = Set(found.map(\.id))
        for expected in ["netflix|expense", "spotify|expense", "planet fitness|expense", "oak ridge hoa|expense"] {
            XCTAssertTrue(ids.contains(expected), "\(expected) missing from \(ids.sorted())")
        }
        XCTAssertFalse(ids.contains("acme corp payroll|income"))
        XCTAssertFalse(ids.contains("rocket mortgage|expense"))
        XCTAssertFalse(ids.contains { $0.hasPrefix("whole foods") || $0.hasPrefix("costco") || $0.hasPrefix("trader joe") })
    }

    func testBudgetsCoverStatuses() {
        let s = generate()
        XCTAssertEqual(s.budgets.count, 6)
        let progress = BudgetCalculator(calendar: cal).progress(for: s.budgets, categories: categories,
                                                                 transactions: s.transactions, month: asOf)
        let statuses = Set(progress.map(\.status))
        XCTAssertEqual(statuses, [.under, .approaching, .over], "\(progress.map { ($0.spent, $0.budget.monthlyLimit) })")
        for b in s.budgets { XCTAssertGreaterThan(b.monthlyLimit, 0) }
    }

    func testMissingCategoriesLeaveUncategorizedAndNoBudgets() {
        let s = SampleData.generate(asOf: asOf, calendar: cal, categories: [])
        XCTAssertTrue(s.transactions.allSatisfy { $0.categoryId == nil })
        XCTAssertTrue(s.budgets.isEmpty)
        XCTAssertFalse(s.transactions.isEmpty)
    }

    func testEarlyInMonthStillNoFutureTransactions() {
        let early = TestSupport.date(2026, 10, 1, 8) // before noon on the 1st
        let s = SampleData.generate(asOf: early, calendar: cal, categories: categories)
        XCTAssertLessThanOrEqual(s.transactions.map(\.date).max()!, early)
        XCTAssertTrue(s.transactions.contains { TestSupport.ymd($0.date) == "2026-10-01" && $0.merchant == "Rocket Mortgage" })
        XCTAssertEqual(s.budgets.count, 6)
        XCTAssertTrue(s.budgets.allSatisfy { $0.monthlyLimit > 0 })
    }
}
