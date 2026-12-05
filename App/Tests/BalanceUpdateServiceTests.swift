import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Accounts & net worth A2 data safety (docs/requirements/ACCOUNTS_NET_WORTH.md §10): a balance update
/// is ONE `ValuationRecord` (source "balance") written through `ValuationService`, in one save, and
/// nothing else — no transaction, no opening balance, no other account (ACC-GR-3, -4); one point per
/// account per day PER FAMILY (ACC-GR-16); deleted only by id (ACC-GR-5); negative values exact on disk
/// and in backups (ACC-GR-6); a type change keeps and re-uses both families (ACC-14, ACC-GR-7).
/// Required by name in `scripts/verify.sh`. Fixed dates only (never "today").
@MainActor
final class BalanceUpdateServiceTests: XCTestCase {
    private var containers: [ModelContainer] = []
    private let calendar = DashboardSnapshot.calendar

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        containers.append(container)
        return container.mainContext
    }

    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }
    private var now: Date { day(2026, 10, 24, 15) }

    private func points(_ context: ModelContext) throws -> [ValuationRecord] {
        try context.fetch(FetchDescriptor<ValuationRecord>())
    }

    private struct Store {
        var context: ModelContext
        var checking: AccountRecord
        var card: AccountRecord
        var savings: AccountRecord
        var brokerage: AccountRecord
    }

    /// Every record type: seeded categories and settings, sample data (accounts, transactions, rules,
    /// budgets, values, holdings), and the user's own checking (opening $1,000, a purchase), card,
    /// savings and brokerage (a value).
    private func store() throws -> Store {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: day(2026, 9, 15))
        let checking = AccountRecord(name: "My Checking", typeRaw: "checking", openingBalance: 1000, sortOrder: 20,
                                     createdAt: day(2026, 1, 1))
        let card = AccountRecord(name: "My Card", typeRaw: "creditCard", sortOrder: 21, createdAt: day(2026, 1, 1))
        let savings = AccountRecord(name: "My Savings", typeRaw: "savings", openingBalance: 50, sortOrder: 22,
                                    createdAt: day(2026, 1, 1))
        let brokerage = AccountRecord(name: "My Brokerage", typeRaw: "investment", sortOrder: 23, createdAt: day(2026, 1, 1),
                                      investmentKindRaw: "brokerage")
        for a in [checking, card, savings, brokerage] { context.insert(a) }
        context.insert(TransactionRecord(date: day(2026, 10, 5), amount: 400, typeRaw: "expense", merchant: "Rent part",
                                         accountId: checking.id, createdAt: day(2026, 10, 5), updatedAt: day(2026, 10, 5)))
        context.insert(ValuationRecord(accountId: brokerage.id, date: day(2026, 10, 1), value: 5000,
                                       createdAt: day(2026, 10, 1), updatedAt: day(2026, 10, 1)))
        try context.save()
        return Store(context: context, checking: checking, card: card, savings: savings, brokerage: brokerage)
    }

    private func balance(_ account: AccountRecord, _ context: ModelContext) throws -> Decimal {
        Balances.balance(of: account.toDomain(), transactions: try context.fetch(FetchDescriptor<TransactionRecord>()).toDomain(),
                         valuations: try points(context).toDomain(), calendar: calendar)
    }

    // MARK: - ACC-GR-3 / ACC-GR-4

    /// A Save of the Update Balances sheet writes exactly one balance update per filled row, in ONE
    /// save, through `ValuationService.record` — every other record of every type (transactions,
    /// opening balances, other accounts, values, holdings, rules, budgets, settings) stays field for
    /// field. The card's "What you owe" 803.10 is stored −803.10. A failed save writes nothing (rolled
    /// back), and an invalid batch (an account that is gone, a future day) writes nothing at all.
    func testBalanceUpdateSaveWritesOnlyItsPointsInOneSave() throws {
        let s = try store()
        let before = try StoreSnapshot.take(s.context)
        var saves = 0
        try ValuationService.record([.init(accountId: s.checking.id, value: 558),
                                     .init(accountId: s.card.id,
                                           value: BalanceUpdate.storedBalance(typed: dec("803.10"), type: .creditCard))],
                                    day: day(2026, 10, 22), context: s.context, calendar: calendar, now: now,
                                    save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1, "one save for the batch")
        let after = try StoreSnapshot.take(ModelContext(s.context.container))
        for (entity, rows) in before where entity != "valuations" {
            XCTAssertEqual(after[entity], rows, "\(entity): untouched (no transaction, no opening balance)")
        }
        let added = (after["valuations"] ?? [:]).filter { before["valuations"]?[$0.key] == nil }
        XCTAssertEqual(added.count, 2)
        XCTAssertEqual(Set(added.values.map { $0["sourceRaw"] }), [StoreSnapshot.t("balance")])
        XCTAssertEqual(Set(added.values.map { $0["value"] }), [StoreSnapshot.t(dec("558")), StoreSnapshot.t(dec("-803.10"))])
        for (id, row) in before["valuations"] ?? [:] { XCTAssertEqual(after["valuations"]?[id], row, "other points untouched") }
        XCTAssertEqual(try balance(s.checking, s.context), 558)
        XCTAssertEqual(try balance(s.card, s.context), dec("-803.10"))

        // A failed save: nothing written, the context rolled back.
        let saved = try StoreSnapshot.take(ModelContext(s.context.container))
        struct Boom: Error {}
        XCTAssertThrowsError(try ValuationService.record([.init(accountId: s.savings.id, value: 75)], day: day(2026, 10, 22),
                                                         context: s.context, calendar: calendar, now: now,
                                                         save: { _ in throw Boom() }))
        XCTAssertFalse(s.context.hasChanges)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container)), saved)
        XCTAssertEqual(try StoreSnapshot.take(s.context), saved, "rolled back")
        // All or nothing: one row for an account that is gone, or a future day, writes no row.
        XCTAssertThrowsError(try ValuationService.record([.init(accountId: s.savings.id, value: 75), .init(accountId: UUID(), value: 1)],
                                                         day: day(2026, 10, 22), context: s.context, calendar: calendar, now: now))
        XCTAssertThrowsError(try ValuationService.record([.init(accountId: s.savings.id, value: 75)], day: day(2026, 10, 25),
                                                         context: s.context, calendar: calendar, now: now))
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container)), saved)
        // A value can't be negative; a balance can (an overdraft).
        XCTAssertThrowsError(try ValuationService.record([.init(accountId: s.brokerage.id, value: -1)], day: day(2026, 10, 22),
                                                         context: s.context, calendar: calendar, now: now))
        try ValuationService.record([.init(accountId: s.savings.id, value: dec("-12.34"))], day: day(2026, 10, 22),
                                    context: s.context, calendar: calendar, now: now)
        XCTAssertEqual(try balance(s.savings, s.context), dec("-12.34"))
    }

    // MARK: - ACC-GR-16

    /// One point per account per day PER FAMILY (Guardrails B1, E8): an account whose type changed has
    /// a value and a balance update on the same day. Writing (record), editing and an import's staging
    /// of one family leave the other family's point byte-identical; a day clash is only within a family;
    /// an import can never write or change a balance update.
    func testBothFamiliesSameDayEachWriteLeavesTheOtherByteIdentical() throws {
        let s = try store()
        let d = day(2026, 10, 1)
        let value = try XCTUnwrap(try points(s.context).first { $0.accountId == s.brokerage.id })
        let valueRow = { try StoreSnapshot.take(ModelContext(s.context.container))["valuations"]?[value.id.uuidString] }
        let valueBefore = try valueRow()
        // The brokerage becomes checking: its value stays, unused; a balance update of that day is a new point.
        try AccountEditing.update(s.brokerage, with: form(s.brokerage, type: .checking), context: s.context)
        try ValuationService.record([.init(accountId: s.brokerage.id, value: dec("-50"))], day: d, context: s.context,
                                    calendar: calendar, now: now)
        let update = try XCTUnwrap(try points(s.context).first { $0.accountId == s.brokerage.id && $0.sourceRaw == "balance" })
        XCTAssertEqual(try valueRow(), valueBefore, "the value is byte-identical")
        XCTAssertEqual(try balance(s.brokerage, s.context), -50)
        let updateRow = { try StoreSnapshot.take(ModelContext(s.context.container))["valuations"]?[update.id.uuidString] }
        // A second balance update that day replaces only the update, in place.
        try ValuationService.record([.init(accountId: s.brokerage.id, value: dec("-60"))], day: d, context: s.context,
                                    calendar: calendar, now: now.addingTimeInterval(60))
        XCTAssertEqual(try points(s.context).filter { $0.accountId == s.brokerage.id }.count, 2)
        XCTAssertEqual(update.value, -60)
        XCTAssertEqual(try valueRow(), valueBefore)
        let updateBefore = try updateRow()
        // Back to investment: a value of that day updates only the value.
        try AccountEditing.update(s.brokerage, with: form(s.brokerage, type: .investment), context: s.context)
        try ValuationService.record([.init(accountId: s.brokerage.id, value: 5100)], day: d, context: s.context,
                                    calendar: calendar, now: now.addingTimeInterval(120))
        XCTAssertEqual(value.value, 5100)
        XCTAssertEqual(try updateRow(), updateBefore, "the balance update is byte-identical")
        XCTAssertEqual(try balance(s.brokerage, s.context), 5100)
        // Edit: a day clash only within the family; a balance update may be negative, a value not.
        try ValuationService.record([.init(accountId: s.brokerage.id, value: 5200)], day: day(2026, 10, 2), context: s.context,
                                    calendar: calendar, now: now)
        let second = try XCTUnwrap(try points(s.context).first { $0.accountId == s.brokerage.id && $0.value == 5200 })
        XCTAssertFalse(try ValuationService.edit(id: second.id, value: 5200, day: d, note: "", context: s.context,
                                                 calendar: calendar, now: now), "another VALUE that day: refused")
        XCTAssertTrue(try ValuationService.edit(id: update.id, value: dec("-70.555"), day: day(2026, 10, 2), note: "moved",
                                                context: s.context, calendar: calendar, now: now),
                      "the value of Oct 2 is no clash for a balance update")
        XCTAssertEqual(update.value, dec("-70.56"))
        XCTAssertEqual(update.sourceRaw, "balance", "the family stays")
        XCTAssertThrowsError(try ValuationService.edit(id: second.id, value: -1, day: day(2026, 10, 2), note: "",
                                                       context: s.context, calendar: calendar, now: now))
        // Imports stage values only: a value insert next to a same-day balance update is no clash and
        // leaves it alone; a balance-family insert or an update of a balance update is refused.
        let staged = try StoreSnapshot.take(ModelContext(s.context.container))
        XCTAssertThrowsError(try ValuationService.stageImported(
            inserts: [Valuation(accountId: s.checking.id, date: day(2026, 10, 3), value: 1, sourceRaw: Valuation.balanceSource)],
            updates: [], context: s.context, calendar: calendar))
        var forged = update.toDomain()
        forged.sourceRaw = Valuation.valuesFileSource
        forged.value = 1
        XCTAssertThrowsError(try ValuationService.stageImported(inserts: [], updates: [forged], context: s.context, calendar: calendar))
        XCTAssertFalse(s.context.hasChanges)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container)), staged)
        // Oct 4 has only a balance update (left from a type change): a value insert of that day is no
        // clash and leaves the update as it is.
        let lone = ValuationRecord(accountId: s.brokerage.id, date: day(2026, 10, 4), value: -5, sourceRaw: Valuation.balanceSource,
                                   createdAt: now, updatedAt: now)
        s.context.insert(lone)
        try s.context.save()
        let loneBefore = try StoreSnapshot.take(s.context)["valuations"]?[lone.id.uuidString]
        try ValuationService.stageImported(
            inserts: [Valuation(accountId: s.brokerage.id, date: day(2026, 10, 4), value: 1, sourceRaw: Valuation.valuesFileSource)],
            updates: [], context: s.context, calendar: calendar)
        try s.context.save()
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container))["valuations"]?[lone.id.uuidString], loneBefore)
        // …while a second value insert of a day that has a value is stale (one value per day).
        XCTAssertThrowsError(try ValuationService.stageImported(
            inserts: [Valuation(accountId: s.brokerage.id, date: day(2026, 10, 4), value: 2, sourceRaw: Valuation.valuesFileSource)],
            updates: [], context: s.context, calendar: calendar))
    }

    private func form(_ a: AccountRecord, type: AccountType) -> AccountEditing.Form {
        AccountEditing.Form(name: a.name, type: type, openingBalance: a.openingBalance, isArchived: a.isArchived, owner: a.owner,
                            pickedKind: nil, currentValue: nil, valueDay: day(2026, 10, 12))
    }

    // MARK: - ACC-GR-5

    /// Balance updates are deleted only as values are: by id, exactly one, with one confirmation in
    /// the UI. The account then uses the update before it, and without one the old formula (E6).
    func testBalanceUpdateDeleteRemovesExactlyOne() throws {
        let s = try store()
        try ValuationService.record([.init(accountId: s.checking.id, value: 700)], day: day(2026, 10, 10), context: s.context,
                                    calendar: calendar, now: now)
        try ValuationService.record([.init(accountId: s.checking.id, value: 558), .init(accountId: s.card.id, value: -10)],
                                    day: day(2026, 10, 22), context: s.context, calendar: calendar, now: now)
        let before = try StoreSnapshot.take(s.context)["valuations"] ?? [:]
        let latest = try XCTUnwrap(try points(s.context).first { $0.accountId == s.checking.id && $0.value == 558 })
        XCTAssertTrue(try ValuationService.delete(id: latest.id, context: s.context))
        var expected = before
        expected[latest.id.uuidString] = nil
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container))["valuations"], expected, "exactly that one")
        XCTAssertEqual(try balance(s.checking, s.context), 700, "the update before it")
        let earlier = try XCTUnwrap(try points(s.context).first { $0.accountId == s.checking.id && $0.value == 700 })
        XCTAssertTrue(try ValuationService.delete(id: earlier.id, context: s.context))
        XCTAssertEqual(try balance(s.checking, s.context), 600, "no update: opening + transactions, exactly")
        XCTAssertFalse(try ValuationService.delete(id: UUID(), context: s.context))
        XCTAssertEqual(try points(s.context).count, before.count - 2)
    }

    // MARK: - ACC-GR-6

    /// Negative balance updates (−1,203.10; −999,999,999,999.99) round-trip exactly through an
    /// on-disk store (SQLite REAL) and through backup v4 → restore; values still refuse negatives.
    func testNegativeBalanceUpdatesExactThroughOnDiskStoreAndBackup() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("balance-\(UUID().uuidString).store")
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let amounts = ["-1203.10", "-999999999999.99", "25", "-0.01"]
        var accountIds: [UUID] = []
        do {
            let container = try PersistenceController.openUncheckedForTests(storeURL: url)
            let context = ModelContext(container)
            for (i, _) in amounts.enumerated() {
                let a = AccountRecord(name: "Card \(i)", typeRaw: "creditCard", sortOrder: i)
                context.insert(a)
                accountIds.append(a.id)
            }
            try context.save()
            for (i, text) in amounts.enumerated() {
                try ValuationService.record([.init(accountId: accountIds[i], value: dec(text))], day: day(2026, 10, 20),
                                            context: context, calendar: calendar, now: now)
            }
        }
        let container = try PersistenceController.openUncheckedForTests(storeURL: url)
        let reopened = ModelContext(container)
        let read = try reopened.fetch(FetchDescriptor<ValuationRecord>())
        XCTAssertEqual(Set(read.map(\.value)), Set(amounts.map(dec)), "exact on disk")
        XCTAssertTrue(read.allSatisfy { $0.sourceRaw == "balance" })
        // Backup (v5 since A3) → restore into another store: every value exact, the source kept.
        let decoded = try BackupCodec.decode(try BackupCodec.encode(try BackupService.makeDocument(context: reopened)))
        XCTAssertEqual(decoded.schemaVersion, BackupDocument.currentSchemaVersion)
        let target = try makeContext()
        try BackupService.restore(BackupService.BackupPackage(document: decoded, receipts: [:], missingReceipts: []), context: target)
        defer { try? BackupService.replaceReceipts(with: [:]) }
        let restored = try points(target)
        XCTAssertEqual(Set(restored.map(\.value)), Set(amounts.map(dec)))
        XCTAssertEqual(Set(restored.map(\.sourceRaw)), ["balance"])
        XCTAssertEqual(Set(restored.map(\.id)), Set(read.map(\.id)))
    }

    // MARK: - ACC-14 / ACC-GR-7

    /// A type change across the investment boundary deletes and rewrites nothing; the editor footer
    /// counts the other family's points; changing back restores the balance exactly.
    func testTypeChangeKeepsBothFamiliesAndCountsThem() throws {
        let s = try store()
        try ValuationService.record([.init(accountId: s.checking.id, value: 700)], day: day(2026, 10, 10), context: s.context,
                                    calendar: calendar, now: now)
        try ValuationService.record([.init(accountId: s.checking.id, value: 558)], day: day(2026, 10, 22), context: s.context,
                                    calendar: calendar, now: now)
        let pointsBefore = try StoreSnapshot.take(s.context)["valuations"]
        let anchored = try balance(s.checking, s.context)
        XCTAssertEqual(anchored, 558)
        let all = { try self.points(s.context).toDomain() }
        XCTAssertNil(AccountEditing.keptButUnusedText(accountId: s.checking.id, type: .checking, valuations: try all()))
        XCTAssertEqual(AccountEditing.keptButUnusedText(accountId: s.checking.id, type: .investment, valuations: try all()),
                       "2 balance updates are kept but not used while the type is Investment.",
                       "the footer while the picker shows Investment, before Save")
        try AccountEditing.update(s.checking, with: form(s.checking, type: .investment), context: s.context)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container))["valuations"], pointsBefore, "nothing deleted or rewritten")
        XCTAssertEqual(try balance(s.checking, s.context), 600, "an investment without values: opening + transactions")
        XCTAssertEqual(s.checking.openingBalance, 1000)
        try AccountEditing.update(s.checking, with: form(s.checking, type: .checking), context: s.context)
        XCTAssertEqual(try balance(s.checking, s.context), anchored, "back: the updates again, exactly")
        // The other direction: an investment with a value, shown as checking.
        XCTAssertEqual(AccountEditing.keptButUnusedText(accountId: s.brokerage.id, type: .savings, valuations: try all()),
                       "1 value is kept but not used while the type isn't Investment.")
        XCTAssertNil(AccountEditing.keptButUnusedText(accountId: s.brokerage.id, type: .investment, valuations: try all()))
    }

    // MARK: - ACC-GR-8

    /// The launch path writes no point: seeding again and the recurring processor never create a
    /// balance update (no automatic snapshots).
    func testLaunchPathWritesNoPoint() throws {
        let s = try store()
        try ValuationService.record([.init(accountId: s.checking.id, value: 558)], day: day(2026, 10, 22), context: s.context,
                                    calendar: calendar, now: now)
        let before = try StoreSnapshot.take(s.context)["valuations"]
        DefaultDataSeeder.seedIfNeeded(in: s.context)
        RecurringProcessor.run(context: s.context, now: now)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(s.context.container))["valuations"], before)
    }
}
