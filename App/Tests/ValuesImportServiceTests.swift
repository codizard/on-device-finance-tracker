import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Portfolio P2b data safety (docs/requirements/PORTFOLIO.md §14.7.4, §14.9): the values import
/// previews without writing, never replaces a value of yours unless you chose the file's for that
/// row (P2-GR-14), never replaces a value that has holdings, writes in exactly one save (all or
/// nothing); the values and holdings CSV exports leave sample records out (P2-GR-13) and keep the
/// stored text exactly (P2-GR-8). Required by name in `scripts/verify.sh`.
@MainActor
final class ValuesImportServiceTests: XCTestCase {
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

    private func investment(_ context: ModelContext, _ name: String) -> AccountRecord {
        let r = AccountRecord(name: name, typeRaw: AccountType.investment.rawValue, investmentKindRaw: "brokerage")
        context.insert(r)
        try? context.save()
        return r
    }

    private func values(_ context: ModelContext) throws -> [ValuationRecord] {
        try context.fetch(FetchDescriptor<ValuationRecord>())
    }

    /// The user's store: Brokerage with Aug 31 = 90 (note "mine") and Sep 30 = 100; a 401(k) whose
    /// Sep 30 value came from a positions file (it has a holding); a checking account; a transaction.
    private func store() throws -> (ModelContext, brokerage: AccountRecord, k401: AccountRecord) {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let brokerage = investment(context, "Brokerage")
        let k401 = investment(context, "401(k)")
        let checking = AccountRecord(name: "Checking", typeRaw: "checking", openingBalance: 10)
        context.insert(checking)
        context.insert(ValuationRecord(accountId: brokerage.id, date: day(2026, 8, 31), value: 90, note: "mine",
                                       createdAt: day(2026, 9, 1), updatedAt: day(2026, 9, 1)))
        context.insert(ValuationRecord(accountId: brokerage.id, date: day(2026, 9, 30), value: 100,
                                       createdAt: day(2026, 10, 1), updatedAt: day(2026, 10, 1)))
        let imported = ValuationRecord(accountId: k401.id, date: day(2026, 9, 30), value: 50, sourceRaw: "positionsFile")
        context.insert(imported)
        context.insert(HoldingRecord(valuationId: imported.id, accountId: k401.id, symbol: "FXAIX", quantityText: "0.5",
                                     priceText: "100", value: 50))
        context.insert(TransactionRecord(date: day(2026, 9, 2), amount: 5, typeRaw: "expense", accountId: checking.id))
        try context.save()
        return (context, brokerage, k401)
    }

    /// Aug 31 differs (95), Sep 30 equal, 401(k) Sep 30 has holdings, Checking skipped, a new Roth IRA.
    nonisolated static let file = """
    date,account,value,note
    2026-08-31,Brokerage,95,from file
    2026-09-30,Brokerage,100.00,
    2026-07-31,Brokerage,80,
    2026-09-30,401(k),60,
    2026-09-30,Checking,5,
    2026-09-30,Roth IRA,1000,
    """

    private func writeFile(_ text: String = ValuesImportServiceTests.file) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("values-\(UUID().uuidString).csv")
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The preview's path: read the file (as the flow does) and plan against the store.
    private func preview(_ context: ModelContext, text: String = ValuesImportServiceTests.file,
                         preset: ValuesPreset = .native) throws -> ValuesImportPlan {
        let pending = try ValuesImportFlow.prepare(url: try writeFile(text), preset: preset, context: context)
        return try ValuesImportService.plan(for: pending.read.file, context: context, calendar: calendar)
    }

    private func changes(_ plan: ValuesImportPlan, _ context: ModelContext, useFile: Set<Int>? = nil) throws -> ValuesImportPlan.Changes {
        plan.changes(useFileFor: useFile ?? ValuesImportFlow.defaultUseFile(),
                     accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(), calendar: calendar,
                     now: day(2026, 10, 15, 15))
    }

    // MARK: - P2-GR-4 (values)

    /// Reading, planning and choosing in the preview change nothing.
    func testValuesPreviewWritesNothing() throws {
        let (context, _, _) = try store()
        let before = try StoreSnapshot.take(context)
        let plan = try preview(context)
        XCTAssertEqual(plan.summary, "2 to add · 1 already there · 1 differs from yours")
        _ = try changes(plan, context)
        _ = try changes(plan, context, useFile: Set(plan.differences.map(\.line)))
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(context.container)), before)
    }

    // MARK: - P2-GR-14

    /// By default a differing value is KEPT, field for field (value, note, source, updatedAt); an
    /// equal value is a no-op (updatedAt unchanged); only the user's per-row choice replaces it, in
    /// place. Negative control: a default of "use the file" makes the first half fail.
    func testDifferingValueKeptUnlessChosen() throws {
        let (context, brokerage, _) = try store()
        let plan = try preview(context)
        XCTAssertEqual(ValuesImportFlow.defaultUseFile(), [], "the preview starts with Keep yours")
        let mine = try XCTUnwrap(try values(context).first { $0.accountId == brokerage.id && $0.note == "mine" }).toDomain()
        let equal = try XCTUnwrap(try values(context).first { $0.accountId == brokerage.id && $0.value == 100 }).toDomain()

        let summary = try ValuesImportService.apply(try changes(plan, context), context: context, calendar: calendar)
        XCTAssertEqual(summary, .init(added: 2, replaced: 0, accountsCreated: 1))
        XCTAssertEqual(summary.resultLine, "Added 2 values (1 new account).")
        let fresh = ModelContext(context.container)
        let all = try fresh.fetch(FetchDescriptor<ValuationRecord>())
        XCTAssertEqual(all.first { $0.id == mine.id }?.toDomain(), mine, "kept, field for field")
        XCTAssertEqual(all.first { $0.id == equal.id }?.toDomain(), equal, "equal: untouched, updatedAt too")
        let added = all.filter { $0.sourceRaw == "valuesFile" }
        XCTAssertEqual(Set(added.map(\.value)), [80, 1000])
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Roth IRA" }?.investmentKindRaw, "rothIRA")

        // Now the user switches the row on: replaced in place.
        let again = try preview(context)
        XCTAssertEqual(again.additions, [], "already imported")
        XCTAssertEqual(again.alreadyThere, 3)
        let line = try XCTUnwrap(again.differences.first?.line)
        try ValuesImportService.apply(try changes(again, context, useFile: [line]), context: context, calendar: calendar)
        let replaced = try XCTUnwrap(try ModelContext(context.container).fetch(FetchDescriptor<ValuationRecord>()).first { $0.id == mine.id })
        XCTAssertEqual(replaced.value, 95)
        XCTAssertEqual(replaced.note, "mine", "the user's note is never replaced (Guardrails review, P2b)")
        XCTAssertEqual(replaced.sourceRaw, "valuesFile")
        XCTAssertEqual(replaced.createdAt, mine.createdAt)
        XCTAssertEqual(try values(context).filter { $0.accountId == brokerage.id && calendar.isDate($0.date, inSameDayAs: day(2026, 8, 31)) }.count, 1)
    }

    /// A value that has holdings is never offered, and a forged change replacing it is refused
    /// without writing anything.
    func testValueWithHoldingsIsNeverReplaced() throws {
        let (context, _, k401) = try store()
        let plan = try preview(context)
        XCTAssertTrue(plan.skipped.contains { $0.reason == "Has holdings from a file; re-import positions instead" })
        XCTAssertFalse(plan.differences.contains { $0.accountName == "401(k)" })
        let imported = try XCTUnwrap(try values(context).first { $0.accountId == k401.id }).toDomain()
        var forged = imported
        forged.value = 60
        let before = try StoreSnapshot.take(context)
        XCTAssertThrowsError(try ValuesImportService.apply(.init(newAccounts: [], inserts: [], updates: [forged]),
                                                           context: context, calendar: calendar))
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(context.container)), before)
    }

    // MARK: - One save, all or nothing (P2-GR-6-style)

    func testValuesImportIsExactlyOneSave() throws {
        let (context, _, _) = try store()
        let plan = try preview(context)
        var saves = 0
        try ValuesImportService.apply(try changes(plan, context, useFile: Set(plan.differences.map(\.line))),
                                      context: context, calendar: calendar) { ctx in
            saves += 1
            try ctx.save()
        }
        XCTAssertEqual(saves, 1)
    }

    func testValuesFailedSaveWritesNothing() throws {
        let (context, _, _) = try store()
        let before = try StoreSnapshot.take(context)
        let plan = try preview(context)
        XCTAssertThrowsError(try ValuesImportService.apply(try changes(plan, context, useFile: Set(plan.differences.map(\.line))),
                                                           context: context, calendar: calendar) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(context.container)), before)
        XCTAssertEqual(try values(context).count, before["valuations"]?.count)
    }

    /// Applying changes exactly the plan's records: the new values, the chosen replacement, the new
    /// account — every other record of every type stays field for field.
    func testValuesImportChangesOnlyItsRecords() throws {
        let (context, brokerage, _) = try store()
        let before = try StoreSnapshot.take(context)
        let plan = try preview(context)
        let c = try changes(plan, context, useFile: Set(plan.differences.map(\.line)))
        try ValuesImportService.apply(c, context: context, calendar: calendar)
        let after = try StoreSnapshot.take(ModelContext(context.container))
        let added: [String: Set<String>] = ["accounts": Set(c.newAccounts.map(\.id.uuidString)),
                                            "valuations": Set(c.inserts.map(\.id.uuidString))]
        let changedId = try XCTUnwrap(c.updates.first?.id.uuidString)
        for (entity, rows) in before {
            let now = after[entity] ?? [:]
            XCTAssertEqual(Set(now.keys).subtracting(rows.keys), added[entity] ?? [], entity)
            XCTAssertEqual(Set(rows.keys).subtracting(now.keys), [], "\(entity): nothing removed")
            for (id, fields) in rows {
                let diff = Set(fields.keys.filter { fields[$0] != now[id]?[$0] })
                XCTAssertEqual(diff, entity == "valuations" && id == changedId ? ["value", "sourceRaw", "updatedAt"] : [],
                               "\(entity) \(id)")
            }
        }
        XCTAssertEqual(c.updates.first?.accountId, brokerage.id)
    }

    /// Backlog 7 (2026-11-08): a SAMPLE value the file has with the same value becomes yours on Import —
    /// only its `isSample` flag changes (value, day, note, source, dates stay); a user's equal value is
    /// untouched; every other record is as the plan says. Clear sample data then keeps it, and backups /
    /// exports include it. A forged adopt of a value that isn't a sample value is refused, writing nothing.
    func testEqualSampleValueBecomesYoursByItsFlagOnly() throws {
        let (context, brokerage, _) = try store()
        // A sample value on Jul 31 = 80: the file's "2026-07-31,Brokerage,80" is already there.
        let sample = ValuationRecord(accountId: brokerage.id, date: day(2026, 7, 31), value: 80, note: "sample note",
                                     createdAt: day(2026, 8, 1), updatedAt: day(2026, 8, 1))
        sample.isSample = true
        context.insert(sample)
        try context.save()
        let before = try StoreSnapshot.take(context)
        let plan = try preview(context)
        let sampleIds = Set(try values(context).filter(\.isSample).map(\.id))
        XCTAssertTrue(plan.summary(skippedNewAccounts: [], sampleIds: sampleIds).contains("2 already there (1 sample value becomes yours)"),
                      plan.summary(skippedNewAccounts: [], sampleIds: sampleIds))
        let c = plan.changes(useFileFor: [], sampleIds: sampleIds, accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                             calendar: calendar, now: day(2026, 10, 15, 15))
        XCTAssertEqual(c.adopt, [sample.id])
        let summary = try ValuesImportService.apply(c, context: context, calendar: calendar)
        XCTAssertEqual(summary.resultLine, "Added 1 value (1 new account). 1 sample value is yours now (the file has it too).")
        let after = try StoreSnapshot.take(ModelContext(context.container))
        let added: [String: Set<String>] = ["accounts": Set(c.newAccounts.map(\.id.uuidString)),
                                            "valuations": Set(c.inserts.map(\.id.uuidString))]
        for (entity, rows) in before {
            let now = after[entity] ?? [:]
            XCTAssertEqual(Set(now.keys).subtracting(rows.keys), added[entity] ?? [], entity)
            XCTAssertEqual(Set(rows.keys).subtracting(now.keys), [], "\(entity): nothing removed")
            for (id, fields) in rows {
                let diff = Set(fields.keys.filter { fields[$0] != now[id]?[$0] })
                XCTAssertEqual(diff, entity == "valuations" && id == sample.id.uuidString ? ["isSample"] : [], "\(entity) \(id)")
            }
        }
        // Clear sample data keeps it; the values export (backups' scope) has it.
        try SampleDataService.clear(context: context)
        XCTAssertNotNil(try values(context).first { $0.id == sample.id && !$0.isSample })
        XCTAssertTrue(try ValuesImportService.valuesCSV(context: context, calendar: calendar).contains("2026-07-31,Brokerage,80,sample note"))

        // A forged adopt (a value of yours, not a sample) is refused and writes nothing.
        let mine = try XCTUnwrap(try values(context).first { $0.note == "mine" })
        let snapshot = try StoreSnapshot.take(context)
        XCTAssertThrowsError(try ValuesImportService.apply(.init(newAccounts: [], inserts: [], updates: [], adopt: [mine.id]),
                                                           context: context, calendar: calendar))
        context.rollback()
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(context.container)), snapshot)
    }

    // MARK: - Round trip and exports

    /// PORT-P2-24 through the app: export → import into a store with the same accounts and no values
    /// recreates every value (day, account, value, note).
    /// ACC-GR-13 / -16 (A2): a values import compares only with values. A balance update of the same
    /// account and day (an account whose type changed) is never "already there", never a difference,
    /// never replaced: the import adds a value next to it and the update stays byte-identical.
    func testValuesImportNeverTouchesBalanceUpdates() throws {
        let (context, brokerage, _) = try store()
        let update = ValuationRecord(accountId: brokerage.id, date: day(2026, 7, 31), value: 80, note: "bank said",
                                     sourceRaw: Valuation.balanceSource, createdAt: day(2026, 8, 1), updatedAt: day(2026, 8, 2))
        context.insert(update)
        try context.save()
        let row = { try StoreSnapshot.take(ModelContext(context.container))["valuations"]?[update.id.uuidString] }
        let before = try row()
        let plan = try preview(context)
        // The file's Jul 31 = 80 for Brokerage: equal to the update, but the update is no value.
        XCTAssertEqual(plan.summary, "2 to add · 1 already there · 1 differs from yours")
        XCTAssertTrue(plan.differences.allSatisfy { $0.existing.id != update.id })
        let c = try changes(plan, context, useFile: Set(plan.differences.map(\.line)))
        XCTAssertFalse(c.updates.contains { $0.id == update.id })
        try ValuesImportService.apply(c, context: context, calendar: calendar)
        XCTAssertEqual(try row(), before, "the balance update is byte-identical")
        let jul31 = try values(context).filter { $0.accountId == brokerage.id && calendar.isDate($0.date, inSameDayAs: day(2026, 7, 31)) }
        XCTAssertEqual(Set(jul31.map(\.sourceRaw)), ["balance", "valuesFile"], "a value added next to it")
    }

    /// ACC-18 / ACC-GR-17: the values export leaves balance updates out and says so; export → import
    /// on an empty store recreates exactly the values (record sets equal), never a balance update.
    func testValuesExportLeavesOutBalanceUpdatesAndRoundTrips() throws {
        let (context, brokerage, _) = try store()
        let checking = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        try ValuationService.record([.init(accountId: checking.id, value: dec("-42.10"))], day: day(2026, 10, 1),
                                    context: context, calendar: calendar, now: day(2026, 10, 15))
        let export = try ValuesImportService.valuesExport(context: context, calendar: calendar)
        XCTAssertFalse(export.csv.contains("Checking"), export.csv)
        XCTAssertFalse(export.csv.contains("-42.1"))
        let valueCount = try values(context).filter { !$0.isSample && $0.sourceRaw != "balance" }.count
        XCTAssertEqual(export.resultLine, "Exported \(valueCount) values. 1 balance update is in Export balances.")
        // Round trip into a store with the same accounts and no points.
        let target = try makeContext()
        for a in try context.fetch(FetchDescriptor<AccountRecord>()) {
            target.insert(AccountRecord(id: a.id, name: a.name, typeRaw: a.typeRaw, openingBalance: a.openingBalance,
                                        sortOrder: a.sortOrder, createdAt: a.createdAt, ownerRaw: a.ownerRaw,
                                        investmentKindRaw: a.investmentKindRaw))
        }
        try target.save()
        let plan = try preview(target, text: export.csv)
        try ValuesImportService.apply(try changes(plan, target), context: target, calendar: calendar)
        func key(_ r: ValuationRecord) -> String { "\(r.accountId)|\(calendar.startOfDay(for: r.date))|\(r.value)|\(r.note)" }
        XCTAssertEqual(Set(try values(target).map(key)),
                       Set(try values(context).filter { !$0.isSample && $0.sourceRaw != "balance" }.map(key)))
        XCTAssertFalse(try values(target).contains { $0.sourceRaw == "balance" })
        _ = brokerage
    }

    /// A2 follow-up: the balances export has every non-sample balance update (typed and from a
    /// screenshot, archived accounts too), no values, and writes nothing.
    func testBalancesExportHasOnlyTheUsersBalanceUpdatesAndWritesNothing() throws {
        let (context, _, _) = try store()
        let checking = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        let card = AccountRecord(name: "Old Card", typeRaw: "creditCard", openingBalance: 0)
        card.isArchived = true
        context.insert(card)
        context.insert(ValuationRecord(accountId: checking.id, date: day(2026, 10, 1), value: dec("-42.10"), sourceRaw: "balance"))
        context.insert(ValuationRecord(accountId: card.id, date: day(2026, 10, 2), value: dec("-803.10"), note: "statement",
                                       sourceRaw: "balanceScreenshot"))
        let sample = ValuationRecord(accountId: checking.id, date: day(2026, 9, 1), value: 5, sourceRaw: "balance")
        sample.isSample = true
        context.insert(sample)
        try context.save()
        let before = try values(context).map { "\($0.id)|\($0.value)|\($0.updatedAt)" }.sorted()

        let export = try ValuesImportService.balancesExport(context: context, calendar: calendar)
        XCTAssertEqual(CSVCodec.decode(export.csv), [BalancesCSV.header,
                                                     ["2026-10-01", "Checking", "-42.1", "balance", ""],
                                                     ["2026-10-02", "Old Card", "-803.1", "balanceScreenshot", "statement"]])
        XCTAssertEqual(export.resultLine, "Exported 2 balance updates.")
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try values(context).map { "\($0.id)|\($0.value)|\($0.updatedAt)" }.sorted(), before)
        XCTAssertEqual(ValuesImportService.balancesFileName(day(2026, 10, 2)), "finance-balances-2026-10-02.csv")
    }

    func testValuesExportImportRoundTripThroughTheStore() throws {
        let (source, _, _) = try store()
        let csv = try ValuesImportService.valuesCSV(context: source, calendar: calendar)
        func key(_ v: Valuation, _ names: [UUID: String]) -> String {
            "\(BackupService.dayStamp(v.date))|\(names[v.accountId] ?? "?")|\(v.value)|\(v.note)"
        }
        let sourceNames = Dictionary(try source.fetch(FetchDescriptor<AccountRecord>()).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let expected = Set(try values(source).toDomain().map { key($0, sourceNames) })

        let target = try makeContext()
        for a in try source.fetch(FetchDescriptor<AccountRecord>()).toDomain() { target.insert(AccountRecord(a)) }
        try target.save()
        let plan = try preview(target, text: csv)
        XCTAssertEqual(plan.skipped, [])
        try ValuesImportService.apply(try changes(plan, target), context: target, calendar: calendar)
        let targetNames = Dictionary(try target.fetch(FetchDescriptor<AccountRecord>()).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(Set(try values(target).toDomain().map { key($0, targetNames) }), expected)
        XCTAssertEqual(try values(target).count, expected.count)
    }

    /// P2-GR-13: both CSV exports leave sample records out; the user's own value on a sample account
    /// is in (with that account's name).
    func testCSVExportsLeaveOutSampleRecords() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let now = RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
        try SampleDataService.load(context: context, now: now)
        XCTAssertFalse(try values(context).isEmpty)
        XCTAssertFalse(try context.fetch(FetchDescriptor<HoldingRecord>()).isEmpty)
        XCTAssertEqual(CSVCodec.decode(try ValuesImportService.valuesCSV(context: context, calendar: calendar)), [ValuesCSV.header])
        XCTAssertEqual(CSVCodec.decode(try ValuesImportService.holdingsCSV(context: context, calendar: calendar)), [ValuesCSV.holdingsHeader])
        let brokerage = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Brokerage" })
        try ValuationService.record([.init(accountId: brokerage.id, value: 1234)], day: now, context: context,
                                    calendar: calendar, now: now)
        XCTAssertEqual(CSVCodec.decode(try ValuesImportService.valuesCSV(context: context, calendar: calendar)).dropFirst().map { $0 },
                       [["2026-09-15", "Brokerage", "1234", ""]])
    }

    /// P2-GR-8: the holdings CSV carries quantity, price and cost basis byte for byte as stored, read
    /// back from an ON-DISK store.
    func testHoldingsCSVKeepsStoredTextExactly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("holdings-\(UUID().uuidString).store")
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let long = "98765432109876543210.123456789012345678"
        do {
            let context = ModelContext(try PersistenceController.openUncheckedForTests(storeURL: url))
            let a = investment(context, "Mine, \"taxable\"")
            let v = ValuationRecord(accountId: a.id, date: day(2026, 10, 12), value: dec("7.57"), sourceRaw: "positionsFile")
            context.insert(v)
            context.insert(HoldingRecord(valuationId: v.id, accountId: a.id, symbol: "VXUS", name: "Intl\nETF",
                                         quantityText: "0.123456789012", priceText: "61.34", value: dec("7.57"),
                                         costBasisText: long, kindRaw: "futureKind"))
            try context.save()
        }
        let context = ModelContext(try PersistenceController.openUncheckedForTests(storeURL: url))
        let rows = CSVCodec.decode(try ValuesImportService.holdingsCSV(context: context, calendar: calendar))
        XCTAssertEqual(rows.count, 2)
        let expected = ["2026-10-12", "Mine, \"taxable\"", "VXUS", "Intl\nETF", "futureKind", "0.123456789012", "61.34", "7.57", long]
        XCTAssertEqual(rows[1].map { Array($0.utf8) }, expected.map { Array($0.utf8) })
    }

    /// Guardrails review (P2b): a values import never changes a non-empty note of yours — an empty
    /// file note doesn't wipe it, a different file note doesn't replace it; an empty note of yours
    /// takes the file's. Through the store.
    func testValuesImportNeverChangesYourNote() throws {
        let context = try makeContext()
        let a = investment(context, "Brokerage")
        context.insert(ValuationRecord(accountId: a.id, date: day(2026, 8, 31), value: 90, note: "my note"))
        context.insert(ValuationRecord(accountId: a.id, date: day(2026, 7, 31), value: 70, note: "mine too"))
        context.insert(ValuationRecord(accountId: a.id, date: day(2026, 6, 30), value: 60))
        try context.save()
        let text = "date,account,value,note\n2026-08-31,Brokerage,95,\n2026-07-31,Brokerage,75,file note\n2026-06-30,Brokerage,65,from file\n"
        let plan = try preview(context, text: text)
        try ValuesImportService.apply(try changes(plan, context, useFile: Set(plan.differences.map(\.line))),
                                      context: context, calendar: calendar)
        let notes = Dictionary(try ModelContext(context.container).fetch(FetchDescriptor<ValuationRecord>()).map { ($0.value, $0.note) },
                               uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(notes, [95: "my note", 75: "mine too", 65: "from file"])
    }

    /// Guardrails NIT (P2b): a new account switched off in the preview is not created and none of its
    /// values are written.
    func testSkippedNewAccountWritesNothingOfIt() throws {
        let (context, _, _) = try store()
        let accountsBefore = try context.fetchCount(FetchDescriptor<AccountRecord>())
        let plan = try preview(context)
        let roth = try XCTUnwrap(plan.newAccounts.first { $0.name == "Roth IRA" })
        let c = plan.changes(useFileFor: ValuesImportFlow.defaultUseFile(), skippedNewAccounts: [roth.id],
                             accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                             calendar: calendar, now: day(2026, 10, 15, 15))
        try ValuesImportService.apply(c, context: context, calendar: calendar)
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<AccountRecord>()), accountsBefore)
        XCTAssertFalse(try fresh.fetch(FetchDescriptor<AccountRecord>()).contains { $0.name == "Roth IRA" })
        XCTAssertFalse(try fresh.fetch(FetchDescriptor<ValuationRecord>()).contains { $0.value == 1000 })
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<ValuationRecord>()).filter { $0.sourceRaw == "valuesFile" }.map(\.value), [80])
    }

    /// Guardrails NIT (P2b): an account created with a new account's name after the preview makes the
    /// import refuse (no twin), and nothing is written.
    func testNewAccountCreatedSinceThePreviewRefuses() throws {
        let (context, _, _) = try store()
        let plan = try preview(context)
        XCTAssertTrue(plan.newAccounts.contains { $0.name == "Roth IRA" })
        let c = try changes(plan, context)
        _ = investment(context, "roth  ira")
        let before = try StoreSnapshot.take(ModelContext(context.container))
        XCTAssertThrowsError(try ValuesImportService.apply(c, context: context, calendar: calendar)) {
            XCTAssertEqual($0 as? ValuesImportService.Failure, .stale("a new account exists already"))
        }
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(context.container)), before)
    }
}
