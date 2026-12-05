import XCTest
@testable import FinanceCore

/// BUDSUG1 "Suggest budgets from my spending": table tests of the rules in `BudgetSuggestions` (PRODUCT.md).
final class BudgetSuggestionsTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let account = UUID()
    private let partnerAccount = UUID()
    private let incomeGroup = Category(name: "Income")
    private lazy var salary = Category(name: "Salary", parentId: incomeGroup.id)
    private let food = Category(name: "Food")
    private lazy var dining = Category(name: "Dining", parentId: food.id)
    private lazy var groceries = Category(name: "Groceries", parentId: food.id)
    private let travel = Category(name: "Travel")
    private let home = Category(name: "Home")
    private var categories: [Category] { [incomeGroup, salary, food, dining, groceries, travel, home] }

    /// November 2026: the months read are Aug, Sep, Oct.
    private var asOf: Date { d(2026, 11, 8) }
    private func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 12) -> Date { TestSupport.date(y, m, day, h) }

    private func expense(_ amount: String, _ month: Int, _ category: Category?, day: Int = 10, account: UUID? = nil,
                         year: Int = 2026) -> Transaction {
        Transaction(date: d(year, month, day), amount: TestSupport.dec(amount), type: .expense, categoryId: category?.id,
                    accountId: account ?? self.account)
    }

    private func income(_ amount: String, _ month: Int, _ category: Category?) -> Transaction {
        Transaction(date: d(2026, month, 12), amount: TestSupport.dec(amount), type: .income, categoryId: category?.id,
                    accountId: account)
    }

    /// History from July so Aug–Oct are all counted.
    private var start: Transaction { expense("1", 7, nil, day: 1) }

    private func suggest(_ txns: [Transaction], budgets: [Budget] = [], sample: Set<UUID> = [],
                         categories: [Category]? = nil, currency: String? = nil) -> BudgetSuggestionSet {
        BudgetSuggestions.suggest(transactions: txns, categories: categories ?? self.categories, budgets: budgets,
                                  sampleTransactionIds: sample, asOf: asOf, calendar: cal, currencyCode: currency)
    }

    private func row(_ set: BudgetSuggestionSet, _ category: Category) -> BudgetSuggestion? {
        set.suggestions.first { $0.categoryId == category.id }
    }

    private func skip(_ set: BudgetSuggestionSet, _ category: Category) -> BudgetSuggestionSkip? {
        set.skipped.first { $0.categoryId == category.id }
    }

    // MARK: Pieces

    func testMedianTable() {
        let table: [([String], String)] = [
            ([], "0"), (["5"], "5"), (["300", "0", "320"], "300"), (["612", "580", "700"], "612"),
            (["100", "200"], "150"), (["0.01", "0.02"], "0.02"), (["10", "10", "10"], "10"),
        ]
        for (values, expected) in table {
            XCTAssertEqual(BudgetSuggestions.median(values.map(TestSupport.dec)), TestSupport.dec(expected), "\(values)")
        }
    }

    func testRoundingTiers() {
        let table: [(String, String)] = [
            ("20", "20"), ("21", "30"), ("195", "200"), ("199.99", "200"), ("200", "200"), ("200.01", "225"),
            ("612", "625"), ("612.40", "625"), ("975", "975"), ("999", "1000"), ("1000", "1000"), ("1000.01", "1050"),
            ("1610", "1650"), ("2400", "2400"),
        ]
        for (amount, expected) in table {
            XCTAssertEqual(BudgetSuggestions.roundUp(TestSupport.dec(amount)), TestSupport.dec(expected), amount)
        }
        XCTAssertEqual(BudgetSuggestions.step(for: 150), 10)
        XCTAssertEqual(BudgetSuggestions.step(for: 625), 25)
        XCTAssertEqual(BudgetSuggestions.step(for: 1650), 50)
        // A currency without minor units: every number × 100.
        XCTAssertEqual(BudgetSuggestions.unitScale(currencyCode: "JPY"), 100)
        XCTAssertEqual(BudgetSuggestions.unitScale(currencyCode: "USD"), 1)
        XCTAssertEqual(BudgetSuggestions.roundUp(61_200, scale: 100), 62_500)
        XCTAssertEqual(BudgetSuggestions.roundUp(1_950, scale: 100), 2_000)
    }

    // MARK: Months and history

    func testMonthsAreTheLastThreeFullMonths() {
        let set = suggest([start, expense("612", 8, groceries), expense("580", 9, groceries), expense("700", 10, groceries),
                           expense("999", 11, groceries, day: 2)])
        XCTAssertEqual(set.months.map { TestSupport.ymd($0.start) }, ["2026-08-01", "2026-09-01", "2026-10-01"])
        let food = try! XCTUnwrap(row(set, self.food))
        XCTAssertEqual(food.monthly, [612, 580, 700]) // this month's 999 is not read
        XCTAssertEqual(food.usual, 612)
        XCTAssertEqual(food.suggested, 625)
        XCTAssertEqual(food.step, 25)
    }

    func testShortHistory() {
        // Only October: no suggestion at all.
        let one = suggest([expense("300", 10, travel), expense("300", 10, travel, day: 20)])
        XCTAssertFalse(one.hasEnoughHistory)
        XCTAssertTrue(one.suggestions.isEmpty)
        XCTAssertTrue(one.skipped.isEmpty)
        // From September: two months read (August is before the history, not "no spending").
        let two = suggest([expense("100", 9, travel, day: 15), expense("200", 10, travel)])
        XCTAssertEqual(two.months.count, 2)
        XCTAssertEqual(row(two, travel)?.monthly, [100, 200])
        XCTAssertEqual(row(two, travel)?.usual, 150)
        XCTAssertEqual(row(two, travel)?.suggested, 150)
        // Nothing at all.
        XCTAssertFalse(suggest([]).hasEnoughHistory)
    }

    func testSkippedCategoriesSayWhy() {
        let set = suggest([start,
                           expense("50", 10, travel),                                           // 1 of 3 months
                           expense("15", 8, home), expense("15", 9, home), expense("19", 10, home), // usual 15 < 20
                           expense("100", 8, nil), expense("100", 9, nil), expense("100", 10, nil)]) // uncategorized
        XCTAssertEqual(skip(set, travel)?.reason, .fewMonths(1, of: 3))
        XCTAssertEqual(skip(set, home)?.reason, .small(20))
        XCTAssertEqual(skip(set, travel)?.text(money: { "$\($0)" }), "Spending in only 1 of the last 3 months.")
        XCTAssertEqual(skip(set, home)?.text(money: { "$\($0)" }), "Usually under $20 a month.")
        XCTAssertTrue(set.suggestions.isEmpty, "uncategorized spending is never budgeted")
        XCTAssertEqual(set.skipped.count, 2)
        // Two months of spending, one zero month: the median of [0, 300, 320] is 300.
        let gap = suggest([start, expense("300", 8, travel), expense("320", 10, travel)])
        XCTAssertEqual(row(gap, travel)?.monthly, [300, 0, 320])
        XCTAssertEqual(row(gap, travel)?.usual, 300)
        XCTAssertEqual(row(gap, travel)?.suggested, 300) // already a calm number
        // In JPY the minimum is 2,000.
        let yen = suggest([start, expense("1500", 8, home), expense("1500", 9, home), expense("1500", 10, home)], currency: "JPY")
        XCTAssertEqual(skip(yen, home)?.reason, .small(2_000))
    }

    // MARK: What counts as spending

    func testRefundsLowerSpendingTransfersAndIncomeDoNot() {
        let transfer = Transaction(date: d(2026, 9, 5), amount: 900, type: .transfer, accountId: account, toAccountId: partnerAccount)
        let set = suggest([start,
                           expense("200", 8, dining), expense("200", 9, dining), expense("200", 10, dining),
                           income("40", 9, dining),           // a Dining refund: September is 160
                           income("500", 10, dining),         // a refund bigger than the month: 0, never below
                           income("5000", 9, salary),         // income, not a refund
                           income("30", 9, nil),              // no category: ignored
                           transfer])
        let food = try! XCTUnwrap(row(set, self.food))
        XCTAssertEqual(food.monthly, [200, 160, 0])
        XCTAssertEqual(food.usual, 160)
        XCTAssertEqual(food.suggested, 160)
        XCTAssertNil(row(set, incomeGroup), "the Income group is never budgeted")
        XCTAssertNil(skip(set, incomeGroup))
        XCTAssertEqual(set.suggestions.count, 1)
    }

    func testChildrenRollUpToTheirParent() {
        let set = suggest([start,
                           expense("400", 8, groceries), expense("212", 8, dining),
                           expense("380", 9, groceries), expense("200", 9, dining),
                           expense("500", 10, groceries), expense("150", 10, food)])
        XCTAssertEqual(set.suggestions.map(\.categoryId), [food.id])
        XCTAssertEqual(row(set, food)?.monthly, [612, 580, 650])
        XCTAssertEqual(row(set, food)?.name, "Food")
        XCTAssertEqual(row(set, food)?.suggested, 625)
    }

    func testAParentWhoseSubcategoryHasABudgetIsSkipped() {
        let groceriesBudget = Budget(categoryId: groceries.id, monthlyLimit: 450)
        let txns = [start, expense("400", 8, groceries), expense("400", 9, groceries), expense("400", 10, groceries)]
        let set = suggest(txns, budgets: [groceriesBudget])
        XCTAssertNil(row(set, food))
        XCTAssertEqual(skip(set, food)?.reason, .budgetedSubcategories(["Groceries"]))
        // With a budget on the parent itself, the parent is suggested (Keep yours by default).
        let foodBudget = Budget(categoryId: food.id, monthlyLimit: 600)
        let both = suggest(txns, budgets: [groceriesBudget, foodBudget])
        XCTAssertEqual(row(both, food)?.existing, foodBudget)
    }

    func testArchivedCategoryWithoutABudgetIsSkipped() {
        var old = travel
        old.isArchived = true
        let txns = [start, expense("100", 8, old), expense("100", 9, old), expense("100", 10, old)]
        let cats = categories.filter { $0.id != travel.id } + [old]
        XCTAssertEqual(skip(suggest(txns, categories: cats), old)?.reason, .archived)
    }

    // MARK: Scope

    func testPersonFilterIsNeverAppliedEveryAccountCounts() {
        // Budgets are household-wide: the partner's spending counts with yours (there is no filter parameter).
        let set = suggest([start,
                           expense("100", 8, travel), expense("100", 8, travel, account: partnerAccount),
                           expense("100", 9, travel), expense("100", 9, travel, account: partnerAccount),
                           expense("100", 10, travel), expense("100", 10, travel, account: partnerAccount)])
        XCTAssertEqual(row(set, travel)?.monthly, [200, 200, 200])
    }

    func testSampleDataIsLeftOutWhenTheUserHasOwnTransactions() {
        let sample = [expense("1", 5, nil, day: 1), expense("900", 8, travel), expense("900", 9, travel), expense("900", 10, travel)]
        let own = [start, expense("100", 8, travel), expense("100", 9, travel), expense("100", 10, travel)]
        let ids = Set(sample.map(\.id))
        let mixed = suggest(sample + own, sample: ids)
        XCTAssertEqual(row(mixed, travel)?.monthly, [100, 100, 100])
        XCTAssertFalse(mixed.usesSampleData)
        // Only sample data (exploring): it is used, and the set says so.
        let onlySample = suggest(sample, sample: ids)
        XCTAssertEqual(row(onlySample, travel)?.monthly, [900, 900, 900])
        XCTAssertTrue(onlySample.usesSampleData)
        // The history's start is the user's own first transaction, not the sample's.
        let late = [expense("100", 9, travel), expense("100", 10, travel)]
        XCTAssertEqual(suggest(sample + late, sample: ids).months.count, 2)
    }

    func testTheSampleSetGivesSuggestions() {
        let defaults = SampleDataTests.defaultCategories()
        let generated = SampleData.generate(asOf: asOf, calendar: cal, categories: defaults, seed: 42)
        let set = BudgetSuggestions.suggest(transactions: generated.transactions, categories: defaults,
                                            budgets: [], sampleTransactionIds: Set(generated.transactions.map(\.id)),
                                            asOf: asOf, calendar: cal)
        XCTAssertTrue(set.hasEnoughHistory)
        XCTAssertFalse(set.suggestions.isEmpty)
        for s in set.suggestions {
            XCTAssertGreaterThanOrEqual(s.suggested, s.usual)
            XCTAssertEqual(BudgetSuggestions.roundUp(s.suggested), s.suggested, "a calm number: \(s.name)")
            XCTAssertNil(defaults.first { $0.id == s.categoryId }?.parentId, "top-level only")
        }
    }

    // MARK: Plan

    func testPlanAddsNewKeepsYoursByDefaultAndReplacesOnlyWhenChosen() throws {
        let foodBudget = Budget(categoryId: food.id, monthlyLimit: 600)
        let travelBudget = Budget(categoryId: travel.id, monthlyLimit: 150)
        let set = suggest([start,
                           expense("612", 8, food), expense("612", 9, food), expense("612", 10, food),
                           expense("150", 8, travel), expense("150", 9, travel), expense("150", 10, travel),
                           expense("90", 8, home), expense("90", 9, home), expense("90", 10, home)],
                          budgets: [foodBudget, travelBudget])
        let seed = UUID()
        XCTAssertTrue(try XCTUnwrap(row(set, travel)).isSame)

        // Default: Home added, Food kept (Keep yours), Travel the same.
        let plan = BudgetSuggestions.plan(set, choices: BudgetSuggestions.defaultChoices(set), idSeed: seed)
        XCTAssertEqual(plan.newBudgets.map(\.categoryId), [home.id])
        XCTAssertEqual(plan.newBudgets.first?.monthlyLimit, 90)
        XCTAssertTrue(plan.changes.isEmpty)
        XCTAssertEqual(plan.keptCount, 1)
        XCTAssertEqual(plan.summary, "Adds 1 budget, keeps 1 of yours.")
        // The same seed plans the same ids (preview = written records).
        XCTAssertEqual(BudgetSuggestions.plan(set, choices: [:], idSeed: seed), plan)

        // Use $625 for Food, Home adjusted to 100, Travel untouched.
        var choices = BudgetSuggestions.defaultChoices(set)
        choices[food.id]?.replaceYours = true
        choices[home.id]?.amount = 100
        let chosen = BudgetSuggestions.plan(set, choices: choices, idSeed: seed)
        XCTAssertEqual(chosen.changes, [BudgetChange(budgetId: foodBudget.id, categoryId: food.id, from: 600, to: 625)])
        XCTAssertEqual(chosen.newBudgets.first?.monthlyLimit, 100)
        XCTAssertEqual(chosen.keptCount, 0)

        // Unticked rows write nothing; a 0 amount writes nothing.
        choices[food.id]?.included = false
        choices[home.id]?.amount = 0
        let none = BudgetSuggestions.plan(set, choices: choices, idSeed: seed)
        XCTAssertTrue(none.writesNothing)
        XCTAssertEqual(none.summary, "Nothing to save.")

        // Undo record: what it added and changed, never a category.
        let undo = chosen.undoRecord(name: "suggestions", time: asOf)
        XCTAssertEqual(undo.createdBudgets, chosen.newBudgets)
        XCTAssertEqual(undo.changes, chosen.changes)
        XCTAssertTrue(undo.createdCategories.isEmpty)
    }

    func testOrderIsLargestUsualFirst() {
        let set = suggest([start,
                           expense("100", 8, travel), expense("100", 9, travel), expense("100", 10, travel),
                           expense("600", 8, food), expense("600", 9, food), expense("600", 10, food),
                           expense("100", 8, home), expense("100", 9, home), expense("100", 10, home)])
        XCTAssertEqual(set.suggestions.map(\.name), ["Food", "Home", "Travel"])
    }
}
