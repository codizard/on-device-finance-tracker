import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Portfolio P1 data safety (docs/requirements/PORTFOLIO.md §8): values are written one per
/// account per day, deleted only by id, backed up and restored field for field, kept on account
/// edits, and sample-scoped like every other record.
@MainActor
final class PortfolioServiceTests: XCTestCase {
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

    private func investment(_ context: ModelContext, _ name: String = "401(k)", kind: String = "retirement401k") -> AccountRecord {
        let record = AccountRecord(name: name, typeRaw: AccountType.investment.rawValue, investmentKindRaw: kind)
        context.insert(record)
        try? context.save()
        return record
    }

    private func values(_ context: ModelContext) throws -> [ValuationRecord] {
        try context.fetch(FetchDescriptor<ValuationRecord>())
    }

    func testRecordUpsertsOnePerDayAndRounds() throws {
        let context = try makeContext()
        let a = investment(context)
        let now = day(2026, 10, 12, 15)
        try ValuationService.record([.init(accountId: a.id, value: dec("98400.004"))], day: day(2026, 10, 1),
                                    context: context, calendar: calendar, now: now)
        let first = try XCTUnwrap(try values(context).first)
        XCTAssertEqual(first.value, dec("98400"))
        try ValuationService.record([.init(accountId: a.id, value: dec("98500.5"))], day: day(2026, 10, 1, 20),
                                    context: context, calendar: calendar, now: now.addingTimeInterval(60))
        let all = try values(context)
        XCTAssertEqual(all.count, 1, "same day updates in place")
        XCTAssertEqual(all[0].id, first.id)
        XCTAssertEqual(all[0].value, dec("98500.5"))
        try ValuationService.record([.init(accountId: a.id, value: 1)], day: day(2026, 10, 2), context: context,
                                    calendar: calendar, now: now)
        XCTAssertEqual(try values(context).count, 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TransactionRecord>()), 0, "no adjustment transactions")
        // Two entries for one account in one batch: one value (the last).
        try ValuationService.record([.init(accountId: a.id, value: 1), .init(accountId: a.id, value: 2)], day: day(2026, 10, 3),
                                    context: context, calendar: calendar, now: now)
        XCTAssertEqual(try values(context).filter { calendar.isDate($0.date, inSameDayAs: self.day(2026, 10, 3)) }.map(\.value), [2])
    }

    func testRecordRefusesNegativeAndFutureWritingNothing() throws {
        let context = try makeContext()
        let a = investment(context)
        let b = investment(context, "Roth", kind: "rothIRA")
        let now = day(2026, 10, 12)
        XCTAssertThrowsError(try ValuationService.record([.init(accountId: a.id, value: 5), .init(accountId: b.id, value: -1)],
                                                         day: now, context: context, calendar: calendar, now: now))
        XCTAssertThrowsError(try ValuationService.record([.init(accountId: a.id, value: 5)], day: day(2026, 10, 13),
                                                         context: context, calendar: calendar, now: now))
        XCTAssertEqual(try values(context).count, 0)
    }

    func testDeleteRemovesExactlyOneById() throws {
        let context = try makeContext()
        let a = investment(context)
        let b = investment(context, "HSA", kind: "hsa")
        let now = day(2026, 10, 12)
        try ValuationService.record([.init(accountId: a.id, value: 10), .init(accountId: b.id, value: 20)],
                                    day: now, context: context, calendar: calendar, now: now)
        try ValuationService.record([.init(accountId: a.id, value: 11)], day: day(2026, 10, 1), context: context,
                                    calendar: calendar, now: now)
        let target = try XCTUnwrap(try values(context).first { $0.accountId == a.id && $0.value == 10 })
        XCTAssertTrue(try ValuationService.delete(id: target.id, context: context))
        // Exactly that one: the same account's other value and the other account's stay.
        XCTAssertEqual(Set(try values(context).map(\.value)), [11, 20])
        XCTAssertFalse(try ValuationService.delete(id: UUID(), context: context), "unknown id: no-op")
        XCTAssertEqual(try values(context).count, 2)
        // Also from a fresh context (what is saved).
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<ValuationRecord>()), 2)
    }

    func testEditRefusesAnotherValuesDay() throws {
        let context = try makeContext()
        let a = investment(context)
        let now = day(2026, 10, 12)
        try ValuationService.record([.init(accountId: a.id, value: 10)], day: day(2026, 10, 1), context: context,
                                    calendar: calendar, now: now)
        try ValuationService.record([.init(accountId: a.id, value: 20)], day: day(2026, 10, 2), context: context,
                                    calendar: calendar, now: now)
        let second = try XCTUnwrap(try values(context).first { $0.value == 20 })
        XCTAssertFalse(try ValuationService.edit(id: second.id, value: 30, day: day(2026, 10, 1), note: "", context: context,
                                                 calendar: calendar, now: now))
        XCTAssertEqual(second.value, 20)
        XCTAssertTrue(try ValuationService.edit(id: second.id, value: dec("30.555"), day: day(2026, 10, 3), note: "Q3",
                                                context: context, calendar: calendar, now: now))
        XCTAssertEqual(second.value, dec("30.56"))
        XCTAssertTrue(calendar.isDate(second.date, inSameDayAs: day(2026, 10, 3)))
        XCTAssertEqual(second.note, "Q3")
    }

    private func form(_ a: AccountRecord, type: AccountType? = nil, name: String? = nil, opening: Decimal? = nil,
                      picked: InvestmentKind? = nil) -> AccountEditing.Form {
        AccountEditing.Form(name: name ?? a.name, type: type ?? a.accountType, openingBalance: opening ?? a.openingBalance,
                            isArchived: a.isArchived, owner: a.owner, pickedKind: picked, currentValue: nil,
                            valueDay: day(2026, 10, 12))
    }

    /// PORT-GR-9 / GR-14, through the editor's own save path (`AccountEditing`): an unknown kind
    /// survives a rename; investment → checking → investment keeps every value and uses them again;
    /// the opening balance isn't overwritten while values set the balance.
    func testAccountEditsKeepKindAndValues() throws {
        let context = try makeContext()
        let a = investment(context, "Future", kind: "futureKind")
        try ValuationService.record([.init(accountId: a.id, value: 10)], day: day(2026, 10, 1), context: context,
                                    calendar: calendar, now: day(2026, 10, 12))
        try AccountEditing.update(a, with: form(a, name: "Renamed", opening: 999), context: context)
        XCTAssertEqual(a.name, "Renamed")
        XCTAssertEqual(a.investmentKindRaw, "futureKind", "an unknown kind is never rewritten")
        XCTAssertEqual(a.openingBalance, 0, "values set the balance: opening balance untouched")

        try AccountEditing.update(a, with: form(a, type: .checking), context: context)
        XCTAssertEqual(try values(context).count, 1, "a type change keeps the values")
        XCTAssertEqual(a.investmentKindRaw, "futureKind")
        let txs: [FinanceCore.Transaction] = []
        XCTAssertEqual(Balances.balance(of: a.toDomain(), transactions: txs, valuations: try values(context).toDomain(),
                                        calendar: calendar), 0, "not used while not an investment")
        try AccountEditing.update(a, with: form(a, type: .investment), context: context)
        XCTAssertEqual(Balances.balance(of: a.toDomain(), transactions: txs, valuations: try values(context).toDomain(),
                                        calendar: calendar), 10, "used again")

        try AccountEditing.update(a, with: form(a, picked: .rothIRA), context: context)
        XCTAssertEqual(a.investmentKindRaw, "rothIRA", "a pick is written")
        XCTAssertEqual(try ModelContext(context.container).fetchCount(FetchDescriptor<ValuationRecord>()), 1)
    }

    /// A new investment account and its first value are written together, or not at all.
    func testCreateWritesAccountAndFirstValueTogether() throws {
        let context = try makeContext()
        let now = day(2026, 10, 12)
        var f = AccountEditing.Form(name: "HSA Bank", type: .investment, openingBalance: 55, isArchived: false, owner: .me,
                                    pickedKind: .hsa, currentValue: dec("8000.004"), valueDay: day(2026, 9, 30))
        let made = try AccountEditing.create(f, sortOrder: 3, context: context, calendar: calendar, now: now)
        XCTAssertEqual(made.investmentKindRaw, "hsa")
        XCTAssertEqual(made.openingBalance, 0)
        XCTAssertEqual(try values(context).map(\.value), [8000])
        // An invalid value (future day) creates nothing.
        f.name = "Later"
        f.valueDay = day(2026, 10, 20)
        XCTAssertThrowsError(try AccountEditing.create(f, sortOrder: 4, context: context, calendar: calendar, now: now))
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<AccountRecord>()).map(\.name), ["HSA Bank"])
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<ValuationRecord>()), 1)
        // No kind picked for a new investment: Brokerage.
        f.valueDay = now
        f.pickedKind = nil
        f.currentValue = nil
        XCTAssertEqual(try AccountEditing.create(f, sortOrder: 5, context: context, calendar: calendar, now: now)
                        .investmentKindRaw, "brokerage")
    }

    /// PORT-GR-6 / GR-13: export → restore keeps every value and kind field for field; restore
    /// replaces the old store's values.
    func testBackupRoundTripsValuesAndReplacesOldOnes() throws {
        let source = try makeContext()
        let a = investment(source, "Fidelity 401(k)")
        try ValuationService.record([.init(accountId: a.id, value: dec("999999999999.99"), note: "Q3 – ünïcode")],
                                    day: day(2026, 9, 30), context: source, calendar: calendar, now: day(2026, 10, 12))
        let document = try BackupService.makeDocument(context: source)
        XCTAssertEqual(document.valuations.count, 1)
        let data = try BackupCodec.encode(document)
        let decoded = try BackupCodec.decode(data)

        let target = try makeContext()
        let stale = investment(target, "Old")
        try ValuationService.record([.init(accountId: stale.id, value: 5)], day: day(2026, 1, 1), context: target,
                                    calendar: calendar, now: day(2026, 10, 12))
        try BackupService.restore(BackupService.BackupPackage(document: decoded, receipts: [:], missingReceipts: []), context: target)
        defer { try? BackupService.replaceReceipts(with: [:]) }
        // Field by field against the literals written (not the same mapper on both sides).
        let r = try XCTUnwrap(try values(target).first)
        XCTAssertEqual(try values(target).count, 1, "the old store's values are replaced")
        XCTAssertEqual(r.accountId, a.id)
        XCTAssertEqual(r.value, dec("999999999999.99"))
        XCTAssertEqual(r.note, "Q3 – ünïcode")
        XCTAssertEqual(r.sourceRaw, "manual")
        XCTAssertTrue(calendar.isDate(r.date, inSameDayAs: day(2026, 9, 30)))
        XCTAssertEqual(r.createdAt, day(2026, 10, 12))
        XCTAssertEqual(r.updatedAt, day(2026, 10, 12))
        XCTAssertFalse(r.isSample)
        XCTAssertEqual(try target.fetch(FetchDescriptor<AccountRecord>()).map(\.investmentKindRaw), ["retirement401k"])
        XCTAssertEqual(BackupService.recordCounts(context: target).valuations, 1)
    }

    /// PORT-GR-13 / GR-3: a restore that fails half-way (staging the receipts) keeps every old value.
    func testFailedRestoreKeepsValues() throws {
        let target = try makeContext()
        let a = investment(target, "Mine")
        let now = day(2026, 10, 12)
        try ValuationService.record([.init(accountId: a.id, value: 123, note: "keep")], day: now, context: target,
                                    calendar: calendar, now: now)
        let before = try values(target).toDomain()
        let other = Account(name: "Other", type: .investment)
        let document = BackupDocument(accounts: [other], valuations: [Valuation(accountId: other.id, date: now, value: 5)])
        var failing = BackupService.ReceiptFileOperations.live
        failing.write = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let receipts = FileManager.default.temporaryDirectory
            .appendingPathComponent("portfolio-restore-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        XCTAssertThrowsError(try BackupService.restore(
            BackupService.BackupPackage(document: document, receipts: ["x.jpg": Data([1])], missingReceipts: []),
            context: target, receiptsDirectory: receipts, fileOperations: failing))
        XCTAssertEqual(try values(target).toDomain(), before)
        XCTAssertEqual(try ModelContext(target.container).fetch(FetchDescriptor<ValuationRecord>()).toDomain(), before,
                       "saved store unchanged")
    }

    /// PORT-GR-8: sample values are flagged, cleared alone, never on the user's own account, and a
    /// user's value keeps its sample account.
    func testSampleValuesScope() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let now = RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
        // The user's own "Brokerage" (same name and type as the sample's) must not get sample values.
        let own = investment(context, "Brokerage", kind: "brokerage")
        try SampleDataService.load(context: context, now: now)
        let loaded = try values(context)
        XCTAssertFalse(loaded.isEmpty)
        XCTAssertTrue(loaded.allSatisfy(\.isSample))
        XCTAssertFalse(loaded.contains { $0.accountId == own.id }, "no sample value on the user's account")

        // Backups leave sample values out.
        XCTAssertEqual(try BackupService.makeDocument(context: context).valuations.count, 0)

        // A user value on the sample 401(k) keeps that account through Clear.
        let sample401k = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "401(k)" })
        XCTAssertTrue(sample401k.isSample)
        try ValuationService.record([.init(accountId: sample401k.id, value: 1234)], day: now, context: context,
                                    calendar: calendar, now: now)
        try SampleDataService.clear(context: context)
        let left = try values(context)
        XCTAssertEqual(left.map(\.value), [1234])
        let kept = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == sample401k.id })
        XCTAssertFalse(kept.isSample)
        XCTAssertNotNil(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == own.id })
    }

    /// A value the user enters on a day that has a SAMPLE value (every sample month end) becomes the
    /// user's: it is in backups and survives Clear sample data (Guardrails review P1, probe P1).
    func testUserValueOnSampleDayIsTheUsers() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let now = RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
        try SampleDataService.load(context: context, now: now)
        let sample401k = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "401(k)" })
        let sampleValue = try XCTUnwrap(try values(context).filter { $0.accountId == sample401k.id }.max { $0.date < $1.date })
        try ValuationService.record([.init(accountId: sample401k.id, value: 77777)], day: sampleValue.date,
                                    context: context, calendar: calendar, now: now)
        XCTAssertEqual(try BackupService.makeDocument(context: context, now: now).valuations.map(\.value), [77777])
        // Editing a sample value makes it the user's too.
        let older = try XCTUnwrap(try values(context).filter { $0.accountId == sample401k.id && $0.isSample }.first)
        XCTAssertTrue(try ValuationService.edit(id: older.id, value: 1, day: older.date, note: "", context: context,
                                                calendar: calendar, now: now))
        try SampleDataService.clear(context: context)
        XCTAssertEqual(Set(try values(context).map(\.value)), [77777, 1])
    }

    /// PORT-GR-12: the extremes round-trip exactly through an on-disk store (SQLite REAL).
    func testPrecisionThroughOnDiskStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("portfolio-\(UUID().uuidString).store")
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let accountId = UUID()
        let amounts = ["999999999999.99", "0.01", "50000.1", "12345.67", "0"]
        do {
            let container = try PersistenceController.openUncheckedForTests(storeURL: url)
            let context = ModelContext(container)
            for (i, text) in amounts.enumerated() {
                context.insert(ValuationRecord(Valuation(accountId: accountId, date: day(2026, 1, i + 1), value: dec(text))))
            }
            try context.save()
        }
        let container = try PersistenceController.openUncheckedForTests(storeURL: url)
        let read = try ModelContext(container).fetch(FetchDescriptor<ValuationRecord>())
        // Raw, as stored (SQLite REAL): cent values come back exactly; nothing normalizes on read here.
        XCTAssertEqual(Set(read.map(\.value)), Set(amounts.map(dec)))
        // A value with more than cents is stored rounded, on every path that creates a record.
        XCTAssertEqual(ValuationRecord(accountId: accountId, date: day(2026, 2, 1), value: dec("12.345")).value, dec("12.35"))
        XCTAssertEqual(ValuationRecord(Valuation(accountId: accountId, date: day(2026, 2, 1), value: dec("0.004"))).value, 0)
    }
}
