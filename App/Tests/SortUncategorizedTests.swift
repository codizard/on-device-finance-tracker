import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// SORT1 "Sort uncategorized" guardrails: applying a group writes ONLY `categoryId` (+ `updatedAt`,
/// IMP-GR-15) of exactly the group's ticked rows in one save (every other field and record
/// byte-identical, `StoreSnapshot`); transfers are never listed nor written; Undo restores exactly; the
/// screen, the Dashboard line and the Transactions row write nothing when rendered; an import's
/// "Sort N without a category…" counts only its own uncategorized, non-transfer rows.
@MainActor
final class SortUncategorizedTests: XCTestCase {
    private var containers: [ModelContainer] = []
    private var window: UIWindow?
    private var folder: URL?
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let keys = [Household.filterKey, DashboardLayoutStore.key]
    private var savedDefaults: [String: Any?] = [:]

    override func setUp() {
        super.setUp()
        for key in keys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        containers.removeAll()
        for key in keys {
            if let value = savedDefaults[key] ?? nil { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        if let folder { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    private struct Store {
        let context: ModelContext
        let groceries: CategoryRecord
        let dining: CategoryRecord
        let records: [TransactionRecord]
        /// "Shell" expenses without a category (3, one a sample row), newest first.
        var shell: [TransactionRecord] { [records[2], records[1], records[0]] }
        var transfer: TransactionRecord { records[4] }
    }

    /// Seeded categories, two accounts, a budget and a recurring rule (so "nothing else" covers every
    /// entity), and transactions: three uncategorized "Shell" expenses (one sample), a "SHELL" income, a
    /// "Shell" transfer, a categorized "Shell", an uncategorized "Costco", with tags, notes and flags.
    private func store(onDisk: Bool = false) throws -> Store {
        let container: ModelContainer
        if onDisk {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sort-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.folder = folder
            container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        } else {
            container = try PersistenceController.makeInMemoryContainer()
        }
        containers.append(container)
        let ctx = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: ctx)
        let checking = AccountRecord(name: "Checking", typeRaw: "checking", sortOrder: 10)
        let savings = AccountRecord(name: "Savings", typeRaw: "savings", sortOrder: 11)
        ctx.insert(checking)
        ctx.insert(savings)
        let categories = try ctx.fetch(FetchDescriptor<CategoryRecord>())
        let groceries = try XCTUnwrap(categories.first { $0.name == "Groceries" })
        let dining = try XCTUnwrap(categories.first { $0.name == "Restaurants" })
        ctx.insert(BudgetRecord(categoryId: groceries.id, monthlyLimit: 400, createdAt: t0))
        ctx.insert(try RecurringRuleRecord(RecurringRule(name: "Gym", amount: 30, type: .expense, accountId: checking.id,
                                                         frequency: .monthly, startDate: t0, mode: .remind)))
        let specs: [(String, String, UUID?, [String], Bool, Bool)] = [
            ("Shell", "expense", nil, ["car"], true, false),
            ("SHELL ", "expense", nil, [], false, true),                    // a sample row: listed like any other
            ("shell", "expense", nil, [], false, false),
            ("SHELL", "income", nil, [], false, false),                     // a refund: its own group
            ("Shell", "transfer", nil, [], false, false),
            ("Shell", "expense", dining.id, [], false, false),
            ("Costco", "expense", nil, ["bulk"], true, false),
        ]
        var records: [TransactionRecord] = []
        for (i, s) in specs.enumerated() {
            let r = TransactionRecord(date: t0.addingTimeInterval(Double(i) * 86_400), amount: Decimal(10 + i),
                                      typeRaw: s.1, categoryId: s.2, merchant: s.0, accountId: checking.id,
                                      toAccountId: s.1 == "transfer" ? savings.id : nil, notes: "n\(i)",
                                      tags: s.3, needsReview: s.4, isSample: s.5,
                                      createdAt: t0.addingTimeInterval(Double(i)), updatedAt: t0.addingTimeInterval(Double(i)))
            ctx.insert(r)
            records.append(r)
        }
        try ctx.save()
        return Store(context: ctx, groceries: groceries, dining: dining, records: records)
    }

    private func groups(_ s: Store, only: Set<UUID>? = nil) throws -> [UncategorizedGroups.Group] {
        let all = try s.context.fetch(FetchDescriptor<TransactionRecord>())
        return UncategorizedGroups.groups(all.toDomain(), categories: try s.context.fetch(FetchDescriptor<CategoryRecord>()).toDomain(),
                                          only: only)
    }

    private func fresh(_ ctx: ModelContext) throws -> [String: [String: [String: String]]] {
        try StoreSnapshot.take(ModelContext(ctx.container))
    }

    // MARK: Applying a group

    func testApplyingAGroupWritesOnlyTheCategoryOfExactlyTheTickedRows() throws {
        let s = try store()
        let group = try XCTUnwrap(try groups(s).first { $0.key == "shell" && $0.type == .expense })
        XCTAssertEqual(group.transactionIds, s.shell.map(\.id), "the three uncategorized Shell expenses, newest first")
        XCTAssertEqual(group.suggestion, .init(categoryId: s.dining.id, source: .history), "the user's own Shell row")
        let unticked = s.records[1]
        let before = try StoreSnapshot.take(s.context)
        let all = try s.context.fetch(FetchDescriptor<TransactionRecord>())
        let undo = try XCTUnwrap(try SortUncategorizedView.sort(group, into: s.groceries.id, excluded: [unticked.id],
                                                                records: all, categories: try s.context.fetch(FetchDescriptor<CategoryRecord>()),
                                                                in: s.context))
        XCTAssertFalse(s.context.hasChanges, "saved in the one save")
        let after = try fresh(s.context)
        for entity in before.keys where entity != "transactions" {
            XCTAssertEqual(after[entity], before[entity], "\(entity) untouched")
        }
        let changed = Set([s.records[0].id, s.records[2].id].map(\.uuidString))
        XCTAssertEqual(Set(undo.rows.map(\.id.uuidString)), changed, "exactly the ticked rows")
        for (id, old) in try XCTUnwrap(before["transactions"]) {
            let new = try XCTUnwrap(after["transactions"]?[id])
            if changed.contains(id) {
                for (k, v) in old where k != "categoryId" && k != "updatedAt" {
                    XCTAssertEqual(new[k], v, "\(k) of a sorted row untouched")
                }
                XCTAssertEqual(new["categoryId"], StoreSnapshot.t(s.groceries.id))
                XCTAssertNotEqual(new["updatedAt"], old["updatedAt"], "IMP-GR-15: updatedAt moved")
            } else {
                XCTAssertEqual(new, old, "an unticked or other row is byte-identical")
            }
        }
        XCTAssertTrue(s.records[0].isSample == false && s.records[1].isSample, "the sample flag is untouched")
        // Applying again: the group's rows are sorted now; the unticked one is the only one left.
        let again = try XCTUnwrap(try groups(s).first { $0.key == "shell" && $0.type == .expense })
        XCTAssertEqual(again.transactionIds, [unticked.id])
    }

    func testTransfersAreNeverListedNorWritten() throws {
        let s = try store()
        let listed = Set(try groups(s).flatMap(\.transactionIds))
        XCTAssertFalse(listed.contains(s.transfer.id), "a transfer is never listed")
        XCTAssertEqual(listed.count, 5, "3 Shell expenses, the Shell refund, Costco")
        // Even a group that names the transfer (forged) never writes it.
        var forged = try XCTUnwrap(try groups(s).first { $0.key == "shell" && $0.type == .expense })
        forged.transactionIds.append(s.transfer.id)
        let before = try StoreSnapshot.take(s.context)
        let all = try s.context.fetch(FetchDescriptor<TransactionRecord>())
        let undo = try XCTUnwrap(try SortUncategorizedView.sort(forged, into: s.groceries.id, excluded: [], records: all,
                                                                categories: try s.context.fetch(FetchDescriptor<CategoryRecord>()),
                                                                in: s.context))
        XCTAssertFalse(undo.rows.contains { $0.id == s.transfer.id })
        XCTAssertEqual(try fresh(s.context)["transactions"]?[s.transfer.id.uuidString],
                       before["transactions"]?[s.transfer.id.uuidString], "the transfer is byte-identical")
        XCTAssertNil(s.transfer.categoryId)
    }

    func testUndoRestoresExactly() throws {
        let s = try store()
        let before = try StoreSnapshot.take(s.context)
        let group = try XCTUnwrap(try groups(s).first { $0.key == "shell" && $0.type == .expense })
        let all = try s.context.fetch(FetchDescriptor<TransactionRecord>())
        let undo = try XCTUnwrap(try SortUncategorizedView.sort(group, into: s.groceries.id, excluded: [], records: all,
                                                                categories: try s.context.fetch(FetchDescriptor<CategoryRecord>()),
                                                                in: s.context))
        XCTAssertEqual(undo.rows.count, 3)
        XCTAssertNotEqual(try fresh(s.context), before)
        let offer = BulkUndoOffer(undo: undo, message: "Sorted 3 transactions into Groceries.")
        XCTAssertNil(BulkUndoOffer.perform(offer, in: s.context), "every row came back")
        XCTAssertEqual(try fresh(s.context), before, "every field of every record as before, updatedAt too")
    }

    func testNothingLeftToSortWritesNothing() throws {
        let s = try store()
        let group = try XCTUnwrap(try groups(s).first { $0.key == "costco" })
        let before = try StoreSnapshot.take(s.context)
        let all = try s.context.fetch(FetchDescriptor<TransactionRecord>())
        let cats = try s.context.fetch(FetchDescriptor<CategoryRecord>())
        XCTAssertNil(try SortUncategorizedView.sort(group, into: s.groceries.id, excluded: Set(group.transactionIds),
                                                    records: all, categories: cats, in: s.context), "every row unticked")
        XCTAssertEqual(try fresh(s.context), before)
    }

    // MARK: Entry points

    func testImportResultSortLineCountsOnlyItsUncategorizedRows() {
        var result = ImportService.ApplyResult(inserted: 50, accountCount: 1, firstDay: nil, lastDay: nil,
                                               newRecurringSuggestions: 0, undoAvailable: true)
        XCTAssertNil(result.sortLine)
        result.uncategorizedIds = (0..<43).map { _ in UUID() }
        XCTAssertEqual(result.sortLine, "Sort 43 without a category…")
    }

    func testDashboardCountIsFinanceCoresAndTheLineNeedsFive() throws {
        let s = try store()
        let snapshot = DashboardSnapshot.inView(.everyone, transactions: try s.context.fetch(FetchDescriptor<TransactionRecord>()),
                                                accounts: try s.context.fetch(FetchDescriptor<AccountRecord>()),
                                                categories: try s.context.fetch(FetchDescriptor<CategoryRecord>()),
                                                rules: [], valuations: [])
        XCTAssertEqual(snapshot.uncategorizedCount, 5, "no transfer, no categorized row")
        XCTAssertEqual(DashboardSnapshot.sortLineMinimum, 5)
    }

    // MARK: Rendering writes nothing

    func testSortScreenDashboardLineAndTransactionsRowWriteNothing() throws {
        let s = try store(onDisk: true)
        UserDefaults.standard.removeObject(forKey: DashboardLayoutStore.key)
        let domain = Bundle.main.bundleIdentifier ?? ""
        let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        let before = try StoreSnapshot.take(s.context)
        let filesBefore = try files()
        try render([AnyView(NavigationStack { SortUncategorizedView() }),
                    AnyView(NavigationStack { SortUncategorizedView(only: [s.records[6].id]) }),
                    AnyView(NavigationStack { DashboardView() }),
                    AnyView(NavigationStack { TransactionListView() })], container: s.context.container)
        XCTAssertEqual(try StoreSnapshot.take(s.context), before, "no record changed")
        XCTAssertFalse(s.context.hasChanges)
        XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written")
    }

    private func files() throws -> [String: Data] {
        guard let folder else { return [:] }
        var out: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            out[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return out
    }

    private func render(_ screens: [AnyView], container: ModelContainer) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        self.window = window
        for screen in screens {
            window.rootViewController = UIHostingController(rootView: screen.modelContainer(container))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            window.layoutIfNeeded()
        }
    }
}
