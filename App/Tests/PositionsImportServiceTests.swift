import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Portfolio P2a data safety (docs/requirements/PORTFOLIO.md §14.9): a positions import previews
/// without writing, changes exactly the plan's records in one save, replaces only that day's
/// holdings, keeps the file's text byte for byte, and holdings are backed up, restored, erased,
/// deleted with their value and sample-scoped like every other record. Required by name in
/// `scripts/verify.sh` (P2-GR-20).
@MainActor
final class PositionsImportServiceTests: XCTestCase {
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

    private var now: Date { day(2026, 10, 13, 15) }

    /// 38 significant digits: the most a Decimal keeps exactly.
    nonisolated static let longCostBasis = "98765432109876543210.123456789012345678"

    /// A Fidelity file (two accounts) as of `date`, with 12-dp shares and a 38-digit cost basis.
    nonisolated static func fidelity(date: String = "Oct-12-2026", vti: String = "\"$52,105.00\"") -> String {
        """
        Account Number,Account Name,Symbol,Description,Quantity,Last Price,Current Value,Cost Basis Total,
        ZQ7315678,Individual,SPAXX**,HELD IN MONEY MARKET,,,$4210.11,,
        ZQ7315678,Individual,VTI,VANGUARD TOTAL STK MKT,212.5,$245.20,\(vti),\(longCostBasis),
        ZQ7315678,Individual,VXUS,VANGUARD TOTAL INTL,0.123456789012,$61.3400,$7.57,"$7.00",
        ZQ7315678,Individual,Pending Activity,,,,-$120.00,,
        ZQ7319012,ROTH IRA,FXAIX,FIDELITY 500 INDEX FUND,100,$200.00,"$20,000.00",--,

        "Date downloaded \(date) 10:15 a.m ET"
        """
    }

    private func parse(_ text: String = PositionsImportServiceTests.fidelity()) -> PositionsFile {
        PositionsCSV.parse(text: text, preset: .fidelity, calendar: calendar)
    }

    private func investment(_ context: ModelContext, _ name: String, owner: String = "me") -> AccountRecord {
        let record = AccountRecord(name: name, typeRaw: AccountType.investment.rawValue, ownerRaw: owner,
                                   investmentKindRaw: "brokerage")
        context.insert(record)
        try? context.save()
        return record
    }

    /// The plan the preview would show for the current store (reads only).
    private func plan(_ file: PositionsFile, _ context: ModelContext, targets: [String: PositionsImportTarget],
                      day: Date? = nil) throws -> PositionsImportPlan {
        PositionsImportPlan.make(file: file, targets: targets, day: day ?? file.asOfDate ?? now,
                                 accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                                 valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                                 holdings: try context.fetch(FetchDescriptor<HoldingRecord>()).toDomain(),
                                 calendar: calendar, now: now)
    }

    @discardableResult
    private func importFile(_ text: String = PositionsImportServiceTests.fidelity(), into context: ModelContext,
                            first: PositionsImportTarget, second: PositionsImportTarget = .skip) throws -> PositionsImportPlan {
        let file = parse(text)
        let p = try plan(file, context, targets: [file.accounts[0].id: first, file.accounts[1].id: second])
        XCTAssertTrue(p.canImport, "\(p.blockingIssues) \(p.entries.map(\.refusal))")
        try PositionsImportService.apply(p, context: context, calendar: calendar)
        return p
    }

    private func holdings(_ context: ModelContext) throws -> [HoldingRecord] {
        try context.fetch(FetchDescriptor<HoldingRecord>())
    }

    private func values(_ context: ModelContext) throws -> [ValuationRecord] {
        try context.fetch(FetchDescriptor<ValuationRecord>())
    }

    // MARK: - Store snapshot (every field of every record, as text)

    private func t(_ v: Any?) -> String {
        guard let v else { return "nil" }
        switch v {
        case let d as Date: return "date:\(d.timeIntervalSinceReferenceDate)"
        case let d as Decimal: return "dec:\(d)"
        case let a as [String]: return "arr:" + a.map { "[\($0)]" }.joined()
        default: return "\(type(of: v)):\(v)"
        }
    }

    /// entity → id → field → value.
    private func snapshot(_ ctx: ModelContext) throws -> [String: [String: [String: String]]] {
        func rows<T: PersistentModel>(_ type: T.Type, id: (T) -> UUID, fields: (T) -> [String: Any?]) throws -> [String: [String: String]] {
            var out: [String: [String: String]] = [:]
            for r in try ctx.fetch(FetchDescriptor<T>()) { out[id(r).uuidString] = fields(r).mapValues(t) }
            return out
        }
        var s: [String: [String: [String: String]]] = [:]
        s["accounts"] = try rows(AccountRecord.self, id: \.id) { r in
            ["name": r.name, "typeRaw": r.typeRaw, "openingBalance": r.openingBalance, "isArchived": r.isArchived,
             "sortOrder": r.sortOrder, "isSample": r.isSample, "createdAt": r.createdAt, "ownerRaw": r.ownerRaw,
             "investmentKindRaw": r.investmentKindRaw, "positionsImportKey": r.positionsImportKey,
             "institution": r.institution]
        }
        s["categories"] = try rows(CategoryRecord.self, id: \.id) { r in
            ["name": r.name, "parentId": r.parentId, "symbolName": r.symbolName, "colorHex": r.colorHex,
             "isArchived": r.isArchived, "sortOrder": r.sortOrder]
        }
        s["transactions"] = try rows(TransactionRecord.self, id: \.id) { r in
            ["date": r.date, "amount": r.amount, "typeRaw": r.typeRaw, "categoryId": r.categoryId, "merchant": r.merchant,
             "accountId": r.accountId, "toAccountId": r.toAccountId, "notes": r.notes, "receiptId": r.receiptId,
             "receiptFileName": r.receiptFileName, "receiptCreatedAt": r.receiptCreatedAt, "receiptOCRText": r.receiptOCRText,
             "tags": r.tags, "recurringRuleId": r.recurringRuleId, "needsReview": r.needsReview, "isSample": r.isSample,
             "createdAt": r.createdAt, "updatedAt": r.updatedAt]
        }
        s["rules"] = try rows(RecurringRuleRecord.self, id: \.id) { r in
            ["name": r.name, "amount": r.amount, "typeRaw": r.typeRaw, "categoryId": r.categoryId, "accountId": r.accountId,
             "toAccountId": r.toAccountId, "merchant": r.merchant, "frequencyJSON": r.frequencyJSON,
             "startDate": r.startDate, "endDate": r.endDate, "modeRaw": r.modeRaw,
             "lastProcessedDate": r.lastProcessedDate, "isActive": r.isActive, "isSample": r.isSample]
        }
        s["budgets"] = try rows(BudgetRecord.self, id: \.id) { r in
            ["categoryId": r.categoryId, "monthlyLimit": r.monthlyLimit, "isSample": r.isSample, "createdAt": r.createdAt]
        }
        s["settings"] = try rows(AppSettingsRecord.self, id: \.id) { r in
            ["hasSeededDefaults": r.hasSeededDefaults, "currencyCode": r.currencyCode, "appLockEnabled": r.appLockEnabled,
             "lastUsedAccountId": r.lastUsedAccountId, "lastUsedCategoryId": r.lastUsedCategoryId,
             "createdAt": r.createdAt, "partnerName": r.partnerName]
        }
        s["valuations"] = try rows(ValuationRecord.self, id: \.id) { r in
            ["accountId": r.accountId, "date": r.date, "value": r.value, "note": r.note, "sourceRaw": r.sourceRaw,
             "isSample": r.isSample, "createdAt": r.createdAt, "updatedAt": r.updatedAt]
        }
        s["holdings"] = try rows(HoldingRecord.self, id: \.id) { r in
            ["valuationId": r.valuationId, "accountId": r.accountId, "symbol": r.symbol, "name": r.name,
             "quantityText": r.quantityText, "priceText": r.priceText, "value": r.value, "costBasisText": r.costBasisText,
             "kindRaw": r.kindRaw, "sortOrder": r.sortOrder, "isSample": r.isSample, "createdAt": r.createdAt]
        }
        XCTAssertEqual(s.count, PersistenceController.modelTypes.count, "the snapshot covers every stored model")
        return s
    }

    /// A store with every record type: defaults, the sample set (with its holdings), the user's own
    /// investment account with a typed value on the import day and an earlier import, an orphan
    /// holding, a partner account and one of each user record.
    private func populatedStore() throws -> (ModelContext, mine: AccountRecord) {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        let mine = investment(context, "Mine")
        _ = investment(context, "Zoë's IRA", owner: "partner")
        try ValuationService.record([.init(accountId: mine.id, value: 97000)], day: day(2026, 10, 12), context: context,
                                    calendar: calendar, now: day(2026, 10, 12))
        try ValuationService.record([.init(accountId: mine.id, value: 90000, note: "Oct 1 import")], day: day(2026, 10, 1),
                                    context: context, calendar: calendar, now: day(2026, 10, 1))
        let oct1 = try XCTUnwrap(try values(context).first { $0.note == "Oct 1 import" })
        context.insert(HoldingRecord(valuationId: oct1.id, accountId: mine.id, symbol: "OLD", name: "Old day",
                                     quantityText: "1.5", priceText: "60000", value: 90000))
        context.insert(HoldingRecord(valuationId: UUID(), accountId: mine.id, symbol: "ORPH", name: "Orphan",
                                     value: 1))
        let checking = AccountRecord(name: "User Checking", typeRaw: "checking", openingBalance: 100)
        context.insert(checking)
        context.insert(TransactionRecord(date: day(2026, 10, 2), amount: dec("12.34"), typeRaw: "expense",
                                         merchant: "Café", accountId: checking.id, tags: ["x"]))
        try context.save()
        return (context, mine)
    }

    // MARK: - P2-GR-4

    /// Parsing, planning and showing the preview create, change or delete nothing.
    func testPreviewWritesNothing() throws {
        let (context, mine) = try populatedStore()
        let before = try snapshot(context)
        let file = parse()
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>()).toDomain()
        let suggested = PositionsImportPlan.suggestedTargets(for: file, accounts: accounts)
        for targets in [suggested, [file.accounts[0].id: .existing(accountId: mine.id), file.accounts[1].id: .newAccount(name: "ROTH IRA")]] {
            let p = try plan(file, context, targets: targets)
            _ = p.resultLine(calendar: calendar, day: now)
        }
        // The app's own preview path: `PositionsImportFlow.prepare` (what runs when a file is picked),
        // then the plan from its pre-selection — exactly what the preview shows.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Portfolio_Positions_Oct-12-2026.csv")
        try Data(Self.fidelity().utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let pending = try PositionsImportFlow.prepare(url: url, preset: .fidelity, context: context)
        XCTAssertEqual(pending.read.file.accounts.count, 2)
        XCTAssertEqual(pending.read.daySource, .content)
        let shown = try plan(pending.read.file, context, targets: pending.initialTargets,
                             day: pending.read.suggestedDay)
        _ = shown.resultLine(calendar: calendar, day: now)
        XCTAssertFalse(context.hasChanges, "nothing pending")
        XCTAssertEqual(try snapshot(context), before)
        XCTAssertEqual(try snapshot(ModelContext(context.container)), before, "saved store unchanged")
    }

    // MARK: - P2-GR-5

    /// Applying a plan changes exactly the plan's records — the mapped account's key, that day's
    /// value, its holdings, the confirmed new account — and every other record of every type stays
    /// field for field. Negative control: a plan that also deletes a holding of another day is refused.
    func testImportChangesOnlyThePlansRecords() throws {
        let (context, mine) = try populatedStore()
        let before = try snapshot(context)
        let file = parse()
        let p = try plan(file, context, targets: [file.accounts[0].id: .existing(accountId: mine.id),
                                                  file.accounts[1].id: .newAccount(name: "ROTH IRA")])

        // Negative control first: the same plan, tampered to also delete the Oct 1 holding.
        var tampered = p
        let oldDay = try XCTUnwrap(try holdings(context).first { $0.symbol == "OLD" })
        tampered.holdingDeleteIds.append(oldDay.id)
        XCTAssertThrowsError(try PositionsImportService.apply(tampered, context: context, calendar: calendar))
        XCTAssertEqual(try snapshot(context), before, "a refused plan changes nothing")
        // … or to add a holding to another day's value (or to another account).
        var tamperedInsert = p
        let otherDayValue = try XCTUnwrap(try values(context).first { $0.id == oldDay.valuationId })
        tamperedInsert.holdingInserts[0].valuationId = otherDayValue.id
        XCTAssertThrowsError(try PositionsImportService.apply(tamperedInsert, context: context, calendar: calendar))
        XCTAssertEqual(try snapshot(context), before)

        try PositionsImportService.apply(p, context: context, calendar: calendar)
        let after = try snapshot(ModelContext(context.container))

        let newAccountId = try XCTUnwrap(p.newAccounts.first?.id).uuidString
        let updatedValue = try XCTUnwrap(p.valuationUpdates.first?.id).uuidString
        let insertedValue = try XCTUnwrap(p.valuationInserts.first?.id).uuidString
        XCTAssertEqual(p.valuationUpdates.count, 1)
        XCTAssertEqual(p.valuationInserts.count, 1)
        let added: [String: Set<String>] = ["accounts": [newAccountId], "valuations": [insertedValue],
                                            "holdings": Set(p.holdingInserts.map(\.id.uuidString))]
        let removed: [String: Set<String>] = ["holdings": Set(p.holdingDeleteIds.map(\.uuidString))]
        let changed: [String: [String: Set<String>]] = [
            "accounts": [mine.id.uuidString: ["positionsImportKey"]],
            "valuations": [updatedValue: ["value", "note", "sourceRaw", "updatedAt"]],
        ]
        for (entity, rowsBefore) in before {
            let rowsAfter = after[entity] ?? [:]
            XCTAssertEqual(Set(rowsAfter.keys).subtracting(rowsBefore.keys), added[entity] ?? [], "\(entity) added")
            XCTAssertEqual(Set(rowsBefore.keys).subtracting(rowsAfter.keys), removed[entity] ?? [], "\(entity) removed")
            for (id, fields) in rowsBefore {
                guard let now = rowsAfter[id] else { continue }
                let diff = Set(fields.keys.filter { fields[$0] != now[$0] })
                XCTAssertEqual(diff, changed[entity]?[id] ?? [], "\(entity) \(id) changed fields")
            }
        }
        XCTAssertEqual(after["accounts"]?[mine.id.uuidString]?["positionsImportKey"], t("fidelity:5678"))
    }

    // MARK: - P2-GR-6

    /// The plan is applied in one save; a failing save leaves every record as it was (no old
    /// holdings deleted without the new ones).
    func testFailedSaveWritesNothing() throws {
        let (context, mine) = try populatedStore()
        try importFile(into: context, first: .existing(accountId: mine.id))   // holdings exist for the day now
        let before = try snapshot(context)
        let file = parse(Self.fidelity(vti: "\"$60,000.00\""))
        let p = try plan(file, context, targets: [file.accounts[0].id: .existing(accountId: mine.id),
                                                  file.accounts[1].id: .newAccount(name: "ROTH IRA")])
        XCTAssertFalse(p.holdingDeleteIds.isEmpty, "the test has teeth: old holdings would be deleted")
        var saves = 0
        XCTAssertThrowsError(try PositionsImportService.apply(p, context: context, calendar: calendar) { _ in
            saves += 1
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertEqual(saves, 1, "one save attempt")
        XCTAssertEqual(try snapshot(ModelContext(context.container)), before, "saved store unchanged")
        XCTAssertFalse(context.hasChanges, "rolled back")
        XCTAssertEqual(try holdings(context).count, before["holdings"]?.count, "no holding added or lost")
        XCTAssertEqual(try values(context).count, before["valuations"]?.count)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AccountRecord>()), before["accounts"]?.count)
    }

    /// P2-GR-6, success path: the whole plan goes in ONE save (a second save would leave a real store
    /// half applied if it failed).
    func testImportIsExactlyOneSave() throws {
        let (context, mine) = try populatedStore()
        try importFile(into: context, first: .existing(accountId: mine.id))
        let file = parse(Self.fidelity(vti: "\"$61,000.00\""))
        let p = try plan(file, context, targets: [file.accounts[0].id: .existing(accountId: mine.id),
                                                  file.accounts[1].id: .newAccount(name: "ROTH IRA")])
        var saves = 0
        try PositionsImportService.apply(p, context: context, calendar: calendar) { saves += 1; try $0.save() }
        XCTAssertEqual(saves, 1)
        XCTAssertFalse(context.hasChanges, "nothing left unsaved")
    }

    // MARK: - P2-GR-7

    /// Importing the same day twice: one value (same id), holdings = the second file's; another
    /// day's holdings untouched.
    func testSameDayReimportReplacesOnlyThatValuesHoldings() throws {
        let (context, mine) = try populatedStore()
        let oldDay = try XCTUnwrap(try holdings(context).first { $0.symbol == "OLD" }).toDomain()
        let first = try importFile(into: context, first: .existing(accountId: mine.id))
        let valueId = try XCTUnwrap(first.valuationUpdates.first?.id)
        let second = try importFile(Self.fidelity(vti: "\"$60,000.00\""), into: context, first: .existing(accountId: mine.id))
        XCTAssertEqual(second.valuationUpdates.map(\.id), [valueId], "updated in place, same id")
        let own = try holdings(context).filter { $0.valuationId == valueId }
        XCTAssertEqual(own.count, 4, "replaced, not duplicated")
        XCTAssertEqual(Set(own.map(\.id)), Set(second.holdingInserts.map(\.id)))
        XCTAssertEqual(own.first { $0.symbol == "VTI" }?.value, 60000)
        XCTAssertEqual(try values(context).filter { $0.accountId == mine.id && calendar.isDate($0.date, inSameDayAs: day(2026, 10, 12)) }.count, 1)
        XCTAssertEqual(try holdings(context).first { $0.id == oldDay.id }?.toDomain(), oldDay, "another day's holding untouched")
        XCTAssertTrue(second.entries[0].facts.contains { $0.hasPrefix("Replaces the Oct 12 import") }, "\(second.entries[0].facts)")
    }

    /// ACC-GR-13 / -16 (A2): a positions import never creates, compares or changes a balance update.
    /// On an account with a value AND a balance update of the import's day (its type changed), the
    /// import replaces only the value (same id) and its holdings; the balance update stays byte-identical.
    func testPositionsImportNeverTouchesABalanceUpdate() throws {
        let (context, mine) = try populatedStore()
        let update = ValuationRecord(accountId: mine.id, date: day(2026, 10, 12), value: dec("-1203.10"), note: "statement",
                                     sourceRaw: Valuation.balanceSource, createdAt: day(2026, 10, 12), updatedAt: day(2026, 10, 12, 20))
        context.insert(update)
        try context.save()
        let updateRow = { try self.snapshot(ModelContext(context.container))["valuations"]?[update.id.uuidString] }
        let before = try updateRow()
        let value = try XCTUnwrap(try values(context).first { $0.accountId == mine.id && $0.value == 97000 })
        let p = try importFile(into: context, first: .existing(accountId: mine.id))
        XCTAssertEqual(p.valuationUpdates.map(\.id), [value.id], "the value of that day, never the update")
        XCTAssertEqual(p.valuationInserts, [])
        XCTAssertEqual(try updateRow(), before)
        XCTAssertTrue(try holdings(context).allSatisfy { $0.valuationId != update.id })
        // (The sample set has balance updates of its own since A3: the mortgage and the home.)
        XCTAssertTrue(try values(context).filter { $0.accountId == mine.id && $0.sourceRaw == Valuation.balanceSource }
                        .map(\.id) == [update.id])
    }

    // MARK: - P2-GR-8

    /// Quantity, price and cost basis text survive the store ON DISK and backup v4 byte for byte.
    func testExactTextThroughOnDiskStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("positions-\(UUID().uuidString).store")
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        do {
            let container = try PersistenceController.openUncheckedForTests(storeURL: url)
            let context = ModelContext(container)
            let mine = investment(context, "Mine")
            try importFile(into: context, first: .existing(accountId: mine.id))
        }
        let container = try PersistenceController.openUncheckedForTests(storeURL: url)
        let context = ModelContext(container)
        let read = Dictionary(try holdings(context).map { ($0.symbol, $0) }, uniquingKeysWith: { a, _ in a })
        func bytes(_ s: String?) -> [UInt8] { Array((s ?? "<missing>").utf8) }
        XCTAssertEqual(bytes(read["VXUS"]?.quantityText), bytes("0.123456789012"))
        XCTAssertEqual(bytes(read["VXUS"]?.priceText), bytes("61.34"))
        XCTAssertEqual(bytes(read["VXUS"]?.costBasisText), bytes("7"))
        XCTAssertEqual(bytes(read["VTI"]?.quantityText), bytes("212.5"))
        XCTAssertEqual(bytes(read["VTI"]?.priceText), bytes("245.2"))
        XCTAssertEqual(bytes(read["VTI"]?.costBasisText), bytes(Self.longCostBasis))
        XCTAssertEqual(bytes(read["SPAXX"]?.quantityText), bytes(""))
        XCTAssertEqual(read["VXUS"]?.value, dec("7.57"))
        // Display rounding is display only (8 dp shares), never written back.
        XCTAssertEqual(HoldingText.shares("0.123456789012", locale: Locale(identifier: "en_US")), "0.12345679")
        XCTAssertEqual(bytes(try holdings(context).first { $0.symbol == "VXUS" }?.quantityText), bytes("0.123456789012"))

        // Backup v4: the text is written as stored and reads back the same.
        let json = try BackupCodec.encode(try BackupService.makeDocument(context: context, now: now))
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertTrue(text.contains("\"quantity\" : \"0.123456789012\"") || text.contains("\"quantity\":\"0.123456789012\""), text)
        XCTAssertTrue(text.contains(Self.longCostBasis))
        let decoded = try BackupCodec.decode(json)
        XCTAssertEqual(decoded.schemaVersion, BackupDocument.currentSchemaVersion)
        XCTAssertEqual(bytes(decoded.holdings.first { $0.symbol == "VXUS" }?.quantityText), bytes("0.123456789012"))
        XCTAssertEqual(bytes(decoded.holdings.first { $0.symbol == "VTI" }?.costBasisText), bytes(Self.longCostBasis))
    }

    // MARK: - P2-GR-9

    /// Each holding value is in cents and the imported value is exactly their sum.
    func testHoldingsAddUpToTheValue() throws {
        let context = try makeContext()
        let mine = investment(context, "Mine")
        let p = try importFile(Self.fidelity(vti: "$52105.005"), into: context, first: .existing(accountId: mine.id),
                               second: .newAccount(name: "ROTH IRA"))
        for v in try values(context) {
            let own = try holdings(context).filter { $0.valuationId == v.id }
            XCTAssertFalse(own.isEmpty)
            XCTAssertEqual(own.reduce(Decimal(0)) { $0 + $1.value }, v.value, "Σ holdings = value (\(v.value))")
            XCTAssertTrue(own.allSatisfy { Valuation.normalize($0.value) == $0.value }, "cents")
        }
        let mineValue = try XCTUnwrap(try values(context).first { $0.accountId == mine.id })
        XCTAssertEqual(mineValue.value, dec("56202.69"), "4210.11 + 52105.01 + 7.57 − 120")
        XCTAssertEqual(mineValue.sourceRaw, "positionsFile")
        XCTAssertEqual(mineValue.note, "Imported from Fidelity file")
        XCTAssertEqual(p.resultLine(calendar: calendar, day: day(2026, 10, 12)), "Imported 5 holdings into 2 accounts for Oct 12.")
    }

    // MARK: - P2-GR-10 / P2-GR-11

    /// Backup v4 → restore keeps every holding field (against literals) and the import key; restore
    /// replaces the old store's holdings; the confirmation counts them; erase removes them.
    func testBackupRoundTripsHoldingsAndRestoreEraseCoverThem() throws {
        let source = try makeContext()
        let mine = investment(source, "Mine")
        try importFile(into: source, first: .existing(accountId: mine.id))
        let orphan = HoldingRecord(valuationId: UUID(), accountId: mine.id, symbol: "ORPH", value: dec("1.5"),
                                   kindRaw: "futureKind", sortOrder: 9, createdAt: day(2026, 1, 2))
        source.insert(orphan)
        try source.save()
        let document = try BackupService.makeDocument(context: source, now: now)
        XCTAssertEqual(document.holdings.count, 5, "4 imported + the orphan")
        let decoded = try BackupCodec.decode(try BackupCodec.encode(document))

        let target = try makeContext()
        let stale = investment(target, "Old")
        try importFile(into: target, first: .existing(accountId: stale.id))
        try BackupService.restore(BackupService.BackupPackage(document: decoded, receipts: [:], missingReceipts: []), context: target)
        defer { try? BackupService.replaceReceipts(with: [:]) }
        let restored = try holdings(target)
        XCTAssertEqual(restored.count, 5, "the old store's holdings are replaced")
        XCTAssertFalse(restored.contains { $0.accountId == stale.id })
        let vti = try XCTUnwrap(restored.first { $0.symbol == "VTI" })
        let value = try XCTUnwrap(try values(target).first)
        XCTAssertEqual(vti.valuationId, value.id)
        XCTAssertEqual(vti.accountId, mine.id)
        XCTAssertEqual(vti.name, "VANGUARD TOTAL STK MKT")
        XCTAssertEqual(vti.quantityText, "212.5")
        XCTAssertEqual(vti.priceText, "245.2")
        XCTAssertEqual(vti.value, dec("52105"))
        XCTAssertEqual(vti.costBasisText, Self.longCostBasis)
        XCTAssertEqual(vti.kindRaw, "security")
        XCTAssertEqual(vti.sortOrder, 1)
        XCTAssertEqual(vti.createdAt, now)
        XCTAssertFalse(vti.isSample)
        let cash = try XCTUnwrap(restored.first { $0.symbol == "SPAXX" })
        XCTAssertEqual([cash.kindRaw, cash.quantityText, cash.priceText, cash.costBasisText], ["cash", "", "", ""])
        XCTAssertEqual(restored.first { $0.name == "" && $0.symbol == "Pending Activity" }?.value, dec("-120"))
        XCTAssertEqual(restored.first { $0.symbol == "Pending Activity" }?.kindRaw, "pending")
        let restoredOrphan = try XCTUnwrap(restored.first { $0.id == orphan.id })
        XCTAssertEqual([restoredOrphan.kindRaw, "\(restoredOrphan.value)", "\(restoredOrphan.sortOrder)"], ["futureKind", "1.5", "9"])
        XCTAssertEqual(restoredOrphan.createdAt, day(2026, 1, 2))
        XCTAssertEqual(try target.fetch(FetchDescriptor<AccountRecord>()).map(\.positionsImportKey), ["fidelity:5678"])
        XCTAssertEqual(BackupService.recordCounts(context: target).holdings, 5)

        try BackupService.eraseAllData(context: target)
        XCTAssertEqual(try holdings(target).count, 0, "erase covers holdings")
        XCTAssertEqual(try ModelContext(target.container).fetchCount(FetchDescriptor<HoldingRecord>()), 0)
    }

    /// A restore that fails half-way (staging the receipts) keeps every holding.
    func testFailedRestoreKeepsHoldings() throws {
        let target = try makeContext()
        let mine = investment(target, "Mine")
        try importFile(into: target, first: .existing(accountId: mine.id))
        let before = try holdings(target).toDomain().sorted { $0.id.uuidString < $1.id.uuidString }
        let document = BackupDocument(holdings: [Holding(valuationId: UUID(), accountId: UUID(), value: 5)])
        var failing = BackupService.ReceiptFileOperations.live
        failing.write = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let receipts = FileManager.default.temporaryDirectory
            .appendingPathComponent("positions-restore-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        XCTAssertThrowsError(try BackupService.restore(
            BackupService.BackupPackage(document: document, receipts: ["x.jpg": Data([1])], missingReceipts: []),
            context: target, receiptsDirectory: receipts, fileOperations: failing))
        let fresh = try ModelContext(target.container).fetch(FetchDescriptor<HoldingRecord>()).toDomain()
        XCTAssertEqual(fresh.sorted { $0.id.uuidString < $1.id.uuidString }, before, "saved store unchanged")
    }

    // MARK: - P2-GR-12

    /// Deleting a value deletes exactly its holdings, in the same save; another value's holdings and
    /// orphan holdings stay (and orphans are backed up, never swept by an import or Clear).
    func testDeleteValueTakesItsHoldingsAndOrphansStay() throws {
        let (context, mine) = try populatedStore()
        try importFile(into: context, first: .existing(accountId: mine.id))
        let oct12 = try XCTUnwrap(try values(context).first { $0.accountId == mine.id && $0.sourceRaw == "positionsFile" })
        XCTAssertEqual(ValuationService.holdingCount(ofValuation: oct12.id, context: context), 4)
        let othersBefore = try holdings(context).filter { $0.valuationId != oct12.id }.toDomain()
        XCTAssertTrue(try ValuationService.delete(id: oct12.id, context: context))
        let fresh = ModelContext(context.container)
        XCTAssertFalse(try fresh.fetch(FetchDescriptor<HoldingRecord>()).contains { $0.valuationId == oct12.id })
        XCTAssertEqual(Set(try fresh.fetch(FetchDescriptor<HoldingRecord>()).toDomain()), Set(othersBefore),
                       "every other holding (another day, the orphan, sample) kept")
        XCTAssertFalse(try fresh.fetch(FetchDescriptor<ValuationRecord>()).contains { $0.id == oct12.id })

        // The orphan: in backups, through another import and Clear sample data.
        let orphanId = try XCTUnwrap(try holdings(context).first { $0.symbol == "ORPH" }).id
        XCTAssertTrue(try BackupService.makeDocument(context: context, now: now).holdings.contains { $0.id == orphanId })
        try importFile(Self.fidelity(date: "Oct-13-2026"), into: context, first: .existing(accountId: mine.id))
        try SampleDataService.clear(context: context)
        XCTAssertTrue(try holdings(context).contains { $0.id == orphanId }, "orphan never auto-deleted")
    }

    // MARK: - P2-GR-13

    /// Sample holdings are flagged, sit on the sample Brokerage's latest value, add up to it, are
    /// left out of backups and removed alone by Clear. A user import onto a sample account keeps the
    /// account (un-flagged), its value and holdings — on a new day and on a sample value's day.
    func testSampleHoldingsScope() throws {
        let sampleNow = RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
        for onSampleDay in [false, true] {
            let context = try makeContext()
            DefaultDataSeeder.seedIfNeeded(in: context)
            try SampleDataService.load(context: context, now: sampleNow)
            let sample = try holdings(context)
            XCTAssertEqual(sample.count, 5)
            XCTAssertTrue(sample.allSatisfy(\.isSample))
            let brokerage = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Brokerage" })
            let latest = try XCTUnwrap(try values(context).filter { $0.accountId == brokerage.id }.max { $0.date < $1.date })
            XCTAssertTrue(sample.allSatisfy { $0.valuationId == latest.id && $0.accountId == brokerage.id })
            XCTAssertEqual(sample.reduce(Decimal(0)) { $0 + $1.value }, latest.value)
            XCTAssertTrue(sample.contains { h in
                let fraction = h.quantityText.split(separator: ".").dropFirst().first?.count ?? 0
                return h.symbol == "AAPL" && fraction > 4 && fraction <= 8 },
                          "fractional shares to 8 dp: \(sample.map(\.quantityText))")
            XCTAssertEqual(try BackupService.makeDocument(context: context, now: sampleNow).holdings.count, 0, "not in backups")

            // The user's import onto the sample Brokerage.
            let fileDay = onSampleDay ? latest.date : day(2026, 9, 10)
            let file = parse(Self.fidelity())
            let p = PositionsImportPlan.make(file: file, targets: [file.accounts[0].id: .existing(accountId: brokerage.id)],
                                             day: fileDay, accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                                             valuations: try values(context).toDomain(), holdings: try holdings(context).toDomain(),
                                             calendar: calendar, now: sampleNow)
            XCTAssertEqual(p.holdingDeleteIds.count, onSampleDay ? 5 : 0, "on a sample day the sample holdings are replaced")
            try PositionsImportService.apply(p, context: context, calendar: calendar)
            let userValueId = try XCTUnwrap((p.valuationInserts + p.valuationUpdates).first?.id)
            XCTAssertEqual(try BackupService.makeDocument(context: context, now: sampleNow).holdings.count, 4, "the user's are")

            try SampleDataService.clear(context: context)
            let kept = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == brokerage.id },
                                     "a user import keeps its sample account")
            XCTAssertFalse(kept.isSample)
            XCTAssertEqual(try values(context).map(\.id), [userValueId])
            XCTAssertFalse(try XCTUnwrap(try values(context).first).isSample)
            let left = try holdings(context)
            XCTAssertEqual(left.count, 4)
            XCTAssertTrue(left.allSatisfy { !$0.isSample && $0.valuationId == userValueId })
            XCTAssertFalse(SampleDataService.hasSampleData(context: context))
        }
    }

    // MARK: - P2-GR-16

    /// Only "<preset>:<last 4>" of a file's account number is stored — nowhere the full number —
    /// and reading the file copies nothing into the app.
    func testStoredKeyIsPresetAndLastFour() throws {
        let context = try makeContext()
        let mine = investment(context, "Mine")
        try importFile(into: context, first: .existing(accountId: mine.id), second: .newAccount(name: "ROTH IRA"))
        let keys = try context.fetch(FetchDescriptor<AccountRecord>()).map(\.positionsImportKey).sorted()
        XCTAssertEqual(keys, ["fidelity:5678", "fidelity:9012"])
        for (entity, rows) in try snapshot(context) {
            for (id, fields) in rows {
                // Text fields (ids and dates are random/hex and can't hold a number by chance here).
                for (field, value) in fields where value.hasPrefix("String:") {
                    // Any 5+ character piece of either full number ("ZQ7315678", "ZQ7319012").
                    XCTAssertFalse(["ZQ73", "Q731", "73156", "73190", "31567", "31901"].contains { value.contains($0) },
                                   "\(entity) \(id).\(field) = \(value)")
                }
            }
        }
        let json = String(decoding: try BackupCodec.encode(try BackupService.makeDocument(context: context, now: now)), as: UTF8.self)
        XCTAssertFalse(json.contains("ZQ7315678") || json.contains("ZQ7319012") || json.contains("Q731"))

        // Read in place: the app's own folders get no copy.
        let fm = FileManager.default
        let appFolders = [fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                          fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                          fm.urls(for: .cachesDirectory, in: .userDomainMask)[0],
                          fm.temporaryDirectory]
        func listing() -> [String] {
            appFolders.flatMap { folder in
                (fm.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).map(\.path)
            }.sorted()
        }
        let source = fm.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).csv")
        try Data(Self.fidelity().utf8).write(to: source)
        defer { try? fm.removeItem(at: source) }
        let filesBefore = listing()
        _ = try PositionsImportService.read(url: source, preset: .fidelity, calendar: calendar)
        XCTAssertEqual(listing(), filesBefore, "the file is not copied into the app")
    }

    // MARK: - P2-GR-17

    /// An unknown `kindRaw` (and source) from a newer build survives an import of another day
    /// verbatim and reads as a security.
    func testUnknownKindKeptThroughAnotherDaysImport() throws {
        let context = try makeContext()
        let mine = investment(context, "Mine")
        let oct1 = ValuationRecord(accountId: mine.id, date: day(2026, 10, 1), value: 10, sourceRaw: "brokerFeedV9")
        context.insert(oct1)
        let future = HoldingRecord(valuationId: oct1.id, accountId: mine.id, symbol: "NFT", value: 10, kindRaw: "futureKind")
        context.insert(future)
        try context.save()
        let before = future.toDomain()
        try importFile(into: context, first: .existing(accountId: mine.id))
        let fresh = ModelContext(context.container)
        let kept = try XCTUnwrap(try fresh.fetch(FetchDescriptor<HoldingRecord>()).first { $0.id == before.id })
        XCTAssertEqual(kept.toDomain(), before)
        XCTAssertEqual(kept.kindRaw, "futureKind")
        XCTAssertEqual(kept.toDomain().kind, .security, "shown as a security")
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<ValuationRecord>()).first { $0.id == oct1.id }?.sourceRaw, "brokerFeedV9")
    }

    // MARK: - Store changed since the preview (sign-off finding 10)

    /// A plan made before the store changed is refused and writes nothing: a holding added to the
    /// value it replaces (it would survive next to the new ones), and a target archived or turned
    /// into a checking account since.
    func testStoreChangedSincePlanIsRefused() throws {
        let context = try makeContext()
        let mine = investment(context, "Mine")
        let first = try importFile(into: context, first: .existing(accountId: mine.id))
        let valueId = try XCTUnwrap(first.valuationInserts.first?.id)
        let file = parse(Self.fidelity(vti: "\"$60,000.00\""))
        let targets: [String: PositionsImportTarget] = [file.accounts[0].id: .existing(accountId: mine.id)]

        // 1. A holding added to the replaced value after planning.
        var p = try plan(file, context, targets: targets)
        context.insert(HoldingRecord(valuationId: valueId, accountId: mine.id, symbol: "LATE", value: 1))
        try context.save()
        var before = try snapshot(context)
        XCTAssertThrowsError(try PositionsImportService.apply(p, context: context, calendar: calendar))
        XCTAssertEqual(try snapshot(ModelContext(context.container)), before)

        // 2. The target archived, then changed to checking, after planning.
        p = try plan(file, context, targets: targets)
        for change in [{ mine.isArchived = true }, { mine.isArchived = false; mine.typeRaw = "checking" }] {
            change()
            try context.save()
            before = try snapshot(context)
            XCTAssertThrowsError(try PositionsImportService.apply(p, context: context, calendar: calendar))
            XCTAssertEqual(try snapshot(ModelContext(context.container)), before)
        }
    }

    // MARK: - P2-GR-15 (app side)

    /// A file over 5 MB is refused by its size, before its contents are read.
    func testTooLargeFileRefusedBeforeReading() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("huge-\(UUID().uuidString).csv")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(PositionsCSV.maxBytes + 1))   // sparse: nothing to read
        try handle.close()
        let read = try PositionsImportService.readContents(of: url, fileName: "huge.csv", preset: .fidelity, calendar: calendar)
        XCTAssertEqual(read.file.accounts.count, 0)
        XCTAssertEqual(read.file.failure, PositionsCSV.tooLargeMessage)
    }

    // MARK: - I4 part 2a: investment OFX → the same positions pipeline

    /// An investment OFX (1.x SGML, Fidelity-like): two positions, a fund missing from SECLIST, cash.
    /// `bank` adds a checking statement (a mixed file).
    nonisolated static func investmentOFX(currency: String = "USD", bank: Bool = false) -> String {
        let checking = bank ? """
            <BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>USD<BANKACCTFROM><BANKID>1<ACCTID>55554321<ACCTTYPE>CHECKING</BANKACCTFROM>\r
            <BANKTRANLIST><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20261005<TRNAMT>-25.00<FITID>B1<NAME>COFFEE</STMTTRN></BANKTRANLIST>\r
            </STMTRS></STMTTRNRS></BANKMSGSRSV1>\r

            """ : ""
        return """
            OFXHEADER:100\r
            DATA:OFXSGML\r
            VERSION:102\r
            \r
            <OFX><SIGNONMSGSRSV1><SONRS><STATUS><CODE>0<SEVERITY>INFO</STATUS><FI><ORG>Fidelity<FID>7776</FI></SONRS></SIGNONMSGSRSV1>\r
            \(checking)<INVSTMTMSGSRSV1><INVSTMTTRNRS><INVSTMTRS><DTASOF>20261012160000.000[-4:EDT]<CURDEF>\(currency)\r
            <INVACCTFROM><BROKERID>fidelity.com<ACCTID>Z12345678</INVACCTFROM>\r
            <INVTRANLIST><INCOME><INVTRAN><FITID>T2<DTTRADE>20260930</INVTRAN><SECID><UNIQUEID>31617H102<UNIQUEIDTYPE>CUSIP</SECID><INCOMETYPE>DIV<TOTAL>12.34</INCOME></INVTRANLIST>\r
            <INVPOSLIST>\r
            <POSMF><INVPOS><SECID><UNIQUEID>922908769<UNIQUEIDTYPE>CUSIP</SECID><UNITS>212.123456789012<UNITPRICE>245.20<MKTVAL>52012.67<DTPRICEASOF>20261012</INVPOS></POSMF>\r
            <POSMF><INVPOS><SECID><UNIQUEID>31617H102<UNIQUEIDTYPE>CUSIP</SECID><UNITS>100<UNITPRICE>200.00<MKTVAL>20100.00<DTPRICEASOF>20261012</INVPOS></POSMF>\r
            <POSDEBT><INVPOS><SECID><UNIQUEID>912828ZZ9<UNIQUEIDTYPE>CUSIP</SECID><UNITS>10000<UNITPRICE>99.5<MKTVAL>9950.00</INVPOS></POSDEBT>\r
            </INVPOSLIST>\r
            <INVBAL><AVAILCASH>1523.45</INVBAL>\r
            </INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1>\r
            <SECLISTMSGSRSV1><SECLIST>\r
            <MFINFO><SECINFO><SECID><UNIQUEID>922908769<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>VANGUARD TOTAL STK MKT IDX ETF<TICKER>VTI</SECINFO></MFINFO>\r
            <MFINFO><SECINFO><SECID><UNIQUEID>31617H102<UNIQUEIDTYPE>CUSIP</SECID><SECNAME>FIDELITY 500 INDEX FUND<TICKER>FXAIX</SECINFO></MFINFO>\r
            </SECLIST></SECLISTMSGSRSV1></OFX>\r

            """
    }

    private func prepareOFX(_ context: ModelContext, _ text: String, positionsFirst: Bool = false) throws -> ImportService.Prepared {
        ImportService.prepare([ImportService.PickedFile(fileName: "Fidelity.qfx", data: Data(text.utf8))], kinds: [nil],
                              existing: try ImportService.existing(context: context), now: now,
                              remembered: ImportService.Remembered(), positionsFirst: positionsFirst)
    }

    /// I4 part 2a (IMP-44; P2-GR-4, -5, -7, -8, -9 for an OFX): an investment-only OFX goes to the positions
    /// preview (writes nothing), and Import changes exactly its plan's records — the mapped account's key
    /// `ofx:5678`, that day's value (updated in place), its new holdings — and nothing else, field for
    /// field. The file's text is kept, cost basis stays empty, Σ holdings = the value; a same-day re-import
    /// replaces only those holdings. Negative control: the plan tampered to touch another day is refused.
    func testInvestmentOFXImportChangesOnlyThePlansRecords() throws {
        let (context, mine) = try populatedStore()
        let before = try snapshot(context)

        // Detection → the existing positions preview, from the same bytes.
        let prepared = try prepareOFX(context, Self.investmentOFX())
        guard case let .positions(picked, preset) = prepared else { return XCTFail("\(prepared)") }
        XCTAssertEqual(preset, .ofx)
        let pending = try PositionsImportFlow.prepare(data: picked.data, fileName: picked.fileName, preset: .ofx, context: context)
        let file = pending.read.file
        XCTAssertNil(file.failure)
        XCTAssertEqual(pending.read.daySource, .content)
        XCTAssertEqual(file.accounts.map(\.fileAccountId), ["5678"])
        XCTAssertEqual(file.accounts[0].rows.map(\.name), ["VANGUARD TOTAL STK MKT IDX ETF", "FIDELITY 500 INDEX FUND", "912828ZZ9", "Cash"])
        XCTAssertEqual(file.warningItems.count, 2, "the off MKTVAL and the CUSIP-only bond are flagged")
        XCTAssertTrue(file.footnotes.contains(PositionsOFX.transactionsNote(1)))
        let day = try XCTUnwrap(pending.read.suggestedDay)
        XCTAssertTrue(calendar.isDate(day, inSameDayAs: self.day(2026, 10, 12)))
        XCTAssertEqual(pending.initialTargets, [file.accounts[0].id: .skip], "no account has the key yet")
        XCTAssertEqual(try snapshot(context), before, "reading and previewing write nothing")
        XCTAssertFalse(context.hasChanges)

        let p = try plan(file, context, targets: [file.accounts[0].id: .existing(accountId: mine.id)], day: day)
        XCTAssertTrue(p.canImport, "\(p.blockingIssues)")
        XCTAssertEqual(p.valuationUpdates.count, 1, "the typed Oct 12 value is updated in place")
        XCTAssertEqual(p.valuationInserts, [])
        XCTAssertEqual(p.newAccounts, [])

        // Negative controls: another day's holding deleted, or a holding added to another day's value.
        let oldDay = try XCTUnwrap(try holdings(context).first { $0.symbol == "OLD" })
        var tampered = p
        tampered.holdingDeleteIds.append(oldDay.id)
        XCTAssertThrowsError(try PositionsImportService.apply(tampered, context: context, calendar: calendar))
        var tamperedInsert = p
        tamperedInsert.holdingInserts[0].valuationId = oldDay.valuationId
        XCTAssertThrowsError(try PositionsImportService.apply(tamperedInsert, context: context, calendar: calendar))
        XCTAssertEqual(try snapshot(context), before, "a refused plan changes nothing")

        try PositionsImportService.apply(p, context: context, calendar: calendar)
        let after = try snapshot(ModelContext(context.container))
        let updatedValue = try XCTUnwrap(p.valuationUpdates.first?.id).uuidString
        let added: [String: Set<String>] = ["holdings": Set(p.holdingInserts.map(\.id.uuidString))]
        let changed: [String: [String: Set<String>]] = [
            "accounts": [mine.id.uuidString: ["positionsImportKey"]],
            "valuations": [updatedValue: ["value", "note", "sourceRaw", "updatedAt"]],
        ]
        for (entity, rowsBefore) in before {
            let rowsAfter = after[entity] ?? [:]
            XCTAssertEqual(Set(rowsAfter.keys).subtracting(rowsBefore.keys), added[entity] ?? [], "\(entity) added")
            XCTAssertEqual(Set(rowsBefore.keys).subtracting(rowsAfter.keys), [], "\(entity) removed")
            for (id, fields) in rowsBefore {
                guard let now = rowsAfter[id] else { continue }
                let diff = Set(fields.keys.filter { fields[$0] != now[$0] })
                XCTAssertEqual(diff, changed[entity]?[id] ?? [], "\(entity) \(id) changed fields")
            }
        }
        XCTAssertEqual(after["accounts"]?[mine.id.uuidString]?["positionsImportKey"], t("ofx:5678"), "the bank downloads' key scheme")
        XCTAssertEqual(HoldingText.footer(positionsImportKey: "ofx:5678"), "From an OFX download. Values are from the file, not live prices.")
        XCTAssertEqual(after["valuations"]?[updatedValue]?["value"], t(dec("83586.12")))
        XCTAssertEqual(after["valuations"]?[updatedValue]?["sourceRaw"], t(Valuation.positionsFileSource))
        let own = try holdings(context).filter { $0.valuationId.uuidString == updatedValue }.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(own.map(\.quantityText), ["212.123456789012", "100", "10000", ""], "the file's text")
        XCTAssertEqual(own.map(\.priceText), ["245.2", "200", "99.5", ""])
        XCTAssertEqual(own.map(\.costBasisText), ["", "", "", ""], "OFX has no cost basis: never guessed")
        XCTAssertEqual(own.map(\.kindRaw), ["security", "security", "security", "cash"])
        XCTAssertEqual(own.reduce(Decimal(0)) { $0 + $1.value }, dec("83586.12"), "Σ holdings = the value")

        // The next import of this file pre-selects the account by its key; the same day replaces only its holdings.
        let again = try PositionsImportFlow.prepare(data: picked.data, fileName: picked.fileName, preset: .ofx, context: context)
        XCTAssertEqual(again.initialTargets, [file.accounts[0].id: .existing(accountId: mine.id)])
        let second = try plan(again.read.file, context, targets: again.initialTargets, day: day)
        XCTAssertEqual(second.valuationUpdates.map(\.id.uuidString), [updatedValue], "same value, same id")
        XCTAssertEqual(Set(second.holdingDeleteIds), Set(own.map(\.id)), "exactly that value's holdings")
        try PositionsImportService.apply(second, context: context, calendar: calendar)
        XCTAssertEqual(Set(try holdings(context).filter { $0.valuationId.uuidString == updatedValue }.map(\.id)),
                       Set(second.holdingInserts.map(\.id)), "replaced, not duplicated")
        XCTAssertNotNil(try holdings(context).first { $0.id == oldDay.id }, "another day's holding untouched")
    }

    /// I4 part 2a: a mixed OFX (bank + investment) imports its bank part as transactions and says the
    /// positions were left out; from Update Values (`positionsFirst`) it goes to the positions preview.
    /// An investment part in another currency is refused. Nothing is written by any of them.
    func testMixedAndOtherCurrencyInvestmentOFXRoute() throws {
        let (context, _) = try populatedStore()
        let before = try snapshot(context)
        let mixed = Self.investmentOFX(bank: true)
        guard case let .transactions(session) = try prepareOFX(context, mixed) else { return XCTFail("the bank part is a transactions import") }
        XCTAssertEqual(session.positionsLeftOut, [0])
        XCTAssertEqual(session.parsed.first?.rows.map(\.description), ["COFFEE"])
        XCTAssertEqual(ImportService.investmentPositionsLeftOut,
                       "This file also has investment positions — import it again from Update Values to add them.")
        guard case .positions(_, .ofx) = try prepareOFX(context, mixed, positionsFirst: true) else { return XCTFail("Update Values → positions") }
        let pending = try PositionsImportFlow.prepare(data: Data(mixed.utf8), fileName: "Fidelity.qfx", preset: .ofx, context: context)
        XCTAssertTrue(pending.read.file.footnotes.contains(PositionsOFX.bankPartNote))
        // A bank-only OFX from Update Values is still a transactions import.
        guard case let .transactions(plain) = try prepareOFX(context, Self.investmentOFX(bank: true)
            .replacingOccurrences(of: #"<INVSTMTMSGSRSV1>[\s\S]*</INVSTMTMSGSRSV1>"#, with: "", options: .regularExpression),
            positionsFirst: true) else { return XCTFail("no positions: transactions") }
        XCTAssertEqual(plain.positionsLeftOut, [])
        // Another currency: refused, not converted.
        guard case let .refused(refusal) = try prepareOFX(context, Self.investmentOFX(currency: "CAD")) else { return XCTFail("CAD") }
        XCTAssertEqual(refusal, .otherCurrency(file: "CAD", app: "USD"))
        XCTAssertEqual(try snapshot(context), before)
        XCTAssertFalse(context.hasChanges)
    }
}
