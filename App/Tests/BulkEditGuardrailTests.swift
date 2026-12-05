import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// BULK1 "Change many at once" guardrails: a batch change writes exactly the chosen field of exactly
/// the selected records in ONE save (every other field and record byte-identical, `StoreSnapshot`),
/// all or nothing (failed save rolls back; a stale row refuses before writing), transfer rows are
/// refused for account and category, sample rows keep their flag, Undo restores exactly, and bulk
/// delete removes exactly the selected records and only their unreferenced receipt files (GR-7).
@MainActor
final class BulkEditGuardrailTests: XCTestCase {
    private var containers: [ModelContainer] = []
    private var files: [String] = []
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let now = Date(timeIntervalSinceReferenceDate: 800_100_000)
    private struct Boom: Error {}

    override func tearDown() {
        for name in files { try? FileManager.default.removeItem(at: ReceiptStore.url(for: name)) }
        containers.removeAll()
    }

    private struct Store {
        let context: ModelContext
        let checking: AccountRecord
        let savings: AccountRecord
        let groceries: CategoryRecord
        let records: [TransactionRecord]
    }

    private func file(_ label: String) throws -> String {
        let name = "bulk-\(label)-\(UUID().uuidString).jpg"
        files.append(name)
        try Data([0xFF, 0xD8, 0xFF]).write(to: ReceiptStore.url(for: name))
        return name
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: ReceiptStore.url(for: name).path)
    }

    /// Seeded categories and accounts, a recurring rule and a budget (so "nothing else" covers every
    /// entity), and transactions: plain, tagged, flagged, a sample row, a transfer, with receipts.
    private func store(receipts: [String?] = []) throws -> Store {
        let container = try PersistenceController.makeInMemoryContainer()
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
        func receipt(_ i: Int) -> String? { i < receipts.count ? receipts[i] : nil }
        var records: [TransactionRecord] = []
        let specs: [(String, String, UUID?, [String], Bool, Bool)] = [
            ("Trader Joe's", "expense", dining.id, ["Trip"], false, false),
            ("Safeway", "expense", nil, [], true, false),
            ("Payroll", "income", nil, ["work"], true, false),
            ("Sample Cafe", "expense", dining.id, [], false, true),
            ("To savings", "transfer", nil, [], false, false),
            ("Untouched", "expense", groceries.id, ["keep"], true, false),
        ]
        for (i, s) in specs.enumerated() {
            let fileName = receipt(i)
            let r = TransactionRecord(date: t0.addingTimeInterval(Double(i) * 86_400), amount: Decimal(10 + i),
                                      typeRaw: s.1, categoryId: s.2, merchant: s.0, accountId: checking.id,
                                      toAccountId: s.1 == "transfer" ? savings.id : nil, notes: "n\(i)",
                                      receiptId: fileName.map { _ in UUID() }, receiptFileName: fileName,
                                      receiptCreatedAt: fileName.map { _ in t0 }, receiptOCRText: fileName.map { _ in "TOTAL" },
                                      tags: s.3, needsReview: s.4, isSample: s.5,
                                      createdAt: t0.addingTimeInterval(Double(i)), updatedAt: t0.addingTimeInterval(Double(i)))
            ctx.insert(r)
            records.append(r)
        }
        try ctx.save()
        return Store(context: ctx, checking: checking, savings: savings, groceries: groceries, records: records)
    }

    private func fresh(_ ctx: ModelContext) throws -> [String: [String: [String: String]]] {
        try StoreSnapshot.take(ModelContext(ctx.container))
    }

    /// The fields a change may write (plus updatedAt), by change.
    private func field(_ change: BulkEdit.Change) -> String {
        switch change {
        case .category: return "categoryId"
        case .account: return "accountId"
        case .addTag, .removeTag: return "tags"
        case .markReviewed: return "needsReview"
        case .merchants: return "merchant"
        }
    }

    // MARK: Exactly the chosen field of exactly the selected records, one save

    func testBatchChangeWritesOnlyTheChosenFieldOfTheSelectedRecordsInOneSave() throws {
        let probe = try store()
        let changes: [BulkEdit.Change] = [.category(probe.groceries.id), .category(nil), .account(probe.savings.id),
                                          .addTag("Groceries run"), .removeTag("trip"), .markReviewed, .merchants([:])]
        for change in changes {
            let s = try store()
            let target: BulkEdit.Change
            switch change {
            case .category(let id): target = .category(id == nil ? nil : s.groceries.id)
            case .account: target = .account(s.savings.id)
            case .merchants: target = .merchants(Dictionary(uniqueKeysWithValues: s.records[0...4].map { ($0.id, "Clean \($0.merchant)") }))
            default: target = change
            }
            let selected = Array(s.records[0...4])                          // not "Untouched"
            let before = try StoreSnapshot.take(s.context)
            let plan = BulkEdit.plan(target, for: selected.map { $0.toDomain() })
            XCTAssertFalse(plan.rows.isEmpty, "\(target)")
            var saves = 0
            try TransactionEditing.applyBatch(plan, records: selected, in: s.context, now: now,
                                              save: { saves += 1; try $0.save() })
            XCTAssertEqual(saves, 1, "one save: \(target)")
            let after = try fresh(s.context)
            XCTAssertEqual(after, try StoreSnapshot.take(s.context), "saved")
            for entity in before.keys where entity != "transactions" {
                XCTAssertEqual(after[entity], before[entity], "\(entity) untouched: \(target)")
            }
            let changed = Set(plan.rows.map { $0.id.uuidString })
            let allowed: Set<String> = [field(target), "updatedAt"]
            for (id, old) in before["transactions"]! {
                let new = try XCTUnwrap(after["transactions"]?[id])
                if changed.contains(id) {
                    for (k, v) in old where !allowed.contains(k) {
                        XCTAssertEqual(new[k], v, "\(k) of a changed row untouched: \(target)")
                    }
                    XCTAssertEqual(new["updatedAt"], StoreSnapshot.t(now), "IMP-GR-15: updatedAt moved")
                    XCTAssertNotEqual(new[field(target)], old[field(target)])
                } else {
                    XCTAssertEqual(new, old, "a row outside the plan is byte-identical: \(target)")
                }
            }
            XCTAssertEqual(after["transactions"]?.count, before["transactions"]?.count)
        }
    }

    func testSampleRowsAreEditedLikeAnyOtherAndStaySample() throws {
        let s = try store()
        let sample = s.records[3]
        let plan = BulkEdit.plan(.category(s.groceries.id), for: [sample.toDomain()])
        try TransactionEditing.applyBatch(plan, records: [sample], in: s.context, now: now)
        XCTAssertEqual(sample.categoryId, s.groceries.id)
        XCTAssertTrue(sample.isSample, "the sample flag is not a bulk field (as with the entry form)")
    }

    // MARK: All or nothing

    func testBatchFailedSaveRollsBackEverything() throws {
        let s = try store()
        let before = try StoreSnapshot.take(s.context)
        let plan = BulkEdit.plan(.account(s.savings.id), for: s.records.map { $0.toDomain() })
        XCTAssertThrowsError(try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now,
                                                               save: { _ in throw Boom() }))
        XCTAssertEqual(try fresh(s.context), before)
        XCTAssertEqual(try StoreSnapshot.take(s.context), before, "rolled back")
    }

    func testStaleRowRefusesTheWholeChangeBeforeWriting() throws {
        let s = try store()
        let plan = BulkEdit.plan(.addTag("x"), for: s.records.map { $0.toDomain() })
        TransactionEditing.toggleReview(s.records[2], now: t0)            // changed under the user
        try s.context.save()
        let before = try StoreSnapshot.take(s.context)
        var saves = 0
        XCTAssertThrowsError(try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now,
                                                               save: { saves += 1; try $0.save() })) {
            XCTAssertEqual($0 as? TransactionEditing.BatchError, .stale)
        }
        XCTAssertEqual(saves, 0)
        XCTAssertEqual(try StoreSnapshot.take(s.context), before, "nothing written")
        let gone = try store()
        let plan2 = BulkEdit.plan(.markReviewed, for: gone.records.map { $0.toDomain() })
        XCTAssertThrowsError(try TransactionEditing.applyBatch(plan2, records: gone.records.filter { $0 !== gone.records[1] },
                                                               in: gone.context, now: now), "a planned (flagged) row missing")
    }

    // MARK: Transfers

    func testTransferRowsAreRefusedForAccountAndCategory() throws {
        let s = try store()
        let transfer = s.records[4]
        let before = try StoreSnapshot.take(s.context)
        for change in [BulkEdit.Change.account(s.savings.id), .category(s.groceries.id)] {
            let plan = BulkEdit.plan(change, for: [s.records[0], transfer].map { $0.toDomain() })
            XCTAssertEqual(plan.skipped.map(\.id), [transfer.id])
            XCTAssertFalse(plan.rows.contains { $0.id == transfer.id })
            try TransactionEditing.applyBatch(plan, records: [s.records[0], transfer], in: s.context, now: now)
            XCTAssertEqual(try fresh(s.context)["transactions"]?[transfer.id.uuidString],
                           before["transactions"]?[transfer.id.uuidString], "the transfer is byte-identical")
        }
        XCTAssertEqual(transfer.accountId, s.checking.id)
        XCTAssertEqual(transfer.toAccountId, s.savings.id)
        XCTAssertNil(transfer.categoryId)
    }

    // MARK: Undo

    func testUndoRestoresExactlyThePreviousValues() throws {
        for change in [BulkEdit.Change.addTag("trip2"), .markReviewed, .removeTag("work")] {
            let s = try store()
            let before = try StoreSnapshot.take(s.context)
            let plan = BulkEdit.plan(change, for: s.records.map { $0.toDomain() })
            let undo = try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now)
            XCTAssertNotEqual(try fresh(s.context), before)
            var saves = 0
            let result = try TransactionEditing.undoBatch(undo, records: s.records, in: s.context,
                                                          save: { saves += 1; try $0.save() })
            XCTAssertEqual(saves, 1)
            XCTAssertEqual(result.restored, plan.rows.count)
            XCTAssertEqual(result.kept, 0)
            XCTAssertEqual(try fresh(s.context), before, "every field of every record as before, updatedAt too: \(change)")
        }
        let s = try store()
        let before = try StoreSnapshot.take(s.context)
        let plan = BulkEdit.plan(.category(s.groceries.id), for: s.records.map { $0.toDomain() })
        let undo = try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now)
        // Changed after the bulk change: left as the user made it.
        TransactionEditing.toggleReview(s.records[0], now: now.addingTimeInterval(5))
        try s.context.save()
        let edited = try StoreSnapshot.take(s.context)["transactions"]?[s.records[0].id.uuidString]
        let result = try TransactionEditing.undoBatch(undo, records: s.records, in: s.context)
        XCTAssertEqual(result.kept, 1)
        XCTAssertEqual(result.restored, plan.rows.count - 1)
        let after = try fresh(s.context)
        XCTAssertEqual(after["transactions"]?[s.records[0].id.uuidString], edited, "the row changed since is kept")
        for r in s.records.dropFirst() {
            XCTAssertEqual(after["transactions"]?[r.id.uuidString], before["transactions"]?[r.id.uuidString])
        }
    }

    func testUndoFailedSaveRollsBack() throws {
        let s = try store()
        let plan = BulkEdit.plan(.markReviewed, for: s.records.map { $0.toDomain() })
        let undo = try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now)
        let changed = try StoreSnapshot.take(s.context)
        XCTAssertThrowsError(try TransactionEditing.undoBatch(undo, records: s.records, in: s.context, save: { _ in throw Boom() }))
        XCTAssertEqual(try StoreSnapshot.take(s.context), changed)
        XCTAssertEqual(try fresh(s.context), changed)
    }

    // MARK: Delete

    func testBulkDeleteRemovesExactlyTheSelectedRecordsAndTheirReceiptFiles() throws {
        let own = try file("own"), shared = try file("shared"), other = try file("other")
        // 0: own image; 1 and 5 share one (5 is not deleted); 2: none; 3: another kept row's image.
        let s = try store(receipts: [own, shared, nil, other, nil, shared])
        let before = try StoreSnapshot.take(s.context)
        let selected = [s.records[0], s.records[1], s.records[2], s.records[4]]
        var saves = 0
        let n = try TransactionBulkDelete.delete(selected, in: s.context, save: { saves += 1; try $0.save() })
        XCTAssertEqual(n, 4)
        XCTAssertEqual(saves, 1)
        var expected = before
        for r in selected { expected["transactions"]?[r.id.uuidString] = nil }
        XCTAssertEqual(try fresh(s.context), expected, "exactly the selected records are gone; the rest byte-identical")
        XCTAssertFalse(exists(own), "its own image goes (GR-7: after the save)")
        XCTAssertTrue(exists(shared), "an image another transaction still uses is kept")
        XCTAssertTrue(exists(other))
    }

    func testBulkDeleteFailedSaveKeepsEveryRecordAndFile() throws {
        let own = try file("own")
        let s = try store(receipts: [own])
        let before = try StoreSnapshot.take(s.context)
        XCTAssertThrowsError(try TransactionBulkDelete.delete(Array(s.records[0...2]), in: s.context, save: { _ in throw Boom() }))
        XCTAssertEqual(try fresh(s.context), before)
        XCTAssertEqual(try StoreSnapshot.take(s.context), before, "rolled back")
        XCTAssertTrue(exists(own), "no file deleted when the delete wasn't saved")
    }
}
