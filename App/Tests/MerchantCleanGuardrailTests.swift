import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// MERCH1 "Readable merchant names" guardrails, through the real services: an import with "Clean up
/// names" on writes the cleaned names and importing the same file again adds nothing (the duplicate
/// keys keep the file's text); Clean Names… writes only `merchant` (and `updatedAt`) of the selected
/// rows in one save through `TransactionEditing.applyBatch`, and Undo restores them exactly
/// (`StoreSnapshot`). Required by name in `scripts/verify.sh`.
@MainActor
final class MerchantCleanGuardrailTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "MerchantCleanGuardrailTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        ImportService.defaults = suite
    }

    override func tearDown() {
        ImportService.defaults = .standard
        suite.removePersistentDomain(forName: suiteName)
        container = nil
        super.tearDown()
    }

    private var calendar: Calendar { ImportService.calendar }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
    private var now: Date { day(2026, 10, 16) }

    private static let chaseCard = """
        Transaction Date,Post Date,Description,Category,Type,Amount,Memo
        09/28/2025,09/29/2025,AUTOMATIC PAYMENT - THANK,,Payment,500.00,
        09/20/2025,09/21/2025,WHOLEFDS SJC #10234,Groceries,Sale,-54.20,
        09/18/2025,09/19/2025,AMZN Mktp US*2K3AB1CD0,Shopping,Sale,-23.99,
        09/18/2025,09/19/2025,AMZN Mktp US*9ZZ8YY7X6,Shopping,Sale,-23.99,
        09/12/2025,09/12/2025,SQ *BLUE BOTTLE COFFEE,Food & Drink,Sale,-6.25,
        09/10/2025,09/11/2025,STARBUCKS STORE 123,Food & Drink,Sale,-4.50,coffee

        """

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try context.save()
        return context
    }

    private func session(_ context: ModelContext) throws -> ImportService.Session {
        let f = ImportService.PickedFile(fileName: "Chase1234_Activity20250930.CSV", data: Data(Self.chaseCard.utf8))
        let prepared = ImportService.prepare([f], kinds: [nil], existing: try ImportService.existing(context: context), now: now,
                                             remembered: .init())
        guard case let .transactions(s) = prepared else { XCTFail("\(prepared)"); throw ImportService.Failure.nothingToImport }
        return s
    }

    private func transactions(_ context: ModelContext) throws -> [TransactionRecord] {
        try context.fetch(FetchDescriptor<TransactionRecord>())
    }

    // MARK: Import

    func testImportWithCleaningWritesCleanedNamesAndReimportAddsNothing() throws {
        let context = try makeContext()
        let card = AccountRecord(name: "Sapphire", typeRaw: "creditCard", sortOrder: 5, createdAt: day(2025, 1, 1))
        context.insert(card)
        try context.save()

        let s = try session(context)
        let q = try XCTUnwrap(s.accountQuestions.first)
        var c = s.initialChoices
        c.targets[q.fileAccountId] = .existing(card.id)
        let preview = s.planned(c).plan
        XCTAssertTrue(preview.cleansNames, "on by default for a card download")
        XCTAssertTrue(preview.cleanedNames.contains { $0.original == "AMZN Mktp US*2K3AB1CD0" && $0.cleaned == "Amazon" })
        let firstResult = try ImportService.apply(s, choices: c, context: context, now: now)
        XCTAssertNil(firstResult.namesLine, "cleaned names don't look raw")

        let names = try transactions(context).filter { $0.transactionType == .expense }.map(\.merchant).sorted()
        XCTAssertEqual(names, ["Amazon", "Amazon", "Blue Bottle Coffee", "Starbucks", "Whole Foods"])
        let count = try transactions(context).count
        let afterFirst = try StoreSnapshot.take(context)

        // The same file again — with the switch on, and with it off: nothing to add, nothing written.
        for clean in [true, false] {
            let again = try session(context)
            var c2 = again.initialChoices
            c2.targets[q.fileAccountId] = .existing(card.id)
            c2.cleanNames = clean
            let plan = again.planned(c2).plan
            XCTAssertEqual(plan.transactions.count, 0, "clean \(clean)")
            XCTAssertEqual(plan.alreadyThere.count, 5, "clean \(clean)")
            XCTAssertTrue(plan.alreadyThere.contains { $0.description == "AMZN Mktp US*9ZZ8YY7X6" }, "listed by the file's text")
            XCTAssertThrowsError(try ImportService.apply(again, choices: c2, context: context, now: now.addingTimeInterval(60)))
            XCTAssertEqual(try transactions(context).count, count)
            XCTAssertEqual(try StoreSnapshot.take(context), afterFirst, "clean \(clean): nothing written")
        }

        // Off: the file's text is written as it is.
        let other = try makeContext()
        let card2 = AccountRecord(name: "Sapphire", typeRaw: "creditCard", sortOrder: 5, createdAt: day(2025, 1, 1))
        other.insert(card2)
        try other.save()
        let s3 = try session(other)
        var c3 = s3.initialChoices
        c3.targets[q.fileAccountId] = .existing(card2.id)
        c3.cleanNames = false
        let raw = try ImportService.apply(s3, choices: c3, context: other, now: now)
        XCTAssertTrue(try transactions(other).contains { $0.merchant == "WHOLEFDS SJC #10234" })
        // The one-time calm line: names in this account look like bank text — once per account.
        XCTAssertEqual(raw.namesLine, "Names in Sapphire look like bank text — tidy them in Transactions: Select, then Names.")
        XCTAssertNotNil(suite.data(forKey: ImportService.namesHintKey))
        XCTAssertNil(ImportService.rawNamesHint(inserted: try transactions(other).map { $0.toDomain() }, before: [],
                                                names: [card2.id: "Sapphire"]), "shown once")
    }

    // MARK: Clean Names…

    private struct Seeded {
        let context: ModelContext
        let records: [TransactionRecord]
    }

    private func seeded() throws -> Seeded {
        let context = try makeContext()
        let checking = AccountRecord(name: "Checking", typeRaw: "checking", sortOrder: 10)
        let savings = AccountRecord(name: "Savings", typeRaw: "savings", sortOrder: 11)
        context.insert(checking)
        context.insert(savings)
        let t0 = day(2026, 9, 1)
        let specs: [(String, String)] = [
            ("SQ *BLUE BOTTLE COFFEE", "expense"),
            ("AMZN Mktp US*2K3AB1CD0", "expense"),
            ("ACME CORP PAYROLL 1234567", "income"),
            ("ONLINE TRANSFER TO SAV 1234", "transfer"),
            ("UBER *TRIP", "expense"),          // not selected
            ("Blue Bottle Coffee", "expense"),  // already clean
        ]
        var records: [TransactionRecord] = []
        for (i, s) in specs.enumerated() {
            let r = TransactionRecord(date: t0.addingTimeInterval(Double(i) * 86_400), amount: Decimal(10 + i), typeRaw: s.1,
                                      categoryId: nil, merchant: s.0, accountId: checking.id,
                                      toAccountId: s.1 == "transfer" ? savings.id : nil, notes: "n\(i)", tags: ["t\(i)"],
                                      needsReview: i % 2 == 0, createdAt: t0.addingTimeInterval(Double(i)),
                                      updatedAt: t0.addingTimeInterval(Double(i)))
            context.insert(r)
            records.append(r)
        }
        try context.save()
        return Seeded(context: context, records: records)
    }

    func testCleanNamesWritesOnlyTheMerchantOfTheSelectedRowsInOneSave() throws {
        let s = try seeded()
        let selected = [s.records[0], s.records[1], s.records[2], s.records[3], s.records[5]]
        let proposals = MerchantCleaner.proposals(for: selected.map { $0.toDomain() })
        XCTAssertEqual(proposals.map(\.id), [s.records[0].id, s.records[1].id, s.records[2].id], "no transfer, no clean name")
        // The user unticks the payroll row.
        let kept = proposals.filter { $0.id != s.records[2].id }
        let plan = BulkEdit.plan(.merchants(Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0.to) })),
                                 for: selected.map { $0.toDomain() })
        XCTAssertEqual(plan.rows.count, 2)
        let before = try StoreSnapshot.take(s.context)
        var saves = 0
        let changedAt = now
        try TransactionEditing.applyBatch(plan, records: selected, in: s.context, now: changedAt,
                                          save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        let after = try StoreSnapshot.take(ModelContext(s.context.container))
        for entity in before.keys where entity != "transactions" {
            XCTAssertEqual(after[entity], before[entity], "\(entity) untouched")
        }
        let changed = Set(plan.rows.map { $0.id.uuidString })
        for (id, old) in before["transactions"]! {
            let new = try XCTUnwrap(after["transactions"]?[id])
            if changed.contains(id) {
                for (k, v) in old where k != "merchant" && k != "updatedAt" { XCTAssertEqual(new[k], v, "\(k) untouched") }
                XCTAssertEqual(new["updatedAt"], StoreSnapshot.t(changedAt), "IMP-GR-15")
            } else {
                XCTAssertEqual(new, old, "a row not chosen is byte-identical")
            }
        }
        XCTAssertEqual(s.records[0].merchant, "Blue Bottle Coffee")
        XCTAssertEqual(s.records[1].merchant, "Amazon")
        XCTAssertEqual(s.records[2].merchant, "ACME CORP PAYROLL 1234567", "unticked")
        XCTAssertEqual(s.records[4].merchant, "UBER *TRIP", "not selected")
    }

    func testCleanNamesUndoRestoresExactly() throws {
        let s = try seeded()
        let before = try StoreSnapshot.take(s.context)
        let all = s.records.map { $0.toDomain() }
        let proposals = MerchantCleaner.proposals(for: all)
        let plan = BulkEdit.plan(.merchants(Dictionary(uniqueKeysWithValues: proposals.map { ($0.id, $0.to) })), for: all)
        let undo = try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now)
        XCTAssertNotEqual(try StoreSnapshot.take(s.context), before)
        let result = try TransactionEditing.undoBatch(undo, records: s.records, in: s.context)
        XCTAssertEqual(result.restored, plan.rows.count)
        XCTAssertEqual(result.kept, 0)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container)), before, "every field and updatedAt back")
        // A row renamed by hand since is kept by Undo.
        let undo2 = try TransactionEditing.applyBatch(
            BulkEdit.plan(.merchants(Dictionary(uniqueKeysWithValues: proposals.map { ($0.id, $0.to) })), for: s.records.map { $0.toDomain() }),
            records: s.records, in: s.context, now: now)
        let edited = s.records[0]
        TransactionEditing.saveForm(edited, .init(amount: edited.amount, type: edited.transactionType, categoryId: nil,
                                                  merchant: "My café", accountId: edited.accountId, toAccountId: nil,
                                                  date: edited.date, notes: edited.notes, tags: edited.tags, receipt: nil),
                                    now: now.addingTimeInterval(5))
        try s.context.save()
        let r2 = try TransactionEditing.undoBatch(undo2, records: s.records, in: s.context)
        XCTAssertEqual(r2.kept, 1)
        XCTAssertEqual(edited.merchant, "My café")
    }

    /// A stale plan (a name changed under the user) refuses before writing.
    func testCleanNamesStaleRowWritesNothing() throws {
        let s = try seeded()
        let all = s.records.map { $0.toDomain() }
        let proposals = MerchantCleaner.proposals(for: all)
        let plan = BulkEdit.plan(.merchants(Dictionary(uniqueKeysWithValues: proposals.map { ($0.id, $0.to) })), for: all)
        let r = s.records[1]
        TransactionEditing.saveForm(r, .init(amount: r.amount, type: r.transactionType, categoryId: r.categoryId,
                                             merchant: "Amazon order", accountId: r.accountId, toAccountId: nil, date: r.date,
                                             notes: r.notes, tags: r.tags, receipt: nil), now: now)
        try s.context.save()
        let before = try StoreSnapshot.take(s.context)
        XCTAssertThrowsError(try TransactionEditing.applyBatch(plan, records: s.records, in: s.context, now: now))
        XCTAssertEqual(try StoreSnapshot.take(s.context), before)
    }
}
