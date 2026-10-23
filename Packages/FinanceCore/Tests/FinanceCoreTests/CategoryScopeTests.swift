import XCTest
@testable import FinanceCore

final class CategoryScopeTests: XCTestCase {
    private func cat(_ name: String, parent: Category? = nil) -> Category {
        Category(id: UUID(), name: name, parentId: parent?.id, symbolName: "tag", colorHex: "#000000",
                 isArchived: false, sortOrder: 0)
    }
    private lazy var food = cat("Food")
    private lazy var groceries = cat("Groceries", parent: food)
    private lazy var income = cat("Income")
    private lazy var salary = cat("Salary", parent: income)
    private lazy var shopping = cat("Shopping")
    private var all: [Category] { [food, groceries, income, salary, shopping] }

    private func txn(_ category: Category, _ type: TransactionType) -> Transaction {
        Transaction(date: TestSupport.date(2026, 9, 1), amount: 10, type: type, categoryId: category.id, accountId: UUID())
    }

    func testIncomeShowsOnlyTheIncomeGroupByDefault() {
        let s = CategoryScope.split(categories: all, type: .income, history: [])
        XCTAssertEqual(s.fitting, [income.id])
        XCTAssertEqual(s.other, [food.id, shopping.id])
    }

    func testExpenseHidesTheIncomeGroup() {
        let s = CategoryScope.split(categories: all, type: .expense, history: [])
        XCTAssertEqual(s.fitting, [food.id, shopping.id])
        XCTAssertEqual(s.other, [income.id])
    }

    func testHistoryAddsGroupsTheUserActuallyUses() {
        // Refunds filed as income under Shopping; a reimbursement expense under Income.
        let history = [txn(shopping, .income), txn(salary, .expense)]
        XCTAssertEqual(CategoryScope.split(categories: all, type: .income, history: history).fitting, [income.id, shopping.id])
        XCTAssertEqual(CategoryScope.split(categories: all, type: .expense, history: history).fitting,
                       [food.id, income.id, shopping.id])
    }

    func testChildUseCountsForItsGroupAndRenamedIncomeStillWorksViaHistory() {
        let pay = cat("Paychecks")                       // user renamed "Income"
        let s = CategoryScope.split(categories: [food, pay], type: .income, history: [txn(pay, .income)])
        XCTAssertEqual(s.fitting, [pay.id])
        XCTAssertEqual(CategoryScope.split(categories: [food, groceries], type: .income, history: [txn(groceries, .income)]).fitting,
                       [food.id])
    }

    func testTransfersFitNothing() {
        XCTAssertTrue(CategoryScope.split(categories: all, type: .transfer, history: []).fitting.isEmpty)
    }

    func testNothingFittingShowsEverything() {
        let pay = cat("Paychecks")
        let s = CategoryScope.split(categories: [food, pay], type: .income, history: [])
        XCTAssertEqual(s.fitting, [food.id, pay.id])
        XCTAssertTrue(s.other.isEmpty)
    }

    func testSelectionInAFoldedGroupUnfolds() {
        let s = CategoryScope.split(categories: all, type: .income, history: [])
        XCTAssertTrue(CategoryScope.unfoldsOther(selection: groceries.id, split: s, categories: all))
        XCTAssertFalse(CategoryScope.unfoldsOther(selection: salary.id, split: s, categories: all))
        XCTAssertFalse(CategoryScope.unfoldsOther(selection: nil, split: s, categories: all))
    }
}
