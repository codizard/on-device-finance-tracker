import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Import I3 "Zero decisions" through the real service: bank presets ask "Which account?" (IMP-9) and
/// write nothing before Import; Import is one save and Undo takes it back exactly (IMP-GR-1…5); the
/// other side already saved adds nothing and changes no saved row (IMP-23); a remembered mapping wins
/// over a best known preset. Required by name in `scripts/verify.sh`.
@MainActor
final class ImportI3ServiceTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "ImportI3ServiceTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        ImportService.defaults = suite
    }

    override func tearDown() {
        ImportService.defaults = .standard
        suite.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var calendar: Calendar { ImportService.calendar }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }
    private var now: Date { day(2026, 10, 16) }

    private static let chaseCard = """
        Transaction Date,Post Date,Description,Category,Type,Amount,Memo
        09/28/2025,09/29/2025,AUTOMATIC PAYMENT - THANK,,Payment,500.00,
        09/20/2025,09/21/2025,WHOLEFDS SJC #10234,Groceries,Sale,-54.20,
        09/10/2025,09/11/2025,STARBUCKS STORE 123,Food & Drink,Sale,-4.50,coffee

        """

    private func file(_ name: String, _ text: String) -> ImportService.PickedFile {
        ImportService.PickedFile(fileName: name, data: Data(text.utf8))
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try context.save()
        return context
    }

    private func session(_ context: ModelContext, _ f: ImportService.PickedFile,
                         remembered: ImportService.Remembered = .init()) throws -> ImportService.Session {
        let prepared = ImportService.prepare([f], kinds: [nil], existing: try ImportService.existing(context: context), now: now,
                                             remembered: remembered)
        guard case let .transactions(s) = prepared else { XCTFail("\(prepared)"); throw ImportService.Failure.nothingToImport }
        return s
    }

    func testBankPresetAsksWhichAccountAndImportsOnceWithUndo() throws {
        let context = try makeContext()
        let checking = AccountRecord(name: "Chase Checking", typeRaw: "checking", openingBalance: 1000, sortOrder: 5,
                                     createdAt: day(2025, 1, 1))
        context.insert(checking)
        try context.save()
        let before = try StoreSnapshot.take(context)

        let s = try session(context, file("Chase1234_Activity20250930.CSV", Self.chaseCard))
        XCTAssertEqual(s.formats, [.chaseCard])
        let q = try XCTUnwrap(s.accountQuestions.first)
        XCTAssertEqual(q.sourceKey, "chaseCard:1234")
        XCTAssertEqual(q.defaultName, "Chase card …1234")
        XCTAssertEqual(q.defaultType, .creditCard)
        XCTAssertNil(q.preselected, "never a guess")
        XCTAssertEqual(s.initialPlan.transactions.count, 0, "nothing goes anywhere before the answer")
        // Answered "New account": the preview plans; nothing is written before Import.
        var c = s.initialChoices
        c.targets[q.fileAccountId] = .new
        let answered = s.answering(c)
        XCTAssertEqual(answered.initialPlan.transactions.count, 2)
        XCTAssertTrue(answered.initialPlan.transactions.allSatisfy(\.needsReview), "best known layout")
        XCTAssertEqual(answered.initialPlan.unpairedGroups.count, 1)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertNil(suite.data(forKey: ImportService.accountMapKey))

        var saves = 0
        let result = try ImportService.apply(answered, choices: c, context: context, now: now,
                                             save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(result.inserted, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AccountRecord>()).filter { $0.name == "Chase card …1234" }.count, 1)
        XCTAssertNotNil(ImportAccountMap.read(suite.data(forKey: ImportService.accountMapKey)).value?.entries["chaseCard:1234"])
        // The same file again: the remembered account is preselected and nothing is added twice.
        let again = try session(context, file("Chase1234_Activity20250930.CSV", Self.chaseCard), remembered: ImportService.rememberedChoices())
        XCTAssertNotNil(again.accountQuestions.first?.preselected)
        XCTAssertEqual(again.initialPlan.transactions.count, 0)
        // Undo puts the store back exactly.
        _ = try ImportService.undo(context: context)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    /// IMP-23: the checking side was saved as a transfer by an earlier import; the card file adds no
    /// second payment, and no saved row is changed.
    func testOtherSideAlreadySavedAddsNothingAndChangesNothing() throws {
        let context = try makeContext()
        let checking = AccountRecord(name: "Chase Checking", typeRaw: "checking", openingBalance: 1000, sortOrder: 5,
                                     createdAt: day(2025, 1, 1))
        let card = AccountRecord(name: "Chase card …1234", typeRaw: "creditCard", openingBalance: 0, sortOrder: 6,
                                 createdAt: day(2025, 1, 1))
        context.insert(checking)
        context.insert(card)
        context.insert(TransactionRecord(FinanceCore.Transaction(date: day(2025, 9, 26), amount: 500, type: .transfer,
                                                                 merchant: "Payment to Chase card", accountId: checking.id,
                                                                 toAccountId: card.id)))
        try context.save()
        let s = try session(context, file("Chase1234_Activity20250930.CSV", Self.chaseCard))
        var c = s.initialChoices
        c.targets[try XCTUnwrap(s.accountQuestions.first).fileAccountId] = .existing(card.id)
        let plan = s.planned(c).plan
        XCTAssertEqual(plan.alreadyThere.map(\.description), ["AUTOMATIC PAYMENT - THANK"])
        XCTAssertEqual(plan.unpairedGroups, [])
        let savedBefore = try context.fetch(FetchDescriptor<TransactionRecord>()).map(\.importSnapshotText)
        _ = try ImportService.apply(s, choices: c, context: context, now: now)
        let after = try context.fetch(FetchDescriptor<TransactionRecord>())
        XCTAssertEqual(after.count, savedBefore.count + 2)
        XCTAssertTrue(Set(after.map(\.importSnapshotText)).isSuperset(of: savedBefore), "no saved row changed")
    }

    /// The user's own confirmed mapping for this header wins over a best known preset (P-7).
    func testRememberedLayoutWinsOverAPreset() throws {
        let context = try makeContext()
        let f = file("Chase1234_Activity20250930.CSV", Self.chaseCard)
        guard case let .success(table) = ImportReader.read(f.data, fileName: f.fileName) else { return XCTFail() }
        var layout = ImportLayout.suggest(for: table, calendar: calendar, now: now)
        layout.purchases = .negative
        layout.guessed = []
        let s = try session(context, f, remembered: ImportService.Remembered(layouts: ImportLayoutStore(layouts: [layout])))
        XCTAssertEqual(s.formats, [.custom])
        XCTAssertNotNil(s.layouts.first ?? nil)
    }

    /// YNAB through the service: Starting Balance sets the created account's starting balance, not income.
    func testYNABStartingBalanceIsNotIncome() throws {
        let context = try makeContext()
        let text = """
            "Account","Flag","Date","Payee","Category Group/Category","Category Group","Category","Memo","Outflow","Inflow","Cleared"
            "Checking","","09/01/2025","Starting Balance","Inflow: Ready to Assign","Inflow","Ready to Assign","",$0.00,$1000.00,"Reconciled"
            "Checking","","09/02/2025","Trader Joe's","Everyday: Groceries","Everyday","Groceries","",$30.00,$0.00,"Cleared"

            """
        let s = try session(context, file("YNAB Export - Plan Register.csv", text))
        XCTAssertEqual(s.formats, [.ynab])
        let plan = s.initialPlan
        XCTAssertEqual(plan.transactions.count, 1)
        XCTAssertEqual(plan.summary.income, 0)
        XCTAssertEqual(plan.newAccounts.first?.account.openingBalance, 1000)
        _ = try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        XCTAssertEqual(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" }?.openingBalance, 1000)
    }
}

// MARK: - .xlsx (IMP-36) through the service

/// A stored (uncompressed) zip — enough for workbooks built in a test.
enum StoredZip {
    static func make(_ entries: [(String, String)]) -> Data {
        var out: [UInt8] = [], directory: [UInt8] = []
        func u16(_ v: Int, _ a: inout [UInt8]) { a += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int, _ a: inout [UInt8]) { a += (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        for (name, text) in entries {
            let body = Array(text.utf8), n = Array(name.utf8), crc = Int(CRC32.checksum(body)), offset = out.count
            u32(0x0403_4B50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(body.count, &out); u32(body.count, &out); u16(n.count, &out); u16(0, &out)
            out += n + body
            u32(0x0201_4B50, &directory); u16(20, &directory); u16(20, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory); u32(crc, &directory); u32(body.count, &directory); u32(body.count, &directory)
            u16(n.count, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u32(0, &directory); u32(offset, &directory)
            directory += n
        }
        let cd = out.count
        out += directory
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(directory.count, &out); u32(cd, &out); u16(0, &out)
        return Data(out)
    }

    /// A workbook of inline-string / number sheets: (name, rows of cells).
    static func workbook(_ sheets: [(String, [[String]])]) -> Data {
        var entries: [(String, String)] = []
        var tags = "", rels = ""
        for (i, sheet) in sheets.enumerated() {
            tags += "<sheet name=\"\(sheet.0)\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
            rels += "<Relationship Id=\"rId\(i + 1)\" Target=\"worksheets/sheet\(i + 1).xml\"/>"
            let rows = sheet.1.enumerated().map { r, cells in
                "<row r=\"\(r + 1)\">" + cells.map { c in
                    !c.isEmpty && c.allSatisfy({ "0123456789.-".contains($0) })
                        ? "<c><v>\(c)</v></c>" : "<c t=\"inlineStr\"><is><t>\(c)</t></is></c>"
                }.joined() + "</row>"
            }.joined()
            entries.append(("xl/worksheets/sheet\(i + 1).xml", "<worksheet><sheetData>\(rows)</sheetData></worksheet>"))
        }
        entries.append(("xl/workbook.xml", "<workbook xmlns:r=\"r\"><sheets>\(tags)</sheets></workbook>"))
        entries.append(("xl/_rels/workbook.xml.rels", "<Relationships>\(rels)</Relationships>"))
        return make(entries)
    }
}

@MainActor
final class ImportXLSXServiceTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "ImportXLSXServiceTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        ImportService.defaults = suite
    }

    override func tearDown() {
        ImportService.defaults = .standard
        suite.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var now: Date { ImportService.calendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 12))! }

    private static let monarch: [[String]] = [
        ["Date", "Merchant", "Category", "Account", "Original Statement", "Notes", "Amount", "Tags"],
        ["45902", "Blue Bottle", "Coffee Shops", "Chase Sapphire", "BLUE BOTTLE", "", "-4.5"],
        ["45903", "Acme", "Paychecks", "Chase Sapphire", "ACME", "", "2500"],
    ]

    private func context() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        DefaultDataSeeder.seedIfNeeded(in: container.mainContext)
        try container.mainContext.save()
        return container.mainContext
    }

    /// A workbook goes through the same preview, one save and Undo as a CSV; the preview writes nothing.
    func testWorkbookImportsLikeACSVWithUndo() throws {
        let context = try context()
        let before = try StoreSnapshot.take(context)
        let file = ImportService.PickedFile(fileName: "Budget.xlsx", data: StoredZip.workbook([("Transactions", Self.monarch)]))
        guard case .failure(.failure(.unreadableFile)) = ImportService.readContents(of: URL(fileURLWithPath: "/nonexistent/Budget.xlsx"),
                                                                                   fileName: "Budget.xlsx") else {
            return XCTFail("an .xlsx is no longer refused by its name")
        }
        guard case let .transactions(s) = ImportService.prepare(file, existing: try ImportService.existing(context: context), now: now)
        else { return XCTFail("a workbook previews") }
        XCTAssertEqual(s.formats, [.monarch])
        XCTAssertEqual(s.initialPlan.transactions.count, 2)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        let result = try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        XCTAssertEqual(result.inserted, 2)
        _ = try ImportService.undo(context: context)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    /// Several sheets ask "Which sheet?"; a damaged workbook is refused calmly and writes nothing.
    func testSeveralSheetsAskAndDamagedWorkbooksWriteNothing() throws {
        let context = try context()
        let before = try StoreSnapshot.take(context)
        let existing = try ImportService.existing(context: context)
        let two = ImportService.PickedFile(fileName: "Budget.xlsx", data: StoredZip.workbook([("Jan", Self.monarch), ("Feb", Self.monarch)]))
        guard case let .chooseSheet(_, names) = ImportService.prepare(two, existing: existing, now: now) else { return XCTFail("asks") }
        XCTAssertEqual(names, ["Jan", "Feb"])
        var chosen = two
        chosen.sheet = "Feb"
        guard case .transactions = ImportService.prepare(chosen, existing: existing, now: now) else { return XCTFail("reads Feb") }
        guard case .failed = ImportService.prepare([two, two], kinds: [nil, nil], existing: existing, now: now) else { return XCTFail() }
        var damaged = StoredZip.workbook([("Transactions", Self.monarch)])
        damaged[damaged.count / 2] ^= 0xFF
        let bad = ImportService.PickedFile(fileName: "Budget.xlsx", data: damaged)
        guard case let .refused(refusal) = ImportService.prepare(bad, existing: existing, now: now) else { return XCTFail("refused") }
        XCTAssertEqual(refusal, .workbookUnreadable)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertNil(suite.data(forKey: ImportService.undoKey))
    }

    /// A positions sheet in a workbook reaches the positions reader as its CSV text.
    func testPositionsWorkbookIsHandedOnAsText() throws {
        let context = try context()
        let rows = [["Account Number", "Account Name", "Symbol", "Description", "Quantity", "Last Price", "Current Value"],
                    ["X1234", "Brokerage", "VTI", "Vanguard Total", "10", "250", "2500"]]
        let file = ImportService.PickedFile(fileName: "Positions.xlsx", data: StoredZip.workbook([("Positions", rows)]))
        guard case let .positions(handed, _) = ImportService.prepare(file, existing: try ImportService.existing(context: context), now: now)
        else { return XCTFail("routed to positions") }
        XCTAssertTrue(String(decoding: handed.data, as: UTF8.self).hasPrefix("Account Number,Account Name,Symbol"))
    }
}

private extension TransactionRecord {
    var importSnapshotText: String {
        "\(id)|\(accountId)|\(toAccountId?.uuidString ?? "")|\(amount)|\(transactionType)|\(date.timeIntervalSince1970)|\(merchant)|\(updatedAt.timeIntervalSince1970)"
    }
}
