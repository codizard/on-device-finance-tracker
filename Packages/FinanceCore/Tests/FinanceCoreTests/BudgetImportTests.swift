import Foundation
import XCTest
@testable import FinanceCore

/// BUDIMP1 "Bring your budgets": detection per source, the latest full month, rows left out with the
/// reason, the plan against existing categories and budgets (Keep yours by default), Undo's rules.
final class BudgetImportTests: XCTestCase {
    private let calendar = ImportFixtures.calendar
    /// 2026-10-16: the latest full month is September 2026.
    private let now = ImportFixtures.now

    private func table(_ text: String) -> ImportTable { ImportFixtures.table(text: text) }

    private func read(_ text: String) throws -> BudgetFile {
        let t = table(text)
        let layout = try XCTUnwrap(BudgetImport.detect(t), "not detected as a budget file")
        return BudgetImport.read(t, layout: layout, calendar: calendar, now: now)
    }

    private func amounts(_ file: BudgetFile) -> [String: Decimal] {
        Dictionary(uniqueKeysWithValues: file.rows.map { ($0.name, $0.amount) })
    }

    private func reason(_ file: BudgetFile, _ name: String) -> String? {
        file.leftOut.first { $0.name == name }?.reason
    }

    // MARK: - YNAB

    static let ynab = """
    "Month","Category Group/Category","Category Group","Category","Assigned","Activity","Available"
    "Aug 2026","Bills: Rent","Bills","Rent","$1,500.00","-$1,500.00","$0.00"
    "Aug 2026","Everyday: Groceries","Everyday","Groceries","$500.00","-$420.10","$79.90"
    "Sep 2026","Bills: Rent","Bills","Rent","$1,600.00","-$1,600.00","$0.00"
    "Sep 2026","Everyday: Groceries","Everyday","Groceries","$550.00","-$600.00","-$50.00"
    "Sep 2026","Everyday: Dining Out","Everyday","Dining Out","$0.00","-$35.00","-$35.00"
    "Sep 2026","Credit Card Payments: Chase Sapphire","Credit Card Payments","Chase Sapphire","$300.00","$0.00","$300.00"
    "Sep 2026","Hidden Categories: Old Gym","Hidden Categories","Old Gym","$40.00","$0.00","$40.00"
    "Sep 2026","Inflow: Ready to Assign","Inflow","Ready to Assign","$0.00","$5,000.00","$100.00"
    "Sep 2026","Fun: Café & Coffee","Fun","Café & Coffee","$60.00","-$12.00","$48.00"
    "Oct 2026","Bills: Rent","Bills","Rent","$1,700.00","$0.00","$1,700.00"
    "Nov 2026","Bills: Rent","Bills","Rent","$1,800.00","$0.00","$1,800.00"
    """

    func testYNABPlanPicksTheLatestFullMonthAndIgnoresActivityAndAvailable() throws {
        let file = try read(Self.ynab)
        XCTAssertEqual(file.layout.source, .ynab)
        XCTAssertTrue(file.layout.source.isBestKnown)
        XCTAssertEqual(file.monthCount, 4)
        XCTAssertEqual(file.month.map { calendar.component(.month, from: $0) }, 9, "September: October is not over on Oct 16")
        XCTAssertEqual(amounts(file), ["Rent": 1600, "Groceries": 550, "Café & Coffee": 60], "Assigned, never Activity / Available")
        XCTAssertEqual(file.rows.first { $0.name == "Rent" }?.group, "Bills")
    }

    func testYNABLeavesOutHiddenCreditCardInflowAndZeroRowsWithTheReason() throws {
        let file = try read(Self.ynab)
        XCTAssertEqual(reason(file, "Chase Sapphire"), "A credit card payment, not spending.")
        XCTAssertEqual(reason(file, "Old Gym"), "Hidden in YNAB.")
        XCTAssertEqual(reason(file, "Ready to Assign"), "Income (Ready to Assign), not a budget.")
        XCTAssertEqual(reason(file, "Dining Out"), "No budget (0).")
        XCTAssertEqual(file.leftOut.count, 4, "rows of other months are not listed")
    }

    func testYNABCombinedColumnOnlyAndBudgetedHeader() throws {
        let file = try read("""
        Month,Category Group/Category,Budgeted,Activity,Available
        Sep 2026,Bills: Electric,120.00,-98.00,22.00
        Sep 2026,Credit Card Payments: Amex,50.00,0,50.00
        """)
        XCTAssertEqual(file.layout.source, .ynab)
        XCTAssertEqual(amounts(file), ["Electric": 120])
        XCTAssertEqual(file.rows.first?.group, "Bills")
        XCTAssertEqual(reason(file, "Amex"), "A credit card payment, not spending.")
    }

    func testYNAB4BudgetExport() throws {
        let file = try read("""
        "Month","Category","Master Category","Sub Category","Budgeted","Outflows","Category Balance"
        "September 2026","Monthly Bills: Phone","Monthly Bills","Phone","$80.00","-$80.00","$0.00"
        "September 2026","Hidden Categories: Boat","Hidden Categories","Boat","$10.00","$0.00","$10.00"
        """)
        XCTAssertEqual(file.layout.source, .ynab)
        XCTAssertEqual(amounts(file), ["Phone": 80])
        XCTAssertEqual(reason(file, "Boat"), "Hidden in YNAB.")
    }

    func testOnlyFutureMonthsUseTheFirstOne() throws {
        let file = try read("""
        Month,Category Group,Category,Assigned,Activity,Available
        Nov 2026,Bills,Rent,1800,0,1800
        Oct 2026,Bills,Rent,1700,0,1700
        """)
        XCTAssertEqual(file.month.map { calendar.component(.month, from: $0) }, 10)
        XCTAssertEqual(amounts(file), ["Rent": 1700])
    }

    func testDecimalCommaPlan() throws {
        let file = try read("""
        Month;Category Group;Category;Assigned;Activity;Available
        Sep 2026;Alltag;Lebensmittel;1.234,50 €;-1.000,00 €;234,50 €
        """)
        XCTAssertEqual(amounts(file), ["Lebensmittel": Decimal(string: "1234.5")!])
    }

    // MARK: - Monarch (best known)

    func testMonarchBudgetExport() throws {
        let file = try read("""
        Month,Group,Category,Budget,Actual,Remaining
        2026-08-01,Food & Dining,Groceries,500,450,50
        2026-09-01,Food & Dining,Groceries,520,530,-10
        2026-09-01,Food & Dining,Restaurants & Bars,200,180,20
        2026-09-01,Income,Paychecks,6000,6000,0
        2026-09-01,Transfers,Transfer,0,0,0
        2026-09-01,Total,,6720,6710,10
        """)
        XCTAssertEqual(file.layout.source, .monarch)
        XCTAssertTrue(file.layout.source.isBestKnown)
        XCTAssertEqual(amounts(file), ["Groceries": 520, "Restaurants & Bars": 200])
        XCTAssertEqual(reason(file, "Paychecks"), "Income, not a spending budget.")
        XCTAssertEqual(reason(file, "Transfer"), "A transfer, not spending.")
        XCTAssertEqual(file.leftOut.first { $0.line == 7 }?.reason, "A total, not a category.")
    }

    // MARK: - Any sheet (mapping)

    func testSheetWithCategoryAndAmountIsDetectedForMapping() throws {
        let t = table("""
        Category,Monthly Budget,Notes
        Housing,,
        Rent,"1,500.00",apartment
        Groceries,$450,
        Fun money,abc,
        Gifts,0,
        Total,"1,950.00",
        """)
        let layout = try XCTUnwrap(BudgetImport.detect(t))
        XCTAssertEqual(layout.source, .sheet)
        XCTAssertFalse(layout.source.isBestKnown)
        XCTAssertEqual(layout.categoryColumn, 0)
        XCTAssertEqual(layout.amountColumn, 1)
        XCTAssertNil(layout.monthColumn)
        let file = BudgetImport.read(t, layout: layout, calendar: calendar, now: now)
        XCTAssertNil(file.month)
        XCTAssertEqual(amounts(file), ["Rent": 1500, "Groceries": 450])
        XCTAssertEqual(reason(file, "Housing"), "No amount — a group heading?")
        XCTAssertEqual(reason(file, "Fun money"), "Not a number: “abc”.")
        XCTAssertEqual(reason(file, "Gifts"), "No budget (0).")
        XCTAssertEqual(reason(file, "Total"), "A total, not a category.")
    }

    func testMappedColumnsAndAMonthColumn() throws {
        // No header the detector knows: the user picks "Envelope" → category, "Per month" → amount.
        let t = table("""
        Envelope name,When,Per month amount
        Rent,Aug 2026,1400
        Rent,Sep 2026,1450
        Pets,Sep 2026,75.5
        Pets,someday,80
        """)
        XCTAssertNil(BudgetImport.detect(t))
        var layout = BudgetImport.suggest(t)
        layout.categoryColumn = 0
        layout.amountColumn = 2
        layout.monthColumn = 1
        let file = BudgetImport.read(t, layout: layout, calendar: calendar, now: now)
        XCTAssertEqual(amounts(file), ["Rent": 1450, "Pets": Decimal(string: "75.5")!])
        XCTAssertEqual(file.leftOut.map(\.reason), ["The month “someday” can't be read."])
        XCTAssertEqual(BudgetImport.columnNames(t), ["Envelope name", "When", "Per month amount"])
    }

    func testSuggestPicksATextAndANumberColumn() {
        let t = table("Name,Amt\nRent,1200\nFood,300\n")
        let layout = BudgetImport.suggest(t)
        XCTAssertEqual(layout.categoryColumn, 0)
        XCTAssertEqual(layout.amountColumn, 1)
    }

    func testSameCategoryTwiceKeepsTheFirst() throws {
        let file = try read("Category,Budget\nGroceries,400\ngroceries ,300\n")
        XCTAssertEqual(amounts(file), ["Groceries": 400])
        XCTAssertEqual(file.leftOut.first?.reason, "The same category as line 2.")
    }

    // MARK: - Refusals: not budget files

    func testTransactionsPositionsAndValuesFilesAreNotBudgets() {
        for text in [
            "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2026-09-01,Cafe,Coffee,Chase,x,,-4.50,\n",
            "date,type,amount,merchant,category,account,to_account,notes,tags\n2026-09-01,expense,4.50,Cafe,Coffee,Cash,,,\n",
            "Account,Flag,Date,Payee,Category Group/Category,Category Group,Category,Memo,Outflow,Inflow,Cleared\n",
            "Symbol,Description,Quantity,Current Value\nVTI,Total market,10,2500\n",
            "date,account,value,note\n2026-09-01,Brokerage,1000,\n",
            "Notes only\nhello\n",
        ] {
            XCTAssertNil(BudgetImport.detect(table(text)), text)
        }
    }

    func testMonthCells() {
        let cases: [(String, BudgetMonth?)] = [
            ("Jan 2026", BudgetMonth(year: 2026, month: 1)), ("September 2026", BudgetMonth(year: 2026, month: 9)),
            ("2026-03", BudgetMonth(year: 2026, month: 3)), ("2026-03-01", BudgetMonth(year: 2026, month: 3)),
            ("3/2026", BudgetMonth(year: 2026, month: 3)), ("03/01/2026", BudgetMonth(year: 2026, month: 3)),
            ("01-Feb-2026", BudgetMonth(year: 2026, month: 2)), ("46023", BudgetMonth(year: 2026, month: 1)),
            ("13/2026", nil), ("someday", nil), ("", nil), ("2026", nil),
        ]
        for (text, expected) in cases { XCTAssertEqual(BudgetImport.month(text), expected, text) }
    }

    // MARK: - Plan

    private let groceries = Category(name: "Groceries", sortOrder: 0)
    private let food = Category(name: "Food", sortOrder: 1)
    private lazy var coffee = Category(name: "Cafe and Coffees", parentId: food.id, sortOrder: 0)
    private let archivedGym = Category(name: "Old Gym", isArchived: true, sortOrder: 2)

    func testPlanMatchesFoldedNamesCreatesNewAndKeepsYoursByDefault() throws {
        let file = try read(Self.ynab)
        let yours = Budget(categoryId: groceries.id, monthlyLimit: 400)
        let categories = [groceries, food, coffee]
        let plan = BudgetImport.plan(file, categories: categories, budgets: [yours])
        let byName = Dictionary(uniqueKeysWithValues: plan.lines.map { ($0.row.name, $0) })
        // "Café & Coffee" = "Cafe and Coffees" (accents, &, trailing s).
        XCTAssertEqual(byName["Café & Coffee"]?.categoryId, coffee.id)
        XCTAssertEqual(byName["Café & Coffee"]?.state, .add)
        XCTAssertEqual(byName["Groceries"]?.state, .keepYours)
        XCTAssertEqual(byName["Groceries"]?.yours, 400)
        XCTAssertTrue(byName["Groceries"]?.hasChoice == true)
        XCTAssertEqual(byName["Rent"]?.isNew, true)
        XCTAssertEqual(plan.newCategories.map(\.name), ["Rent"])
        XCTAssertEqual(plan.newCategories.first?.parentId, nil)
        XCTAssertEqual(plan.newCategories.first?.sortOrder, 2, "after the user's 2 top-level categories")
        XCTAssertEqual(Set(plan.newBudgets.map(\.monthlyLimit)), [1600, 60])
        XCTAssertTrue(plan.changes.isEmpty, "Keep yours never changes an existing budget")
        XCTAssertEqual(plan.summary, "Adds 2 budgets (1 new category), keeps 1 of yours.")
    }

    func testUseFilesAmountIsTheOnlyChange() throws {
        let file = try read(Self.ynab)
        let yours = Budget(categoryId: groceries.id, monthlyLimit: 400)
        let line = try XCTUnwrap(file.rows.first { $0.name == "Groceries" }?.line)
        let plan = BudgetImport.plan(file, categories: [groceries], budgets: [yours], useFile: [line])
        XCTAssertEqual(plan.changes, [BudgetChange(budgetId: yours.id, categoryId: groceries.id, from: 400, to: 550)])
        XCTAssertEqual(plan.lines.first { $0.row.line == line }?.state, .useFile)
    }

    func testSameAmountArchivedAmbiguousAndTwiceAreNotWritten() throws {
        let otherFood = Category(name: "Groceries", parentId: food.id, sortOrder: 1)
        let file = try read("""
        Category,Budget
        Groceries,400
        Old Gym,40
        Coffee,10
        Café and coffee,20
        """)
        // Two categories named Groceries; none named "Coffee".
        var plan = BudgetImport.plan(file, categories: [groceries, otherFood, food, archivedGym], budgets: [])
        XCTAssertTrue(plan.leftOut.contains { $0.name == "Groceries" && $0.reason.hasPrefix("More than one of your categories") })
        XCTAssertTrue(plan.leftOut.contains { $0.name == "Old Gym" && $0.reason == "Your category “Old Gym” is archived." })
        XCTAssertEqual(plan.newCategories.map(\.name), ["Coffee", "Café and coffee"])
        // Same amount as yours → nothing to write; two rows on one of your categories → the second left out.
        let yours = Budget(categoryId: coffee.id, monthlyLimit: 10)
        let file2 = try read("Category,Budget\nCafe & Coffee,10\nCafé and coffees,20\n")
        XCTAssertEqual(file2.rows.count, 1, "folded alike in the file: the second is left out while reading")
        plan = BudgetImport.plan(file2, categories: [food, coffee], budgets: [yours])
        XCTAssertEqual(plan.lines.first?.state, .same)
        XCTAssertTrue(plan.writesNothing)
        XCTAssertEqual(plan.summary, "1 already the same.")
    }

    func testGroupPicksAmongCategoriesNamedAlike() throws {
        let home = Category(name: "Home", sortOrder: 3)
        let homeOther = Category(name: "Other", parentId: home.id, sortOrder: 0)
        let foodOther = Category(name: "Other", parentId: food.id, sortOrder: 0)
        let file = try read("""
        Month,Category Group,Category,Assigned,Activity,Available
        Sep 2026,Home,Other,25,0,25
        """)
        let plan = BudgetImport.plan(file, categories: [food, home, homeOther, foodOther], budgets: [])
        XCTAssertEqual(plan.lines.first?.categoryId, homeOther.id)
    }

    // MARK: - Undo

    func testUndoTakesBackOnlyWhatIsUnchanged() throws {
        let file = try read(Self.ynab)
        let yours = Budget(categoryId: groceries.id, monthlyLimit: 400)
        let line = try XCTUnwrap(file.rows.first { $0.name == "Groceries" }?.line)
        let plan = BudgetImport.plan(file, categories: [groceries, food, coffee], budgets: [yours], useFile: [line])
        let undo = BudgetImportUndo(fileName: "Plan.csv", time: now, plan: plan)
        // The store right after the import.
        var categories = [groceries, food, coffee] + plan.newCategories
        var budgets = [Budget(id: yours.id, categoryId: groceries.id, monthlyLimit: 550)] + plan.newBudgets
        var u = BudgetUndoPlan.make(undo, categories: categories, budgets: budgets, usedCategoryIds: [])
        XCTAssertEqual(Set(u.deleteBudgets), Set(plan.newBudgets.map(\.id)))
        XCTAssertEqual(u.restore.map(\.from), [400])
        XCTAssertEqual(u.deleteCategories, plan.newCategories.map(\.id))
        XCTAssertTrue(u.kept.isEmpty)

        // Changed since: the user edited the Rent budget and Groceries; a transaction uses nothing yet.
        let rent = try XCTUnwrap(plan.newCategories.first)
        let i = try XCTUnwrap(budgets.firstIndex { $0.categoryId == rent.id })
        budgets[i].monthlyLimit = 1650
        budgets[0].monthlyLimit = 560
        u = BudgetUndoPlan.make(undo, categories: categories, budgets: budgets, usedCategoryIds: [])
        XCTAssertFalse(u.deleteBudgets.contains(budgets[i].id))
        XCTAssertTrue(u.restore.isEmpty)
        XCTAssertTrue(u.deleteCategories.isEmpty, "Rent keeps its (changed) budget, so the category stays")
        XCTAssertEqual(u.kept.count, 3)

        // A renamed created category, or one a transaction uses, is kept.
        budgets[i].monthlyLimit = 1600
        categories[categories.count - 1].name = "Rent & Utilities"
        u = BudgetUndoPlan.make(undo, categories: categories, budgets: budgets, usedCategoryIds: [])
        XCTAssertTrue(u.deleteCategories.isEmpty)
        categories[categories.count - 1].name = "Rent"
        u = BudgetUndoPlan.make(undo, categories: categories, budgets: budgets, usedCategoryIds: [rent.id])
        XCTAssertTrue(u.deleteCategories.isEmpty)
        XCTAssertTrue(u.deleteBudgets.contains(budgets[i].id))
    }

    // MARK: - Parser safety (IMP-GR-9)

    func testMutatedBudgetFilesNeverCrash() {
        var rng = SeededGenerator(seed: 0xB0D6E7)
        let seeds = [Self.ynab, "Category,Budget\nRent,1200\n", "Month,Group,Category,Budget,Actual,Remaining\n2026-09-01,A,B,1,2,3\n"]
        let alphabet = Array("abc,;\t\"\n:$.-0123456789 MonthCategoryAssigned")
        for i in 0..<1000 {
            var chars = Array(seeds[i % seeds.count])
            for _ in 0..<Int.random(in: 1...12, using: &rng) {
                let at = Int.random(in: 0..<max(chars.count, 1), using: &rng)
                switch Int.random(in: 0..<3, using: &rng) {
                case 0 where !chars.isEmpty: chars.remove(at: min(at, chars.count - 1))
                case 1: chars.insert(alphabet.randomElement(using: &rng)!, at: min(at, chars.count))
                default: if !chars.isEmpty { chars[min(at, chars.count - 1)] = alphabet.randomElement(using: &rng)! }
                }
            }
            guard case let .success(t) = ImportReader.read(Data(String(chars).utf8), fileName: "x.csv") else { continue }
            let layout = BudgetImport.suggest(t)
            let file = BudgetImport.read(t, layout: layout, calendar: calendar, now: now)
            _ = BudgetImport.plan(file, categories: [groceries], budgets: [])
        }
    }
}

/// A deterministic generator (xorshift) so the fuzz inputs are the same every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 1 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
