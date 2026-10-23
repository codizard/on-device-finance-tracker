import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Guardrail GR-1 (docs/GUARDRAILS.md): the current build opens a store written by each released
/// build, keeps every record field for field, and can still READ every record (no silent fallback).
/// The fixtures in `App/MigrationFixtures/<version>/` are real stores written by that version's code
/// (see the README there) — never edited by hand.
///
/// Each test opens a COPY in its own temp folder: opening a store may migrate the file, and a
/// fixture must stay as the old app wrote it.
@MainActor
final class MigrationGuardrailTests: XCTestCase {
    private static let fixturesRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../MigrationFixtures").standardizedFileURL

    /// Every released schema with a fixture. Add new versions here (GR-2 checks the list is complete).
    static let versions = ["v0.2", "v0.3", "v0.4", "v0.5"]

    /// The generator's fixed `now` per fixture (see its StoreFixtureGenerator source).
    static let fixtureDates = ["v0.2": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.3": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.4": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.5": Date(timeIntervalSinceReferenceDate: 813_000_000)]

    /// Fixtures written after the household release (0.3): they carry owners, partner name and every
    /// schedule kind, checked by `testHouseholdDataReadsAsWritten`. Every fixture after v0.2 must.
    static var householdVersions: [String] { versions.filter { $0 != "v0.2" } }

    /// Fixtures written before portfolio P1 (0.4): no `ValuationRecord`, no investment kinds.
    static let prePortfolioVersions: Set<String> = ["v0.2", "v0.3"]

    /// Fixtures written by portfolio P1 (0.4) or later: investment kinds and recorded values, checked
    /// by `testPortfolioDataReadsAsWritten`. Every fixture after v0.3 must.
    static var portfolioVersions: [String] { versions.filter { !prePortfolioVersions.contains($0) } }

    /// Fixtures written before portfolio P2a (holdings): no `HoldingRecord`, no `positionsImportKey`.
    static let preHoldingsVersions: Set<String> = ["v0.2", "v0.3", "v0.4"]

    /// Fixtures written by portfolio P2a (0.5) or later: holdings and positions-import keys, checked
    /// by `testHoldingsDataReadsAsWritten`. Every fixture after v0.4 must.
    static var holdingsVersions: [String] { versions.filter { !preHoldingsVersions.contains($0) } }

    /// Manifest entity key → model name in schema.txt. A fixture's manifest has the keys of the
    /// entities ITS schema.txt lists (v0.2/v0.3 have no `valuations`).
    static let entityNames = ["accounts": "AccountRecord", "categories": "CategoryRecord",
                              "transactions": "TransactionRecord", "recurringRules": "RecurringRuleRecord",
                              "budgets": "BudgetRecord", "settings": "AppSettingsRecord",
                              "valuations": "ValuationRecord", "holdings": "HoldingRecord"]

    private var temp: URL!
    /// Containers stay open until the test ends; then the temp folder goes.
    private var openContainers: [ModelContainer] = []

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("gr1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        openContainers.removeAll()
        // Only the test's own temp copy is removed.
        if let temp, temp.lastPathComponent.hasPrefix("gr1-") { try? FileManager.default.removeItem(at: temp) }
    }

    /// Manifest format 1 (v0.2): every value as a string, arrays joined with "|", nil as "nil".
    private func s(_ v: Any?) -> String {
        guard let v else { return "nil" }
        switch v {
        case let d as Date: return String(d.timeIntervalSinceReferenceDate)
        case let d as Decimal: return "\(d)"
        case let a as [String]: return a.joined(separator: "|")
        default: return "\(v)"
        }
    }

    /// Manifest format 2 (v0.3+): typed JSON values, exactly as the generator writes them
    /// (`StoreFixtureGenerator.j` in the fixture folder) — UUID string, Date as a number, Decimal as
    /// its exact string, Bool/Int as JSON, nil as null, [String] as an array.
    private func j(_ v: Any?) -> Any {
        guard let v else { return NSNull() }
        switch v {
        case let u as UUID: return u.uuidString
        case let d as Date: return d.timeIntervalSinceReferenceDate
        case let d as Decimal: return "\(d)"
        case let b as Bool: return b
        case let i as Int: return i
        case let a as [String]: return a
        case let s as String: return s
        default: return "\(v)"
        }
    }

    /// One canonical text per JSON value, so a manifest value and a current value compare exactly
    /// (null ≠ "nil", ["a|b"] ≠ ["a", "b"], true ≠ 1).
    private func canonical(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "<unencodable \(value)>" }
        return text
    }

    private struct Manifest {
        var format: Int
        /// entity key → records → field → value (format 1 as written, format 2 canonical JSON).
        var rows: [String: [[String: String]]]
    }

    private func manifest(_ version: String) throws -> Manifest {
        let url = Self.fixturesRoot.appendingPathComponent(version).appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: url)
        let top = try JSONSerialization.jsonObject(with: data)
        if let object = top as? [String: Any], let format = object["format"] as? Int {
            XCTAssertEqual(format, 2, "\(version): unknown manifest format")
            let entities = try XCTUnwrap(object["entities"] as? [String: [[String: Any]]], "\(version): entities")
            return Manifest(format: 2, rows: entities.mapValues { $0.map { $0.mapValues(canonical) } })
        }
        return Manifest(format: 1, rows: try JSONDecoder().decode([String: [[String: String]]].self, from: data))
    }

    /// A copy of the version's store in its own temp subfolder, opened the way the app opens stores
    /// (`PersistenceController.configuration`).
    private func openCopy(of version: String) throws -> ModelContext {
        let folder = temp.appendingPathComponent(version, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = folder.appendingPathComponent("FinanceTracker.store")
        try FileManager.default.copyItem(
            at: Self.fixturesRoot.appendingPathComponent(version).appendingPathComponent("FinanceTracker.store"), to: store)
        let container = try PersistenceController.openUncheckedForTests(storeURL: store)
        openContainers.append(container)
        return container.mainContext
    }

    /// Every stored field of every current record, as raw values. Only the fields a manifest
    /// recorded are compared (an old fixture doesn't know newer columns; those are checked apart).
    private func records(_ ctx: ModelContext) throws -> [String: [[String: Any?]]] {
        var m: [String: [[String: Any?]]] = [:]
        m["accounts"] = try ctx.fetch(FetchDescriptor<AccountRecord>()).map { r in
            ["id": r.id, "name": r.name, "typeRaw": r.typeRaw, "openingBalance": r.openingBalance,
             "isArchived": r.isArchived, "sortOrder": r.sortOrder, "isSample": r.isSample, "createdAt": r.createdAt,
             "ownerRaw": r.ownerRaw, "investmentKindRaw": r.investmentKindRaw,
             "positionsImportKey": r.positionsImportKey]
        }
        m["categories"] = try ctx.fetch(FetchDescriptor<CategoryRecord>()).map { r in
            ["id": r.id, "name": r.name, "parentId": r.parentId, "symbolName": r.symbolName, "colorHex": r.colorHex,
             "isArchived": r.isArchived, "sortOrder": r.sortOrder]
        }
        m["transactions"] = try ctx.fetch(FetchDescriptor<TransactionRecord>()).map { r in
            ["id": r.id, "date": r.date, "amount": r.amount, "typeRaw": r.typeRaw, "categoryId": r.categoryId,
             "merchant": r.merchant, "accountId": r.accountId, "toAccountId": r.toAccountId, "notes": r.notes,
             "receiptId": r.receiptId, "receiptFileName": r.receiptFileName, "receiptCreatedAt": r.receiptCreatedAt,
             "receiptOCRText": r.receiptOCRText, "tags": r.tags, "recurringRuleId": r.recurringRuleId,
             "needsReview": r.needsReview, "isSample": r.isSample, "createdAt": r.createdAt, "updatedAt": r.updatedAt]
        }
        m["recurringRules"] = try ctx.fetch(FetchDescriptor<RecurringRuleRecord>()).map { r in
            ["id": r.id, "name": r.name, "amount": r.amount, "typeRaw": r.typeRaw, "categoryId": r.categoryId,
             "accountId": r.accountId, "toAccountId": r.toAccountId, "merchant": r.merchant,
             "frequencyJSON": r.frequencyJSON, "startDate": r.startDate, "endDate": r.endDate, "modeRaw": r.modeRaw,
             "lastProcessedDate": r.lastProcessedDate, "isActive": r.isActive, "isSample": r.isSample]
        }
        m["budgets"] = try ctx.fetch(FetchDescriptor<BudgetRecord>()).map { r in
            ["id": r.id, "categoryId": r.categoryId, "monthlyLimit": r.monthlyLimit, "isSample": r.isSample,
             "createdAt": r.createdAt]
        }
        m["settings"] = try ctx.fetch(FetchDescriptor<AppSettingsRecord>()).map { r in
            ["id": r.id, "hasSeededDefaults": r.hasSeededDefaults, "currencyCode": r.currencyCode,
             "appLockEnabled": r.appLockEnabled, "lastUsedAccountId": r.lastUsedAccountId,
             "lastUsedCategoryId": r.lastUsedCategoryId, "createdAt": r.createdAt, "partnerName": r.partnerName]
        }
        m["valuations"] = try ctx.fetch(FetchDescriptor<ValuationRecord>()).map { r in
            ["id": r.id, "accountId": r.accountId, "date": r.date, "value": r.value, "note": r.note,
             "sourceRaw": r.sourceRaw, "isSample": r.isSample, "createdAt": r.createdAt, "updatedAt": r.updatedAt]
        }
        m["holdings"] = try ctx.fetch(FetchDescriptor<HoldingRecord>()).map { r in
            ["id": r.id, "valuationId": r.valuationId, "accountId": r.accountId, "symbol": r.symbol, "name": r.name,
             "quantityText": r.quantityText, "priceText": r.priceText, "value": r.value, "costBasisText": r.costBasisText,
             "kindRaw": r.kindRaw, "sortOrder": r.sortOrder, "isSample": r.isSample, "createdAt": r.createdAt]
        }
        return m
    }

    /// Current records rendered the way the version's manifest is written.
    private func current(_ ctx: ModelContext, format: Int) throws -> [String: [[String: String]]] {
        var m = try records(ctx).mapValues { rows in
            rows.map { row in row.mapValues { format == 1 ? s($0) : canonical(j($0)) } }
        }
        for key in m.keys { m[key]!.sort { $0["id"]! < $1["id"]! } }
        return m
    }

    private func assertSame(_ expected: [String: [[String: String]]], _ actual: [String: [[String: String]]],
                            _ version: String, file: StaticString = #filePath, line: UInt = #line) {
        // An entity the fixture's manifest doesn't know (newer than the fixture) must be empty:
        // records may not appear in it from nowhere.
        for (entity, rows) in actual where expected[entity] == nil {
            XCTAssertEqual(rows.count, 0, "\(version) \(entity): records in an entity the fixture didn't have",
                           file: file, line: line)
        }
        for (entity, rows) in expected {
            let got = actual[entity] ?? []
            XCTAssertEqual(got.count, rows.count, "\(version) \(entity): record count", file: file, line: line)
            let byId = Dictionary(got.map { ($0["id"]!, $0) }, uniquingKeysWith: { a, _ in a })
            for row in rows {
                guard let now = byId[row["id"]!] else {
                    XCTFail("\(version) \(entity) \(row["id"]!) LOST", file: file, line: line); continue
                }
                // Byte for byte: Swift `!=` treats NFC and NFD text as equal.
                for (field, value) in row where now[field].map({ Array($0.utf8) }) != Array(value.utf8) {
                    XCTFail("\(version) \(entity) \(row["id"]!).\(field): was \(value), now \(now[field] ?? "missing")",
                            file: file, line: line)
                }
            }
        }
    }

    /// Opening an old store keeps every record and field; new columns get their documented defaults.
    func testEveryReleasedStoreOpensWithEveryRecordIntact() throws {
        for version in Self.versions {
            let expected = try manifest(version)
            let ctx = try openCopy(of: version)
            XCTAssertGreaterThan(expected.rows["transactions"]?.count ?? 0, 100, "fixture has real data")
            assertSame(expected.rows, try current(ctx, format: expected.format), version)
            if version == "v0.2" {
                // Columns added after v0.2 (0.3): defaults that mean "as before".
                XCTAssertTrue(try ctx.fetch(FetchDescriptor<AccountRecord>()).allSatisfy { $0.ownerRaw == "me" })
                XCTAssertTrue(try ctx.fetch(FetchDescriptor<AppSettingsRecord>()).allSatisfy { $0.partnerName == "" })
            }
            if Self.preHoldingsVersions.contains(version) {
                // Portfolio P2a (P2-GR-2): no holdings appear, every account is "never mapped", and
                // every P1 value keeps its source (checked field for field above).
                XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<HoldingRecord>()), 0, "\(version): no holdings before P2")
                let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>())
                XCTAssertFalse(accounts.isEmpty)
                XCTAssertTrue(accounts.allSatisfy { $0.positionsImportKey == "" }, "\(version): positionsImportKey")
                XCTAssertTrue(accounts.allSatisfy { $0.toDomain().positionsImportKey == "" }, "\(version): key reads as none")
                // Nothing to show: no account has "Holdings as of …".
                let valuations = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
                for a in accounts {
                    XCTAssertNil(ValueHistory.holdingsAsOf(accountId: a.id, valuations: valuations, holdings: [],
                                                           calendar: DashboardSnapshot.calendar), "\(version) \(a.name)")
                }
            }
        }
    }

    /// Every migrated record is READABLE by the current build, not just present: it maps through the
    /// app's own `toDomain()` and no stored raw value relies on a silent fallback (an unknown
    /// `typeRaw` quietly becomes `.expense`/`.other`; an undecodable schedule makes a rule vanish).
    func testEveryMigratedRecordDecodesWithoutFallbacks() throws {
        for version in Self.versions {
            let ctx = try openCopy(of: version)
            let prePortfolio = Self.prePortfolioVersions.contains(version)
            for a in try ctx.fetch(FetchDescriptor<AccountRecord>()) {
                XCTAssertNotNil(AccountType(rawValue: a.typeRaw), "\(version) account \(a.id) typeRaw \(a.typeRaw)")
                XCTAssertNotNil(AccountOwner(rawValue: a.ownerRaw), "\(version) account \(a.id) ownerRaw \(a.ownerRaw)")
                if prePortfolio {
                    // Portfolio P1 (PORT-GR-2): older stores have no kind, read as none (no fallback).
                    XCTAssertEqual(a.investmentKindRaw, "", "\(version) account \(a.id) kind")
                    XCTAssertNil(a.toDomain().investmentKind)
                } else {
                    // PORT-GR-9: a kind is kept verbatim (an unknown one too) and maps without a
                    // fallback: a known raw value → that kind, "" or unknown → nil (never `.other`).
                    XCTAssertEqual(a.toDomain().investmentKindRaw, a.investmentKindRaw, "\(version) account \(a.id) kind")
                    XCTAssertEqual(a.toDomain().investmentKind, InvestmentKind(rawValue: a.investmentKindRaw),
                                   "\(version) account \(a.id) kind \(a.investmentKindRaw)")
                }
            }
            if prePortfolio {
                XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ValuationRecord>()), 0, "\(version): no values before P1")
            } else {
                // Every value reads back through `toDomain()` field for field (source kept verbatim).
                for v in try ctx.fetch(FetchDescriptor<ValuationRecord>()) {
                    let d = v.toDomain()
                    XCTAssertEqual([d.id, d.accountId], [v.id, v.accountId], "\(version) value \(v.id)")
                    XCTAssertEqual([d.date, d.createdAt, d.updatedAt], [v.date, v.createdAt, v.updatedAt], "\(version) value \(v.id)")
                    XCTAssertEqual(d.value, v.value, "\(version) value \(v.id)")
                    XCTAssertEqual(d.note, v.note, "\(version) value \(v.id)")
                    XCTAssertEqual(d.sourceRaw, v.sourceRaw, "\(version) value \(v.id) source")
                }
            }
            // Domain values read back as the user entered them.
            let visa = try ctx.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Visa" }?.toDomain()
            XCTAssertEqual(visa?.type, .creditCard)
            XCTAssertEqual(visa?.openingBalance, Decimal(string: "-200.55"))
            XCTAssertEqual(visa?.owner, .me)
            for t in try ctx.fetch(FetchDescriptor<TransactionRecord>()) {
                XCTAssertNotNil(TransactionType(rawValue: t.typeRaw), "\(version) transaction \(t.id) typeRaw \(t.typeRaw)")
            }
            let shop = try ctx.fetch(FetchDescriptor<TransactionRecord>()).first { $0.notes.hasPrefix("weekly shop") }?.toDomain()
            XCTAssertEqual(shop?.amount, Decimal(string: "23.47"))
            XCTAssertEqual(shop?.tags, ["food", "Trip 2026"])
            XCTAssertEqual(shop?.notes, "weekly shop\nline 2")
            XCTAssertEqual(shop?.receipt?.fileName, "receipt-abc.jpg")
            XCTAssertEqual(shop?.needsReview, true)
            let rules = try ctx.fetch(FetchDescriptor<RecurringRuleRecord>())
            for r in rules {
                XCTAssertNotNil(TransactionType(rawValue: r.typeRaw), "\(version) rule \(r.id) typeRaw")
                XCTAssertNotNil(RecurrenceMode(rawValue: r.modeRaw), "\(version) rule \(r.id) modeRaw \(r.modeRaw)")
                XCTAssertNotNil(r.toDomain(), "\(version) rule \(r.id) no longer decodes (frequencyJSON \(r.frequencyJSON))")
            }
            // The schedule a user set decodes to what they set.
            let gym = rules.first { $0.name == "Gym" }?.toDomain()
            XCTAssertEqual(gym?.frequency, .custom(every: 3, unit: .week), "\(version) custom schedule decodes as written")
            XCTAssertEqual(gym?.mode, .remind)
            XCTAssertEqual(gym?.isActive, false)
        }
    }

    /// PORT-GR-3: the upgrade changes no number. Every account balance and the net worth of every
    /// released store equal the ordinary formula (opening balance + income − expense ∓ transfers),
    /// computed here independently of `Balances` — also when an account is an investment one
    /// (pre-P1 fixtures have none, so one is made an investment in memory: no values → old formula).
    /// From v0.4: an investment account with values = its latest value (same-day tie: later
    /// `updatedAt`, then greater id) + transactions dated after that value's day (PORTFOLIO.md §4.2),
    /// also computed here independently; every other account keeps the ordinary formula.
    func testBalancesUnchangedAfterUpgrade() throws {
        let calendar = DashboardSnapshot.calendar
        for version in Self.versions {
            let ctx = try openCopy(of: version)
            let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>()).toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            let valuations = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
            func ordinary(_ a: Account) -> Decimal {
                // The values rule (only investment accounts with a value; others ignore values).
                var anchor: Valuation?
                if a.type == .investment {
                    for v in valuations where v.accountId == a.id {
                        guard let best = anchor else { anchor = v; continue }
                        let (dv, db) = (calendar.startOfDay(for: v.date), calendar.startOfDay(for: best.date))
                        if dv != db ? dv > db
                            : (v.updatedAt != best.updatedAt ? v.updatedAt > best.updatedAt : v.id.uuidString > best.id.uuidString) {
                            anchor = v
                        }
                    }
                }
                let after = anchor.map { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0.date))! }
                var total = anchor?.value ?? a.openingBalance
                for t in transactions {
                    if let after, t.date < after { continue }
                    switch t.type {
                    case .income: if t.accountId == a.id { total += t.amount }
                    case .expense: if t.accountId == a.id { total -= t.amount }
                    case .transfer:
                        if t.accountId == a.id { total -= t.amount }
                        if t.toAccountId == a.id { total += t.amount }
                    }
                }
                return total
            }
            var variants = [accounts]
            if var first = accounts.first {
                first.type = .investment
                variants.append([first] + accounts.dropFirst())
            }
            for set in variants {
                let map = Balances.balances(accounts: set, transactions: transactions, valuations: valuations, calendar: calendar)
                for a in set { XCTAssertEqual(map[a.id], ordinary(a), "\(version) \(a.name) (\(a.type))") }
                let expectedNet = set.filter { !$0.isArchived }.reduce(Decimal(0)) { $0 + ordinary($1) }
                XCTAssertEqual(Balances.netWorth(accounts: set, transactions: transactions, valuations: valuations,
                                                 calendar: calendar), expectedNet, "\(version) net worth")
            }
        }
    }

    /// The manifest records every field the version stored (nothing silently left unchecked).
    func testManifestCoversEveryStoredField() throws {
        // Every current model has a manifest key (so the newest fixture must record it).
        XCTAssertEqual(Set(Self.entityNames.values), Set(PersistenceController.schema.entities.map(\.name)),
                       "entityNames lists every stored model")
        for version in Self.versions {
            let expected = try manifest(version).rows
            let schemaURL = Self.fixturesRoot.appendingPathComponent(version).appendingPathComponent("schema.txt")
            var fields: [String: Set<String>] = [:]
            for line in try String(contentsOf: schemaURL, encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
                let entityAndField = line.split(separator: ":")[0].split(separator: ".")
                fields[String(entityAndField[0]), default: []].insert(String(entityAndField[1]))
            }
            // The entities THIS fixture stored (its schema.txt): each has a manifest key, and the
            // manifest has no other key. An entity added later (ValuationRecord for v0.2/v0.3) is
            // not required of an older fixture.
            XCTAssertTrue(Set(fields.keys).isSubset(of: Set(Self.entityNames.values)),
                          "\(version): every stored entity has a manifest key: \(Set(fields.keys).subtracting(Self.entityNames.values).sorted())")
            let storedKeys = Self.entityNames.filter { fields[$0.value] != nil }
            XCTAssertEqual(Set(expected.keys), Set(storedKeys.keys), "\(version): manifest entity keys = stored entities")
            for (key, entity) in storedKeys {
                let rows = expected[key] ?? []
                XCTAssertFalse(rows.isEmpty, "\(version) \(key): fixture has records")
                // Every record, not just the first: a field missing from one record would never be
                // compared for it (assertSame checks the fields a record lists).
                for row in rows where Set(row.keys) != fields[entity] ?? [] {
                    XCTFail("\(version) \(key) record \(row["id"] ?? "?") manifest fields: missing "
                            + "\((fields[entity] ?? []).subtracting(row.keys).sorted()), extra \(Set(row.keys).subtracting(fields[entity] ?? []).sorted())")
                }
            }
        }
    }

    /// The app's launch path on an old store (seeding, recurring processing, fixed clock) changes or
    /// loses no existing record, and adds exactly the due recurring transactions — never a duplicate.
    func testLaunchPathOnAnOldStoreOnlyAddsTheDueItems() throws {
        for version in Self.versions {
            let manifest = try manifest(version)
            let expected = manifest.rows
            let ctx = try openCopy(of: version)
            // 40 days after the fixture was written: due recurring items exist, results are fixed.
            let now = Self.fixtureDates[version]!.addingTimeInterval(40 * 86_400)
            let rulesBefore = try ctx.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { $0.toDomain() }
            let expectedAdds = RecurrenceEngine(calendar: RecurringProcessor.calendar).transactionsToGenerate(
                rulesBefore, existing: try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain(), asOf: now)
            XCTAssertGreaterThan(expectedAdds.count, 0, "the fixed clock makes something due (the test has teeth)")

            let valuationsBefore = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
            let kindsBefore = try ctx.fetch(FetchDescriptor<AccountRecord>()).map { "\($0.id)|\($0.investmentKindRaw)" }.sorted()

            DefaultDataSeeder.seedIfNeeded(in: ctx)
            RecurringProcessor.run(context: ctx, now: now)
            try ctx.save()

            // PORT-GR-5: the launch path never creates, changes or deletes a value or a kind.
            XCTAssertEqual(try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain(), valuationsBefore,
                           "\(version): launch path touched recorded values")
            XCTAssertEqual(try ctx.fetch(FetchDescriptor<AccountRecord>()).map { "\($0.id)|\($0.investmentKindRaw)" }.sorted(),
                           kindsBefore, "\(version): launch path touched investment kinds")

            let all = try ctx.fetch(FetchDescriptor<TransactionRecord>())
            XCTAssertEqual(all.count, expected["transactions"]!.count + expectedAdds.count,
                           "\(version): launch adds exactly the due recurring transactions")
            var seen = Set<String>()
            for t in all {
                guard let rule = t.recurringRuleId else { continue }
                let day = RecurringProcessor.calendar.startOfDay(for: t.date)
                XCTAssertTrue(seen.insert("\(rule)|\(day)").inserted, "\(version): duplicate recurring \(rule) on \(day)")
            }

            var after = try current(ctx, format: manifest.format)
            var before = expected
            // Processing advances lastProcessedDate on rules: that field may change, nothing else.
            for i in after["recurringRules"]!.indices { after["recurringRules"]![i]["lastProcessedDate"] = nil }
            for i in before["recurringRules"]!.indices { before["recurringRules"]![i]["lastProcessedDate"] = nil }
            let oldIds = Set(before["transactions"]!.map { $0["id"]! })
            after["transactions"] = after["transactions"]!.filter { oldIds.contains($0["id"]!) }
            assertSame(before, after, version)
        }
    }

    /// v0.3+ fixtures: the household data (owners, partner name, app lock), every schedule kind, a
    /// transfer rule, archived categories, non-ASCII text and long decimals read back as the user
    /// entered them through the app's own `toDomain()`.
    func testHouseholdDataReadsAsWritten() throws {
        XCTAssertFalse(Self.householdVersions.isEmpty, "a household fixture exists (the test has teeth)")
        for version in Self.householdVersions {
            let ctx = try openCopy(of: version)
            let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>()).map { $0.toDomain() }
            let partner = accounts.first { $0.name == "Zoë's Checking" }
            let joint = accounts.first { $0.name == "Joint Visa · 共同" }
            XCTAssertEqual(partner?.owner, .partner, version)
            XCTAssertEqual(joint?.owner, .joint, version)
            XCTAssertEqual(joint?.openingBalance, Decimal(string: "98765.4321"), version)
            let settings = try XCTUnwrap(try ctx.fetch(FetchDescriptor<AppSettingsRecord>()).first)
            XCTAssertEqual(settings.partnerName, "Zoë", version)
            XCTAssertTrue(settings.appLockEnabled, version)
            XCTAssertEqual(settings.currencyCode, "EUR", version)
            XCTAssertEqual(settings.lastUsedAccountId, joint?.id, version)

            let categories = try ctx.fetch(FetchDescriptor<CategoryRecord>()).map { $0.toDomain() }
            let cafe = categories.first { $0.name == "Café ☕ & Snacks" }
            let hobby = categories.first { $0.name == "Old Hobby — Ölmalerei" }
            XCTAssertEqual(hobby?.parentId, cafe?.id, version)
            XCTAssertEqual(hobby?.isArchived, true, version)
            XCTAssertEqual(categories.first { $0.name == "Retired Group" }?.isArchived, true, version)

            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).map { $0.toDomain() }
            let crepe = transactions.first { $0.merchant == "Crêperie Saint-Germain" }
            XCTAssertEqual(crepe?.amount, Decimal(string: "1234567.89"), version)
            XCTAssertEqual(crepe?.tags, ["日本", "a|b", ""], version)
            XCTAssertEqual(crepe?.notes, "naïve façade — “quotes” 'single'", version)
            XCTAssertEqual(crepe?.accountId, joint?.id, version)
            XCTAssertTrue(transactions.contains { $0.amount == Decimal(string: "0.01") && $0.merchant.isEmpty }, version)
            let pay = transactions.first { $0.merchant == "Zoë's Employer GmbH" }
            XCTAssertEqual(pay?.type, .income, version)
            XCTAssertEqual(pay?.accountId, partner?.id, version)
            let move = transactions.first { $0.notes == "to joint" }
            XCTAssertEqual(move?.type, .transfer, version)
            XCTAssertEqual(move?.toAccountId, joint?.id, version)
            XCTAssertEqual(move?.amount, Decimal(string: "98765.4321"), version)

            let rules = try ctx.fetch(FetchDescriptor<RecurringRuleRecord>())
            let byName = Dictionary(rules.compactMap { r in r.toDomain().map { (r.name, $0) } }, uniquingKeysWith: { a, _ in a })
            let schedules: [String: Frequency] = [
                "Partner payroll": .semiMonthly(firstDay: 15, secondDay: 31), "Coffee club": .weekly,
                "Babysitter": .biweekly, "Rent": .monthly, "Car insurance": .quarterly, "Domain renewal": .yearly,
                "Every 10 days": .custom(every: 10, unit: .day), "Every 2 months": .custom(every: 2, unit: .month),
                "Mid-month split": .semiMonthly(firstDay: 1, secondDay: 16), "Save for trip": .monthly,
                "Gym": .custom(every: 3, unit: .week),
            ]
            for (name, frequency) in schedules {
                XCTAssertEqual(byName[name]?.frequency, frequency, "\(version) \(name) schedule decodes as written")
            }
            XCTAssertEqual(byName["Partner payroll"]?.mode, .autoCreate, version)
            XCTAssertEqual(byName["Partner payroll"]?.type, .income, version)
            XCTAssertNotNil(byName["Partner payroll"]?.lastProcessedDate, version)
            XCTAssertEqual(byName["Domain renewal"]?.isActive, false, version)
            XCTAssertNotNil(byName["Every 2 months"]?.endDate, version)
            XCTAssertEqual(byName["Save for trip"]?.type, .transfer, version)
            XCTAssertEqual(byName["Save for trip"]?.toAccountId, joint?.id, version)
        }
    }

    /// v0.4+ fixtures (PORT-GR-4, GR candidate 5): investment accounts of every kind, an unknown and
    /// a pre-P1 "" kind, the same-day value pair, an unknown source, sample flags, the 12-digit value,
    /// an investment account changed to checking, and the balances the values rule gives (literals
    /// worked out by hand from the generator, so a changed rule or a lost value fails here).
    func testPortfolioDataReadsAsWritten() throws {
        XCTAssertFalse(Self.portfolioVersions.isEmpty, "a portfolio fixture exists (the test has teeth)")
        let calendar = DashboardSnapshot.calendar
        for version in Self.portfolioVersions {
            let ctx = try openCopy(of: version)
            let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>()).toDomain()
            let valuations = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            func account(_ name: String) throws -> Account {
                try XCTUnwrap(accounts.first { $0.name == name }, "\(version): account \(name)")
            }
            func values(_ a: Account) -> [Valuation] { valuations.filter { $0.accountId == a.id } }

            // Kinds (every InvestmentKind, an unknown one kept verbatim, a pre-P1 ""), owners, types.
            let kinds: [(String, String, InvestmentKind?, AccountOwner)] = [
                ("Zoë's Brokerage", "brokerage", .brokerage, .partner),
                ("Joint 401(k) · 共同", "retirement401k", .retirement401k, .joint),
                ("Rollover IRA", "ira", .ira, .me), ("Roth IRA ✓", "rothIRA", .rothIRA, .me),
                ("HSA", "hsa", .hsa, .me), ("529 für Mia", "plan529", .plan529, .joint),
                ("Crypto ₿ (closed)", "crypto", .crypto, .me), ("Art & Wine", "other", .other, .me),
                ("Future Thing", "futureKind", nil, .me), ("Legacy Investment", "", nil, .me),
            ]
            for (name, raw, kind, owner) in kinds {
                let a = try account(name)
                XCTAssertEqual(a.type, .investment, "\(version) \(name)")
                XCTAssertEqual(a.investmentKindRaw, raw, "\(version) \(name) kind kept verbatim")
                XCTAssertEqual(a.investmentKind, kind, "\(version) \(name) kind (no fallback)")
                XCTAssertEqual(a.owner, owner, "\(version) \(name) owner")
                XCTAssertGreaterThanOrEqual(values(a).count, 3, "\(version) \(name): >= 3 values")
            }
            XCTAssertEqual(Set(kinds.compactMap(\.2)), Set(InvestmentKind.allCases), "\(version): every kind")
            XCTAssertTrue(try account("Crypto ₿ (closed)").isArchived, version)
            XCTAssertTrue(Set(accounts.map(\.type)).isSuperset(of: [.investment, .other]), "\(version): investment + other types")
            let switched = try account("Was IRA → Checking")
            XCTAssertEqual(switched.type, .checking, version)
            XCTAssertEqual(switched.investmentKindRaw, "ira", "\(version): the kind survives the type change")
            XCTAssertEqual(values(switched).count, 3, "\(version): values kept after the type change")

            // The same-day pair: both kept, the later updatedAt is the anchor.
            let zoe = try account("Zoë's Brokerage")
            let sameDay = values(zoe).filter { $0.note == "first entry" || $0.note == "corrected" }
            XCTAssertEqual(sameDay.count, 2, version)
            XCTAssertTrue(sameDay.count == 2 && calendar.isDate(sameDay[0].date, inSameDayAs: sameDay[1].date), version)
            XCTAssertEqual(Set(sameDay.map(\.value)), [Decimal(string: "50000.00")!, Decimal(string: "50100.55")!], version)
            let anchor = ValueHistory.anchor(accountId: zoe.id, valuations: valuations, asOf: nil, calendar: calendar)
            XCTAssertEqual(anchor?.valuation.note, "corrected", "\(version): same-day tie → later updatedAt")
            // A past-year value and a non-ASCII note, byte for byte.
            let fixtureYear = calendar.component(.year, from: Self.fixtureDates[version]!)
            XCTAssertTrue(values(zoe).contains { calendar.component(.year, from: $0.date) < fixtureYear }, version)
            XCTAssertEqual(values(zoe).filter { Array($0.note.utf8) == Array("Q3 Auszug — Zoë 📈 日本".utf8) }.count, 1, version)

            // Unknown source kept verbatim; the known ones too.
            let unknown = valuations.filter { $0.sourceRaw == "brokerFeedV9" }
            XCTAssertEqual(unknown.count, 1, version)
            XCTAssertEqual(unknown.first?.accountId, try account("Rollover IRA").id, version)
            XCTAssertEqual(unknown.first?.value, Decimal(string: "15500.99"), version)
            XCTAssertEqual(Set(valuations.map(\.sourceRaw)), ["manual", "positionsFile", "valuesFile", "brokerFeedV9"], version)

            // Sample flags: the sample set's values stay flagged and sit on sample accounts only;
            // the user's values are not flagged.
            let records = try ctx.fetch(FetchDescriptor<ValuationRecord>())
            let sampleAccounts = Set(try ctx.fetch(FetchDescriptor<AccountRecord>()).filter(\.isSample).map(\.id))
            // v0.5 adds 6 user values on its new P2a accounts (imports, a typed-in Roth value, Schwab).
            let userValues = ["v0.4": 34, "v0.5": 40]
            XCTAssertEqual(records.filter(\.isSample).count, 12, "\(version): sample-flagged values")
            XCTAssertTrue(records.filter(\.isSample).allSatisfy { sampleAccounts.contains($0.accountId) }, version)
            XCTAssertEqual(records.filter { !$0.isSample }.count, try XCTUnwrap(userValues[version], "\(version): add its count"),
                           "\(version): the user's values")
            XCTAssertTrue(records.filter { !$0.isSample }.allSatisfy { !sampleAccounts.contains($0.accountId) }, version)

            // 12 integer digits + cents, exactly.
            let big = valuations.first { $0.note == "12 integer digits" }
            XCTAssertEqual(big?.value, Decimal(string: "123456789012.34"), version)
            XCTAssertEqual(big.map { "\($0.value)" }, "123456789012.34", version)
            XCTAssertEqual(big?.accountId, try account("Joint 401(k) · 共同").id, version)

            // GR candidate 5: semiMonthly days stored as written, a rule ended in the past, a budget.
            let rules = Dictionary(try ctx.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { r in
                r.toDomain().map { (r.name, $0) } }, uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(rules["Reversed payroll"]?.frequency, .semiMonthly(firstDay: 31, secondDay: 15), version)
            XCTAssertEqual(rules["Out-of-range days"]?.frequency, .semiMonthly(firstDay: 0, secondDay: 40), version)
            let ended = try XCTUnwrap(rules["Ended streaming"]?.endDate, version)
            XCTAssertLessThan(ended, Self.fixtureDates[version]!, "\(version): endDate in the past")
            let cafe = try ctx.fetch(FetchDescriptor<CategoryRecord>()).first { $0.name == "Café ☕ & Snacks" }
            let budget = try ctx.fetch(FetchDescriptor<BudgetRecord>()).first { $0.categoryId == cafe?.id }?.toDomain()
            XCTAssertEqual(budget?.monthlyLimit, Decimal(string: "45.99"), version)
            // 16+ significant digits: SQLite keeps REAL (GR candidate 6) — 12345678901234.5678 comes
            // back within a cent-ish (the manifest pins the exact on-disk value).
            let car = try account("Car (est.) 🚗")
            XCTAssertEqual(car.type, .other, version)
            XCTAssertLessThan(abs(NSDecimalNumber(decimal: car.openingBalance - Decimal(string: "12345678901234.5678")!).doubleValue),
                              0.1, version)

            // Balances = the values rule (hand-computed from the generator): latest value + flows dated
            // after its day; a same-day flow is in the value; archived and switched accounts as stated.
            let map = Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations,
                                        calendar: calendar)
            let expected: [(String, String)] = [
                ("Zoë's Brokerage", "50600.55"),        // 50100.55 (later same-day value) + 500; the 77.77 same-day transfer is in it
                ("Joint 401(k) · 共同", "123456789012.34"),
                ("Rollover IRA", "15500.99"), ("Roth IRA ✓", "7333.33"),   // the dividend is before the value
                ("HSA", "8003.45"),                    // 8123.45 − 120 HSA bill
                ("529 für Mia", "3000"), ("Crypto ₿ (closed)", "1111.11"), ("Art & Wine", "5200"),
                ("Future Thing", "350"),               // unknown kind is still value-tracked: 300 + 50
                ("Legacy Investment", "4575"),         // "" kind, values apply: 4600 − 25
                ("Was IRA → Checking", "216.67"),      // checking now: values ignored, 250 − 33.33
            ]
            for (name, value) in expected {
                XCTAssertEqual(map[try account(name).id], Decimal(string: value), "\(version) \(name) balance")
            }
            XCTAssertEqual(Balances.summary(accounts: accounts, transactions: transactions, valuations: valuations,
                                            calendar: calendar).accountsWithoutValue, 0, version)
        }
    }

    /// v0.5+ fixtures (PORT-P2-GR-3): holdings of every kind read back through `toDomain()` with every
    /// text byte for byte (12-dp shares, a 38-digit cost basis), an unknown `kindRaw` kept, the orphan
    /// kept (and never shown), sample flags, the negative pending value, the same symbol twice in one
    /// value, holdings on an archived account's value, `positionsImportKey`s, values imported through
    /// `PositionsImportService.apply`, and "Holdings as of …" + balances against hand-worked literals.
    func testHoldingsDataReadsAsWritten() throws {
        XCTAssertFalse(Self.holdingsVersions.isEmpty, "a holdings fixture exists (the test has teeth)")
        let calendar = DashboardSnapshot.calendar
        func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
        for version in Self.holdingsVersions {
            let ctx = try openCopy(of: version)
            let accountRecords = try ctx.fetch(FetchDescriptor<AccountRecord>())
            let accounts = accountRecords.toDomain()
            let valuations = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            let records = try ctx.fetch(FetchDescriptor<HoldingRecord>())
            let holdings = records.map { $0.toDomain() }
            func account(_ name: String) throws -> Account {
                try XCTUnwrap(accounts.first { $0.name == name }, "\(version): account \(name)")
            }

            // Every holding reads back through toDomain() field for field; texts byte for byte; the
            // raw kind verbatim (an unknown one reads as .security but is never rewritten).
            XCTAssertEqual(records.count, 24, "\(version): holdings")
            for (r, h) in zip(records, holdings) {
                XCTAssertEqual([h.id, h.valuationId, h.accountId], [r.id, r.valuationId, r.accountId], "\(version) \(r.id)")
                for (a, b) in [(h.symbol, r.symbol), (h.name, r.name), (h.quantityText, r.quantityText),
                               (h.priceText, r.priceText), (h.costBasisText, r.costBasisText), (h.kindRaw, r.kindRaw)] {
                    XCTAssertEqual(bytes(a), bytes(b), "\(version) holding \(r.id) text")
                }
                XCTAssertEqual(h.value, r.value, "\(version) holding \(r.id) value")
                XCTAssertEqual(h.sortOrder, r.sortOrder, "\(version) holding \(r.id)")
                XCTAssertEqual(h.createdAt, r.createdAt, "\(version) holding \(r.id)")
                XCTAssertEqual(h.kind, HoldingKind(rawValue: r.kindRaw) ?? .security, "\(version) holding \(r.id) kind")
            }
            XCTAssertEqual(Set(records.map(\.kindRaw)), ["security", "cash", "pending", "futureHoldingKind"], "\(version): every kind")

            // Imported through the app's own PositionsImportService.apply (Fidelity, two days).
            let individual = try account("Fidelity Individual")
            let roth = try account("Fidelity Roth · Zoë")
            let schwab = try account("Schwab Joint · 共同")
            let imported = valuations.filter { $0.note == "Imported from Fidelity file" }
            XCTAssertEqual(imported.count, 4, version)
            XCTAssertTrue(imported.allSatisfy { $0.sourceRaw == "positionsFile" }, version)
            for v in imported {
                // Σ holdings = the imported value exactly (P2-GR-9).
                XCTAssertEqual(holdings.filter { $0.valuationId == v.id }.reduce(Decimal(0)) { $0 + $1.value }, v.value,
                               "\(version) imported value \(v.id)")
            }
            XCTAssertEqual(individual.investmentKindRaw, "brokerage", "\(version): a new account from the import")
            XCTAssertEqual(individual.owner, .me, version)
            XCTAssertEqual(roth.owner, .partner, version)
            // positionsImportKey "<preset>:<last 4>" (and nothing longer than 4 id characters).
            let keys = Dictionary(accounts.filter { !$0.positionsImportKey.isEmpty }.map { ($0.name, $0.positionsImportKey) },
                                  uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(keys, ["Fidelity Individual": "fidelity:5678", "Fidelity Roth · Zoë": "fidelity:9012",
                                  "Schwab Joint · 共同": "schwab:4321"], version)
            XCTAssertEqual(accountRecords.map(\.positionsImportKey).sorted(), accounts.map(\.positionsImportKey).sorted(), version)

            // Exact texts: 12-dp shares, the 38-digit cost basis, present and absent cost basis.
            let ofIndividual = holdings.filter { $0.accountId == individual.id }
            let vtiLatest = try XCTUnwrap(ofIndividual.first { $0.symbol == "VTI" && $0.quantityText == "212.5" }, version)
            XCTAssertEqual(bytes(vtiLatest.costBasisText), bytes("98765432109876543210.123456789012345678"), version)
            XCTAssertEqual(vtiLatest.priceText, "245.2", version)
            XCTAssertEqual(ofIndividual.filter { $0.symbol == "VXUS" }.map(\.quantityText), ["0.123456789012", "0.123456789012"], version)
            XCTAssertEqual(ofIndividual.filter { $0.symbol == "VXUS" }.map(\.costBasisText), ["7", "7"], version)
            XCTAssertTrue(ofIndividual.filter { $0.symbol == "SPAXX" }.allSatisfy { $0.costBasisText.isEmpty && $0.quantityText.isEmpty }, version)
            // Negative pending value.
            let pending = ofIndividual.filter { $0.kindRaw == "pending" }
            XCTAssertEqual(pending.count, 2, version)
            XCTAssertTrue(pending.allSatisfy { $0.value == Decimal(string: "-120.00") && $0.kind == .pending }, version)

            // The same symbol twice in one value; an unknown kind kept verbatim; non-ASCII text.
            let ofSchwab = holdings.filter { $0.accountId == schwab.id }
            XCTAssertEqual(Set(ofSchwab.map(\.valuationId)).count, 1, version)
            XCTAssertEqual(ofSchwab.filter { $0.symbol == "VOO" }.map(\.quantityText).sorted(), ["20", "30.000000000001"], version)
            let future = try XCTUnwrap(ofSchwab.first { $0.symbol == "OPT-X" }, version)
            XCTAssertEqual(future.kindRaw, "futureHoldingKind", "\(version): unknown kind kept")
            XCTAssertEqual(future.kind, .security, version)
            XCTAssertEqual(future.costBasisText, "3999.999999999999", version)
            XCTAssertEqual(ofSchwab.filter { bytes($0.name) == bytes("Sweep — Bargeld") }.count, 1, version)

            // Holdings on a value of the archived account.
            let crypto = try account("Crypto ₿ (closed)")
            XCTAssertTrue(crypto.isArchived, version)
            let sold = try XCTUnwrap(valuations.first { $0.accountId == crypto.id && $0.note == "sold" }, version)
            XCTAssertEqual(holdings.filter { $0.valuationId == sold.id }.map(\.symbol).sorted(), ["BTC", "USD"], version)

            // The orphan: kept with its missing valuation id, on the IRA, never shown.
            let ira = try account("Rollover IRA")
            let orphan = try XCTUnwrap(holdings.first { $0.id == UUID(uuidString: "0D0D0D0D-0000-4000-8000-0000000000F1") }, version)
            XCTAssertEqual(orphan.valuationId, UUID(uuidString: "0D0D0D0D-0000-4000-8000-00000000DEAD"), version)
            XCTAssertFalse(valuations.contains { $0.id == orphan.valuationId }, "\(version): orphan's valuation is missing")
            XCTAssertEqual(orphan.accountId, ira.id, version)
            XCTAssertEqual(orphan.quantityText, "1.5", version)
            XCTAssertNil(ValueHistory.holdingsAsOf(accountId: ira.id, valuations: valuations, holdings: holdings, calendar: calendar),
                         "\(version): an orphan never shows")

            // Sample flags: the sample Brokerage's 5 holdings flagged, on sample accounts only.
            let sampleAccounts = Set(accountRecords.filter(\.isSample).map(\.id))
            XCTAssertEqual(records.filter(\.isSample).count, 5, version)
            XCTAssertTrue(records.filter(\.isSample).allSatisfy { sampleAccounts.contains($0.accountId) }, version)
            XCTAssertTrue(records.filter { !$0.isSample }.allSatisfy { !sampleAccounts.contains($0.accountId) }, version)

            // "Holdings as of …" (hand-worked from the generator): latest value with holdings, largest first.
            let expectedAsOf: [(String, [String], String)] = [
                ("Fidelity Individual", ["VTI", "SPAXX", "VXUS", "Pending Activity"], "56202.68"),
                ("Fidelity Roth · Zoë", ["FXAIX", "FCASH"], "20512.34"),
                ("Schwab Joint · 共同", ["VOO", "VOO", "OPT-X", ""], "30000"),
                ("Crypto ₿ (closed)", ["BTC", "USD"], "1111.11"),
            ]
            for (name, symbols, total) in expectedAsOf {
                let a = try account(name)
                let asOf = try XCTUnwrap(ValueHistory.holdingsAsOf(accountId: a.id, valuations: valuations, holdings: holdings,
                                                                   calendar: calendar), "\(version) \(name)")
                XCTAssertEqual(asOf.holdings.map(\.symbol), symbols, "\(version) \(name) order")
                XCTAssertEqual(asOf.total, Decimal(string: total), "\(version) \(name) total")
                XCTAssertFalse(asOf.totalDiffersFromValue, "\(version) \(name)")
                XCTAssertNil(asOf.newerValuation, "\(version) \(name)")
            }
            XCTAssertEqual(ValueHistory.holdingsAsOf(accountId: individual.id, valuations: valuations, holdings: holdings,
                                                     calendar: calendar)?.holdings.first?.quantityText, "212.5",
                           "\(version): the later import's holdings")
            let sampleBrokerage = try XCTUnwrap(accounts.first { a in a.isValueTracked && sampleAccounts.contains(a.id)
                && holdings.contains { h in h.accountId == a.id } }, version)
            let sampleAsOf = ValueHistory.holdingsAsOf(accountId: sampleBrokerage.id, valuations: valuations, holdings: holdings,
                                                       calendar: calendar)
            XCTAssertEqual(sampleAsOf?.holdings.count, 5, version)
            XCTAssertEqual(sampleAsOf?.totalDiffersFromValue, false, version)

            // Balances (values rule; holdings change no balance): the new P2a accounts.
            let map = Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            for (name, value) in [("Fidelity Individual", "56202.68"), ("Fidelity Roth · Zoë", "20512.34"),
                                  ("Schwab Joint · 共同", "30000")] {
                XCTAssertEqual(map[try account(name).id], Decimal(string: value), "\(version) \(name) balance")
            }
        }
    }
}
