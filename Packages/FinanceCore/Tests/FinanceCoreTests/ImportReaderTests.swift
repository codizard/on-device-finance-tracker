import XCTest
@testable import FinanceCore

/// IMP-5 (encodings, trailing columns, blank lines), IMP-6 (limits before parsing), §6.3 refusals.
final class ImportReaderTests: XCTestCase {
    /// UTF-8 with a BOM, UTF-16 LE / BE with a BOM and Windows-1252 all read `é`, `’`, `€` and `ï`.
    func testEncodingsReadTheSameText() throws {
        var merchants: [ImportEncoding: [String]] = [:]
        for (file, encoding) in [("monarch-utf8-bom.csv", ImportEncoding.utf8BOM), ("monarch-utf16le.csv", .utf16LE),
                                 ("monarch-utf16be.csv", .utf16BE), ("monarch-cp1252.csv", .windows1252)] {
            let table = try ImportFixtures.table(file)
            XCTAssertEqual(table.encoding, encoding, file)
            XCTAssertEqual(table.headerKeys.first, "date", "the BOM is not part of the first header (\(file))")
            let parsed = ImportParser.parse(table, format: .monarch, calendar: ImportFixtures.calendar, now: ImportFixtures.now)
            XCTAssertEqual(parsed.errors, [], file)
            merchants[encoding] = parsed.rows.map(\.description)
            XCTAssertEqual(parsed.rows.first?.notes, "It’s €5 abroad", file)
        }
        XCTAssertEqual(Set(merchants.values), [["Café Crème", "Naïve Bakery"]])
    }

    /// Windows-1252, not Latin-1: 0x92 is a curly apostrophe and 0x80 the euro sign.
    func testWindows1252IsNotLatin1() {
        let (text, encoding) = ImportReader.decode(Data([0x49, 0x74, 0x92, 0x73, 0x20, 0x80, 0x35, 0x20, 0xE9]))
        XCTAssertEqual(encoding, .windows1252)
        XCTAssertEqual(text, "It’s €5 é")
    }

    func testTrailingEmptyColumnsAndBlankLinesIgnored() throws {
        let table = ImportFixtures.table(text: "Date,Merchant,Account,Amount,Tags,\n\n2025-09-01,A,Card,-1.00,,\n\n\n2025-09-02,B,Card,-2.00,,\n")
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual(table.rows.map(\.line), [1, 3, 6], "physical line numbers, as a spreadsheet shows them")
        XCTAssertEqual(table.rows[0].fields.count, 5, "the trailing empty header cell is dropped")
        XCTAssertEqual(table.firstLine, "Date, Merchant, Account, Amount, Tags")
    }

    /// 200,001 rows refused by count; 200,000 accepted; 20 MB + 1 byte refused by size — both before parsing.
    func testLimitsRefuseBeforeParsing() {
        let header = "Date,Merchant,Account,Amount,Tags\n"
        let line = "2025-09-01,A,Card,-1,x\n"
        let ok = header + String(repeating: line, count: ImportLimits.maxRows)
        guard case .success = ImportReader.read(Data(ok.utf8), fileName: "ok.csv") else { return XCTFail("200,000 rows must be accepted") }
        let tooMany = header + String(repeating: line, count: ImportLimits.maxRows + 1)
        XCTAssertEqual(refusal(ImportReader.read(Data(tooMany.utf8), fileName: "big.csv")), .tooManyRows)
        let big = Data(count: ImportLimits.maxBytes + 1)
        XCTAssertEqual(refusal(ImportReader.read(big, fileName: "big.csv")), .tooLarge)
        XCTAssertEqual(ImportReader.refusal(fileName: "big.csv", byteCount: ImportLimits.maxBytes + 1), .tooLarge)
        XCTAssertNil(ImportReader.refusal(fileName: "ok.csv", byteCount: ImportLimits.maxBytes))
    }

    /// §6.3: Excel, Numbers, PDF, a backup, binary, empty — each with its own message.
    func testRefusalsByKind() {
        // I3: `.xlsx` is read (IMP-36); the old binary `.xls` is refused.
        XCTAssertNil(ImportReader.refusal(fileName: "Budget.xlsx", byteCount: 10))
        XCTAssertEqual(ImportReader.refusal(fileName: "Budget.xls", byteCount: 10), .excel)
        XCTAssertEqual(ImportReader.refusal(fileName: "Budget.numbers", isDirectory: true, byteCount: nil), .numbers)
        XCTAssertEqual(ImportReader.refusal(fileName: "Statement.PDF", byteCount: 10), .pdf)
        XCTAssertEqual(ImportReader.refusal(fileName: "FinanceTrackerBackup-2026-10-01", isDirectory: true, byteCount: nil), .backup)
        XCTAssertEqual(refusal(ImportReader.read(Data([0x50, 0x4B, 0x03, 0x04, 1, 2]), fileName: "download.csv")), .workbookUnreadable)
        XCTAssertEqual(refusal(ImportReader.read(Data("%PDF-1.7 ...".utf8), fileName: "stmt.csv")), .pdf)
        XCTAssertEqual(refusal(ImportReader.read(Data(#"{"accounts":[],"schemaVersion":4}"#.utf8), fileName: "x.json")), .backup)
        XCTAssertEqual(refusal(ImportReader.read(Data([0x41, 0x00, 0x42, 0x00, 0x0A]), fileName: "x.csv")), .notText)
        XCTAssertEqual(refusal(ImportReader.read(Data("\n\n  \n".utf8), fileName: "x.csv")), .empty)
        XCTAssertEqual(refusal(ImportReader.read(Data(), fileName: "x.csv")), .empty)
        for r in [ImportRefusal.tooLarge, .tooManyRows, .empty, .excel, .workbookUnreadable, .numbers, .pdf, .backup, .notText] {
            XCTAssertFalse(r.message.isEmpty)
        }
        XCTAssertTrue(ImportRefusal.tooLarge.message.contains("20 MB"))
    }

    private func refusal(_ r: Result<ImportTable, ImportRefusal>) -> ImportRefusal? {
        if case let .failure(e) = r { return e }
        return nil
    }
}

/// IMP-4: every fixture detects to its format; header permutations; ties ask; nothing for a
/// non-financial file; positions and values files are routed (IMP-37).
final class ImportDetectorTests: XCTestCase {
    func decision(_ file: String) throws -> ImportDetector.Decision {
        ImportDetector.decide(ImportDetector.detect(try ImportFixtures.table(file), fileName: file))
    }

    func testEveryFixtureDetectsToItsFormat() throws {
        let expected: [(String, ImportKind)] = [
            ("mint.csv", .transactions(.mint)), ("monarch.csv", .transactions(.monarch)),
            ("monarch-owner.csv", .transactions(.monarch)), ("native.csv", .transactions(.native)),
            ("monarch-utf8-bom.csv", .transactions(.monarch)), ("monarch-utf16le.csv", .transactions(.monarch)),
            ("monarch-utf16be.csv", .transactions(.monarch)), ("monarch-cp1252.csv", .transactions(.monarch)),
            ("monarch-balances.csv", .values(.monarchBalances)), ("values-native.csv", .values(.native)),
            ("positions-fidelity.csv", .positions(.fidelity)), ("positions-vanguard.csv", .positions(.vanguard)),
            // No brokerage's fixed layout reads it: "Which brokerage?" (today's dialog).
            ("positions-generic.csv", .positions(nil)),
        ]
        for (file, kind) in expected {
            XCTAssertEqual(try decision(file), .use(kind), file)
        }
    }

    func testNonFinancialFileIsNothing() throws {
        XCTAssertEqual(try decision("non-financial.csv"), .ask([]))
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(ImportFixtures.table(text: "This is not a positions file\ndate,merchant,amount\n2026-10-01,Coffee,4.50\n"))), .ask([]))
    }

    /// Order-free, case-, space- and `_`-insensitive, extra columns allowed.
    func testHeaderPermutationsAndSpellings() {
        let headers = [
            "Amount,Tags,Date,Account,Merchant,Original Statement,Notes,Category",
            "DATE,MERCHANT,CATEGORY,ACCOUNT,ORIGINAL_STATEMENT,NOTES,AMOUNT,TAGS,Extra Column",
            "date , merchant,account, amount,original statement",
        ]
        for h in headers {
            let t = ImportFixtures.table(text: h + "\n2025-09-01,a,b,c,d,e,f,g\n")
            XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(t)), .use(.transactions(.monarch)), h)
        }
        let mint = ImportFixtures.table(text: "transaction_type,Account Name,description,AMOUNT,Date\nx\n")
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(mint)), .use(.transactions(.mint)))
        let native = ImportFixtures.table(text: "tags,notes,to_account,account,category,merchant,amount,type,date\nx\n")
        XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(native)), .use(.transactions(.native)))
    }

    /// A file two layouts read differently (sign rule) asks; a weak match alone asks too.
    func testTiesAndWeakMatchesAsk() {
        // Both This app's columns (type) and Mint's (transaction type + account name): different meaning.
        let both = ImportFixtures.table(text: "Date,Type,Amount,Account,Transaction Type,Account Name,Description\nx\n")
        guard case let .ask(c) = ImportDetector.decide(ImportDetector.detect(both)) else { return XCTFail("must ask") }
        XCTAssertEqual(Set(c.map(\.kind)), [.transactions(.native), .transactions(.mint)])
        // Date, Amount, Account only: maybe Monarch (signed) — not sure enough to use.
        let weak = ImportFixtures.table(text: "Date,Amount,Account\n2025-09-01,-1,Card\n")
        guard case let .ask(w) = ImportDetector.decide(ImportDetector.detect(weak)) else { return XCTFail("must ask") }
        XCTAssertEqual(w.map(\.kind), [.transactions(.monarch)])
        XCTAssertFalse(w[0].strong)
    }

    func testDetectFromBytes() throws {
        guard case let .success(r) = ImportDetector.detect(data: try ImportFixtures.data("mint.csv"), fileName: "transactions.csv") else {
            return XCTFail("refused")
        }
        XCTAssertEqual(r.decision, .use(.transactions(.mint)))
        guard case .failure(.workbookUnreadable) = ImportDetector.detect(data: Data([0x50, 0x4B, 0x03, 0x04, 9]), fileName: "Budget.xlsx") else {
            return XCTFail("a damaged xlsx is refused calmly (I3)")
        }
    }
}
