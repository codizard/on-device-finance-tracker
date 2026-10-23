import XCTest
@testable import FinanceCore

/// Guardrail (GR-8, docs/GUARDRAILS.md): stored and backed-up wire formats never change shape.
/// `RecurringRuleRecord.frequencyJSON` and backup.json store `Frequency` as JSON; a change to its
/// Codable shape would make every saved rule unreadable (seen in review: renaming a case key passed
/// every other test). These literals are the format as released — never edit one; add new cases.
final class WireFormatGoldenTests: XCTestCase {
    /// (JSON as stored, value). JSONEncoder with .sortedKeys, as JSONStorage and BackupCodec write it.
    static let frequencies: [(String, Frequency)] = [
        (#"{"weekly":{}}"#, .weekly),
        (#"{"biweekly":{}}"#, .biweekly),
        (#"{"monthly":{}}"#, .monthly),
        (#"{"quarterly":{}}"#, .quarterly),
        (#"{"yearly":{}}"#, .yearly),
        (#"{"custom":{"every":3,"unit":"week"}}"#, .custom(every: 3, unit: .week)),
        (#"{"custom":{"every":2,"unit":"day"}}"#, .custom(every: 2, unit: .day)),
        (#"{"custom":{"every":6,"unit":"month"}}"#, .custom(every: 6, unit: .month)),
        (#"{"semiMonthly":{"firstDay":15,"secondDay":31}}"#, .semiMonthly(firstDay: 15, secondDay: 31)),
    ]

    func testEveryReleasedFrequencyJSONStillDecodes() throws {
        for (json, value) in Self.frequencies {
            XCTAssertEqual(try JSONDecoder().decode(Frequency.self, from: Data(json.utf8)), value, json)
        }
    }

    func testFrequencyEncodesToTheReleasedJSON() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (json, value) in Self.frequencies {
            XCTAssertEqual(String(data: try encoder.encode(value), encoding: .utf8), json)
        }
    }

    /// Raw values stored as strings in records and backups.
    func testStoredRawValuesAreStable() {
        XCTAssertEqual(TransactionType.allCasesForGolden.map(\.rawValue), ["expense", "income", "transfer"])
        XCTAssertEqual(AccountType.allCases.map(\.rawValue), ["checking", "savings", "creditCard", "cash", "investment", "other"])
        XCTAssertEqual([RecurrenceMode.autoCreate, .remind].map(\.rawValue), ["autoCreate", "remind"])
        XCTAssertEqual(AccountOwner.allCases.map(\.rawValue), ["me", "partner", "joint"])
        XCTAssertEqual(FrequencyUnit.allCases.map(\.rawValue), ["day", "week", "month"])
        XCTAssertEqual(InvestmentKind.allCases.map(\.rawValue),
                       ["brokerage", "retirement401k", "ira", "rothIRA", "hsa", "plan529", "crypto", "other"])
        XCTAssertEqual(Valuation.manualSource, "manual")
    }

    /// Portfolio P2 (P2-GR-18): holding kinds, valuation sources, positions presets and the import key.
    func testPortfolioP2RawValuesAreStable() {
        XCTAssertEqual(HoldingKind.allCases.map(\.rawValue), ["security", "cash", "pending"])
        XCTAssertEqual([Valuation.manualSource, Valuation.positionsFileSource, Valuation.valuesFileSource],
                       ["manual", "positionsFile", "valuesFile"])
        XCTAssertEqual(PositionsPreset.allCases.map(\.rawValue), ["fidelity", "schwab", "vanguard", "generic", "wellsFargo", "chase"])
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .wellsFargo, fileAccountId: "WF-00981234"), "wellsFargo:1234")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .fidelity, fileAccountId: "Z12345678"), "fidelity:5678")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .vanguard, fileAccountId: "87654321"), "vanguard:4321")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .schwab, fileAccountId: "12"), "schwab:12")
        // P2b: values CSV presets and both CSV headers (files the user keeps).
        XCTAssertEqual(ValuesPreset.allCases.map(\.rawValue), ["native", "monarchBalances"])
        XCTAssertEqual(ValuesCSV.header, ["date", "account", "value", "note"])
        XCTAssertEqual(ValuesCSV.holdingsHeader, ["date", "account", "symbol", "name", "kind", "quantity", "price", "value", "cost_basis"])
    }

    // MARK: Import I1a (IMP-GR-7)

    /// Format ids are pinned: the released `CSVPreset` raw values, never renamed (new ids are added).
    func testImportFormatIdsAreStable() {
        XCTAssertEqual(ImportFormat.all.map(\.id), ["native", "monarch", "mint"])
        XCTAssertEqual(CSVPreset.allCases.map(\.rawValue), ["native", "monarch", "mint"])
        XCTAssertEqual(ImportFormat.all.map(\.id), CSVPreset.allCases.map(\.rawValue))
    }

    /// UserDefaults `importUndo`: the JSON as written (sorted keys) — never edit; add a version.
    static let importUndoJSON = ##"{"accountIds":["00000000-0000-0000-0000-0000000000A1","00000000-0000-0000-0000-0000000000A2"],"createdAccounts":[{"createdAt":813844800.5,"id":"00000000-0000-0000-0000-0000000000A1","investmentKindRaw":"","isArchived":false,"isSample":false,"name":"Chase Sapphire","openingBalance":"-625.88","ownerRaw":"me","positionsImportKey":"","sortOrder":3,"typeRaw":"creditCard"}],"createdCategories":[{"colorHex":"#8E8E93","id":"00000000-0000-0000-0000-0000000000C1","isArchived":false,"name":"Coffee Shops","sortOrder":9,"symbolName":"tag"}],"fileNames":["transactions.csv"],"firstDay":"2025-09-02","formatIds":["mint"],"id":"00000000-0000-0000-0000-000000000001","importTime":813844800.5,"insertedCount":8,"lastDay":"2025-09-15","openingBalances":[{"accountId":"00000000-0000-0000-0000-0000000000A2","accountName":"Checking","cutoff":813801600,"previous":"1000","set":"-2200.5"}],"version":1}"##

    func testImportUndoRecordJSONIsStable() throws {
        let a1 = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let a2 = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
        let time = Date(timeIntervalSinceReferenceDate: 813_844_800.5)
        let record = ImportUndoRecord(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, importTime: time, fileNames: ["transactions.csv"],
            formatIds: ["mint"], insertedCount: 8, accountIds: [a2, a1],
            createdAccounts: [ImportAccountSnapshot(id: a1, name: "Chase Sapphire", typeRaw: "creditCard",
                                                    openingBalance: Decimal(string: "-625.88")!, isArchived: false, sortOrder: 3,
                                                    isSample: false, createdAt: time, ownerRaw: "me", investmentKindRaw: "",
                                                    positionsImportKey: "")],
            createdCategories: [ImportCategorySnapshot(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!,
                                                       name: "Coffee Shops", parentId: nil, symbolName: "tag", colorHex: "#8E8E93",
                                                       isArchived: false, sortOrder: 9)],
            openingBalances: [ImportOpeningBalanceSnapshot(accountId: a2, accountName: "Checking", previous: 1000,
                                                           set: Decimal(string: "-2200.5")!,
                                                           cutoff: Date(timeIntervalSinceReferenceDate: 813_801_600))],
            firstDay: "2025-09-02", lastDay: "2025-09-15")
        XCTAssertEqual(String(data: try XCTUnwrap(record.encoded()), encoding: .utf8), Self.importUndoJSON)
        XCTAssertEqual(ImportUndoRecord.decode(Data(Self.importUndoJSON.utf8)), record)
        XCTAssertEqual(ImportUndoRecord.currentVersion, 1)
    }
}

private extension TransactionType {
    static var allCasesForGolden: [TransactionType] { [.expense, .income, .transfer] }
}
