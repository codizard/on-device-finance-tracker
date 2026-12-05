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
    static let versions = ["v0.2", "v0.3", "v0.4", "v0.5", "v0.6", "v0.7", "v0.8"]

    /// The generator's fixed `now` per fixture (see its StoreFixtureGenerator source).
    static let fixtureDates = ["v0.2": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.3": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.4": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.5": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.6": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.7": Date(timeIntervalSinceReferenceDate: 813_000_000),
                               "v0.8": Date(timeIntervalSinceReferenceDate: 813_000_000)]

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

    /// Fixtures written before accounts & net worth A2 (store generation 6): no balance-family point
    /// (no `sourceRaw` starting with "balance").
    static let preBalanceUpdateVersions: Set<String> = ["v0.2", "v0.3", "v0.4", "v0.5"]

    /// Fixtures written by A2 (0.6) or later: balance updates, checked by
    /// `testBalanceUpdatesReadAsWritten`. Every fixture after v0.5 must.
    static var balanceUpdateVersions: [String] { versions.filter { !preBalanceUpdateVersions.contains($0) } }

    /// Fixtures written before accounts & net worth A3 (store generation 7): no institution, only the
    /// six types released before A3.
    static let preA3Versions: Set<String> = ["v0.2", "v0.3", "v0.4", "v0.5", "v0.6"]

    /// Fixtures written by A3 (0.7) or later: institutions, loans, property and an unknown type, checked
    /// by `testBanksLoansAndPropertyReadAsWritten`. Every fixture after v0.6 must.
    static var a3Versions: [String] { versions.filter { !preA3Versions.contains($0) } }

    /// Account types this build doesn't know, written raw into A3+ fixtures (a newer build's type):
    /// kept verbatim, read as Other (ACC-GR-10).
    static let unknownTypesWritten: [String: Set<String>] = ["v0.7": ["futureType"], "v0.8": ["futureType"]]

    /// Fixtures written before accounts & net worth A4 (store generation 8): `balanceScreenshot` /
    /// `valueScreenshot` were no source the app wrote (v0.6 / v0.7 hold one raw `balanceScreenshot`
    /// point, written as an unknown balance-family source).
    static let preA4Versions: Set<String> = ["v0.2", "v0.3", "v0.4", "v0.5", "v0.6", "v0.7"]

    /// Fixtures written by A4 (0.8) or later: points saved from a screenshot, checked by
    /// `testScreenshotSourcesReadAsWritten`. Every fixture after v0.7 must.
    static var a4Versions: [String] { versions.filter { !preA4Versions.contains($0) } }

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
             "positionsImportKey": r.positionsImportKey, "institution": r.institution]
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
            if Self.preBalanceUpdateVersions.contains(version) {
                // A2 (ACC-GR-2): a store written before balance updates has no balance-family point,
                // so every non-investment account keeps the ordinary formula after the upgrade.
                let sources = try ctx.fetch(FetchDescriptor<ValuationRecord>()).map(\.sourceRaw)
                XCTAssertFalse(sources.contains { $0.hasPrefix("balance") }, "\(version): no balance update before A2")
                XCTAssertFalse(try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain().contains { $0.family == .balance },
                               "\(version): every point reads as a value")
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

    /// Accounts & net worth A3 (ACC-GR-9, §5.1 "never fill saved data silently"): every older store
    /// opens with institution "" on every account (read through `toDomain()` too), only the six types
    /// released before A3 (no loan, no property), and an edit through the real editor path keeps the
    /// type, the kind and the empty institution.
    func testOlderStoresReadWithNoInstitutionAndNoNewTypes() throws {
        for version in Self.versions where Self.preA3Versions.contains(version) {
            let ctx = try openCopy(of: version)
            let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>())
            XCTAssertFalse(accounts.isEmpty, version)
            for a in accounts {
                XCTAssertEqual(a.institution, "", "\(version) \(a.name)")
                XCTAssertEqual(a.toDomain().institution, "", "\(version) \(a.name)")
                XCTAssertTrue(BackupDocument.typesBeforeV5.contains(a.typeRaw), "\(version) \(a.name): \(a.typeRaw)")
                XCTAssertEqual(a.toDomain().typeRaw, a.typeRaw, "\(version) \(a.name): type verbatim")
            }
            let first = try XCTUnwrap(accounts.sorted { $0.sortOrder < $1.sortOrder }.first)
            let (type, kind) = (first.typeRaw, first.investmentKindRaw)
            try AccountEditing.update(first, with: AccountEditing.Form(record: first, name: first.name + " ✓"), context: ctx)
            XCTAssertEqual(first.typeRaw, type, version)
            XCTAssertEqual(first.investmentKindRaw, kind, version)
            XCTAssertEqual(first.institution, "", version)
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
                if AccountType(rawValue: a.typeRaw) == nil {
                    // A3+: only the unknown type the generator wrote raw, kept verbatim and read as Other
                    // (ACC-GR-10) — never any other raw value that fails to read.
                    XCTAssertTrue(Self.unknownTypesWritten[version]?.contains(a.typeRaw) == true,
                                  "\(version) account \(a.id) typeRaw \(a.typeRaw)")
                    XCTAssertEqual(a.toDomain().typeRaw, a.typeRaw, "\(version) account \(a.id) type verbatim")
                    XCTAssertEqual(a.toDomain().type, .other, "\(version) account \(a.id) reads as Other")
                }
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
    /// also computed here independently; every other account keeps the ordinary formula (A2: stale
    /// values never anchor it — ACC-GR-2; negative control: anchoring on every point regardless of
    /// family fails on v0.4).
    func testBalancesUnchangedAfterUpgrade() throws {
        let calendar = DashboardSnapshot.calendar
        for version in Self.versions {
            let ctx = try openCopy(of: version)
            let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>()).toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            let valuations = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
            func ordinary(_ a: Account) -> Decimal {
                // The family rule (A2, ACC-GR-2/-7), written out here: an investment anchors on its
                // values (any source NOT starting with "balance"), every other account on its balance
                // updates (sources starting with "balance"; fixtures before v0.6 have none, so they keep
                // the ordinary formula — incl. v0.4's investment-changed-to-checking with stale values;
                // v0.6's A2 accounts anchor on their balance updates, an unknown "balance…" source too).
                var anchor: Valuation?
                do {
                    for v in valuations where v.accountId == a.id
                        && v.sourceRaw.hasPrefix("balance") == (a.type != .investment) {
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

    /// ACC-GR-2 (A1 part) / ACC-GR-18: on every released store the trend charts change no current
    /// number — the net worth series ends at today's net worth (`Balances.netWorth`) and each
    /// account's at its balance — and every month-end point is `Balances` at that month's last
    /// instant: A1's derivation rules (ACC-4 start, ACC-5 archived) only decide WHICH months an
    /// account is in. Fixed clock after every fixture's data; a 5-year window covers all of it.
    func testTrendChartsMatchBalancesOnEveryFixture() throws {
        let calendar = DashboardSnapshot.calendar
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12))!
        let window = Reports.trendInterval(monthEnds: 60, now: now, calendar: calendar)
        for version in Self.versions {
            let ctx = try openCopy(of: version)
            let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>()).toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            let valuations = try ctx.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
            let net = Reports.netWorthOverTime(accounts: accounts, transactions: transactions, valuations: valuations,
                                               in: window, now: now, calendar: calendar)
            XCTAssertEqual(net.last?.isNow, true, version)
            XCTAssertEqual(net.last?.balance, Balances.netWorth(accounts: accounts, transactions: transactions,
                                                                valuations: valuations, calendar: calendar),
                           "\(version): the chart's last point = net worth")
            let balances = Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations,
                                             calendar: calendar)
            let activity = Reports.activity(accounts: accounts, transactions: transactions, valuations: valuations,
                                            calendar: calendar)
            let series = Reports.accountBalancesOverTime(accounts: accounts, transactions: transactions,
                                                         valuations: valuations, in: window, now: now, calendar: calendar)
            var monthTotals: [Date: Decimal] = [:]
            for (account, s) in zip(accounts, series) {
                if !account.isArchived {
                    XCTAssertEqual(s.points.last?.balance, balances[account.id], "\(version) \(account.name): now = balance")
                }
                for p in s.points where !p.isNow {
                    let month = DateInterval(start: p.month, end: p.periodEnd)
                    XCTAssertTrue(activity[account.id]!.counts(in: month, isArchived: account.isArchived),
                                  "\(version) \(account.name): only months it counts in")
                    XCTAssertEqual(p.balance, Balances.balance(of: account, transactions: transactions, valuations: valuations,
                                                               calendar: calendar,
                                                               asOf: p.periodEnd.addingTimeInterval(-0.001)),
                                   "\(version) \(account.name) \(p.month)")
                    monthTotals[p.month, default: 0] += p.balance
                }
            }
            for p in net where !p.isNow {
                XCTAssertEqual(p.balance, monthTotals[p.month] ?? 0, "\(version) net worth \(p.month) = Σ its accounts")
            }
        }
    }

    /// The manifest records every field the version stored (nothing silently left unchecked).
    /// Automatic backup AB1 (AB-GR-4): an automatic backup of every released store verifies and restores
    /// into a fresh store with every record the backup's scope holds (the same document, field for
    /// field), the fixtures' missing receipt photos listed.
    func testAutomaticBackupOfEveryFixtureRestores() throws {
        for version in Self.versions {
            let source = try openCopy(of: version)
            let fx = try AutoBackupFixture(container: source.container)
            defer { fx.cleanUp() }
            try fx.turnOn()
            let result = fx.run()
            XCTAssertEqual(result.outcome, .success, version)
            let folder = fx.dest.appendingPathComponent(try XCTUnwrap(fx.finalFolders.first, version))
            let package = try BackupService.readBackup(at: folder)
            let target = try AutoBackupFixture()
            defer { target.cleanUp() }
            try BackupService.restore(package, context: target.context, receiptsDirectory: target.receipts)
            // Restore drops the reference of a photo the backup doesn't have (the fixtures have no files).
            var expected = try BackupService.makeDocument(context: source)
            let missing = Set(package.missingReceipts)
            for i in expected.transactions.indices where expected.transactions[i].receipt.map({ missing.contains($0.fileName) }) ?? false {
                expected.transactions[i].receipt = nil
            }
            XCTAssertEqual(try AutoBackupFixture.canonical(BackupService.makeDocument(context: target.context)),
                           try AutoBackupFixture.canonical(expected), version)
            XCTAssertEqual(missing, Set(BackupService.referencedReceiptFileNames(try BackupService.makeDocument(context: source))), version)
            XCTAssertGreaterThan(try target.context.fetchCount(FetchDescriptor<TransactionRecord>()), 0, version)
        }
    }

    func testManifestCoversEveryStoredField() throws {
        // Every current model has a manifest key (so the newest fixture must record it).
        XCTAssertEqual(Set(Self.entityNames.values), Set(PersistenceController.schema.entities.map(\.name)),
                       "entityNames lists every stored model")
        for version in Self.versions {
            let expected = try manifest(version).rows
            let schemaURL = Self.fixturesRoot.appendingPathComponent(version).appendingPathComponent("schema.txt")
            var fields: [String: Set<String>] = [:]
            // "Enum …" lines (raw values, ACC-GR-9, from A2's schema) are not stored fields.
            for line in try String(contentsOf: schemaURL, encoding: .utf8).split(separator: "\n")
                where !line.hasPrefix("#") && !line.hasPrefix("Enum ") {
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
            let anchor = ValueHistory.anchor(accountId: zoe.id, family: .value, valuations: valuations, asOf: nil, calendar: calendar)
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
            // A2 (v0.6) adds balance updates: typed ("balance") and an unknown balance-family source.
            let sources: [String: Set<String>] = [
                "v0.4": ["manual", "positionsFile", "valuesFile", "brokerFeedV9"],
                "v0.5": ["manual", "positionsFile", "valuesFile", "brokerFeedV9"],
                "v0.6": ["manual", "positionsFile", "valuesFile", "brokerFeedV9", "balance", "balanceScreenshot"],
                "v0.7": ["manual", "positionsFile", "valuesFile", "brokerFeedV9", "balance", "balanceScreenshot"],
                // A4 (v0.8): both screenshot sources, written by the app.
                "v0.8": ["manual", "positionsFile", "valuesFile", "brokerFeedV9", "balance", "balanceScreenshot",
                         "valueScreenshot"],
            ]
            XCTAssertEqual(Set(valuations.map(\.sourceRaw)), try XCTUnwrap(sources[version], "\(version): add its sources"), version)

            // Sample flags: the sample set's values stay flagged and sit on sample accounts only;
            // the user's values are not flagged.
            let records = try ctx.fetch(FetchDescriptor<ValuationRecord>())
            let sampleAccounts = Set(try ctx.fetch(FetchDescriptor<AccountRecord>()).filter(\.isSample).map(\.id))
            // v0.5 adds 6 user values on its new P2a accounts (imports, a typed-in Roth value, Schwab);
            // v0.6 adds 14 user balance updates + 3 values on its A2 accounts, and 1 sample-flagged
            // balance update on the sample Savings.
            // v0.7 adds 25 user points on its A3 accounts (24 balance updates + 1 value) and A3's sample
            // data 8 sample-flagged balance updates (the sample Rocket Mortgage 6, Home 2).
            // v0.8 adds 15 user points on its A4 accounts (8 from a screenshot, 7 typed).
            let userValues = ["v0.4": 34, "v0.5": 40, "v0.6": 57, "v0.7": 82, "v0.8": 97]
            let samplePoints = ["v0.4": 12, "v0.5": 12, "v0.6": 13, "v0.7": 21, "v0.8": 21]
            XCTAssertEqual(records.filter(\.isSample).count, try XCTUnwrap(samplePoints[version], "\(version): add its count"),
                           "\(version): sample-flagged values")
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

    /// v0.6+ fixtures (ACC-GR-19, A2 balance updates, written by commit 6985e4c through the app's own
    /// `AccountEditing` / `ValuationService.record`, raw inserts only for states the app can't type):
    /// every A2 point field for field against literals from the generator's run (id, account, day,
    /// exact value incl. negatives, note byte for byte, source verbatim, sample flag, createdAt,
    /// updatedAt), each point's family read from its source only, both families kept across a type
    /// change, the anchors (the same-day tie → later updatedAt; an unknown `balanceScreenshot`
    /// source anchors as a balance update), and balances + net worth worked out by hand.
    func testBalanceUpdatesReadAsWritten() throws {
        XCTAssertFalse(Self.balanceUpdateVersions.isEmpty, "a balance-update fixture exists (the test has teeth)")
        let calendar = DashboardSnapshot.calendar
        func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
        for version in Self.balanceUpdateVersions {
            let ctx = try openCopy(of: version)
            let accountRecords = try ctx.fetch(FetchDescriptor<AccountRecord>())
            let accounts = accountRecords.toDomain()
            let records = try ctx.fetch(FetchDescriptor<ValuationRecord>())
            let valuations = records.toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            func account(_ name: String) throws -> Account {
                try XCTUnwrap(accounts.first { bytes($0.name) == bytes(name) }, "\(version): account \(name)")
            }
            let sampleSavings = try XCTUnwrap(accounts.first { a in a.name == "Savings" && a.type == .savings
                && accountRecords.contains { $0.id == a.id && $0.isSample } }, "\(version): sample Savings")

            // The A2 accounts as made through AccountEditing (type changes keep the kind verbatim).
            let a2Accounts: [(String, AccountType, String, Bool, AccountOwner, String)] = [
                ("Girokonto · Checking", .checking, "1000", false, .me, ""),
                ("Joint Savings · 共同", .savings, "14000", false, .joint, ""),
                ("Cash wallet 💶", .cash, "100", false, .me, ""),
                ("Zoë's Mastercard", .creditCard, "0", false, .partner, ""),
                ("Was Checking → Brokerage", .investment, "2000", false, .me, "brokerage"),
                ("Was Brokerage → Checking", .checking, "1000", false, .me, "brokerage"),
                ("Old Checking (closed)", .checking, "500", true, .me, ""),
            ]
            for (name, type, opening, archived, owner, kind) in a2Accounts {
                let a = try account(name)
                XCTAssertEqual(a.type, type, "\(version) \(name) type")
                XCTAssertEqual(a.openingBalance, Decimal(string: opening), "\(version) \(name) opening")
                XCTAssertEqual(a.isArchived, archived, "\(version) \(name) archived")
                XCTAssertEqual(a.owner, owner, "\(version) \(name) owner")
                XCTAssertEqual(a.investmentKindRaw, kind, "\(version) \(name) kind")
            }

            // Every A2 point (and, with the A3 accounts left out, the only balance-family points of the
            // store), field for field. The same generator data in every fixture; ids per fixture (each
            // fixture's own run), in the order of `points`.
            let idsByVersion: [String: [String]] = [
                "v0.6": [
                    "1EE0B9DC-60AE-4E7D-A644-7C1449D54CE2",
                    "9C6E73D7-2C22-4AFE-891E-F03A480A0C53",
                    "9C0CBBB9-6266-4080-9FF8-89F48627069F",
                    "B8FE5D11-53F3-4163-BBF6-07D9F4D7E58D",
                    "4BE8FDFA-343F-45D6-AEDA-75BACB545519",
                    "379538C8-3C49-4710-A9DC-36285DED2336",
                    "F01A1C1C-85ED-41FF-A1E1-D550ECEE7C3B",
                    "3DB03B0A-0E12-4E27-80B8-62078F676F0E",
                    "29DB8EF1-7B7D-4C31-A911-218E67F4C3CB",
                    "E90A9ECD-9986-4B5E-ADE0-BC271EC80807",
                    "E8177A79-7157-42A3-A510-47CA67A25104",
                    "DD725F48-0F13-4204-9FA4-D93BF37E082F",
                    "459C1C5F-701F-49C3-A5C2-EF61317DA832",
                    "606A61AA-41FA-43AE-A3FC-0199AD40CC83",
                    "F7451FE4-D0B8-40A4-BAD0-98C2C541036D",
                    "C3969EFB-770C-401A-BF09-3B038E3BA6DF",
                    "0DE9903C-7239-4086-A8B6-1F3EB6A5EE59",
                    "D28D3542-D35E-4722-A92D-9A10EC562BE8",
                ],
                "v0.7": [
                    "D5B16913-19ED-4434-A6B2-F55D4BB403A7",
                    "20EBF06F-FDC2-42D7-B76C-EA267835D53F",
                    "CF6DE72E-BC84-404F-A58B-72169F1298C6",
                    "13CEF6EF-2834-4C6F-B7BA-2F75F4A7DA7B",
                    "4BB4B78F-69F3-4F74-9CF3-F8D295BE8D64",
                    "96E90258-D448-4AB4-B95B-B710FA657EA6",
                    "3CDBFDAD-01F8-490B-8436-1FF7E3A8D0C2",
                    "2B11AC83-52F2-4E01-9781-DF0FEFF9C7D5",
                    "AAD9F161-7382-46C4-BF99-5C77D8B4BD79",
                    "EDD46D60-9782-4D0E-846F-2389BD83BD87",
                    "9DA123A4-091F-4BC7-BC19-1AA6F8DFB7B9",
                    "0BC1FE42-2A56-4728-92CB-BF75E834ABD2",
                    "E5AEE73E-C33A-4CB9-8759-152B91480017",
                    "2BA172F3-B416-48C2-97F4-8BB55461E82B",
                    "2BDFE01F-F715-465F-B43F-629ECC628AB1",
                    "F82D6B1E-E8E9-44B7-9541-86E9156F9BEE",
                    "F9BFFADA-BD03-4133-AE3B-7AB6FA33D472",
                    "902C11D1-3D52-40F4-B768-F5750A34F831",
                ],
                "v0.8": [
                    "78DC9AD1-B0E0-4A9C-A9C7-DBC2CCEC5FB8",
                    "C303D9BC-1B37-499C-9F4A-66D1829005F8",
                    "11AACEA3-993D-4C6F-9122-FFDAC017E9D8",
                    "1DD808EE-F2B9-4131-BD06-EE41CFDC7B02",
                    "0F2C10DC-3DB7-4E2D-94FF-F376A6899748",
                    "D72D62FB-FA3D-4A5D-A8AD-F9D1CE8CF455",
                    "DE4677C8-04CF-4D18-BA0F-36FBE5C3CF09",
                    "AF46E4D3-DB1C-475D-AD79-51372A8A3F7F",
                    "7A91113C-4B4E-4BB2-9B93-AFB7BB94B006",
                    "42412930-113A-460F-ADD1-2EE61B00993E",
                    "3042E4A5-7CF3-4D3E-B0E1-2C6F1F3E9C20",
                    "F46D4A27-293D-47E1-B93D-B1FEE2CCE7D6",
                    "19969E21-B994-4A58-9C60-EF2137D77046",
                    "9F7009A8-A6F6-4F73-82F2-9A9B67B07D06",
                    "4E22ABBB-C03C-416C-80FC-672467A5ECAD",
                    "BE509581-5076-49B2-8BE7-E06C71563189",
                    "C6A94B3A-E730-4B4A-8827-DC77556EEB46",
                    "704F252D-3D0F-48A7-9EE1-26C713B24C93",
                ],
            ]
            let ids = try XCTUnwrap(idsByVersion[version], "\(version): add its A2 point ids")
            // (account, date, value, note, sourceRaw, isSample, createdAt, updatedAt)
            let points: [(String, Double, String, String, String, Bool, Double, Double)] = [
                ("Savings", 812_833_200, "8888.88", "", "balance", true, 812_833_200, 812_833_200),
                ("Girokonto · Checking", 811_278_000, "1520.33", "", "balance", false, 813_000_000, 813_000_000),
                ("Girokonto · Checking", 812_660_400, "-42.1", "Überzogen — overdraft 🙈", "balance", false, 813_000_000, 813_000_000),
                ("Joint Savings · 共同", 812_487_600, "15012.34", "earlier, same day", "balance", false, 812_487_600, 812_487_600),
                ("Joint Savings · 共同", 812_487_600, "15000", "typed", "balance", false, 813_000_000, 813_000_000),
                ("Cash wallet 💶", 811_710_000, "85.5", "", "balance", false, 813_000_000, 813_000_000),
                ("Cash wallet 💶", 812_746_800, "60.25", "from a screenshot", "balanceScreenshot", false, 812_746_800, 812_746_800),
                ("Zoë's Mastercard", 810_414_000, "-803.1", "", "balance", false, 813_000_000, 813_000_000),
                ("Zoë's Mastercard", 812_574_000, "25", "credit after a refund", "balance", false, 813_000_000, 813_000_000),
                ("Was Checking → Brokerage", 807_822_000, "2900", "", "balance", false, 813_000_000, 813_000_000),
                ("Was Checking → Brokerage", 809_550_000, "3000", "", "balance", false, 813_000_000, 813_000_000),
                ("Was Checking → Brokerage", 811_796_400, "3100", "last balance", "balance", false, 813_000_000, 813_000_000),
                ("Was Checking → Brokerage", 811_796_400, "3500", "first value", "manual", false, 813_000_000, 813_000_000),
                ("Was Brokerage → Checking", 808_686_000, "5000", "", "manual", false, 813_000_000, 813_000_000),
                ("Was Brokerage → Checking", 810_846_000, "5100", "", "manual", false, 813_000_000, 813_000_000),
                ("Was Brokerage → Checking", 812_314_800, "1234.56", "statement", "balance", false, 813_000_000, 813_000_000),
                ("Old Checking (closed)", 805_230_000, "480", "", "balance", false, 813_000_000, 813_000_000),
                ("Old Checking (closed)", 809_982_000, "0", "closed", "balance", false, 813_000_000, 813_000_000),
            ]
            XCTAssertEqual(ids.count, points.count, version)
            let expected = zip(ids, points).map { id, p in (id, p.0, p.1, p.2, p.3, p.4, p.5, p.6, p.7) }
            for (id, name, date, value, note, source, isSample, createdAt, updatedAt) in expected {
                let accountId = name == "Savings" ? sampleSavings.id : try account(name).id
                let r = try XCTUnwrap(records.first { $0.id.uuidString == id }, "\(version) point \(id) LOST")
                let v = r.toDomain()
                let what = "\(version) \(name) \(value)"
                // As stored (the record) …
                XCTAssertEqual(r.accountId, accountId, what)
                XCTAssertEqual(r.date.timeIntervalSinceReferenceDate, date, what)
                XCTAssertEqual(r.value, Decimal(string: value), what)
                XCTAssertEqual("\(r.value)", value, "\(what): exact text")
                XCTAssertEqual(bytes(r.note), bytes(note), "\(what): note byte for byte")
                XCTAssertEqual(bytes(r.sourceRaw), bytes(source), "\(what): source verbatim")
                XCTAssertEqual(r.isSample, isSample, "\(what): sample flag")
                XCTAssertEqual(r.createdAt.timeIntervalSinceReferenceDate, createdAt, what)
                XCTAssertEqual(r.updatedAt.timeIntervalSinceReferenceDate, updatedAt, what)
                // … and as the app reads it (toDomain), field for field = the literal.
                XCTAssertEqual(v, Valuation(id: try XCTUnwrap(UUID(uuidString: id)), accountId: accountId,
                                            date: Date(timeIntervalSinceReferenceDate: date), value: Decimal(string: value)!,
                                            note: note, sourceRaw: source,
                                            createdAt: Date(timeIntervalSinceReferenceDate: createdAt),
                                            updatedAt: Date(timeIntervalSinceReferenceDate: updatedAt)), "\(what): toDomain")
                XCTAssertEqual(bytes(v.note), bytes(note), "\(what): read note byte for byte")
                // The family comes from the source alone: "balance…" → balance update, else a value.
                XCTAssertEqual(v.family, source.hasPrefix("balance") ? .balance : .value, "\(version) \(id) family")
                XCTAssertEqual(Valuation.family(ofSource: r.sourceRaw), v.family, "\(version) \(id) family")
            }
            let expectedIds = Set(expected.map(\.0))
            // A3+ (v0.7): loans, property and the accounts made by the A3 part of the generator
            // (sortOrder 40+) have their own balance updates, checked in testBanksLoansAndPropertyReadAsWritten.
            let a3AccountIds = Set(accountRecords.filter { $0.typeRaw == "loan" || $0.typeRaw == "property" || $0.sortOrder >= 40 }
                .map(\.id))
            XCTAssertEqual(a3AccountIds.isEmpty, Self.preA3Versions.contains(version), "\(version): A3 accounts only from v0.7")
            XCTAssertEqual(Set(valuations.filter { $0.family == .balance && !a3AccountIds.contains($0.accountId) }.map(\.id.uuidString)),
                           Set(expected.filter { $0.5.hasPrefix("balance") }.map(\.0)),
                           "\(version): exactly these 15 balance updates")
            XCTAssertEqual(valuations.filter { $0.family == .balance && !a3AccountIds.contains($0.accountId) }.count, 15, version)
            let a2Ids = Set(try a2Accounts.map { try account($0.0).id })
            XCTAssertEqual(Set(valuations.filter { a2Ids.contains($0.accountId) }.map(\.id.uuidString)),
                           expectedIds.subtracting([ids[0]]),
                           "\(version): the A2 accounts have exactly these points")

            // Both families kept across a type change; the unused family counted in the editor.
            XCTAssertEqual(AccountEditing.keptButUnusedText(accountId: try account("Was Checking → Brokerage").id,
                                                            type: .investment, valuations: valuations),
                           "3 balance updates are kept but not used while the type is Investment.", version)
            XCTAssertEqual(AccountEditing.keptButUnusedText(accountId: try account("Was Brokerage → Checking").id,
                                                            type: .checking, valuations: valuations),
                           "2 values are kept but not used while the type isn't Investment.", version)

            // Anchors: the account's own family, latest day, same-day tie → later updatedAt.
            func anchor(_ name: String, _ family: ValuationFamily) throws -> Valuation? {
                let id = name == "Savings" ? sampleSavings.id : try account(name).id
                return ValueHistory.anchor(accountId: id, family: family, valuations: valuations, asOf: nil,
                                           calendar: calendar)?.valuation
            }
            let anchors: [(String, ValuationFamily, String)] = [
                ("Girokonto · Checking", .balance, ids[2]),       // −42.10
                ("Joint Savings · 共同", .balance, ids[4]),        // 15000: later updatedAt wins
                ("Cash wallet 💶", .balance, ids[6]),              // balanceScreenshot 60.25
                ("Zoë's Mastercard", .balance, ids[8]),            // +25.00 credit
                ("Was Checking → Brokerage", .value, ids[12]),      // 3500 value
                ("Was Checking → Brokerage", .balance, ids[11]),    // 3100, kept, unused
                ("Was Brokerage → Checking", .balance, ids[15]),    // 1234.56
                ("Was Brokerage → Checking", .value, ids[14]),      // 5100, kept, unused
                ("Old Checking (closed)", .balance, ids[17]),       // "closed" 0
                ("Savings", .balance, ids[0]),                     // sample 8888.88
            ]
            for (name, family, id) in anchors {
                XCTAssertEqual(try anchor(name, family)?.id.uuidString, id, "\(version) \(name) \(family) anchor")
            }

            // Balances (hand-worked from the generator): anchor + flows dated after its day; a
            // same-day flow is in the update; investments use values only, every other type balance
            // updates only.
            let map = Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            let balances: [(String, String)] = [
                ("Girokonto · Checking", "-52.1"),       // −42.10 − 10.00 after (the 99.99 same day is in it)
                ("Joint Savings · 共同", "15000"),        // the typed point, not 15012.34
                ("Cash wallet 💶", "55"),                 // 60.25 (balanceScreenshot) − 5.25
                ("Zoë's Mastercard", "-15"),             // +25.00 credit − 40.00 purchase
                ("Was Checking → Brokerage", "3500"),    // investment: the value, not 3100
                ("Was Brokerage → Checking", "1269.12"), // 1234.56 + 34.56 interest; values 5000/5100 unused
                ("Old Checking (closed)", "0"),
                ("Savings", "8888.88"),                  // the sample update; sample transfers are before it
            ]
            for (name, value) in balances {
                let id = name == "Savings" ? sampleSavings.id : try account(name).id
                XCTAssertEqual(map[id], Decimal(string: value), "\(version) \(name) balance")
            }
            // Net worth: these accounts (the archived one excluded) add exactly 28645.90.
            let these = Set(a2Ids).union([sampleSavings.id])
            let theseNet = Balances.netWorth(accounts: accounts.filter { these.contains($0.id) }, transactions: transactions,
                                             valuations: valuations, calendar: calendar)
            XCTAssertEqual(theseNet, Decimal(string: "28645.9"), "\(version): net worth of the A2 accounts + sample Savings")
            let all = Balances.netWorth(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            let rest = Balances.netWorth(accounts: accounts.filter { !these.contains($0.id) }, transactions: transactions,
                                         valuations: valuations, calendar: calendar)
            XCTAssertEqual(all - rest, Decimal(string: "28645.9"), "\(version): net worth")
        }
    }

    /// v0.7+ fixtures (GR-18, ACC-GR-9 / -10, A3, written by commit b010fb1 through the app's own
    /// `AccountEditing` / `ValuationService.record`; raw inserts only for an unknown type and kinds):
    /// every A3 account field for field against literals from the generator's run (type verbatim,
    /// institution byte for byte — trimmed, non-ASCII, 200 characters, empty, kept across type changes,
    /// dropped for cash / property —, every LoanKind and PropertyKind, "Not set", unknown kinds), every
    /// point on a loan, property or A3 account (owe statements negative, a loan in credit positive,
    /// estimates), the unknown type kept verbatim and read as Other (also through an editor save on the
    /// copy), and balances + net worth incl. Assets / Debts and the Property / Loans sections by hand.
    func testBanksLoansAndPropertyReadAsWritten() throws {
        XCTAssertFalse(Self.a3Versions.isEmpty, "an A3 fixture exists (the test has teeth)")
        let calendar = DashboardSnapshot.calendar
        func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
        let long = "A" + String(repeating: "ü-bank ", count: 28) + "end"
        XCTAssertEqual(long.count, 200)
        // (id, name, typeRaw, openingBalance, isArchived, owner, investmentKindRaw, institution, isSample,
        //  sortOrder, createdAt) — the sample loan and home first (A3's Load sample data), then sortOrder 40+.
        let expectedAccounts: [(String, String, String, String, Bool, AccountOwner, String, String, Bool, Int, Double)] = [
                ("90F1AFD7-EEBC-4009-934A-8E9AEF782FF3", "Rocket Mortgage", "loan", "0", false, .me, "mortgage", "Rocket Mortgage", true, 6, 799311600.0),
                ("F02A1468-135C-4A64-AEE7-A13AE9D52954", "Home", "property", "0", false, .me, "home", "", true, 7, 799311600.0),
                ("5148CAC0-E8B2-493C-AC5C-F913BDB6CA99", "Chase Savings (was Checking)", "savings", "500", false, .me, "", "Chase", false, 40, 815423175.139003),
                ("AAE5B8C8-A599-45D4-B5B4-63EED54E6E3F", "Girokonto Zoë", "checking", "750.25", false, .partner, "", "Sparkasse Köln-Bonn · 共同銀行 🏦", false, 41, 815423175.145358),
                ("6D6AEA8B-1CAC-4444-A43F-64266E8A49E1", "Long-named Bank Savings", "savings", "1000", false, .me, "", long, false, 42, 815423175.153458),
                ("BA11337C-5705-487F-A4BD-CE7F2BA8DD2D", "No Bank Named", "checking", "10", false, .me, "", "", false, 43, 815423175.1543),
                ("62826BD1-E632-4B37-8F65-D820FB018213", "Amex Gold", "creditCard", "0", false, .me, "", "American Express", false, 44, 815423175.154986),
                ("F50ED0B7-71A9-4AA4-A671-5BA38395471E", "Robinhood Taxable", "investment", "0", false, .me, "brokerage", "Robinhood", false, 45, 815423175.164045),
                ("A3DD2C57-D5BB-449B-B4B8-23C2918ED07F", "Pocket Money", "cash", "20", false, .me, "", "", false, 46, 815423175.171812),
                ("D5E2C846-522E-4E71-9869-EB22F59EB190", "Wells Fargo → Cash", "cash", "300", false, .me, "", "Wells Fargo", false, 47, 815423175.172367),
                ("5C15F831-7971-4EC1-9860-46E37F802E8F", "Mortgage · Hypothek 🏠", "loan", "0", false, .joint, "mortgage", "Wells Fargo Home Mortgage", false, 50, 815423175.177403),
                ("3F6F97FA-8665-4B98-A69E-6ACE591C09A6", "Auto Loan", "loan", "0", false, .me, "auto", "Toyota Financial", false, 51, 815423175.200982),
                ("93B9B63A-9402-4092-A4F2-2CA7D8EFAFC9", "Student Loan", "loan", "0", false, .partner, "student", "Sallie Mae", false, 52, 815423175.217357),
                ("623EBB39-3244-4573-B1DA-C1E81C251007", "HELOC", "loan", "0", false, .me, "heloc", "Chase", false, 53, 815423175.225515),
                ("B00C8ECC-A59C-438E-AF78-E456ACF5FF76", "Personal Loan", "loan", "0", false, .me, "personal", "SoFi", false, 54, 815423175.244175),
                ("9A6023D8-5494-4C07-82BD-19C0EC170570", "Family Loan (Oma)", "loan", "0", false, .me, "other", "", false, 55, 815423175.261528),
                ("FF4CE977-AA5F-4CBD-9AB1-C5FA9D7181D9", "Was Checking → Loan", "loan", "0", false, .me, "", "Ally", false, 56, 815423175.270354),
                ("BC7CEDDB-86FC-48ED-B33B-79851AC3E404", "Paid-off Car Loan", "loan", "0", true, .me, "auto", "Honda Finance", false, 57, 815423175.284416),
                ("96366D6A-127C-4C4A-8150-1C6C78F3507E", "Future Loan ✓", "loan", "0", false, .me, "futureLoanKind", "Neo Bank", false, 58, 813000000.0),
                ("D2D574F9-95CA-4FEA-A7E4-DC5FC32B86F0", "Haus am See", "property", "0", false, .joint, "home", "", false, 60, 815423175.328875),
                ("FAEC1BC8-0E29-4B26-B164-5925570C5738", "Tesla Model 3", "property", "0", false, .me, "vehicle", "", false, 61, 815423175.347678),
                ("3E9EC0D3-9B5D-47D3-A89E-46FD77DEBB96", "Ferienwohnung · 別荘", "property", "0", false, .me, "other", "", false, 62, 815423175.366819),
                ("042668DE-2380-4EDD-B564-E78CD7F7C6D9", "Future Property ✓", "property", "0", false, .me, "futurePropertyKind", "", false, 63, 813000000.0),
                ("75BE54B4-C74E-4DF1-87BB-179F2B65F8CC", "Future Type ✓", "futureType", "100", false, .me, "", "Zukunftsbank", false, 64, 813000000.0),
        ]
        // (id, account, date, value, note, sourceRaw, isSample, createdAt, updatedAt)
        let expectedPoints: [(String, String, Double, String, String, String, Bool, Double, Double)] = [
                ("3607B777-4488-42EE-8333-32DE179DF299", "Rocket Mortgage", 799354800.0, "-312400", "", "balance", true, 799354800.0, 799354800.0),
                ("8197AEA7-D367-4693-9D93-A3023D6094B2", "Rocket Mortgage", 802033200.0, "-311690", "", "balance", true, 802033200.0, 802033200.0),
                ("621EACB1-822B-4DE2-BC56-171EB41EC992", "Rocket Mortgage", 804625200.0, "-310980", "", "balance", true, 804625200.0, 804625200.0),
                ("694FD969-88C2-4FCB-BBEC-46142724B737", "Rocket Mortgage", 807303600.0, "-310270", "", "balance", true, 807303600.0, 807303600.0),
                ("FBB10462-493F-40B2-899B-0CFBD62BEDEB", "Rocket Mortgage", 809982000.0, "-309560", "", "balance", true, 809982000.0, 809982000.0),
                ("52F29BAD-88F8-4BED-8800-EC68C27D82CB", "Rocket Mortgage", 812574000.0, "-308850", "", "balance", true, 812574000.0, 812574000.0),
                ("CF1602D3-D2B8-46B2-966C-ACE177D1FB3C", "Home", 799354800.0, "485000", "", "balance", true, 799354800.0, 799354800.0),
                ("64E0B8DE-6C28-4273-BF9F-36BE42C79C21", "Home", 807303600.0, "492500", "", "balance", true, 807303600.0, 807303600.0),
                ("B11974BE-3E7C-404A-8BE3-F90159654821", "Girokonto Zoë", 812228400.0, "812.4", "Kontoauszug — März ✓", "balance", false, 813000000.0, 813000000.0),
                ("63ED5621-59C5-4D6A-8DC7-0E6D12DA41DD", "Amex Gold", 811969200.0, "-1200.5", "", "balance", false, 813000000.0, 813000000.0),
                ("4C02785A-FE0B-4C01-9E60-93AD3B67DAF5", "Robinhood Taxable", 811710000.0, "2500", "", "manual", false, 813000000.0, 813000000.0),
                ("45E153C9-9F2D-4FD1-98A8-3A40496115D1", "Mortgage · Hypothek 🏠", 807822000.0, "-412000", "", "balance", false, 813000000.0, 813000000.0),
                ("1DE97AE6-138E-4705-94C8-6C52ECFF9D3A", "Mortgage · Hypothek 🏠", 810414000.0, "-411290.55", "", "balance", false, 813000000.0, 813000000.0),
                ("828427AD-685B-4A1D-8C64-59E38F89879B", "Mortgage · Hypothek 🏠", 812833200.0, "-410580.1", "Oktober-Auszug — statement", "balance", false, 813000000.0, 813000000.0),
                ("D221F25D-EEFC-4A69-82F3-6F762A98EAC1", "Auto Loan", 809118000.0, "-18500", "", "balance", false, 813000000.0, 813000000.0),
                ("727610D9-66E6-4841-B410-8D7139F89B05", "Auto Loan", 811796400.0, "-18000", "", "balance", false, 813000000.0, 813000000.0),
                ("284921EC-8CB7-41C2-887F-3277682F4BB5", "Student Loan", 811278000.0, "-23456.78", "", "balance", false, 813000000.0, 813000000.0),
                ("DE6ECF47-B189-4251-9211-6698BC7EE8DD", "HELOC", 809550000.0, "-5000", "", "balance", false, 813000000.0, 813000000.0),
                ("7B282B8A-1A35-4562-98B4-8CDA832D0701", "HELOC", 812574000.0, "-7500", "drew 2,500", "balance", false, 813000000.0, 813000000.0),
                ("98BF7067-9E1A-47B1-A10B-61E52F1825B3", "Personal Loan", 810846000.0, "-250", "", "balance", false, 813000000.0, 813000000.0),
                ("8382DC55-8F32-4843-8AFE-305A344E9863", "Personal Loan", 812746800.0, "150", "overpaid — in credit", "balance", false, 813000000.0, 813000000.0),
                ("C55D5040-4A23-4954-A860-BFE1E3CB78E0", "Family Loan (Oma)", 804366000.0, "-1000", "", "balance", false, 813000000.0, 813000000.0),
                ("3DB55E29-6C5C-4194-A64D-5D1FE18F29E5", "Was Checking → Loan", 812401200.0, "-3000", "", "balance", false, 813000000.0, 813000000.0),
                ("A6CF5CB5-9484-41D7-975E-A57BC00F9BFD", "Paid-off Car Loan", 795726000.0, "-2000", "", "balance", false, 813000000.0, 813000000.0),
                ("B9D32904-4618-4875-8EFC-44D7AD796E12", "Paid-off Car Loan", 804366000.0, "0", "paid off", "balance", false, 813000000.0, 813000000.0),
                ("761F0064-8942-473F-A5C8-E23EF4EE9FD0", "Future Loan ✓", 812487600.0, "-999.99", "", "balance", false, 813000000.0, 813000000.0),
                ("43BC5168-B614-4E1C-915C-7F574A806641", "Haus am See", 805230000.0, "650000", "", "balance", false, 813000000.0, 813000000.0),
                ("EEFE590F-0785-4886-B4AD-86643A15DF3F", "Haus am See", 812142000.0, "675000", "Gutachten — appraisal", "balance", false, 813000000.0, 813000000.0),
                ("C9C84FA2-2D77-4187-90F3-F4D08F0C5C91", "Tesla Model 3", 806958000.0, "32000", "", "balance", false, 813000000.0, 813000000.0),
                ("07C1EF1C-E774-49BD-B1C3-BF0639154AFB", "Tesla Model 3", 812314800.0, "29999.99", "", "balance", false, 813000000.0, 813000000.0),
                ("14304842-DA6C-4DE8-81FB-192EAB7FD57C", "Ferienwohnung · 別荘", 808686000.0, "210000", "", "balance", false, 813000000.0, 813000000.0),
                ("A5838743-36D3-427D-89F3-9032EE719D74", "Future Property ✓", 812055600.0, "1234", "", "balance", false, 813000000.0, 813000000.0),
                ("6871C1BD-8724-45FA-9BC1-F8424374DFE0", "Future Type ✓", 812660400.0, "777.77", "", "balance", false, 813000000.0, 813000000.0),
        ]
        // Ids and the editor's createdAt differ per fixture run (each fixture's own run): (account id,
        // createdAt) in the order of `expectedAccounts`, point ids in the order of `expectedPoints`.
        let runs: [String: (accounts: [(String, Double)], points: [String])] = [
            "v0.7": (expectedAccounts.map { ($0.0, $0.10) }, expectedPoints.map(\.0)),
            "v0.8": ([
                ("90F1AFD7-EEBC-4009-934A-8E9AEF782FF3", 799311600),
                ("F02A1468-135C-4A64-AEE7-A13AE9D52954", 799311600),
                ("DAD1652C-3736-4A18-A059-15D0019AC8BC", 815889839.637861),
                ("375E6D6B-A7D5-4B05-A7CA-3CCF6A1116E2", 815889839.642664),
                ("ECECDA9A-B7A2-469B-B3AB-EA36D54FAB8C", 815889839.649683),
                ("F22A27B8-1BB0-40D0-B843-8C8DD80CCDEA", 815889839.6502),
                ("B4A03BCB-98CF-45E6-828A-7D5A6112EAAC", 815889839.650604),
                ("70E3CA13-0F3D-43A2-B3EA-BDF076108FB3", 815889839.657924),
                ("6B614AB0-C2FC-4AA1-8F93-B5EED398AF90", 815889839.664967),
                ("E7C05952-9B79-41AE-B18A-F7036C573988", 815889839.665455),
                ("5621C34A-0C89-4F56-9DFA-20D2DCBC7927", 815889839.670537),
                ("757B6C44-72EC-48ED-B9ED-77A979211150", 815889839.692058),
                ("BC577956-8536-4931-B917-78622BB22A4B", 815889839.706876),
                ("89E77F51-F80B-45BF-BB84-1C2F6D715D79", 815889839.714352),
                ("AE3EB800-B8FD-4D9B-8EFE-9C492DC73500", 815889839.729405),
                ("9E7DAEBF-8139-42FA-A1AC-2CB2C7D96B6B", 815889839.745147),
                ("F4C98DAC-A187-418C-BAF8-A92A0CA1CFC6", 815889839.753501),
                ("3F41AA43-48C3-4E75-A30D-0FE2F2AAF34E", 815889839.766371),
                ("15B8B686-0D00-40DC-8587-2C5891797A69", 813000000),
                ("8DCCC9E9-9A8F-490C-868B-2BFA85056E9D", 815889839.800934),
                ("D0BD6F1B-6E1E-42E8-92C0-57C876CB57D8", 815889839.818272),
                ("461D7345-033F-4F5E-A4FD-8CFA66E67AF3", 815889839.835705),
                ("62C40F48-2347-46DD-B49D-59E64596EC0B", 813000000),
                ("7A22F780-DBBC-49CC-A852-F3BE1745BDAC", 813000000),
            ], [
                "3607B777-4488-42EE-8333-32DE179DF299",
                "8197AEA7-D367-4693-9D93-A3023D6094B2",
                "621EACB1-822B-4DE2-BC56-171EB41EC992",
                "694FD969-88C2-4FCB-BBEC-46142724B737",
                "FBB10462-493F-40B2-899B-0CFBD62BEDEB",
                "52F29BAD-88F8-4BED-8800-EC68C27D82CB",
                "CF1602D3-D2B8-46B2-966C-ACE177D1FB3C",
                "64E0B8DE-6C28-4273-BF9F-36BE42C79C21",
                "141D315B-AE64-40BB-AC0B-5C86DCA15605",
                "1B224F33-F8BB-4204-A48D-248386315864",
                "03AB0B87-9E98-4803-8693-943DA496AA31",
                "A9B4725A-566A-4FB9-B786-94E142B7E3C4",
                "268D2092-3343-4F59-A73B-88BC58A2AB30",
                "6EF712B0-2ED6-4B36-9E96-3B29E5C81836",
                "8564B9C3-168E-4D51-B5D8-0A029D2F7F89",
                "F5CC1E02-DF5A-4130-8A3B-045130ED1FED",
                "8557A1AD-D75A-4435-B667-3A9B68BAA568",
                "7EB508CC-0E12-4BC6-9E4E-C36D9DDE1789",
                "F018FA96-8F7C-4074-B7CA-5A0C16407AA5",
                "A5C2120A-5FB2-492C-A67B-DF0EA67F322E",
                "CD5EDA9E-2B4F-4CB6-B98C-391405C94730",
                "D03097A3-98A8-45C3-9212-70C28D0E444E",
                "7C3BED7C-D2B9-4D1D-B70F-94082A9FFF5B",
                "211E8BB5-7620-482E-90DE-0B0FDDCFA52E",
                "7B1D5B00-DE77-4703-B939-1F24B727C83C",
                "8EFE9449-F86C-4CFF-9A4E-4DCA0F70B60E",
                "2B6B0B8E-5579-4712-B78B-3268200C917A",
                "14B3D546-6A84-41FF-8D3D-F7C8B443AAEC",
                "18BB1F8C-DF41-491C-A1BD-B4AF1361A3B0",
                "07C29455-817F-430F-BEE5-48A213C7F4F8",
                "6BF31D37-C003-4D67-87E9-FCB7C281E008",
                "DE7CEA57-FD54-4897-9204-2BF7E246D3EC",
                "AC8E3C50-AB66-4276-BBD9-E115D85C87A2",
            ]),
        ]
        for version in Self.a3Versions {
            let run = try XCTUnwrap(runs[version], "\(version): add its A3 ids")
            XCTAssertEqual(run.accounts.count, expectedAccounts.count, version)
            XCTAssertEqual(run.points.count, expectedPoints.count, version)
            let runAccounts = zip(expectedAccounts, run.accounts).map { e, r in (r.0, e.1, e.2, e.3, e.4, e.5, e.6, e.7, e.8, e.9, r.1) }
            let runPoints = zip(expectedPoints, run.points).map { e, id in (id, e.1, e.2, e.3, e.4, e.5, e.6, e.7, e.8) }
            let ctx = try openCopy(of: version)
            let accountRecords = try ctx.fetch(FetchDescriptor<AccountRecord>())
            let accounts = accountRecords.toDomain()
            let records = try ctx.fetch(FetchDescriptor<ValuationRecord>())
            let valuations = records.toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            func account(_ name: String) throws -> Account {
                try XCTUnwrap(accounts.first { bytes($0.name) == bytes(name) }, "\(version): account \(name)")
            }

            // Every A3 account, as stored and as read (toDomain), field for field.
            for (id, name, typeRaw, opening, archived, owner, kind, institution, isSample, sortOrder, createdAt) in runAccounts {
                let what = "\(version) \(name)"
                let r = try XCTUnwrap(accountRecords.first { $0.id.uuidString == id }, "\(what) LOST")
                let a = r.toDomain()
                XCTAssertEqual(bytes(r.name), bytes(name), what)
                XCTAssertEqual(bytes(r.typeRaw), bytes(typeRaw), "\(what): type verbatim")
                XCTAssertEqual(r.openingBalance, Decimal(string: opening), what)
                XCTAssertEqual(r.isArchived, archived, what)
                XCTAssertEqual(r.ownerRaw, owner.rawValue, what)
                XCTAssertEqual(bytes(r.investmentKindRaw), bytes(kind), "\(what): kind verbatim")
                XCTAssertEqual(bytes(r.institution), bytes(institution), "\(what): institution byte for byte")
                XCTAssertEqual(r.isSample, isSample, what)
                XCTAssertEqual(r.sortOrder, sortOrder, what)
                XCTAssertEqual(r.createdAt.timeIntervalSinceReferenceDate, createdAt, what)
                XCTAssertEqual(r.positionsImportKey, "", what)
                XCTAssertEqual(a, Account(id: try XCTUnwrap(UUID(uuidString: id)), name: name, type: .other,
                                          openingBalance: Decimal(string: opening)!, isArchived: archived, sortOrder: sortOrder,
                                          createdAt: Date(timeIntervalSinceReferenceDate: createdAt), owner: owner,
                                          investmentKindRaw: kind, institution: institution, typeRaw: typeRaw),
                               "\(what): toDomain")
                XCTAssertEqual(bytes(a.institution), bytes(institution), "\(what): read institution byte for byte")
                // The type as read: a known raw value is that type, an unknown one Other (never rewritten).
                XCTAssertEqual(a.type, AccountType(rawValue: typeRaw) ?? .other, what)
                XCTAssertEqual(a.loanKind, a.type == .loan ? LoanKind(rawValue: kind) : nil, what)
                XCTAssertEqual(a.propertyKind, a.type == .property ? PropertyKind(rawValue: kind) : nil, what)
                XCTAssertEqual(a.valuationFamily, typeRaw == "investment" ? .value : .balance, what)
            }
            XCTAssertEqual(try account("Long-named Bank Savings").institution.count, 200, version)
            // Every LoanKind and PropertyKind, "Not set" and the unknown kinds.
            let loans = accounts.filter { $0.type == .loan }
            XCTAssertEqual(Set(loans.compactMap(\.loanKind)), Set(LoanKind.allCases), "\(version): every loan kind")
            XCTAssertEqual(Set(accounts.filter { $0.type == .property }.compactMap(\.propertyKind)), Set(PropertyKind.allCases),
                           "\(version): every property kind")
            XCTAssertEqual(loans.filter { $0.investmentKindRaw.isEmpty }.map(\.name), ["Was Checking → Loan"], "\(version): Not set")
            XCTAssertNil(try account("Future Loan ✓").loanKind, version)
            XCTAssertNil(try account("Future Property ✓").propertyKind, version)
            // The unknown type: kept verbatim, read as Other, in Cash & credit, balance family.
            let futureType = try account("Future Type ✓")
            XCTAssertEqual(futureType.typeRaw, "futureType", version)
            XCTAssertEqual(futureType.type, .other, version)
            XCTAssertEqual(NetWorthSection.of(futureType), .cashAndCredit, version)
            XCTAssertEqual(Set(accountRecords.map(\.typeRaw)).subtracting(AccountType.allCases.map(\.rawValue)), ["futureType"],
                           "\(version): the only unknown type")
            // Sample: the loan and home of A3's sample data, flagged, with flagged points only.
            XCTAssertEqual(Set(accountRecords.filter { $0.isSample && ($0.typeRaw == "loan" || $0.typeRaw == "property") }.map(\.name)),
                           ["Rocket Mortgage", "Home"], version)

            // Every point on these accounts, field for field, as stored and as read.
            let ids = Set(runAccounts.map(\.0))
            XCTAssertEqual(Set(records.filter { ids.contains($0.accountId.uuidString) }.map(\.id.uuidString)),
                           Set(runPoints.map(\.0)), "\(version): exactly these points on the A3 accounts")
            for (id, name, date, value, note, source, isSample, createdAt, updatedAt) in runPoints {
                let accountId = try account(name).id
                let r = try XCTUnwrap(records.first { $0.id.uuidString == id }, "\(version) point \(id) LOST")
                let what = "\(version) \(name) \(value)"
                XCTAssertEqual(r.accountId, accountId, what)
                XCTAssertEqual(r.date.timeIntervalSinceReferenceDate, date, what)
                XCTAssertEqual("\(r.value)", value, "\(what): exact text")
                XCTAssertEqual(bytes(r.note), bytes(note), "\(what): note byte for byte")
                XCTAssertEqual(bytes(r.sourceRaw), bytes(source), "\(what): source verbatim")
                XCTAssertEqual(r.isSample, isSample, what)
                XCTAssertEqual(r.createdAt.timeIntervalSinceReferenceDate, createdAt, what)
                XCTAssertEqual(r.updatedAt.timeIntervalSinceReferenceDate, updatedAt, what)
                XCTAssertEqual(r.toDomain(), Valuation(id: try XCTUnwrap(UUID(uuidString: id)), accountId: accountId,
                                                       date: Date(timeIntervalSinceReferenceDate: date),
                                                       value: Decimal(string: value)!, note: note, sourceRaw: source,
                                                       createdAt: Date(timeIntervalSinceReferenceDate: createdAt),
                                                       updatedAt: Date(timeIntervalSinceReferenceDate: updatedAt)),
                               "\(what): toDomain")
            }
            // "What you owe" reads back as typed (stored −owe exactly): 410,580.10 owed; −150 = in credit.
            func latest(_ name: String) throws -> Valuation? {
                let a = try account(name)
                return ValueHistory.anchor(accountId: a.id, family: a.valuationFamily, valuations: valuations, asOf: nil,
                                           calendar: calendar)?.valuation
            }
            let owed: [(String, String)] = [("Mortgage · Hypothek 🏠", "410580.1"), ("Auto Loan", "18000"),
                                            ("Student Loan", "23456.78"), ("HELOC", "7500"), ("Personal Loan", "-150"),
                                            ("Family Loan (Oma)", "1000"), ("Was Checking → Loan", "3000"),
                                            ("Paid-off Car Loan", "0"), ("Future Loan ✓", "999.99"),
                                            ("Rocket Mortgage", "308850"), ("Amex Gold", "1200.5")]
            for (name, typed) in owed {
                let a = try account(name)
                let v = try XCTUnwrap(try latest(name), "\(version) \(name)")
                XCTAssertTrue(BalanceUpdate.asksWhatYouOwe(a.type), "\(version) \(name)")
                XCTAssertEqual(BalanceUpdate.typedEquivalent(of: v.value, type: a.type), Decimal(string: typed), "\(version) \(name) owed")
            }

            // Balances (hand-worked from the generator): anchor + flows dated after its day.
            let map = Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            let balances: [(String, String)] = [
                ("Chase Savings (was Checking)", "500"), ("Girokonto Zoë", "312.4"),   // 812.40 − 500 extra principal
                ("Long-named Bank Savings", "1000"), ("No Bank Named", "10"), ("Amex Gold", "-1200.5"),
                ("Robinhood Taxable", "2500"), ("Pocket Money", "20"), ("Wells Fargo → Cash", "300"),
                ("Mortgage · Hypothek 🏠", "-410080.1"),                                  // −410580.10 + 500 transfer in
                ("Auto Loan", "-18000"), ("Student Loan", "-23456.78"), ("HELOC", "-7500"),
                ("Personal Loan", "150"),                                                // in credit
                ("Family Loan (Oma)", "-1000"), ("Was Checking → Loan", "-3000"), ("Paid-off Car Loan", "0"),
                ("Future Loan ✓", "-999.99"), ("Haus am See", "675000"), ("Tesla Model 3", "29999.99"),
                ("Ferienwohnung · 別荘", "210000"), ("Future Property ✓", "1234"),
                ("Future Type ✓", "770"),                                                // 777.77 − 7.77, as Other
                ("Rocket Mortgage", "-308850"), ("Home", "492500"),
            ]
            XCTAssertEqual(balances.count, runAccounts.count, version)
            for (name, value) in balances {
                XCTAssertEqual(map[try account(name).id], Decimal(string: value), "\(version) \(name) balance")
            }
            // Net worth of these accounts (the archived loan excluded), with Assets / Debts and sections.
            let these = accounts.filter { ids.contains($0.id.uuidString) }
            let s = Balances.summary(accounts: these, transactions: transactions, valuations: valuations, calendar: calendar)
            XCTAssertEqual(s.total, Decimal(string: "640209.02"), "\(version): net worth of the A3 accounts")
            XCTAssertEqual(s.assets, Decimal(string: "1414296.39"), "\(version): assets")
            XCTAssertEqual(s.debts, Decimal(string: "-774087.37"), "\(version): debts")
            XCTAssertEqual(s.cashAndCredit, Decimal(string: "1711.9"), "\(version): cash & credit (Future Type as Other)")
            XCTAssertEqual(s.investments, Decimal(string: "2500"), version)
            XCTAssertEqual(s.property, Decimal(string: "1408733.99"), "\(version): property")
            XCTAssertEqual(s.loans, Decimal(string: "-772736.87"), "\(version): loans")
            XCTAssertEqual(s.assets + s.debts, s.total, version)
            let all = Balances.summary(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            let rest = Balances.summary(accounts: accounts.filter { !ids.contains($0.id.uuidString) }, transactions: transactions,
                                        valuations: valuations, calendar: calendar)
            XCTAssertEqual(all.total - rest.total, Decimal(string: "640209.02"), "\(version): net worth")
            XCTAssertEqual(all.assets - rest.assets, Decimal(string: "1414296.39"), version)
            XCTAssertEqual(all.debts - rest.debts, Decimal(string: "-774087.37"), version)
            XCTAssertEqual(all.assets + all.debts, all.total, version)
            // Only these are property / loans — but A4's own (v0.8+, sortOrder 70+, checked in
            // testScreenshotSourcesReadAsWritten).
            let beforeA4 = Set(accountRecords.filter { $0.sortOrder < 70 }.map(\.id))
            let allBeforeA4 = Balances.summary(accounts: accounts.filter { beforeA4.contains($0.id) }, transactions: transactions,
                                               valuations: valuations, calendar: calendar)
            XCTAssertEqual([allBeforeA4.property, allBeforeA4.loans], [s.property, s.loans], "\(version): only these are property / loans")

            // A later build keeps them: an unrelated editor save (rename) on the copy rewrites no type,
            // kind or institution.
            for name in ["Future Type ✓", "Future Loan ✓", "Future Property ✓", "Wells Fargo → Cash", "Was Checking → Loan",
                         "Long-named Bank Savings"] {
                let r = try XCTUnwrap(accountRecords.first { bytes($0.name) == bytes(name) }, "\(version) \(name)")
                let before = (r.typeRaw, r.investmentKindRaw, r.institution)
                try AccountEditing.update(r, with: AccountEditing.Form(record: r, name: name + " ·"), context: ctx)
                XCTAssertEqual(bytes(r.typeRaw), bytes(before.0), "\(version) \(name): type kept")
                XCTAssertEqual(bytes(r.investmentKindRaw), bytes(before.1), "\(version) \(name): kind kept")
                XCTAssertEqual(bytes(r.institution), bytes(before.2), "\(version) \(name): institution kept")
            }
        }
    }

    /// v0.8+ fixtures (GR-20, ACC-33, A4 "balances from a screenshot", written by commit d99ff02 through the
    /// app's own read path: Vision OCR → `BalanceScreenReader` → `ScreenshotFill` → the Update sheet's save
    /// rule → `ValuationService.record(fromScreenshot:)`, and the editor's `currentValueFromScreenshot` →
    /// `AccountEditing.create` for a new loan): every screenshot-sourced point and every point on the A4
    /// accounts, field for field against literals from the generator's run — in the store AND in the
    /// fixture's manifest (source verbatim) —, each read back with its source (`toDomain`,
    /// `Valuation.isScreenshotSource`) and its family taken from the literal, not from the rule
    /// (`balanceScreenshot` a balance update, `valueScreenshot` a value); a filled field changed before
    /// Save is typed `balance`; the new loan's first point is `balanceScreenshot`. Balances: the anchors,
    /// each A4 account's balance and their net worth by hand — and unchanged when every screenshot source
    /// is read as its typed one (`balance` / `manual`): a screenshot source changes no number. Older
    /// fixtures (v0.6 / v0.7): no `valueScreenshot`; the only `balanceScreenshot` is the raw one on
    /// "Cash wallet 💶" (60.25, written as an unknown source).
    func testScreenshotSourcesReadAsWritten() throws {
        XCTAssertFalse(Self.a4Versions.isEmpty, "an A4 fixture exists (the test has teeth)")
        let calendar = DashboardSnapshot.calendar
        func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
        let screenshotSources = ["balanceScreenshot", "valueScreenshot"]

        for version in Self.balanceUpdateVersions where Self.preA4Versions.contains(version) {
            let ctx = try openCopy(of: version)
            let shots = try ctx.fetch(FetchDescriptor<ValuationRecord>()).filter { screenshotSources.contains($0.sourceRaw) }
            let wallet = try ctx.fetch(FetchDescriptor<AccountRecord>()).first { bytes($0.name) == bytes("Cash wallet 💶") }
            XCTAssertEqual(shots.map(\.sourceRaw), ["balanceScreenshot"], "\(version): only the raw one")
            XCTAssertEqual(shots.first?.accountId, wallet?.id, version)
            XCTAssertEqual(shots.first.map { "\($0.value)" }, "60.25", version)
            XCTAssertEqual(shots.first?.toDomain().family, .balance, version)
        }

        // (id, account, date, value, note, sourceRaw, family, isSample, createdAt, updatedAt) — the raw v0.6
        // point on "Cash wallet 💶", then every point on the A4 accounts (sortOrder 70+), per fixture run.
        let pointsByVersion: [String: [(String, String, Double, String, String, String, ValuationFamily, Bool, Double, Double)]] = [
            "v0.8": [
                ("DE4677C8-04CF-4D18-BA0F-36FBE5C3CF09", "Cash wallet 💶", 812746800, "60.25", "from a screenshot", "balanceScreenshot", .balance, false, 812746800, 812746800),
                ("824FCFAE-63FE-46FE-975C-896BC2773068", "Everyday Checking", 811278000, "3999.99", "", "balance", .balance, false, 813000000, 813000000),
                ("FB5C9D1E-108A-4CDE-8AFF-EE2F1E213EB8", "Everyday Checking", 812746800, "4512.2", "", "balanceScreenshot", .balance, false, 813000000, 813000000),
                ("27E69B58-4A61-49AC-BFE0-523EFC1C01B7", "Savings ...5678", 812746800, "10250.5", "", "balance", .balance, false, 813000000, 813000000),
                ("4A3F74E4-3245-4BA0-A8D9-942FAF815BC1", "Sapphire Card ...2468", 812833200, "-1203.1", "", "balanceScreenshot", .balance, false, 813000000, 813000000),
                ("11BDC03A-E428-4F3F-B19D-0C88BB553751", "Fidelity Account", 810414000, "150000", "", "manual", .value, false, 813000000, 813000000),
                ("B4179437-1D83-4794-A3D8-5EBA01642B11", "Fidelity Account", 812919600, "153210.44", "", "valueScreenshot", .value, false, 813000000, 813000000),
                ("DD49CC80-F7D6-4398-9587-353A87CF947E", "Roth IRA (...1111)", 809550000, "19500", "", "manual", .value, false, 813000000, 813000000),
                ("EFFB935B-0C20-4D77-A65C-28ECF7417E9E", "Roth IRA (...1111)", 812919600, "20250.75", "", "valueScreenshot", .value, false, 813000000, 813000000),
                ("E4795913-DCE5-4BE9-8D24-80233B5E76CE", "Rollover IRA (...2222)", 809550000, "30000", "", "manual", .value, false, 813000000, 813000000),
                ("98BD8106-38F4-4F58-AB8D-C3D9EFD23940", "Rollover IRA (...2222)", 812919600, "31000", "", "valueScreenshot", .value, false, 813000000, 813000000),
                ("6940BA0E-9914-4B5F-BD36-CA7EA3D1489A", "Home Loan (...7788)", 807822000, "-300000", "", "balance", .balance, false, 813000000, 813000000),
                ("02248F3C-A7F2-4AF1-8579-59E12B813F6E", "Home Loan (...7788)", 813006000, "-298765.43", "", "balanceScreenshot", .balance, false, 813000000, 813000000),
                ("33688CFD-A4BD-4C6E-A169-034D8AB149FD", "Lake House", 805230000, "400000", "", "balance", .balance, false, 813000000, 813000000),
                ("5879FEE0-8B2D-48E8-A66C-F67F4A541296", "Lake House", 812660400, "412345", "", "balanceScreenshot", .balance, false, 813000000, 813000000),
                ("E39CE178-9566-4665-A2FA-DE8D0872AD9E", "Car Loan (from a screenshot)", 812574000, "-14250", "", "balanceScreenshot", .balance, false, 813000000, 813000000),
            ],
        ]
        for version in Self.a4Versions {
            let expected = try XCTUnwrap(pointsByVersion[version], "\(version): add its screenshot points")
            let ctx = try openCopy(of: version)
            let accountRecords = try ctx.fetch(FetchDescriptor<AccountRecord>())
            let accounts = accountRecords.toDomain()
            let records = try ctx.fetch(FetchDescriptor<ValuationRecord>())
            let valuations = records.toDomain()
            let transactions = try ctx.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
            func account(_ name: String) throws -> Account {
                try XCTUnwrap(accounts.first { bytes($0.name) == bytes(name) }, "\(version): account \(name)")
            }
            let a4Ids = Set(accountRecords.filter { $0.sortOrder >= 70 }.map(\.id))
            XCTAssertEqual(a4Ids.count, 9, "\(version): the A4 accounts")

            // Exactly these: the screenshot-sourced points of the store, and every point on the A4 accounts.
            XCTAssertEqual(Set(records.filter { screenshotSources.contains($0.sourceRaw) }.map(\.id.uuidString)),
                           Set(expected.filter { screenshotSources.contains($0.5) }.map(\.0)),
                           "\(version): exactly these screenshot-sourced points")
            XCTAssertEqual(Set(records.filter { a4Ids.contains($0.accountId) }.map(\.id.uuidString)),
                           Set(expected.filter { $0.1 != "Cash wallet 💶" }.map(\.0)), "\(version): every point on the A4 accounts")
            XCTAssertEqual(expected.filter { $0.5 == "balanceScreenshot" }.count, 6, version)
            XCTAssertEqual(expected.filter { $0.5 == "valueScreenshot" }.count, 3, version)
            // The fixture's manifest (what the old app wrote, as recorded) holds the same points, source verbatim.
            let manifestRows = try XCTUnwrap(try manifest(version).rows["valuations"], "\(version): manifest valuations")
            let manifestById = Dictionary(manifestRows.map { ($0["id"] ?? "", $0) }, uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(Set(manifestRows.filter { row in screenshotSources.contains { canonical($0) == row["sourceRaw"] } }
                .compactMap { $0["id"] }),
                           Set(expected.filter { screenshotSources.contains($0.5) }.map { canonical($0.0) }),
                           "\(version): the manifest's screenshot-sourced points")

            for (id, name, date, value, note, source, family, isSample, createdAt, updatedAt) in expected {
                let accountId = try account(name).id
                let what = "\(version) \(name) \(value) \(source)"
                let r = try XCTUnwrap(records.first { $0.id.uuidString == id }, "\(what) LOST")
                // As stored …
                XCTAssertEqual(r.accountId, accountId, what)
                XCTAssertEqual(r.date.timeIntervalSinceReferenceDate, date, what)
                XCTAssertEqual(r.value, Decimal(string: value), what)
                XCTAssertEqual("\(r.value)", value, "\(what): exact text")
                XCTAssertEqual(bytes(r.note), bytes(note), "\(what): note byte for byte")
                XCTAssertEqual(bytes(r.sourceRaw), bytes(source), "\(what): source verbatim")
                XCTAssertEqual(r.isSample, isSample, what)
                XCTAssertEqual(r.createdAt.timeIntervalSinceReferenceDate, createdAt, what)
                XCTAssertEqual(r.updatedAt.timeIntervalSinceReferenceDate, updatedAt, what)
                // … as recorded in the manifest …
                let m = try XCTUnwrap(manifestById[canonical(id)], "\(what): not in the manifest")
                let fields: [(String, Any?)] = [("accountId", accountId), ("date", Date(timeIntervalSinceReferenceDate: date)),
                                                ("value", Decimal(string: value)!), ("note", note), ("sourceRaw", source),
                                                ("isSample", isSample), ("createdAt", Date(timeIntervalSinceReferenceDate: createdAt)),
                                                ("updatedAt", Date(timeIntervalSinceReferenceDate: updatedAt))]
                for (field, literal) in fields where m[field].map({ Array($0.utf8) }) != Array(canonical(j(literal)).utf8) {
                    XCTFail("\(what): manifest \(field) is \(m[field] ?? "missing"), written \(canonical(j(literal)))")
                }
                // … and as the app reads it: its source and its family (from the literal, not the rule).
                let v = r.toDomain()
                XCTAssertEqual(v, Valuation(id: try XCTUnwrap(UUID(uuidString: id)), accountId: accountId,
                                            date: Date(timeIntervalSinceReferenceDate: date), value: Decimal(string: value)!,
                                            note: note, sourceRaw: source,
                                            createdAt: Date(timeIntervalSinceReferenceDate: createdAt),
                                            updatedAt: Date(timeIntervalSinceReferenceDate: updatedAt)), "\(what): toDomain")
                XCTAssertEqual(bytes(v.sourceRaw), bytes(source), "\(what): read source verbatim")
                XCTAssertEqual(v.family, family, "\(what): family")
                XCTAssertEqual(Valuation.family(ofSource: r.sourceRaw), family, "\(what): family of the stored source")
                XCTAssertEqual(Valuation.isScreenshotSource(v.sourceRaw), screenshotSources.contains(source), "\(what): from a screenshot")
                // Every point here is of its account's own family: it is used, never kept-but-unused.
                XCTAssertEqual(try account(name).valuationFamily, family, "\(what): the account's family")
            }

            // Anchors: each A4 account's latest point — the screenshot one, but the savings field changed
            // before Save (typed) and the Cash wallet's raw one.
            func anchor(_ name: String) throws -> Valuation? {
                let a = try account(name)
                return ValueHistory.anchor(accountId: a.id, family: a.valuationFamily, valuations: valuations, asOf: nil,
                                           calendar: calendar)?.valuation
            }
            let anchors: [(String, String, String)] = [
                ("Everyday Checking", "4512.2", "balanceScreenshot"), ("Savings ...5678", "10250.5", "balance"),
                ("Sapphire Card ...2468", "-1203.1", "balanceScreenshot"), ("Fidelity Account", "153210.44", "valueScreenshot"),
                ("Roth IRA (...1111)", "20250.75", "valueScreenshot"), ("Rollover IRA (...2222)", "31000", "valueScreenshot"),
                ("Home Loan (...7788)", "-298765.43", "balanceScreenshot"), ("Lake House", "412345", "balanceScreenshot"),
                ("Car Loan (from a screenshot)", "-14250", "balanceScreenshot"), ("Cash wallet 💶", "60.25", "balanceScreenshot"),
            ]
            for (name, value, source) in anchors {
                let v = try XCTUnwrap(try anchor(name), "\(version) \(name)")
                XCTAssertEqual("\(v.value)", value, "\(version) \(name) anchor")
                XCTAssertEqual(v.sourceRaw, source, "\(version) \(name) anchor source")
            }
            // "What you owe" reads back as read from the screen (stored −owe exactly).
            for (name, owed) in [("Sapphire Card ...2468", "1203.1"), ("Home Loan (...7788)", "298765.43"),
                                 ("Car Loan (from a screenshot)", "14250")] {
                let a = try account(name)
                let v = try XCTUnwrap(try anchor(name), "\(version) \(name)")
                XCTAssertEqual(BalanceUpdate.typedEquivalent(of: v.value, type: a.type), Decimal(string: owed), "\(version) \(name) owed")
            }

            // Balances (hand-worked from the generator): anchor + flows dated after its day.
            let balances: [(String, String)] = [
                ("Everyday Checking", "4500"),             // 4512.20 (screenshot) − 12.20 after it
                ("Savings ...5678", "10250.5"),            // the edited, typed point
                ("Sapphire Card ...2468", "-1250"),        // −1203.10 (owed 1,203.10) − 46.90 purchase after
                ("Fidelity Account", "153210.44"), ("Roth IRA (...1111)", "20250.75"), ("Rollover IRA (...2222)", "31000"),
                ("Home Loan (...7788)", "-298765.43"), ("Lake House", "412345"), ("Car Loan (from a screenshot)", "-14250"),
                ("Cash wallet 💶", "55"),                  // 60.25 (raw screenshot point) − 5.25
            ]
            let map = Balances.balances(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            for (name, value) in balances {
                XCTAssertEqual(map[try account(name).id], Decimal(string: value), "\(version) \(name) balance")
            }
            let these = accounts.filter { a4Ids.contains($0.id) }
            let s = Balances.summary(accounts: these, transactions: transactions, valuations: valuations, calendar: calendar)
            XCTAssertEqual(s.total, Decimal(string: "317291.26"), "\(version): net worth of the A4 accounts")
            XCTAssertEqual(s.investments, Decimal(string: "204461.19"), version)
            XCTAssertEqual(s.property, Decimal(string: "412345"), version)
            XCTAssertEqual(s.loans, Decimal(string: "-313015.43"), version)
            let all = Balances.netWorth(accounts: accounts, transactions: transactions, valuations: valuations, calendar: calendar)
            let rest = Balances.netWorth(accounts: accounts.filter { !a4Ids.contains($0.id) }, transactions: transactions,
                                         valuations: valuations, calendar: calendar)
            XCTAssertEqual(all - rest, Decimal(string: "317291.26"), "\(version): net worth")
            // Unchanged: every screenshot source read as its typed one gives the same balances and net worth.
            let typed = valuations.map { v -> Valuation in
                var t = v
                if t.sourceRaw == "balanceScreenshot" { t.sourceRaw = "balance" }
                if t.sourceRaw == "valueScreenshot" { t.sourceRaw = "manual" }
                return t
            }
            XCTAssertEqual(Balances.balances(accounts: accounts, transactions: transactions, valuations: typed, calendar: calendar),
                           map, "\(version): a screenshot source changes no balance")
            XCTAssertEqual(Balances.netWorth(accounts: accounts, transactions: transactions, valuations: typed, calendar: calendar),
                           all, "\(version): a screenshot source changes no net worth")
        }
    }
}
