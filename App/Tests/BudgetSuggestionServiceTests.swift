import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// BUDSUG1 "Suggest budgets from my spending" data safety, through the real service the preview calls: the
/// preview writes nothing, Save writes exactly the plan in one save (only through `BudgetEditing`), "Keep yours"
/// never changes a budget, a failed save or a changed store writes nothing, Undo restores the store and is
/// forgotten on restore / erase / clear sample data. Each test is required by name in `scripts/verify.sh`.
@MainActor
final class BudgetSuggestionServiceTests: XCTestCase {
    private var container: ModelContainer?

    override func setUp() {
        super.setUp()
        BudgetSuggestionService.lastUndo = nil
    }

    override func tearDown() {
        BudgetSuggestionService.lastUndo = nil
        super.tearDown()
    }

    private var calendar: Calendar { DashboardSnapshot.calendar }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }
    /// November 2026: Aug, Sep, Oct are read.
    private var now: Date { day(2026, 11, 8) }

    private struct Store {
        var context: ModelContext
        var food: CategoryRecord
        var groceries: CategoryRecord
        var transportation: CategoryRecord
        var shopping: CategoryRecord
        var foodBudget: BudgetRecord
    }

    /// Default categories, a Food budget of 600; spending Aug–Oct: Food (Groceries) 612 / 580 / 700 → usual 612,
    /// suggest 625; Transportation (Gas) 150 each → 150; Shopping 90 / 95 / 100 → 95 → 100.
    private func store() throws -> Store {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        func named(_ name: String) throws -> CategoryRecord { try XCTUnwrap(categories.first { $0.name == name }, name) }
        let food = try named("Food"), groceries = try named("Groceries"), transportation = try named("Transportation")
        let gas = try named("Gas"), shopping = try named("Shopping")
        let foodBudget = BudgetRecord(categoryId: food.id, monthlyLimit: 600, createdAt: now.addingTimeInterval(-86_400))
        context.insert(foodBudget)
        let account = AccountRecord(name: "Checking", typeRaw: "checking", openingBalance: 100, sortOrder: 0, createdAt: now)
        context.insert(account)
        func spend(_ amount: Decimal, _ month: Int, _ category: CategoryRecord) {
            context.insert(TransactionRecord(date: day(2026, month, 10), amount: amount, typeRaw: "expense",
                                             categoryId: category.id, merchant: "Shop", accountId: account.id,
                                             createdAt: now, updatedAt: now))
        }
        for (month, amount) in [(8, Decimal(612)), (9, 580), (10, 700)] { spend(amount, month, groceries) }
        for month in 8...10 { spend(150, month, gas) }
        for (month, amount) in [(8, Decimal(90)), (9, 95), (10, 100)] { spend(amount, month, shopping) }
        try context.save()
        return Store(context: context, food: food, groceries: groceries, transportation: transportation, shopping: shopping,
                     foodBudget: foodBudget)
    }

    private func session(_ context: ModelContext) throws -> BudgetSuggestionService.Session {
        try BudgetSuggestionService.prepare(context: context, now: now, currencyCode: "USD", calendar: calendar)
    }

    /// Every stored record as text, field for field (categories, budgets, transactions, accounts).
    private func dump(_ context: ModelContext) throws -> [String] {
        let c = try context.fetch(FetchDescriptor<CategoryRecord>()).map {
            "C \($0.id) \($0.name) \($0.parentId?.uuidString ?? "-") \($0.symbolName) \($0.colorHex) \($0.isArchived) \($0.sortOrder)"
        }
        let b = try context.fetch(FetchDescriptor<BudgetRecord>()).map {
            "B \($0.id) \($0.categoryId) \($0.monthlyLimit) \($0.isSample) \($0.createdAt.timeIntervalSinceReferenceDate)"
        }
        let t = try context.fetch(FetchDescriptor<TransactionRecord>()).map { "T \($0.id) \($0.amount) \($0.categoryId?.uuidString ?? "-")" }
        let a = try context.fetch(FetchDescriptor<AccountRecord>()).map { "A \($0.id) \($0.name) \($0.openingBalance)" }
        return (c + b + t + a).sorted()
    }

    private func budgets(_ context: ModelContext) throws -> [UUID: Decimal] {
        Dictionary(try context.fetch(FetchDescriptor<BudgetRecord>()).map { ($0.categoryId, $0.monthlyLimit) },
                   uniquingKeysWith: { a, _ in a })
    }

    // MARK: Preview

    func testSuggestionPreviewWritesNothing() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        let food = try XCTUnwrap(session.suggestions.suggestions.first { $0.categoryId == s.food.id })
        XCTAssertEqual(food.usual, 612)
        XCTAssertEqual(food.suggested, 625)
        XCTAssertEqual(food.existing?.monthlyLimit, 600)
        // Every choice re-plans without writing.
        var choices = BudgetSuggestions.defaultChoices(session.suggestions)
        _ = session.plan(choices)
        choices[s.food.id]?.replaceYours = true
        choices[s.shopping.id]?.amount = 120
        choices[s.transportation.id]?.included = false
        _ = session.plan(choices)
        XCTAssertFalse(s.context.hasChanges)
        XCTAssertEqual(try dump(s.context), before)
        XCTAssertNil(BudgetSuggestionService.lastUndo)
    }

    // MARK: Apply

    func testSuggestionApplyWritesExactlyThePlanInOneSave() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        var choices = BudgetSuggestions.defaultChoices(session.suggestions)
        choices[s.food.id]?.replaceYours = true          // Use $625
        choices[s.shopping.id]?.amount = 120             // adjusted with the stepper
        let plan = session.plan(choices)
        XCTAssertEqual(Set(plan.newBudgets.map(\.categoryId)), [s.transportation.id, s.shopping.id])
        XCTAssertEqual(plan.changes.map(\.to), [625])
        var saves = 0
        let line = try BudgetSuggestionService.apply(session, choices: choices, context: s.context, now: now,
                                                     save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertTrue(line.contains("Undo is available until you close the app."), line)
        // Exactly: + the plan's budgets, Food 600 → 625; nothing else (no category, no transaction).
        var expected = before
        expected.removeAll { $0.hasPrefix("B \(s.foodBudget.id) ") }
        expected.append("B \(s.foodBudget.id) \(s.food.id) 625 false \(s.foodBudget.createdAt.timeIntervalSinceReferenceDate)")
        for b in plan.newBudgets {
            expected.append("B \(b.id) \(b.categoryId) \(b.monthlyLimit) false \(now.timeIntervalSinceReferenceDate)")
        }
        XCTAssertEqual(try dump(s.context), expected.sorted())
        XCTAssertEqual(try budgets(s.context)[s.shopping.id], 120)
        XCTAssertEqual(try budgets(s.context)[s.transportation.id], 150)
        XCTAssertNotNil(BudgetSuggestionService.lastUndo)
    }

    func testSuggestionKeepYoursNeverChangesAnExistingBudget() throws {
        let s = try store()
        let session = try session(s.context)
        // The default: Keep yours. Even with the amount stepped, "Keep yours" writes nothing to that budget.
        var choices = BudgetSuggestions.defaultChoices(session.suggestions)
        choices[s.food.id]?.amount = 700
        let plan = session.plan(choices)
        XCTAssertTrue(plan.changes.isEmpty)
        XCTAssertEqual(plan.keptCount, 1)
        try BudgetSuggestionService.apply(session, choices: choices, context: s.context, now: now)
        let records = try s.context.fetch(FetchDescriptor<BudgetRecord>())
        let food = try XCTUnwrap(records.first { $0.categoryId == s.food.id })
        XCTAssertEqual(food.id, s.foodBudget.id)
        XCTAssertEqual(food.monthlyLimit, 600, "Keep yours: unchanged")
        XCTAssertEqual(records.filter { $0.categoryId == s.food.id }.count, 1, "never a second budget for a category")
        XCTAssertNil(records.first { $0.categoryId == s.groceries.id }, "a child is never budgeted next to its parent")
    }

    func testSuggestionFailedSaveWritesNothing() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        struct Boom: Error {}
        XCTAssertThrowsError(try BudgetSuggestionService.apply(session, choices: [:], context: s.context, now: now,
                                                               save: { _ in throw Boom() }))
        XCTAssertEqual(try dump(s.context), before)
        XCTAssertNil(BudgetSuggestionService.lastUndo)
    }

    func testStaleSuggestionPreviewIsRefused() throws {
        let s = try store()
        let session = try session(s.context)
        // The user sets a Shopping budget on the Budgets screen while the suggestions are open.
        try BudgetEditing.save(limit: 80, categoryId: s.shopping.id, budget: nil, context: s.context)
        let before = try dump(s.context)
        XCTAssertThrowsError(try BudgetSuggestionService.apply(session, choices: [:], context: s.context, now: now)) { error in
            XCTAssertEqual(error as? BudgetSuggestionService.Failure, .stale)
        }
        XCTAssertEqual(try dump(s.context), before)
    }

    // MARK: Undo

    func testSuggestionUndoRestoresTheStoreAsBefore() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        var choices = BudgetSuggestions.defaultChoices(session.suggestions)
        choices[s.food.id]?.replaceYours = true
        try BudgetSuggestionService.apply(session, choices: choices, context: s.context, now: now)
        XCTAssertNotEqual(try dump(s.context), before)
        var saves = 0
        let line = try BudgetSuggestionService.undo(context: s.context, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertTrue(line.hasPrefix("Undid the suggested budgets"), line)
        XCTAssertEqual(try dump(s.context), before, "every record as before the save")
        XCTAssertNil(BudgetSuggestionService.lastUndo, "offered once")
        XCTAssertThrowsError(try BudgetSuggestionService.undo(context: s.context))
    }

    func testSuggestionUndoKeepsWhatChangedSince() throws {
        let s = try store()
        let session = try session(s.context)
        try BudgetSuggestionService.apply(session, choices: [:], context: s.context, now: now)
        let shopping = try XCTUnwrap(s.context.fetch(FetchDescriptor<BudgetRecord>()).first { $0.categoryId == s.shopping.id })
        try BudgetEditing.save(limit: 130, categoryId: s.shopping.id, budget: shopping, context: s.context)
        let line = try BudgetSuggestionService.undo(context: s.context)
        let after = try budgets(s.context)
        XCTAssertEqual(after[s.shopping.id], 130, "changed since: kept")
        XCTAssertNil(after[s.transportation.id], "unchanged: removed")
        XCTAssertEqual(after[s.food.id], 600)
        XCTAssertTrue(line.contains("Kept"), line)
    }

    /// Restore, erase all data and clear sample data replace the records the in-memory Undo refers to; it is
    /// gone afterwards, and an Undo then changes nothing.
    func testSuggestionUndoClearedByRestoreEraseAndClearSample() throws {
        func saved() throws -> Store {
            let s = try store()
            try BudgetSuggestionService.apply(try session(s.context), choices: [:], context: s.context, now: now)
            XCTAssertNotNil(BudgetSuggestionService.lastUndo)
            return s
        }

        var s = try saved()
        let backup = try BackupService.makeDocument(context: s.context, now: now)
        let receipts = FileManager.default.temporaryDirectory.appendingPathComponent("suggest-receipts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: receipts) }
        try BackupService.restore(BackupService.BackupPackage(document: backup, receipts: [:], missingReceipts: []),
                                  context: s.context, receiptsDirectory: receipts)
        XCTAssertNil(BudgetSuggestionService.lastUndo, "restore clears it")
        let restored = try dump(s.context)
        XCTAssertThrowsError(try BudgetSuggestionService.undo(context: s.context))
        XCTAssertEqual(try dump(s.context), restored, "an Undo after the restore changes nothing")

        s = try saved()
        try BackupService.eraseAllData(context: s.context)
        XCTAssertNil(BudgetSuggestionService.lastUndo, "erase clears it")

        s = try saved()
        try SampleDataService.clear(context: s.context)
        XCTAssertNil(BudgetSuggestionService.lastUndo, "clear sample data clears it")
    }

    // MARK: Scope

    func testSampleTransactionsAreLeftOutNextToYourOwn() throws {
        let s = try store()
        let account = try XCTUnwrap(s.context.fetch(FetchDescriptor<AccountRecord>()).first)
        let travel = try XCTUnwrap(s.context.fetch(FetchDescriptor<CategoryRecord>()).first { $0.name == "Travel" })
        for month in 8...10 {
            s.context.insert(TransactionRecord(date: day(2026, month, 5), amount: 900, typeRaw: "expense", categoryId: travel.id,
                                               merchant: "Sample", accountId: account.id, isSample: true, createdAt: now,
                                               updatedAt: now))
        }
        try s.context.save()
        let session = try session(s.context)
        XCTAssertNil(session.suggestions.suggestions.first { $0.categoryId == travel.id }, "sample spending is not yours")
        XCTAssertFalse(session.suggestions.usesSampleData)
    }
}
