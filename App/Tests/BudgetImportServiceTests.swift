import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// BUDIMP1 "Bring your budgets" data safety, through the real service the preview calls: the preview
/// writes nothing, Import writes exactly the plan in one save, "Keep yours" never changes a budget,
/// a failed save or a changed store writes nothing, Undo restores the store and keeps what changed since.
/// Each test is required by name in `scripts/verify.sh`.
@MainActor
final class BudgetImportServiceTests: XCTestCase {
    private var container: ModelContainer?

    override func setUp() {
        super.setUp()
        BudgetImportService.lastUndo = nil
    }

    override func tearDown() {
        BudgetImportService.lastUndo = nil
        super.tearDown()
    }

    private var now: Date { ImportService.calendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 12))! }

    private nonisolated static let planCSV = """
    "Month","Category Group/Category","Category Group","Category","Assigned","Activity","Available"
    "Aug 2026","Everyday: Groceries","Everyday","Groceries","$500.00","-$420.10","$79.90"
    "Sep 2026","Everyday: Groceries","Everyday","Groceries","$550.00","-$600.00","-$50.00"
    "Sep 2026","Everyday: Food","Everyday","Food","$400.00","-$380.00","$20.00"
    "Sep 2026","Bills: Rent","Bills","Rent","$1,600.00","-$1,600.00","$0.00"
    "Sep 2026","Fun: Hobbies","Fun","Hobbies","$75.00","-$20.00","$55.00"
    "Sep 2026","Credit Card Payments: Amex","Credit Card Payments","Amex","$300.00","$0.00","$300.00"
    "Sep 2026","Hidden Categories: Old Gym","Hidden Categories","Old Gym","$40.00","$0.00","$40.00"
    """

    private struct Store {
        var context: ModelContext
        var food: CategoryRecord
        var groceries: CategoryRecord
        var foodBudget: BudgetRecord
        var groceriesBudget: BudgetRecord
    }

    /// Default categories + a Food budget of 400 (the file says 400 too) and a Groceries budget of 450
    /// (the file says 550), a transaction and a rule.
    private func store() throws -> Store {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        let food = try XCTUnwrap(categories.first { $0.name == "Food" })
        let groceries: CategoryRecord
        if let existing = categories.first(where: { $0.name == "Groceries" }) {
            groceries = existing
        } else {
            groceries = CategoryRecord(name: "Groceries", parentId: food.id, sortOrder: 0)
            context.insert(groceries)
        }
        let foodBudget = BudgetRecord(categoryId: food.id, monthlyLimit: 400, createdAt: now.addingTimeInterval(-86_400))
        let groceriesBudget = BudgetRecord(categoryId: groceries.id, monthlyLimit: 450, createdAt: now.addingTimeInterval(-86_400))
        context.insert(foodBudget)
        context.insert(groceriesBudget)
        let account = AccountRecord(name: "Checking", typeRaw: "checking", openingBalance: 100, sortOrder: 0, createdAt: now)
        context.insert(account)
        context.insert(TransactionRecord(date: now, amount: 12, typeRaw: "expense", categoryId: groceries.id, merchant: "Market",
                                         accountId: account.id, createdAt: now, updatedAt: now))
        try context.save()
        return Store(context: context, food: food, groceries: groceries, foodBudget: foodBudget, groceriesBudget: groceriesBudget)
    }

    private func session(_ context: ModelContext, text: String = BudgetImportServiceTests.planCSV) throws -> BudgetImportService.Session {
        let file = ImportService.PickedFile(fileName: "My Plan - Plan.csv", data: Data(text.utf8))
        guard case let .success(s) = BudgetImportService.prepare(file, existing: try BudgetImportService.existing(context: context), now: now)
        else { throw XCTSkip("not read") }
        return s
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

    func testBudgetPreviewWritesNothing() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        // Every choice and column change re-plans without writing.
        let groceriesLine = try XCTUnwrap(session.plan().lines.first { $0.categoryId == s.groceries.id })
        _ = session.plan(useFile: [groceriesLine.row.line])
        _ = session.with(layout: BudgetImport.suggest(session.table)).plan()
        XCTAssertFalse(s.context.hasChanges)
        XCTAssertEqual(try dump(s.context), before)
        XCTAssertNil(BudgetImportService.lastUndo)
    }

    // MARK: Apply

    func testBudgetImportWritesExactlyThePlanInOneSave() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        let groceriesLine = try XCTUnwrap(session.plan().lines.first { $0.categoryId == s.groceries.id })
        let plan = session.plan(useFile: [groceriesLine.row.line])
        XCTAssertEqual(plan.newCategories.map(\.name).sorted(), ["Hobbies", "Rent"].filter { name in
            !before.contains { $0.hasPrefix("C ") && $0.contains(" \(name) ") }
        }.sorted())
        var saves = 0
        let line = try BudgetImportService.apply(session, useFile: [groceriesLine.row.line], context: s.context, now: now,
                                                 save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertTrue(line.contains("Undo is available until you close the app."), line)
        // Exactly: + the plan's categories, + the plan's budgets, Groceries 450 → 550; nothing else.
        var expected = before
        expected.removeAll { $0.hasPrefix("B \(s.groceriesBudget.id) ") }
        expected.append("B \(s.groceriesBudget.id) \(s.groceries.id) 550 false \(s.groceriesBudget.createdAt.timeIntervalSinceReferenceDate)")
        for c in plan.newCategories {
            expected.append("C \(c.id) \(c.name) - \(c.symbolName) \(c.colorHex) false \(c.sortOrder)")
        }
        for b in plan.newBudgets {
            expected.append("B \(b.id) \(b.categoryId) \(b.monthlyLimit) false \(now.timeIntervalSinceReferenceDate)")
        }
        XCTAssertEqual(try dump(s.context), expected.sorted())
        // Hidden and credit card payment rows wrote nothing.
        XCTAssertFalse(try dump(s.context).contains { $0.contains("Old Gym") || $0.contains("Amex") })
        XCTAssertNotNil(BudgetImportService.lastUndo)
    }

    func testKeepYoursNeverChangesAnExistingBudget() throws {
        let s = try store()
        let session = try session(s.context)
        let plan = session.plan()
        XCTAssertEqual(plan.lines.first { $0.categoryId == s.groceries.id }?.state, .keepYours)
        XCTAssertEqual(plan.lines.first { $0.categoryId == s.food.id }?.state, .same)
        XCTAssertTrue(plan.changes.isEmpty)
        try BudgetImportService.apply(session, useFile: [], context: s.context, now: now)
        let after = try budgets(s.context)
        XCTAssertEqual(after[s.groceries.id], 450, "Keep yours: unchanged")
        XCTAssertEqual(after[s.food.id], 400)
        XCTAssertEqual(try s.context.fetch(FetchDescriptor<BudgetRecord>()).filter { $0.categoryId == s.groceries.id }.count, 1,
                       "never a second budget for a category")
    }

    func testBudgetFailedSaveWritesNothing() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        struct Boom: Error {}
        XCTAssertThrowsError(try BudgetImportService.apply(session, useFile: [], context: s.context, now: now, save: { _ in throw Boom() }))
        XCTAssertEqual(try dump(s.context), before)
        XCTAssertNil(BudgetImportService.lastUndo)
    }

    func testStaleBudgetPreviewIsRefused() throws {
        let s = try store()
        let session = try session(s.context)
        // The user changes a budget on the Budgets screen while the preview is open.
        try BudgetEditing.save(limit: 475, categoryId: s.groceries.id, budget: s.groceriesBudget, context: s.context)
        let before = try dump(s.context)
        XCTAssertThrowsError(try BudgetImportService.apply(session, useFile: [], context: s.context, now: now)) { error in
            XCTAssertEqual(error as? BudgetImportService.Failure, .stale)
        }
        XCTAssertEqual(try dump(s.context), before)
    }

    // MARK: Undo

    func testBudgetUndoRestoresTheStoreAsBefore() throws {
        let s = try store()
        let before = try dump(s.context)
        let session = try session(s.context)
        let groceriesLine = try XCTUnwrap(session.plan().lines.first { $0.categoryId == s.groceries.id })
        try BudgetImportService.apply(session, useFile: [groceriesLine.row.line], context: s.context, now: now)
        XCTAssertNotEqual(try dump(s.context), before)
        var saves = 0
        let line = try BudgetImportService.undo(context: s.context, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertTrue(line.hasPrefix("Undid the budget import"), line)
        XCTAssertEqual(try dump(s.context), before, "every record as before the import")
        XCTAssertNil(BudgetImportService.lastUndo, "offered once")
        XCTAssertThrowsError(try BudgetImportService.undo(context: s.context))
    }

    /// Follow-up: restore, erase all data and clear sample data replace the records the in-memory
    /// budget Undo refers to; it is gone afterwards, and an Undo then changes nothing.
    func testBudgetUndoClearedByRestoreEraseAndClearSample() throws {
        func imported() throws -> Store {
            let s = try store()
            let session = try session(s.context)
            try BudgetImportService.apply(session, useFile: [], context: s.context, now: now)
            XCTAssertNotNil(BudgetImportService.lastUndo)
            return s
        }

        var s = try imported()
        let backup = try BackupService.makeDocument(context: s.context, now: now)
        let receipts = FileManager.default.temporaryDirectory.appendingPathComponent("budget-receipts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: receipts) }
        try BackupService.restore(BackupService.BackupPackage(document: backup, receipts: [:], missingReceipts: []),
                                  context: s.context, receiptsDirectory: receipts)
        XCTAssertNil(BudgetImportService.lastUndo, "restore clears it")
        let restored = try dump(s.context)
        XCTAssertThrowsError(try BudgetImportService.undo(context: s.context))
        XCTAssertEqual(try dump(s.context), restored, "an Undo after the restore changes nothing")

        s = try imported()
        try BackupService.eraseAllData(context: s.context)
        XCTAssertNil(BudgetImportService.lastUndo, "erase clears it")

        s = try imported()
        try SampleDataService.clear(context: s.context)
        XCTAssertNil(BudgetImportService.lastUndo, "clear sample data clears it")
    }

    func testBudgetUndoKeepsWhatChangedSince() throws {
        let s = try store()
        let session = try session(s.context)
        let groceriesLine = try XCTUnwrap(session.plan().lines.first { $0.categoryId == s.groceries.id })
        let plan = session.plan(useFile: [groceriesLine.row.line])
        try BudgetImportService.apply(session, useFile: [groceriesLine.row.line], context: s.context, now: now)
        // Since the import: Groceries edited again, a transaction put on the new "Hobbies" category,
        // the new "Rent" budget edited.
        try BudgetEditing.save(limit: 560, categoryId: s.groceries.id, budget: s.groceriesBudget, context: s.context)
        let hobbies = try XCTUnwrap(plan.newCategories.first { $0.name == "Hobbies" })
        let rent = try XCTUnwrap(plan.newCategories.first { $0.name == "Rent" })
        let account = try XCTUnwrap(s.context.fetch(FetchDescriptor<AccountRecord>()).first)
        s.context.insert(TransactionRecord(date: now, amount: 9, typeRaw: "expense", categoryId: hobbies.id, merchant: "Paint",
                                           accountId: account.id, createdAt: now, updatedAt: now))
        let rentBudget = try XCTUnwrap(s.context.fetch(FetchDescriptor<BudgetRecord>()).first { $0.categoryId == rent.id })
        try BudgetEditing.save(limit: 1650, categoryId: rent.id, budget: rentBudget, context: s.context)
        let line = try BudgetImportService.undo(context: s.context)
        let after = try budgets(s.context)
        XCTAssertEqual(after[s.groceries.id], 560, "changed since: kept")
        XCTAssertEqual(after[rent.id], 1650, "changed since: kept")
        XCTAssertNil(after[hobbies.id], "unchanged budget removed")
        let names = try s.context.fetch(FetchDescriptor<CategoryRecord>()).map(\.name)
        XCTAssertTrue(names.contains("Hobbies"), "a category in use is kept")
        XCTAssertTrue(names.contains("Rent"), "a category with a kept budget is kept")
        XCTAssertTrue(line.contains("Kept"), line)
    }

    // MARK: Routing (Import a file… → the budget preview; transactions files never)

    func testImportAFileRoutesBudgetFilesAndOnlyThem() throws {
        let s = try store()
        let existing = try ImportService.existing(context: s.context)
        let plan = ImportService.PickedFile(fileName: "Plan.csv", data: Data(Self.planCSV.utf8))
        guard case let .budgets(_, _, layout) = ImportService.prepare(plan, existing: existing, now: now) else {
            return XCTFail("a YNAB plan goes to the budget preview")
        }
        XCTAssertEqual(layout.source, .ynab)
        let sheet = ImportService.PickedFile(fileName: "Budget.csv", data: Data("Category,Monthly budget\nRent,1200\n".utf8))
        guard case .budgets = ImportService.prepare(sheet, existing: existing, now: now) else { return XCTFail("a budget sheet too") }
        let monarch = ImportService.PickedFile(
            fileName: "transactions.csv",
            data: Data("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2026-09-01,Cafe,Coffee Shops,Chase,CAFE,,-4.50,\n".utf8))
        if case .budgets = ImportService.prepare(monarch, existing: existing, now: now) { XCTFail("transactions are not budgets") }
        // Picked with other files: refused naming it, nothing planned.
        guard case let .failed(message) = ImportService.prepare([monarch, plan], kinds: [nil, nil], existing: existing, now: now) else {
            return XCTFail("several files with a budget file")
        }
        XCTAssertTrue(message.contains("Plan.csv is a budget file"), message)
    }
}
