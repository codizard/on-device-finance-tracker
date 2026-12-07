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
        // A3 appended `loan` and `property`; the six released ones unchanged, in place (ACC-GR-9).
        XCTAssertEqual(AccountType.allCases.map(\.rawValue),
                       ["checking", "savings", "creditCard", "cash", "investment", "other", "loan", "property"])
        XCTAssertEqual([RecurrenceMode.autoCreate, .remind].map(\.rawValue), ["autoCreate", "remind"])
        XCTAssertEqual(AccountOwner.allCases.map(\.rawValue), ["me", "partner", "joint"])
        XCTAssertEqual(FrequencyUnit.allCases.map(\.rawValue), ["day", "week", "month"])
        XCTAssertEqual(InvestmentKind.allCases.map(\.rawValue),
                       ["brokerage", "retirement401k", "ira", "rothIRA", "hsa", "plan529", "crypto", "other"])
        XCTAssertEqual(Valuation.manualSource, "manual")
    }

    /// Accounts & net worth A3 (GR-8, ACC-GR-9, ACC-22): the loan and property kinds (stored in
    /// `investmentKindRaw`), the backup key `institution` and v5; the "Taxable brokerage" label left
    /// the raw value `brokerage` as it was.
    func testLoanAndPropertyRawValuesAreStable() throws {
        XCTAssertEqual(AccountType.loan.rawValue, "loan")
        XCTAssertEqual(AccountType.property.rawValue, "property")
        XCTAssertEqual(LoanKind.allCases.map(\.rawValue), ["mortgage", "auto", "student", "heloc", "personal", "other"])
        XCTAssertEqual(PropertyKind.allCases.map(\.rawValue), ["home", "vehicle", "other"])
        XCTAssertEqual(InvestmentKind.brokerage.rawValue, "brokerage")
        XCTAssertEqual(BackupDocument.currentSchemaVersion, 5)
        let json = String(decoding: try BackupCodec.encode(BackupDocument(accounts: [
            Account(name: "Rocket Mortgage", type: .loan, investmentKindRaw: "mortgage", institution: "Rocket Mortgage")])),
                          as: UTF8.self)
        XCTAssertTrue(json.contains("\"institution\" : \"Rocket Mortgage\""))
        XCTAssertTrue(json.contains("\"type\" : \"loan\""))
        XCTAssertTrue(json.contains("\"investmentKind\" : \"mortgage\""))
    }

    /// Accounts & net worth A2 (GR-8, ACC-GR-9): the balance-update source and the family rule — every
    /// source starting with "balance" is a balance update; every other one (also unknown) a value.
    func testBalanceUpdateSourceAndFamilyAreStable() {
        XCTAssertEqual(Valuation.balanceSource, "balance")
        XCTAssertEqual(Valuation.balanceFamilyPrefix, "balance")
        XCTAssertEqual(Valuation.knownSources, ["manual", "positionsFile", "valuesFile", "balance",
                                                "balanceScreenshot", "valueScreenshot"])
        XCTAssertEqual(ValuationFamily.allCases.map(\.rawValue), ["value", "balance"])
        XCTAssertEqual(Valuation.family(ofSource: "balance"), .balance)
        XCTAssertEqual(Valuation.family(ofSource: "balanceScreenshot"), .balance)
        XCTAssertEqual(Valuation.family(ofSource: "manual"), .value)
        XCTAssertEqual(Valuation.family(ofSource: "laterSource"), .value)
    }

    /// Accounts & net worth A4 (ACC-33, GR-8): the screenshot sources are pinned, and a generation-7
    /// build (A3) — whose rule is "a source starting with `balance` is a balance update, anything else
    /// a value", written out here independently — reads both with the same family as this build.
    func testScreenshotSourcesAreStableAndReadAsTheirFamilyByGeneration7() {
        XCTAssertEqual(Valuation.balanceScreenshotSource, "balanceScreenshot")
        XCTAssertEqual(Valuation.valueScreenshotSource, "valueScreenshot")
        let generation7Family: (String) -> ValuationFamily = { $0.hasPrefix("balance") ? .balance : .value }
        for source in [Valuation.balanceScreenshotSource, Valuation.valueScreenshotSource] {
            XCTAssertEqual(Valuation.family(ofSource: source), generation7Family(source), source)
        }
        XCTAssertEqual(Valuation.family(ofSource: "balanceScreenshot"), .balance)
        XCTAssertEqual(Valuation.family(ofSource: "valueScreenshot"), .value)
        XCTAssertTrue(Valuation.isScreenshotSource("balanceScreenshot"))
        XCTAssertTrue(Valuation.isScreenshotSource("valueScreenshot"))
        XCTAssertFalse(Valuation.isScreenshotSource("balance"))
        XCTAssertFalse(Valuation.isScreenshotSource("manual"))
    }

    /// Portfolio P2 (P2-GR-18): holding kinds, valuation sources, positions presets and the import key.
    func testPortfolioP2RawValuesAreStable() {
        XCTAssertEqual(HoldingKind.allCases.map(\.rawValue), ["security", "cash", "pending"])
        XCTAssertEqual([Valuation.manualSource, Valuation.positionsFileSource, Valuation.valuesFileSource],
                       ["manual", "positionsFile", "valuesFile"])
        XCTAssertEqual(PositionsPreset.allCases.map(\.rawValue), ["fidelity", "schwab", "vanguard", "generic", "wellsFargo", "chase", "ofx"])
        // I4 part 2a: an investment OFX's key is the bank downloads' source key (`ofx:<last 4>`).
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .ofx, fileAccountId: "5678"), "ofx:5678")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .ofx, fileAccountId: "5678"),
                       ImportAccountMap.sourceKey(formatId: ImportFormat.ofx.id, lastFour: "5678"))
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .wellsFargo, fileAccountId: "WF-00981234"), "wellsFargo:1234")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .fidelity, fileAccountId: "Z12345678"), "fidelity:5678")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .vanguard, fileAccountId: "87654321"), "vanguard:4321")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .schwab, fileAccountId: "12"), "schwab:12")
        // P2b: values CSV presets and both CSV headers (files the user keeps).
        XCTAssertEqual(ValuesPreset.allCases.map(\.rawValue), ["native", "monarchBalances"])
        XCTAssertEqual(ValuesCSV.header, ["date", "account", "value", "note"])
        XCTAssertEqual(ValuesCSV.holdingsHeader, ["date", "account", "symbol", "name", "kind", "quantity", "price", "value", "cost_basis"])
    }

    /// A2 follow-up: the balances CSV header (a file the user keeps), and one golden row in stored
    /// terms (a card owing $803.10 = `-803.1`, the source verbatim).
    func testBalancesCSVHeaderAndRowAreStable() {
        XCTAssertEqual(BalancesCSV.header, ["date", "account", "balance_update", "source", "note"])
        let card = Account(name: "Visa", type: .creditCard)
        let csv = BalancesCSV.export(valuations: [Valuation(accountId: card.id, date: TestSupport.date(2026, 10, 22, 12),
                                                            value: TestSupport.dec("-803.10"), note: "Oct statement",
                                                            sourceRaw: "balanceScreenshot")],
                                     accounts: [card], calendar: TestSupport.calendar)
        XCTAssertEqual(csv, "date,account,balance_update,source,note\r\n2026-10-22,Visa,-803.1,balanceScreenshot,Oct statement\r\n")
    }

    /// YEAR1: the year exports a user keeps for tax time. The category-totals header (always twelve
    /// month columns) and one golden row; the tag export is the transactions format, header pinned.
    func testYearExportsHeaderAndRowAreStable() {
        XCTAssertEqual(YearCSV.categoryTotalsHeader, ["type", "category", "jan", "feb", "mar", "apr", "may", "jun",
                                                      "jul", "aug", "sep", "oct", "nov", "dec", "total"])
        let health = Category(name: "Health")
        let doctor = Category(name: "Doctor", parentId: health.id)
        let account = Account(name: "Checking", type: .checking)
        let txns = [Transaction(date: TestSupport.date(2026, 2, 3), amount: TestSupport.dec("120.50"), type: .expense,
                                categoryId: doctor.id, merchant: "Clinic", accountId: account.id, tags: ["medical"])]
        XCTAssertEqual(YearCSV.categoryTotals(transactions: txns, categories: [health, doctor], year: 2026,
                                              calendar: TestSupport.calendar),
                       "type,category,jan,feb,mar,apr,may,jun,jul,aug,sep,oct,nov,dec,total\r\n"
                       + "expense,Health > Doctor,0,120.5,0,0,0,0,0,0,0,0,0,0,120.5\r\n")
        XCTAssertEqual(YearCSV.taggedTransactions(transactions: txns, accounts: [account], categories: [health, doctor],
                                                  tag: "medical", year: 2026, calendar: TestSupport.calendar),
                       "date,type,amount,merchant,category,account,to_account,notes,tags\r\n"
                       + "2026-02-03,expense,120.5,Clinic,Health > Doctor,Checking,,,medical\r\n")
    }

    // MARK: Import I1a (IMP-GR-7)

    /// Format ids are pinned: the released `CSVPreset` raw values, never renamed (new ids are added).
    func testImportFormatIdsAreStable() {
        XCTAssertEqual(ImportFormat.all.map(\.id), ["native", "monarch", "mint"])
        XCTAssertEqual(CSVPreset.allCases.map(\.rawValue), ["native", "monarch", "mint"])
        XCTAssertEqual(ImportFormat.all.map(\.id), CSVPreset.allCases.map(\.rawValue))
        // I2: a mapped layout, and every raw value `importLayouts` stores.
        XCTAssertEqual(ImportFormat.custom.id, "layout")
        // I3 presets (stored in the undo record's formatIds and in importAccountMap source keys).
        XCTAssertEqual(ImportFormat.presets.map(\.id), ["ynab", "copilot", "rocketMoney", "empower", "chaseCard", "chaseChecking",
                                                        "wellsFargo", "amex", "citi", "bofaChecking", "bofaCard", "capitalOne",
                                                        "discover"])
        XCTAssertEqual(ImportAccountMap.sourceKey(formatId: ImportFormat.capitalOne.id, lastFour: "4321"), "capitalOne:4321")
        // I4 bank downloads: source keys `ofx:1234`, `qif:1234`, `qif:<account name>`.
        XCTAssertEqual([ImportFormat.ofx.id, ImportFormat.qif.id], ["ofx", "qif"])
        XCTAssertEqual(BankFile(kind: .ofx, statements: []).sourceKey(BankStatement(kind: .checking, lastFour: "1234"), fileName: "x.ofx"),
                       "ofx:1234")
        XCTAssertEqual(BankFile(kind: .qif, statements: []).sourceKey(BankStatement(kind: .creditCard, accountName: "My Visa"),
                                                                      fileName: "x.qif"), "qif:my visa")
        XCTAssertEqual(ImportField.allCases.map(\.rawValue), ["date", "amount", "moneyOut", "moneyIn", "description", "category",
                                                             "account", "notes", "tags", "balance", "status"])
        XCTAssertEqual([ImportLayoutKind.transactions, .valuesByAccount, .valuesByDate].map(\.rawValue),
                       ["transactions", "valuesByAccount", "valuesByDate"])
        XCTAssertEqual([ImportPurchaseSign.negative, .positive].map(\.rawValue), ["negative", "positive"])
        XCTAssertEqual(ImportDateOrder.allCases.map(\.rawValue), ["monthFirst", "dayFirst"])
        XCTAssertEqual([ImportDecimalMark.point, .comma].map(\.rawValue), ["point", "comma"])
    }

    // MARK: Import I2 (IMP-GR-7): remembered layouts and accounts

    /// UserDefaults `importLayouts`: the JSON as written (sorted keys) — never edit; add a version.
    static let importLayoutsJSON = ##"{"layouts":[{"columns":{"amount":2,"balance":3,"date":0,"description":1,"status":4},"dateOrder":"dayFirst","decimalMark":"comma","guessed":["balance","status"],"kind":"transactions","purchases":"negative","savedAt":813844800.5,"signature":",|posteddate|payee|amount|runningbalance|status","skipped":[]},{"columns":{},"decimalMark":"point","guessed":[],"kind":"valuesByDate","labelColumn":0,"savedAt":813844900,"signature":"by-date|,|account","skipped":["Net worth"]}],"version":1}"##

    func testImportLayoutsJSONIsStable() throws {
        let transactions = ImportLayout(signature: ",|posteddate|payee|amount|runningbalance|status", kind: .transactions,
                                        savedAt: Date(timeIntervalSinceReferenceDate: 813_844_800.5),
                                        columns: ["date": 0, "description": 1, "amount": 2, "balance": 3, "status": 4],
                                        purchases: .negative, dateOrder: .dayFirst, decimalMark: .comma, guessed: ["status", "balance"])
        let values = ImportLayout(signature: "by-date|,|account", kind: .valuesByDate,
                                  savedAt: Date(timeIntervalSinceReferenceDate: 813_844_900), labelColumn: 0, skipped: ["Net worth"])
        let store = ImportLayoutStore(layouts: [transactions, values])
        let json = String(data: try XCTUnwrap(store.encoded()), encoding: .utf8)
        XCTAssertEqual(json, Self.importLayoutsJSON)
        XCTAssertEqual(ImportLayoutStore.read(Data(Self.importLayoutsJSON.utf8)), .readable(store))
        XCTAssertEqual(ImportLayoutStore.currentVersion, 1)
        XCTAssertEqual(ImportLayoutStore.maxLayouts, 50)
    }

    /// UserDefaults `importAccountMap`: source key → account id. Source keys are pinned too (a changed
    /// key would "forget" every remembered account).
    static let importAccountMapJSON = ##"{"entries":{"layout-0000000000000001":"00000000-0000-0000-0000-0000000000A2","layout-f26705463468304f:1234":"00000000-0000-0000-0000-0000000000A1"},"version":1}"##

    func testImportAccountMapJSONIsStable() throws {
        let signature = ",|posteddate|payee|amount|runningbalance|status"
        XCTAssertEqual(ImportLayout.shortId(signature), "f26705463468304f")
        XCTAssertEqual(ImportLayout.shortId(""), "cbf29ce484222325")
        let key = ImportAccountMap.sourceKey(formatId: "layout-" + ImportLayout.shortId(signature),
                                             lastFour: ImportAccountMap.lastFour(fileName: "Chase1234_Activity_20261001.CSV"))
        XCTAssertEqual(key, "layout-f26705463468304f:1234")
        let map = ImportAccountMap(entries: [key: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!,
                                             "layout-0000000000000001": UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!])
        let json = String(data: try XCTUnwrap(map.encoded()), encoding: .utf8)
        XCTAssertEqual(json, Self.importAccountMapJSON)
        XCTAssertEqual(ImportAccountMap.read(Data(Self.importAccountMapJSON.utf8)), .readable(map))
        XCTAssertEqual(ImportAccountMap.currentVersion, 1)
    }

    /// UserDefaults `importUndo`: the JSON as written (sorted keys) — never edit; add a version.
    /// As written before A3 (no `institution`): still decodes — the account's institution reads as "".
    static let importUndoJSONBeforeA3 = ##"{"accountIds":["00000000-0000-0000-0000-0000000000A1","00000000-0000-0000-0000-0000000000A2"],"createdAccounts":[{"createdAt":813844800.5,"id":"00000000-0000-0000-0000-0000000000A1","investmentKindRaw":"","isArchived":false,"isSample":false,"name":"Chase Sapphire","openingBalance":"-625.88","ownerRaw":"me","positionsImportKey":"","sortOrder":3,"typeRaw":"creditCard"}],"createdCategories":[{"colorHex":"#8E8E93","id":"00000000-0000-0000-0000-0000000000C1","isArchived":false,"name":"Coffee Shops","sortOrder":9,"symbolName":"tag"}],"fileNames":["transactions.csv"],"firstDay":"2025-09-02","formatIds":["mint"],"id":"00000000-0000-0000-0000-000000000001","importTime":813844800.5,"insertedCount":8,"lastDay":"2025-09-15","openingBalances":[{"accountId":"00000000-0000-0000-0000-0000000000A2","accountName":"Checking","cutoff":813801600,"previous":"1000","set":"-2200.5"}],"version":1}"##
    /// From A3 the created account's `institution` is part of the record (Guardrails review: Undo keeps
    /// a created account whose bank name was set afterwards).
    static let importUndoJSON = ##"{"accountIds":["00000000-0000-0000-0000-0000000000A1","00000000-0000-0000-0000-0000000000A2"],"createdAccounts":[{"createdAt":813844800.5,"id":"00000000-0000-0000-0000-0000000000A1","institution":"Chase","investmentKindRaw":"","isArchived":false,"isSample":false,"name":"Chase Sapphire","openingBalance":"-625.88","ownerRaw":"me","positionsImportKey":"","sortOrder":3,"typeRaw":"creditCard"}],"createdCategories":[{"colorHex":"#8E8E93","id":"00000000-0000-0000-0000-0000000000C1","isArchived":false,"name":"Coffee Shops","sortOrder":9,"symbolName":"tag"}],"fileNames":["transactions.csv"],"firstDay":"2025-09-02","formatIds":["mint"],"id":"00000000-0000-0000-0000-000000000001","importTime":813844800.5,"insertedCount":8,"lastDay":"2025-09-15","openingBalances":[{"accountId":"00000000-0000-0000-0000-0000000000A2","accountName":"Checking","cutoff":813801600,"previous":"1000","set":"-2200.5"}],"version":1}"##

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
                                                    positionsImportKey: "", institution: "Chase")],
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
        // A record written before A3 reads with institution "" (every account had none then).
        var before = record
        before.createdAccounts[0].institution = ""
        XCTAssertEqual(ImportUndoRecord.decode(Data(Self.importUndoJSONBeforeA3.utf8)), before)
    }

    // MARK: Automatic backup AB1 (AB-GR-11): the claim and the manifest written into every folder

    /// Canonical JSON (sorted keys, no whitespace) so the pin is the keys and values, not the spacing.
    private func canonical(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data)
        return String(data: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
                      encoding: .utf8)!
    }

    /// `inprogress.json` v1 as written — never edit; add a version.
    static let autoBackupClaimJSON = ##"{"createdAt":"2026-11-03T09:14:05.250Z","format":"financetracker.autobackup.claim","installId":"A1B2C3D4-0000-4000-8000-000000000001","runId":"0F0E0D0C-0000-4000-8000-000000000002","version":1}"##

    func testAutoBackupClaimV1() throws {
        let claim = AutoBackupClaim(installId: "A1B2C3D4-0000-4000-8000-000000000001",
                                    runId: "0F0E0D0C-0000-4000-8000-000000000002",
                                    createdAt: Date(timeIntervalSince1970: 1_793_697_245.25))
        XCTAssertEqual(try canonical(try claim.encoded()), Self.autoBackupClaimJSON)
        XCTAssertEqual(AutoBackupClaim.read(Data(Self.autoBackupClaimJSON.utf8)), .readable(claim))
        XCTAssertEqual(AutoBackupClaim.formatId, "financetracker.autobackup.claim")
        XCTAssertEqual(AutoBackupClaim.currentVersion, 1)
        XCTAssertEqual(AutoBackupNames.claimFileName, "inprogress.json")
        XCTAssertEqual(AutoBackupNames.tempName(runId: claim.runId), ".FinanceTrackerBackup-inprogress-0F0E0D0C-0000-4000-8000-000000000002")
        // A newer claim is not this build's; another format is not a claim.
        let newer = Self.autoBackupClaimJSON.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)
        XCTAssertEqual(AutoBackupClaim.read(Data(newer.utf8)), .newerVersion(2))
        let other = Self.autoBackupClaimJSON.replacingOccurrences(of: "autobackup.claim", with: "autobackup.claims")
        XCTAssertEqual(AutoBackupClaim.read(Data(other.utf8)), .unreadable)
    }

    /// `backup-info.json` v1 as written — never edit; add a version.
    static let autoBackupInfoJSON = ##"{"appVersion":"0.7.0 (12)","backupSchemaVersion":5,"counts":{"accounts":3,"budgets":1,"categories":12,"danglingReferences":{"transaction.categoryId":2},"holdings":4,"missingReceipts":1,"receipts":2,"recurringRules":2,"transactions":1204,"valuations":6},"createdAt":"2026-11-03T09:14:05.250Z","files":[{"path":"backup.json","sha256":"aa11","size":5120},{"path":"receipts/1.jpg","sha256":"bb22","size":700000}],"folderName":"FinanceTrackerBackup-2026-11-03-0914-a1b2","format":"financetracker.autobackup","installId":"A1B2C3D4-0000-4000-8000-000000000001","reason":"daily","runId":"0F0E0D0C-0000-4000-8000-000000000002","sequence":42,"shrinkPin":{"folderName":"FinanceTrackerBackup-2026-11-02-2010-a1b2","until":"2027-01-02T09:14:05.250Z"},"unreadable":["9.jpg"],"version":1}"##

    func testAutoBackupInfoV1() throws {
        let at = Date(timeIntervalSince1970: 1_793_697_245.25)
        let info = AutoBackupInfo(
            installId: "A1B2C3D4-0000-4000-8000-000000000001", runId: "0F0E0D0C-0000-4000-8000-000000000002", sequence: 42,
            folderName: "FinanceTrackerBackup-2026-11-03-0914-a1b2", createdAt: at, reason: .daily,
            shrinkPin: .init(folderName: "FinanceTrackerBackup-2026-11-02-2010-a1b2", until: at.addingTimeInterval(60 * 86_400)),
            appVersion: "0.7.0 (12)", backupSchemaVersion: 5,
            counts: .init(accounts: 3, categories: 12, transactions: 1204, recurringRules: 2, budgets: 1, valuations: 6,
                          holdings: 4, receipts: 2, missingReceipts: 1, danglingReferences: ["transaction.categoryId": 2]),
            unreadable: ["9.jpg"],
            files: [.init(path: "backup.json", size: 5120, sha256: "aa11"), .init(path: "receipts/1.jpg", size: 700_000, sha256: "bb22")])
        XCTAssertEqual(try canonical(try info.encoded()), Self.autoBackupInfoJSON)
        XCTAssertEqual(AutoBackupInfo.read(Data(Self.autoBackupInfoJSON.utf8)), .readable(info))
        XCTAssertEqual(AutoBackupInfo.formatId, "financetracker.autobackup")
        XCTAssertEqual(AutoBackupInfo.currentVersion, 1)
        XCTAssertEqual(AutoBackupNames.infoFileName, "backup-info.json")
        XCTAssertEqual([AutoBackupReason.daily, .manual, .beforeRestore, .beforeErase].map(\.rawValue),
                       ["daily", "manual", "beforeRestore", "beforeErase"])
        // Without a shrink pin the key is absent (AB1 writes none).
        var plain = info
        plain.shrinkPin = nil
        XCTAssertFalse(String(data: try plain.encoded(), encoding: .utf8)!.contains("shrinkPin"))
        XCTAssertEqual(AutoBackupInfo.read(try plain.encoded()), .readable(plain))
        // A higher version is not this build's (never treated as its own, never deleted).
        let newer = Self.autoBackupInfoJSON.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)
        XCTAssertEqual(AutoBackupInfo.read(Data(newer.utf8)), .newerVersion(2))
        XCTAssertEqual(AutoBackupInfo.read(Data("{}".utf8)), .unreadable)
    }

    /// UserDefaults `autoBackupStatus` v1 (sorted keys, compact) — never edit; add a version.
    static let autoBackupStatusJSON = ##"{"enabledAt":"2026-10-01T08:00:00.000Z","folder":{"choiceId":"C1","displayName":"My Private Tally Backups","location":"iCloudDrive","path":"/x/My Private Tally Backups"},"installId":"A1B2C3D4-0000-4000-8000-000000000001","lastAttempt":{"at":"2026-11-03T09:14:05.250Z","floorBytes":1000000000,"neededBytes":340000000,"outcomeRaw":"noSpace"},"lastGood":{"at":"2026-11-02T20:10:00.000Z","contentHash":"ff00","folderId":"C1","folderName":"FinanceTrackerBackup-2026-11-02-2010-a1b2","receipts":37,"runId":"R1","sequence":41,"sizeBytes":5000000,"transactions":1204,"unreadable":[]},"lastResultDay":"2026-11-02","lastResultFolderId":"C1","lastSequence":41,"newerBackup":{"createdAt":"2026-11-03T07:00:00.000Z","folderName":"FinanceTrackerBackup-2026-11-03-0700-ffff"},"pendingRun":{"at":"2026-11-03T09:14:05.250Z","contentHash":"ee11","folderName":"FinanceTrackerBackup-2026-11-03-0914-a1b2","runId":"R2","sequence":42},"rejectedRunIds":["R0"],"throughputBytesPerSecond":8000000,"unreadableRuns":{"9.jpg":1},"upload":{"checkedAt":"2026-11-03T09:14:05.250Z","folderName":"FinanceTrackerBackup-2026-11-02-2010-a1b2","stateRaw":"waiting"},"version":1}"##

    func testAutoBackupStatusV1() throws {
        func date(_ s: String) -> Date { BackupCodec.parseISO(s)! }
        let status = AutoBackupStatus(
            installId: "A1B2C3D4-0000-4000-8000-000000000001",
            folder: .init(choiceId: "C1", displayName: "My Private Tally Backups", path: "/x/My Private Tally Backups", location: "iCloudDrive"),
            lastGood: .init(at: date("2026-11-02T20:10:00.000Z"), folderName: "FinanceTrackerBackup-2026-11-02-2010-a1b2", folderId: "C1",
                            sequence: 41, runId: "R1", contentHash: "ff00", sizeBytes: 5_000_000, transactions: 1204, receipts: 37,
                            unreadable: []),
            lastAttempt: .init(at: date("2026-11-03T09:14:05.250Z"), outcome: .noSpace, neededBytes: 340_000_000, floorBytes: 1_000_000_000),
            pendingRun: .init(runId: "R2", sequence: 42, folderName: "FinanceTrackerBackup-2026-11-03-0914-a1b2", contentHash: "ee11",
                              at: date("2026-11-03T09:14:05.250Z")),
            lastResultDay: "2026-11-02", lastResultFolderId: "C1", lastSequence: 41, unreadableRuns: ["9.jpg": 1], rejectedRunIds: ["R0"],
            throughputBytesPerSecond: 8_000_000, enabledAt: date("2026-10-01T08:00:00.000Z"),
            newerBackup: .init(folderName: "FinanceTrackerBackup-2026-11-03-0700-ffff", createdAt: date("2026-11-03T07:00:00.000Z")),
            upload: .init(state: .waiting, checkedAt: date("2026-11-03T09:14:05.250Z"), folderName: "FinanceTrackerBackup-2026-11-02-2010-a1b2"))
        XCTAssertEqual(try canonical(try status.encoded()), Self.autoBackupStatusJSON)
        XCTAssertEqual(AutoBackupStatus.read(Data(Self.autoBackupStatusJSON.utf8)), .readable(status))
        XCTAssertEqual(AutoBackupStatus.currentVersion, 1)
        XCTAssertEqual(AutoBackupOutcome.allCases.map(\.rawValue),
                       ["success", "upToDate", "folderUnreachable", "noSpace", "verifyFailed", "interrupted"])
        XCTAssertEqual([AutoBackupUploadState.uploaded, .waiting, .unknown].map(\.rawValue), ["uploaded", "waiting", "unknown"])
        XCTAssertEqual([AutoBackupLocation.iCloudDrive, .onThisPhone, .removableOrServer, .sharedFolder].map(\.rawValue),
                       ["iCloudDrive", "onThisPhone", "removableOrServer", "sharedFolder"])
        // A minimal status (only the version) reads with defaults; a newer one is reported, not read.
        XCTAssertEqual(AutoBackupStatus.read(Data(#"{"version":1}"#.utf8)), .readable(AutoBackupStatus()))
        XCTAssertEqual(AutoBackupStatus.read(Data(#"{"version":2,"x":1}"#.utf8)), .newerVersion(2))
        XCTAssertEqual(AutoBackupStatus.read(Data("not json".utf8)), .unreadable)
        XCTAssertNil(AutoBackupStatus.read(nil))
        // GR-19 B-1 (additive): `folder.chosenAt` absent = nil (the golden above still reads and
        // writes byte-for-byte); present, it is one more sorted key inside `folder`.
        XCTAssertNil(status.folder?.chosenAt)
        var chosen = status
        chosen.folder?.chosenAt = date("2026-10-01T08:00:00.000Z")
        let withChosenAt = Self.autoBackupStatusJSON.replacingOccurrences(
            of: #""choiceId":"C1","displayName""#, with: #""choiceId":"C1","chosenAt":"2026-10-01T08:00:00.000Z","displayName""#)
        XCTAssertEqual(try canonical(try chosen.encoded()), withChosenAt)
        XCTAssertEqual(AutoBackupStatus.read(Data(withChosenAt.utf8)), .readable(chosen))
    }
}

private extension TransactionType {
    static var allCasesForGolden: [TransactionType] { [.expense, .income, .transfer] }
}
