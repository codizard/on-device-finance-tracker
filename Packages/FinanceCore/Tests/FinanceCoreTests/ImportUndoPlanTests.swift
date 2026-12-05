import XCTest
@testable import FinanceCore

/// IMP-30 (a)–(d), IMP-GR-5: undo removes exactly the import, refuses when it can't tell.
final class ImportUndoPlanTests: XCTestCase {
    let importTime = Date(timeIntervalSinceReferenceDate: 800_000_000.123)
    let checking = UUID()

    struct Fixture {
        var record: ImportUndoRecord
        var store: ImportUndoStore
        var card: ImportAccountSnapshot
        var category: ImportCategorySnapshot
        var rows: [ImportUndoStore.Row]
    }

    func row(_ account: UUID, to: UUID? = nil, category: UUID? = nil, created: Date? = nil, updated: Date? = nil,
             sample: Bool = false, rule: UUID? = nil) -> ImportUndoStore.Row {
        ImportUndoStore.Row(id: UUID(), accountId: account, toAccountId: to, categoryId: category, isSample: sample,
                            recurringRuleId: rule, createdAt: created ?? importTime, updatedAt: updated ?? created ?? importTime)
    }

    /// An import of 3 rows: two on a card it created (one in a category it created), one on the user's checking,
    /// plus a Keep today's balance change on checking (1000 → -2200).
    func fixture() -> Fixture {
        let card = ImportAccountSnapshot(id: UUID(), name: "Chase Sapphire", typeRaw: "creditCard", openingBalance: -625.88,
                                         isArchived: false, sortOrder: 3, isSample: false, createdAt: importTime,
                                         ownerRaw: "me", investmentKindRaw: "", positionsImportKey: "")
        let category = ImportCategorySnapshot(id: UUID(), name: "Coffee Shops", parentId: nil, symbolName: "tag",
                                              colorHex: "#8E8E93", isArchived: false, sortOrder: 9)
        let rows = [row(card.id, category: category.id), row(card.id), row(checking)]
        let checkingNow = ImportAccountSnapshot(id: checking, name: "Checking", typeRaw: "checking", openingBalance: -2200,
                                                isArchived: false, sortOrder: 0, isSample: false,
                                                createdAt: Date(timeIntervalSinceReferenceDate: 1), ownerRaw: "me",
                                                investmentKindRaw: "", positionsImportKey: "")
        let record = ImportUndoRecord(importTime: importTime, fileNames: ["transactions.csv"], formatIds: ["mint"], insertedCount: 3,
                                      accountIds: [card.id, checking], createdAccounts: [card], createdCategories: [category],
                                      openingBalances: [ImportOpeningBalanceSnapshot(accountId: checking, accountName: "Checking",
                                                                                     previous: 1000, set: -2200,
                                                                                     cutoff: Date(timeIntervalSinceReferenceDate: 790_000_000))],
                                      firstDay: "2025-09-02", lastDay: "2025-09-15")
        // The user's own rows: one typed by hand in the same second (another millisecond), one recurring.
        let typed = row(checking, created: importTime.addingTimeInterval(0.4))
        let recurring = row(checking, created: importTime.addingTimeInterval(-0.2), rule: UUID())
        let store = ImportUndoStore(transactions: rows + [typed, recurring], accounts: [card, checkingNow], categories: [category],
                                    otherAccountReferences: [], otherCategoryReferences: [])
        return Fixture(record: record, store: store, card: card, category: category, rows: rows)
    }

    func testUnchangedImportGoesBackExactly() throws {
        let f = fixture()
        let d = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(d.deleteTransactionIds, Set(f.rows.map(\.id)), "only the import's rows; the typed and recurring rows stay")
        XCTAssertEqual(d.deleteAccountIds, [f.card.id])
        XCTAssertEqual(d.deleteCategoryIds, [f.category.id])
        XCTAssertEqual(d.restoreOpeningBalances, [checking: 1000])
        XCTAssertEqual(d.keptChangedCount, 0)
        XCTAssertEqual(d.message, "Removed 3 imported transactions.")
    }

    /// (b) A row edited or marked reviewed after the import (`updatedAt` moved) is kept — and keeps its account
    /// and category (c).
    func testChangedRowsAreKeptWithWhatTheyUse() throws {
        var f = fixture()
        f.store.transactions[0].updatedAt = importTime.addingTimeInterval(60)
        let d = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(d.deleteTransactionIds, Set(f.rows.dropFirst().map(\.id)))
        XCTAssertEqual(d.keptChangedCount, 1)
        XCTAssertEqual(d.deleteAccountIds, [], "the kept row still uses the created card")
        XCTAssertEqual(d.deleteCategoryIds, [])
        XCTAssertEqual(d.keptAccountNames, ["Chase Sapphire"])
        XCTAssertTrue(d.message.hasPrefix("Removed 2 imported transactions. Kept 1 you changed or marked reviewed after importing."))
    }

    /// (c) A created account kept when something else uses it (a user row, a transfer's to-account, a rule,
    /// a value, a holding) or when it was changed (renamed); a category kept when a rule / budget / child uses it.
    func testCreatedRecordsKeptWhenUsedOrChanged() throws {
        var f = fixture()
        f.store.transactions.append(row(checking, to: f.card.id, created: importTime.addingTimeInterval(5)))
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.deleteAccountIds, [], "a transfer's toAccountId keeps it")

        f = fixture()
        f.store.otherAccountReferences = [f.card.id]
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.deleteAccountIds, [], "a rule / value / holding keeps it")

        f = fixture()
        f.store.accounts[0].name = "My card"
        let renamed = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(renamed.deleteAccountIds, [])
        XCTAssertEqual(renamed.keptAccountNames, ["My card"])

        f = fixture()
        f.store.otherCategoryReferences = [f.category.id]
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.deleteCategoryIds, [], "a rule / budget keeps it")

        f = fixture()
        f.store.categories.append(ImportCategorySnapshot(id: UUID(), name: "Espresso", parentId: f.category.id, symbolName: "tag",
                                                         colorHex: "#8E8E93", isArchived: false, sortOrder: 0))
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.deleteCategoryIds, [], "a child the user made keeps it")

        // A created parent + created child: both go (children first).
        f = fixture()
        let child = ImportCategorySnapshot(id: UUID(), name: "Beans", parentId: f.category.id, symbolName: "tag",
                                           colorHex: "#8E8E93", isArchived: false, sortOrder: 0)
        f.record.createdCategories.append(child)
        f.store.categories.append(child)
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.deleteCategoryIds, [f.category.id, child.id])
    }

    /// A3 (Guardrails review, ACC-19): a created account whose bank name the user set after the import
    /// is CHANGED — Undo keeps it (and says so). Negative control in the same test: the same account
    /// with no institution, as the import wrote it, goes. A record written before A3 (no
    /// `institution` key) reads as "" and follows the same rule.
    func testCreatedAccountWhoseInstitutionWasSetIsKept() throws {
        var f = fixture()
        f.store.accounts[0].institution = "Chase"
        let kept = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(kept.deleteAccountIds, [], "the bank name was typed after the import: kept")
        XCTAssertEqual(kept.keptAccountNames, ["Chase Sapphire"])
        XCTAssertEqual(kept.deleteTransactionIds, Set(f.rows.map(\.id)), "its unchanged rows still go")

        let control = fixture()
        let unchanged = try XCTUnwrap(ImportUndoPlan.make(record: control.record, store: control.store))
        XCTAssertEqual(unchanged.deleteAccountIds.count, 1, "control: the untouched created account goes")

        f = fixture()
        let old = try XCTUnwrap(JSONEncoder().encode(f.record.createdAccounts[0]))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        object["institution"] = nil
        let decoded = try JSONDecoder().decode(ImportAccountSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded, f.card, "a pre-A3 snapshot reads with institution \"\"")
        f.store.accounts[0].institution = "Chase"
        f.record.createdAccounts = [decoded]
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.deleteAccountIds, [])
    }

    /// (d) The opening balance goes back only if it still is the value the import set.
    func testOpeningBalanceRestoredOnlyIfUnchanged() throws {
        var f = fixture()
        f.store.accounts[1].openingBalance = "-2100"
        let d = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(d.restoreOpeningBalances, [:])
        XCTAssertEqual(d.keptOpeningBalanceNames, ["Checking"])
        XCTAssertTrue(d.message.contains("Kept Checking's starting balance: you changed it after importing."))
        // REAL storage noise below a cent is not a change.
        f.store.accounts[1].openingBalance = "-2200.0000000001"
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.restoreOpeningBalances, [checking: 1000])
    }

    /// (a) Refuse and write nothing: more rows than recorded, or one fails the field check.
    func testRefusesWhenRowsCantBeToldApart() {
        var f = fixture()
        f.store.transactions.append(row(checking))                       // a 4th row with the import's exact time
        XCTAssertNil(ImportUndoPlan.make(record: f.record, store: f.store))
        f = fixture()
        f.store.transactions[2].isSample = true
        XCTAssertNil(ImportUndoPlan.make(record: f.record, store: f.store), "a sample row")
        f = fixture()
        f.store.transactions[2].recurringRuleId = UUID()
        XCTAssertNil(ImportUndoPlan.make(record: f.record, store: f.store), "a row from a rule")
        f = fixture()
        f.store.transactions[2].updatedAt = importTime.addingTimeInterval(-1)
        XCTAssertNil(ImportUndoPlan.make(record: f.record, store: f.store), "updatedAt before createdAt")
        f = fixture()
        f.store.transactions.append(row(UUID()))                         // same time, an account outside the set
        XCTAssertNil(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(ImportUndoPlan.refusedMessage, "Undo isn't safe any more: some imported rows were moved or changed, "
                       + "so they can't be told apart from others. Nothing was removed.")
    }

    /// After a restore of a backup taken after the import, or when the rows are gone: nothing to remove.
    func testNothingLeftRemovesNothing() throws {
        var f = fixture()
        f.store.transactions = []
        f.store.accounts = []
        f.store.categories = []
        let d = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(d.deleteTransactionIds, [])
        XCTAssertEqual(d.deleteAccountIds, [])
        XCTAssertEqual(d.restoreOpeningBalances, [:])
    }

    /// IMP-GR-7: an unreadable or other-version record is ignored.
    func testUnreadableRecordIsIgnored() {
        XCTAssertNil(ImportUndoRecord.decode(Data("{".utf8)))
        XCTAssertNil(ImportUndoRecord.decode(nil))
        var r = fixture().record
        r.version = 2
        XCTAssertNil(ImportUndoRecord.decode(r.encoded()))
        let written = fixture().record
        XCTAssertEqual(ImportUndoRecord.decode(written.encoded()), written)
    }

    func testCountText() {
        XCTAssertEqual(ImportText.count(3402), "3,402")
        XCTAssertEqual(ImportText.count(1_234_567), "1,234,567")
        XCTAssertEqual(ImportText.count(12), "12")
        XCTAssertEqual(ImportText.plural(1, "transaction"), "1 transaction")
        XCTAssertEqual(ImportText.plural(3402, "transaction"), "3,402 transactions")
    }

    /// Blocking 3: Keep today's balance moved checking's opening balance by the imported rows from
    /// before its start. If undo KEEPS one of them (changed by the user), restoring the old opening
    /// balance would move today's balance by that row: undo restores previous − its signed amount.
    func testPartialUndoKeepsTodaysBalance() throws {
        var f = fixture()
        let cutoff = Date(timeIntervalSinceReferenceDate: 790_000_000)
        // The import added on checking: +3200 (kept, edited), −500 (deleted) — both before the cutoff —
        // and −20 after it (deleted). Opening 1000 → 1000 − 2700 = −1700.
        let pay = ImportUndoStore.Row(id: UUID(), accountId: checking, toAccountId: nil, categoryId: nil, isSample: false,
                                      recurringRuleId: nil, createdAt: importTime, updatedAt: importTime.addingTimeInterval(60),
                                      date: cutoff.addingTimeInterval(-86_400 * 30), amount: 3200, type: .income)
        let out = ImportUndoStore.Row(id: UUID(), accountId: checking, toAccountId: f.card.id, categoryId: nil, isSample: false,
                                      recurringRuleId: nil, createdAt: importTime, updatedAt: importTime,
                                      date: cutoff.addingTimeInterval(-86_400 * 20), amount: 500, type: .transfer)
        let late = ImportUndoStore.Row(id: UUID(), accountId: checking, toAccountId: nil, categoryId: nil, isSample: false,
                                       recurringRuleId: nil, createdAt: importTime, updatedAt: importTime,
                                       date: cutoff.addingTimeInterval(86_400), amount: 20, type: .expense)
        f.record.insertedCount = 3
        f.record.openingBalances = [ImportOpeningBalanceSnapshot(accountId: checking, accountName: "Checking", previous: 1000,
                                                                 set: -1700, cutoff: cutoff)]
        // A kept (changed) imported row AFTER the cutoff: it never moved the opening balance, so the
        // restore leaves it out.
        let keptLate = ImportUndoStore.Row(id: UUID(), accountId: checking, toAccountId: nil, categoryId: nil, isSample: false,
                                           recurringRuleId: nil, createdAt: importTime, updatedAt: importTime.addingTimeInterval(90),
                                           date: cutoff.addingTimeInterval(86_400 * 2), amount: 40, type: .expense)
        f.record.insertedCount = 4
        f.store.transactions = [pay, out, late, keptLate]
        f.store.accounts[1].openingBalance = "-1700"
        let d = try XCTUnwrap(ImportUndoPlan.make(record: f.record, store: f.store))
        XCTAssertEqual(d.deleteTransactionIds, [out.id, late.id])
        XCTAssertEqual(d.restoreOpeningBalances, [checking: -2200], "1000 − 3200: the kept paycheck counts, the kept later row doesn't")
        // Before the import checking was 1000. After undo: −2200 + the kept 3200 = 1000 — unchanged.
        XCTAssertEqual(Decimal(-2200) + 3200, 1000)
        // Nothing kept → the previous value exactly.
        f.store.transactions = [pay, out, late, keptLate].map { var r = $0; r.updatedAt = importTime; return r }
        XCTAssertEqual(ImportUndoPlan.make(record: f.record, store: f.store)?.restoreOpeningBalances, [checking: 1000])
    }

    /// (a) The account-set filter: one imported row deleted by the user and a row with the import's
    /// exact time on an account outside the set (count still fits) → refuse.
    func testSameTimeRowOutsideTheAccountSetRefuses() {
        var f = fixture()
        f.store.transactions.removeFirst()                 // the user deleted one imported row
        f.store.transactions.append(row(UUID()))           // same time, another account
        XCTAssertNil(ImportUndoPlan.make(record: f.record, store: f.store))
        // Control: without the stray row, undo goes ahead.
        f.store.transactions.removeLast()
        XCTAssertNotNil(ImportUndoPlan.make(record: f.record, store: f.store))
    }

}
