import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Import I4 part 1 (bank download files) through the real service: an OFX / QFX / QIF file asks
/// "Which account?" per account (`ofx:<last 4>`, `qif:<account name>`), writes nothing before Import,
/// writes exactly its plan in one save (IMP-GR-1…3), remembers the account only after the save, adds
/// nothing the second time, and Undo puts the store back exactly (IMP-GR-5). Damaged, investment and
/// other-currency files are refused with nothing written. Required by name in `scripts/verify.sh`.
@MainActor
final class ImportBankFileServiceTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "ImportBankFileServiceTests-\(UUID().uuidString)"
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

    /// QFX (OFX 1.x SGML, Chase-like): a card; purchases negative, the payment positive; LEDGERBAL.
    private static let qfx = """
        OFXHEADER:100\r
        DATA:OFXSGML\r
        VERSION:102\r
        SECURITY:NONE\r
        ENCODING:USASCII\r
        CHARSET:1252\r
        COMPRESSION:NONE\r
        OLDFILEUID:NONE\r
        NEWFILEUID:NONE\r
        \r
        <OFX><SIGNONMSGSRSV1><SONRS><STATUS><CODE>0<SEVERITY>INFO</STATUS><DTSERVER>20251001<LANGUAGE>ENG<FI><ORG>Chase<FID>10898</FI></SONRS></SIGNONMSGSRSV1>\r
        <CREDITCARDMSGSRSV1><CCSTMTTRNRS><TRNUID>1<STATUS><CODE>0<SEVERITY>INFO</STATUS><CCSTMTRS><CURDEF>USD\r
        <CCACCTFROM><ACCTID>4266841234569012</CCACCTFROM><BANKTRANLIST><DTSTART>20250901<DTEND>20250930\r
        <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20250910120000[0:GMT]<TRNAMT>-4.50<FITID>F1<NAME>STARBUCKS STORE 123</STMTTRN>\r
        <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20250920120000[0:GMT]<TRNAMT>-54.20<FITID>F2<NAME>WHOLEFDS SJC #10234</STMTTRN>\r
        <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20250920120000[0:GMT]<TRNAMT>-54.20<FITID>F2<NAME>WHOLEFDS SJC #10234</STMTTRN>\r
        <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20250922120000[0:GMT]<TRNAMT>-12.00<FITID>F3<NAME>CAFE</STMTTRN>\r
        </BANKTRANLIST><LEDGERBAL><BALAMT>-358.70<DTASOF>20250930</LEDGERBAL></CCSTMTRS></CCSTMTTRNRS></CREDITCARDMSGSRSV1></OFX>\r

        """

    /// Quicken "all accounts" QIF: two accounts, the card payment on both sides.
    private static let qif = """
        !Account
        NChecking
        TBank
        ^
        !Type:Bank
        D9/1'25
        T2,500.00
        PACME CORP PAYROLL
        LSalary
        ^
        D9/26'25
        T-500.00
        PPayment to Visa
        L[Visa]
        ^
        !Account
        NVisa
        TCCard
        ^
        !Type:CCard
        D9/3'25
        T-54.20
        PSAFEWAY #1234
        LGroceries
        ^
        D9/26'25
        T500.00
        PPayment from checking
        L[Checking]
        ^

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

    private func prepared(_ context: ModelContext, _ f: ImportService.PickedFile) throws -> ImportService.Prepared {
        ImportService.prepare([f], kinds: [nil], existing: try ImportService.existing(context: context), now: now,
                              remembered: ImportService.rememberedChoices())
    }

    private func session(_ context: ModelContext, _ f: ImportService.PickedFile) throws -> ImportService.Session {
        let p = try prepared(context, f)
        guard case let .transactions(s) = p else { XCTFail("\(p)"); throw ImportService.Failure.nothingToImport }
        return s
    }

    func testOFXImportWritesExactlyItsPlanAndUndoTakesItBack() throws {
        let context = try makeContext()
        context.insert(AccountRecord(name: "Checking", typeRaw: "checking", openingBalance: 1000, sortOrder: 5,
                                     createdAt: day(2025, 1, 1)))
        try context.save()
        let before = try StoreSnapshot.take(context)

        let s = try session(context, file("Chase_Activity.qfx", Self.qfx))
        XCTAssertEqual(s.formats, [.ofx])
        let q = try XCTUnwrap(s.accountQuestions.first)
        XCTAssertEqual(s.accountQuestions.count, 1)
        XCTAssertEqual(q.sourceKey, "ofx:9012")
        XCTAssertEqual(q.defaultName, "Chase card …9012")
        XCTAssertEqual(q.defaultType, .creditCard)
        XCTAssertEqual(q.lastFour, "9012")
        XCTAssertNil(q.preselected, "never a guess")
        XCTAssertEqual(s.initialPlan.transactions.count, 0, "nothing goes anywhere before the answer")
        XCTAssertEqual(s.initialPlan.unreadable.count, 1, "the FITID repeat is listed, added once")

        var c = s.initialChoices
        c.targets[q.fileAccountId] = .new
        let answered = s.answering(c)
        let plan = answered.initialPlan
        XCTAssertEqual(plan.transactions.count, 3)
        XCTAssertEqual(plan.newAccounts.count, 1)
        // IMP-10a: the ledger balance gives the starting balance (−358.70 + 70.70 = −288.00).
        XCTAssertEqual(plan.newAccounts.first?.account.openingBalance, Decimal(string: "-288.00"))
        XCTAssertNotNil(plan.newAccounts.first?.balanceFromFile)
        XCTAssertEqual(try StoreSnapshot.take(context), before, "the preview writes nothing")
        XCTAssertNil(suite.data(forKey: ImportService.accountMapKey))

        var saves = 0
        let result = try ImportService.apply(answered, choices: c, context: context, now: now,
                                             save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(result.inserted, plan.transactions.count)
        // Exactly the plan: nothing removed or changed; only its account and rows added.
        let after = try StoreSnapshot.take(ModelContext(context.container))
        for (entity, rows) in before {
            let current = after[entity] ?? [:]
            XCTAssertEqual(Set(rows.keys).subtracting(current.keys), [], "\(entity): nothing removed")
            for (id, fields) in rows { XCTAssertEqual(current[id], fields, "\(entity) \(id) unchanged") }
            let added = ["accounts": plan.newAccounts.count, "categories": plan.newCategories.count,
                         "transactions": plan.transactions.count][entity] ?? 0
            XCTAssertEqual(current.count - rows.count, added, entity)
        }
        let stored = try context.fetch(FetchDescriptor<TransactionRecord>()).filter { before["transactions"]?[$0.id.uuidString] == nil }
        XCTAssertEqual(Set(stored.map(\.amount)), [Decimal(string: "4.50")!, Decimal(string: "54.20")!, 12])
        XCTAssertNotNil(ImportAccountMap.read(suite.data(forKey: ImportService.accountMapKey)).value?.entries["ofx:9012"],
                        "remembered only after the save")

        // The same file again: the account is preselected and nothing is added twice.
        let again = try session(context, file("Chase_Activity.qfx", Self.qfx))
        XCTAssertEqual(again.accountQuestions.first?.preselection, .remembered)
        XCTAssertEqual(again.initialPlan.transactions.count, 0)

        // Undo: the store is back exactly.
        _ = try ImportService.undo(context: context)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    func testQIFAllAccountsAsksPerAccountPairsTheTransferAndUndoes() throws {
        let context = try makeContext()
        let before = try StoreSnapshot.take(context)
        let s = try session(context, file("Quicken export.qif", Self.qif))
        XCTAssertEqual(s.formats, [.qif])
        XCTAssertEqual(s.accountQuestions.map(\.sourceKey), ["qif:checking", "qif:visa"])
        XCTAssertEqual(s.accountQuestions.map(\.defaultName), ["Checking", "Visa"])
        XCTAssertEqual(s.accountQuestions.map(\.defaultType), [.checking, .creditCard])
        var c = s.initialChoices
        for q in s.accountQuestions { c.targets[q.fileAccountId] = .new }
        let answered = s.answering(c)
        let plan = answered.initialPlan
        XCTAssertEqual(plan.transactions.count, 3)
        XCTAssertEqual(plan.transactions.filter { $0.type == .transfer }.count, 1, "the payment is one transfer")
        XCTAssertEqual(try StoreSnapshot.take(context), before)

        let result = try ImportService.apply(answered, choices: c, context: context, now: now)
        XCTAssertEqual(result.inserted, 3)
        let map = try XCTUnwrap(ImportAccountMap.read(suite.data(forKey: ImportService.accountMapKey)).value)
        XCTAssertNotNil(map.entries["qif:checking"])
        XCTAssertNotNil(map.entries["qif:visa"])
        _ = try ImportService.undo(context: context)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    func testDamagedInvestmentAndOtherCurrencyFilesWriteNothing() throws {
        let context = try makeContext()
        let before = try StoreSnapshot.take(context)
        let qfx = Data(Self.qfx.utf8)
        let eur = Self.qfx.replacingOccurrences(of: "<CURDEF>USD", with: "<CURDEF>EUR")
        let investment = "OFXHEADER:100\r\n\r\n<OFX><INVSTMTMSGSRSV1><INVSTMTTRNRS><INVSTMTRS><CURDEF>USD<INVACCTFROM>"
            + "<ACCTID>X1</INVACCTFROM></INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1></OFX>"
        let cases: [(ImportService.PickedFile, ImportRefusal)] = [
            (ImportService.PickedFile(fileName: "cut.qfx", data: qfx.prefix(qfx.count * 2 / 3)), .bankFileUnreadable),
            (file("cut.qif", String(Self.qif.dropLast(3))), .bankFileUnreadable),
            (file("not.ofx", "Date,Amount\n2025-09-01,1\n"), .bankFileUnreadable),
            (ImportService.PickedFile(fileName: "bin.qfx", data: Data([0x00, 0x01, 0x02, 0xFF])), .notText),
            (file("eur.qfx", eur), .otherCurrency(file: "EUR", app: "USD")),
            (file("fidelity.ofx", investment), .investmentDownload),
        ]
        for (f, refusal) in cases {
            let p = try prepared(context, f)
            guard case let .refused(r) = p else { XCTFail("\(f.fileName): \(p)"); continue }
            XCTAssertEqual(r, refusal, f.fileName)
        }
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertNil(suite.data(forKey: ImportService.undoKey))
        XCTAssertNil(suite.data(forKey: ImportService.accountMapKey))

        // A file in the app's own currency is read.
        let settings = try XCTUnwrap(context.fetch(FetchDescriptor<AppSettingsRecord>()).first)
        settings.currencyCode = "EUR"
        try context.save()
        guard case .transactions = try prepared(context, file("eur.qfx", eur)) else { return XCTFail("EUR app reads a EUR file") }
    }
}
