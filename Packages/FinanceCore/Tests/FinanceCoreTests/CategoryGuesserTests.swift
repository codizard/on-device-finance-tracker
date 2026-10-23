import XCTest
@testable import FinanceCore

final class CategoryGuesserTests: XCTestCase {
    private func cat(_ name: String, archived: Bool = false) -> Category {
        Category(id: UUID(), name: name, parentId: nil, symbolName: "tag", colorHex: "#000000",
                 isArchived: archived, sortOrder: 0)
    }

    /// Every category the rules target (the default seed's names).
    private lazy var categories: [Category] = CategoryGuesser.ruleCategoryNames.map { cat($0) }

    private func name(_ merchant: String, _ text: [String] = []) -> String? {
        CategoryGuesser.guess(merchant: merchant, text: text, categories: categories)?.categoryName
    }

    func testMerchantKeywords() {
        XCTAssertEqual(name("TRADER JOE'S"), "Groceries")
        XCTAssertEqual(name("Trader Joe’s"), "Groceries")          // curly apostrophe from OCR
        XCTAssertEqual(name("Blue Bottle Coffee"), "Coffee")
        XCTAssertEqual(name("Shell"), "Gas")
        XCTAssertEqual(name("Comcast Xfinity"), "Utilities")
        XCTAssertEqual(name("CVS Pharmacy"), "Healthcare")
        XCTAssertEqual(name("NETFLIX.COM"), "Subscriptions")
        XCTAssertEqual(name("Netflix"), "Subscriptions")
    }

    func testWholeWordsOnly() {
        XCTAssertNil(name("Shellfish Shack"))                      // not "shell"
        XCTAssertNil(name("Gasworks Studio"))                      // not "gas"
    }

    func testOneReceiptWordIsNotEnough() {
        XCTAssertNil(name("Corner 42", ["SPARKLING WATER 1.99"]))
    }

    func testReceiptTextCanDecideWithTwoWords() {
        XCTAssertEqual(name("Corner Spot", ["LATTE 5.75", "ESPRESSO 3.00"]), "Coffee")
    }

    func testMerchantBeatsReceiptBody() {
        // A grocery receipt that sells coffee beans is still groceries.
        XCTAssertEqual(name("Safeway", ["COFFEE BEANS 9.96"]), "Groceries")
    }

    func testArchivedOrMissingCategoriesNeverMatch() {
        let only = [cat("Groceries", archived: true), cat("Coffee")]
        XCTAssertNil(CategoryGuesser.guess(merchant: "Whole Foods", categories: only))
        XCTAssertNil(CategoryGuesser.guess(merchant: "Whole Foods", categories: []))
    }

    func testRenamedCategoryMatchesCaseInsensitively() {
        let renamed = [cat("groceries")]
        XCTAssertEqual(CategoryGuesser.guess(merchant: "Aldi", categories: renamed)?.categoryName, "groceries")
    }

    func testEmptyInput() {
        XCTAssertNil(name(""))
        XCTAssertNil(name("   "))
    }

    /// Real merchant names that tie or mislead (iteration-2 sign-off findings).
    func testTiesAndLookalikes() {
        XCTAssertEqual(name("Costco Gas"), "Gas")
        XCTAssertEqual(name("Safeway Fuel"), "Gas")
        XCTAssertEqual(name("Delta Dental"), "Healthcare")
        XCTAssertEqual(name("United Grocery Outlet"), "Groceries")
        XCTAssertEqual(name("Uber Eats"), "Restaurants")
        XCTAssertEqual(name("Uber"), "Transportation")
        XCTAssertEqual(name("Coffee Shop"), "Coffee")
        XCTAssertEqual(name("Pacific Gas & Electric"), "Utilities")
        XCTAssertEqual(name("Southwest Gas"), "Utilities")
        XCTAssertEqual(name("United Healthcare"), "Healthcare")
        XCTAssertEqual(name("Disney Store"), "Shopping")
        XCTAssertEqual(name("Delta Air Lines"), "Travel")
    }

    func testGenericWordsDontDecideFromAMerchantName() {
        XCTAssertNil(name("Power Yoga"))
        XCTAssertNil(name("Energy Fitness"))
        XCTAssertNil(name("Water Bar"))
        XCTAssertNil(name("Sur La Table"))
        XCTAssertNil(name("Toll Brothers"))
        XCTAssertNil(name("Regal Nails"))
        XCTAssertNil(name("United Way"))
    }

    func testTextOnlyWordsCountOnReceipts() {
        XCTAssertEqual(name("Luigi's", ["TABLE 4", "SERVER: ANNA", "GRATUITY 15.00"]), "Restaurants")
    }

    // MARK: CategorySuggester (history first, expenses only)

    private func txn(_ merchant: String, _ category: UUID, _ type: TransactionType = .expense) -> Transaction {
        Transaction(id: UUID(), date: TestSupport.date(2026, 9, 1), amount: 10, type: type, categoryId: category,
                    merchant: merchant, accountId: UUID(), toAccountId: nil, notes: "", receipt: nil, tags: [],
                    recurringRuleId: nil, createdAt: TestSupport.date(2026, 9, 1), updatedAt: TestSupport.date(2026, 9, 1))
    }

    func testHistoryWinsOverAGuess() {
        let travel = categories.first { $0.name == "Travel" }!
        let s = CategorySuggester.suggest(merchant: "Starbucks", type: .expense,
                                          history: [txn("Starbucks", travel.id)], categories: categories)
        XCTAssertEqual(s, .init(categoryId: travel.id, isGuess: false))
    }

    func testIncomeNeverGetsAKeywordGuess() {
        // No Salary category and no income history: nothing, never Shopping for an "Amazon" paycheck.
        XCTAssertNil(CategorySuggester.suggest(merchant: "Amazon", type: .income, history: [], categories: categories))
        XCTAssertNil(CategorySuggester.suggest(merchant: "Shell", type: .transfer, history: [], categories: categories))
        let salary = cat("Salary")
        let s = CategorySuggester.suggest(merchant: "Amazon", type: .income, history: [txn("Amazon", salary.id, .income)],
                                          categories: categories + [salary])
        XCTAssertEqual(s, .init(categoryId: salary.id, isGuess: false), "income still uses history")
    }

    // MARK: Income default (backlog 1)

    private func child(_ name: String, of parent: Category, archived: Bool = false) -> Category {
        Category(id: UUID(), name: name, parentId: parent.id, symbolName: "tag", colorHex: "#000000",
                 isArchived: archived, sortOrder: 0)
    }

    private func incomeTxn(_ category: UUID, day: Int, merchant: String = "Acme") -> Transaction {
        var t = txn(merchant, category, .income)
        t.date = TestSupport.date(2026, 9, day)
        return t
    }

    func testNewIncomeDefaultsToSeededSalaryAsAGuess() {
        let income = cat("Income")
        let salary = child("Salary", of: income), other = child("Other Income", of: income)
        let all = categories + [income, other, salary]
        for merchant in ["Acme Payroll", "", "Amazon"] {
            XCTAssertEqual(CategorySuggester.suggest(merchant: merchant, type: .income, history: [], categories: all),
                           .init(categoryId: salary.id, isGuess: true), merchant)
        }
        // Expenses never get it, with or without a merchant.
        XCTAssertNil(CategorySuggester.suggest(merchant: "", type: .expense, history: [], categories: all))
        XCTAssertNotEqual(CategorySuggester.suggest(merchant: "Acme Payroll", type: .expense, history: [],
                                                    categories: all)?.categoryId, salary.id)
    }

    func testIncomeDefaultPrefersSalaryUnderTheIncomeGroup() {
        let work = cat("Work"), income = cat("Income")
        let workSalary = child("Salary", of: work), incomeSalary = child("salary ", of: income)
        XCTAssertEqual(CategorySuggester.incomeDefault(history: [], categories: [work, workSalary, income, incomeSalary]),
                       incomeSalary.id)
        XCTAssertEqual(CategorySuggester.incomeDefault(history: [], categories: [work, workSalary]), workSalary.id)
    }

    func testIncomeDefaultFollowsTheUsersOwnIncomeHabit() {
        let income = cat("Income")
        let salary = child("Salary", of: income), paycheck = child("Paycheck", of: income)
        let all = [income, salary, paycheck]
        let history = [incomeTxn(paycheck.id, day: 1), incomeTxn(paycheck.id, day: 15), incomeTxn(salary.id, day: 20)]
        XCTAssertEqual(CategorySuggester.incomeDefault(history: history, categories: all), paycheck.id)
        // A new payer still gets the habit, as a guess; the payer's own history wins over it.
        XCTAssertEqual(CategorySuggester.suggest(merchant: "New Co", type: .income, history: history, categories: all),
                       .init(categoryId: paycheck.id, isGuess: true))
        XCTAssertEqual(CategorySuggester.suggest(merchant: "Acme", type: .income,
                                                 history: [incomeTxn(paycheck.id, day: 1), incomeTxn(salary.id, day: 2, merchant: "acme ")],
                                                 categories: all),
                       .init(categoryId: salary.id, isGuess: false))
        // Expense history doesn't count; a tie goes to the most recent.
        XCTAssertEqual(CategorySuggester.incomeDefault(history: [txn("Acme", paycheck.id), incomeTxn(salary.id, day: 2)],
                                                       categories: all), salary.id)
        XCTAssertEqual(CategorySuggester.incomeDefault(history: [incomeTxn(salary.id, day: 2), incomeTxn(paycheck.id, day: 3)],
                                                       categories: all), paycheck.id)
    }

    func testNoIncomeDefaultWhenEditing() {
        let income = cat("Income")
        let salary = child("Salary", of: income), other = child("Other Income", of: income)
        let all = [income, salary, other]
        XCTAssertNil(CategorySuggester.suggest(merchant: "Acme", type: .income, history: [], categories: all,
                                               allowsIncomeDefault: false))
        XCTAssertNil(CategorySuggester.suggest(merchant: "", type: .income, history: [], categories: all,
                                               allowsIncomeDefault: false))
        // The payer's own history still applies.
        XCTAssertEqual(CategorySuggester.suggest(merchant: "Acme", type: .income, history: [incomeTxn(other.id, day: 1)],
                                                 categories: all, allowsIncomeDefault: false),
                       .init(categoryId: other.id, isGuess: false))
    }

    /// Income from a store the user only shops at is a refund: no Salary guess.
    func testNoIncomeDefaultForAPayeeTheUserOnlyPaid() {
        let income = cat("Income")
        let salary = child("Salary", of: income)
        let shopping = categories.first { $0.name == "Shopping" }!
        let all = categories + [income, salary]
        let history = [txn("Target", shopping.id)]
        XCTAssertNil(CategorySuggester.suggest(merchant: "target ", type: .income, history: history, categories: all))
        // Once they have paid the user too, their income history decides.
        XCTAssertEqual(CategorySuggester.suggest(merchant: "Target", type: .income,
                                                 history: history + [incomeTxn(salary.id, day: 3, merchant: "Target")],
                                                 categories: all),
                       .init(categoryId: salary.id, isGuess: false))
        // Other payers still get the default.
        XCTAssertEqual(CategorySuggester.suggest(merchant: "Acme", type: .income, history: history, categories: all)?.categoryId,
                       salary.id)
    }

    func testIncomeDefaultIgnoresArchivedAndUncategorized() {
        let income = cat("Income")
        let salary = child("Salary", of: income, archived: true), old = child("Old Job", of: income, archived: true)
        var uncategorized = incomeTxn(old.id, day: 2)
        uncategorized.categoryId = nil
        XCTAssertNil(CategorySuggester.incomeDefault(history: [incomeTxn(old.id, day: 1), uncategorized],
                                                     categories: [income, salary, old]))
        XCTAssertNil(CategorySuggester.suggest(merchant: "", type: .income, history: [], categories: [income, salary]))
    }

    func testExpenseGuessIsMarkedAsGuess() {
        let s = CategorySuggester.suggest(merchant: "Shell", type: .expense, history: [], categories: categories)
        XCTAssertEqual(s?.isGuess, true)
    }

    func testArchivedHistoryCategoryFallsBackToGuess() {
        let old = cat("Old", archived: true)
        let s = CategorySuggester.suggest(merchant: "Shell", type: .expense, history: [txn("Shell", old.id)],
                                          categories: categories + [old])
        XCTAssertEqual(s?.isGuess, true)
    }

    func testNumbersAreNotEvidence() {
        XCTAssertEqual(name("Route 76 Diner"), "Restaurants")   // "diner", not the 76
        XCTAssertNil(name("Studio 76"))
        XCTAssertNil(name("Corner Deli", ["TOTAL 12.76", "PUMP 3"]))
        XCTAssertEqual(name("Phillips 66"), "Gas")
        XCTAssertNotEqual(name("Health Food Store"), "Healthcare")
    }

    func testHistoryOnlyCountsTheSameType() {
        let shopping = categories.first { $0.name == "Shopping" }!
        XCTAssertNil(CategorySuggester.suggest(merchant: "Amazon", type: .income,
                                               history: [txn("Amazon", shopping.id)], categories: categories))
    }
}
