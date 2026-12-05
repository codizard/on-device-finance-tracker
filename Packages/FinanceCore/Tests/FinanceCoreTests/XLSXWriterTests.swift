import XCTest
@testable import FinanceCore

/// XLSX1: the workbook writer, read back by this app's own `XLSXReader`.
final class XLSXWriterTests: XCTestCase {
    let calendar = TestSupport.calendar
    let asOf = TestSupport.date(2026, 11, 8, 12)

    /// A document with every sheet populated and the awkward text: non-ASCII, line breaks (CR LF too),
    /// a 32,000-character note, text starting with `= + - @`, a literal `_x0041_`, a control character,
    /// a 38-digit cost basis, a newer build's account type.
    func document() -> BackupDocument {
        let food = Category(name: "Café & Food", sortOrder: 1)
        let groceries = Category(name: "Groceries", parentId: food.id, sortOrder: 0)
        let old = Category(name: "Old", isArchived: true, sortOrder: 2)
        let checking = Account(name: "Chase Checking", type: .checking, openingBalance: 1000, sortOrder: 0, institution: "Chase")
        let card = Account(name: "Sapphire ✈︎", type: .creditCard, sortOrder: 1, owner: .joint)
        let brokerage = Account(name: "Fidelity Brokerage", type: .investment, isArchived: true, sortOrder: 2,
                                investmentKindRaw: "brokerage")
        let future = Account(name: "Future", type: .other, sortOrder: 3, typeRaw: "spaceship")
        let longNote = String(repeating: "Ünïcödé note ", count: 2_462) + "end" // 32,009 characters
        let transactions = [
            Transaction(date: TestSupport.date(2026, 9, 21), amount: TestSupport.dec("24.82"), type: .expense,
                        categoryId: groceries.id, merchant: "Costco", accountId: checking.id, notes: longNote, tags: ["family", "bulk"]),
            Transaction(date: TestSupport.date(2026, 9, 22), amount: TestSupport.dec("2000"), type: .income,
                        categoryId: food.id, merchant: "=HYPERLINK(\"http://x\",\"pay\")", accountId: checking.id,
                        notes: "line 1\r\nline 2\nline 3"),
            Transaction(date: TestSupport.date(2026, 9, 23), amount: TestSupport.dec("0.5"), type: .expense,
                        merchant: "+SUM(A1:A9)", accountId: card.id, notes: "-2+3"),
            Transaction(date: TestSupport.date(2026, 9, 24), amount: TestSupport.dec("300"), type: .transfer,
                        merchant: "@cmd|' /C calc'!A0", accountId: checking.id, toAccountId: card.id,
                        notes: "literal _x0041_ and a \u{0B} control, tab\there, <b>&amp;</b>"),
            Transaction(date: TestSupport.date(2026, 9, 25), amount: TestSupport.dec("12345678901234.5"), type: .expense,
                        merchant: "日本語のお店", accountId: future.id, notes: "  padded  "),
        ]
        let value = Valuation(accountId: brokerage.id, date: TestSupport.date(2026, 10, 12), value: TestSupport.dec("98412.37"),
                              note: "Q3, \"statement\"", sourceRaw: Valuation.positionsFileSource)
        let balance = Valuation(accountId: card.id, date: TestSupport.date(2026, 10, 22), value: TestSupport.dec("-803.1"),
                                note: "Oct statement", sourceRaw: Valuation.balanceSource)
        let holdings = [
            Holding(valuationId: value.id, accountId: brokerage.id, symbol: "VXUS", name: "VANGUARD TOTAL INTL",
                    quantityText: "331.12345678", priceText: "61.34", value: TestSupport.dec("20311.11"), costBasisText: "20000"),
            Holding(valuationId: value.id, accountId: brokerage.id, symbol: "", name: "Cash", quantityText: "", priceText: "",
                    value: TestSupport.dec("78101.26"), costBasisText: "98765432109876543210.123456789012345678",
                    kindRaw: "cash", sortOrder: 1),
        ]
        return BackupDocument(exportedAt: asOf, accounts: [checking, card, brokerage, future],
                              categories: [old, groceries, food], transactions: transactions,
                              budgets: [Budget(categoryId: groceries.id, monthlyLimit: 400), Budget(categoryId: food.id, monthlyLimit: TestSupport.dec("650.5"))],
                              valuations: [value, balance], holdings: holdings)
    }

    func readBack(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws -> [String: [[String]]] {
        guard case let .success(sheets) = XLSXReader.sheets(data) else {
            XCTFail("our own reader can't read the workbook", file: file, line: line); return [:]
        }
        var result: [String: [[String]]] = [:]
        for sheet in sheets {
            let width = sheet.rows.first?.fields.count ?? 0
            result[sheet.name] = sheet.rows.map { $0.fields + Array(repeating: "", count: max(0, width - $0.fields.count)) }
        }
        return result
    }

    /// Every sheet reads back as exactly the CSV's rows (the mirrored sheets) or the expected text.
    func testEverySheetReadsBackToTheSameValues() throws {
        let doc = document()
        let data = FinanceWorkbook.data(document: doc, calendar: calendar, asOf: asOf)
        let sheets = try readBack(data)
        XCTAssertEqual(Set(sheets.keys), Set(FinanceWorkbook.sheetNames))
        guard case let .success(ordered) = XLSXReader.sheets(data) else { return XCTFail() }
        XCTAssertEqual(ordered.map(\.name), FinanceWorkbook.sheetNames, "workbook order")

        let transactions = TransactionCSV.rows(transactions: doc.transactions, accounts: doc.accounts,
                                               categories: doc.categories, calendar: calendar)
        XCTAssertEqual(sheets["Transactions"], transactions)
        XCTAssertEqual(sheets["Transactions"]?[1][7].count, 32_009, "the 32k note is whole")
        XCTAssertEqual(sheets["Transactions"]?[2][7], "line 1\r\nline 2\nline 3", "CR LF survives the XML")
        XCTAssertEqual(sheets["Transactions"]?[4][7], "literal _x0041_ and a \u{0B} control, tab\there, <b>&amp;</b>")
        XCTAssertEqual(sheets["Transactions"]?[5][3], "日本語のお店")
        XCTAssertEqual(sheets["Transactions"]?[5][2], "12345678901234.5", "15 digits stay a number, exactly")
        XCTAssertEqual(sheets["Balances"], BalancesCSV.rows(valuations: doc.valuations, accounts: doc.accounts, calendar: calendar))
        XCTAssertEqual(sheets["Values"], ValuesCSV.rows(valuations: doc.valuations, accounts: doc.accounts, calendar: calendar))
        XCTAssertEqual(sheets["Holdings"], ValuesCSV.holdingsRows(holdings: doc.holdings, valuations: doc.valuations,
                                                                  accounts: doc.accounts, calendar: calendar))
        XCTAssertEqual(sheets["Holdings"]?[2][8], "98765432109876543210.123456789012345678", "a 38-digit cost basis is kept as text")
        XCTAssertEqual(sheets["Accounts"], [
            FinanceWorkbook.accountsHeader,
            ["Chase Checking", "checking", "", "Chase", "me", "2675.18", "FALSE"],
            ["Sapphire ✈︎", "creditCard", "", "", "joint", "-803.1", "FALSE"],
            ["Fidelity Brokerage", "investment", "brokerage", "", "me", "98412.37", "TRUE"],
            ["Future", "spaceship", "", "", "me", "-12345678901234.5", "FALSE"],
        ])
        XCTAssertEqual(sheets["Budgets"], [FinanceWorkbook.budgetsHeader, ["Café & Food", "650.5"], ["Café & Food > Groceries", "400"]])
        XCTAssertEqual(sheets["Categories"], [FinanceWorkbook.categoriesHeader, ["Café & Food", "", "FALSE"],
                                              ["Café & Food > Groceries", "Café & Food", "FALSE"], ["Old", "", "TRUE"]])
    }

    /// Text starting with `=`, `+`, `-` or `@` is an inline string, never a formula (no `<f>` anywhere),
    /// and reads back as typed.
    func testFormulaLikeTextIsNeverAFormula() throws {
        let risky = ["=1+1", "+SUM(A1:A9)", "-2+3", "@cmd", "=HYPERLINK(\"http://x\")", "-5"]
        let sheet = XLSXWorksheet(name: "T", header: ["text"], rows: risky.map { [.text($0)] })
        let xml = XLSXWriter.sheetXML(sheet)
        XCTAssertFalse(xml.contains("<f>") || xml.contains("<f "), xml)
        XCTAssertEqual(xml.components(separatedBy: "t=\"inlineStr\"").count - 1, risky.count + 1, "every text cell (and the header)")
        let data = XLSXWriter.workbook([sheet])
        XCTAssertEqual(try readBack(data)["T"], [["text"]] + risky.map { [$0] })
        // The whole package has no formula and no shared strings part.
        guard case let .success(zip) = ZipArchive.open(data) else { return XCTFail() }
        for name in zip.entries.keys {
            guard case let .success(bytes) = zip.contents(of: name) else { return XCTFail(name) }
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("<f>"), name)
        }
        XCTAssertNil(zip.entries["xl/sharedStrings.xml"])
    }

    /// The sheet XML of a tiny workbook, byte for byte.
    func testGoldenSheetXML() {
        let sheet = XLSXWorksheet(name: "Tiny", header: ["date", "amount", "note", "ok"], rows: [
            [.day("2026-11-08"), .money("-803.1"), .text("a & <b>"), .bool(true)],
            [.day("not a day"), .number("1E5"), .empty, .bool(false)],
        ])
        XCTAssertEqual(XLSXWriter.sheetXML(sheet), """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\
        <dimension ref="A1:D3"/>\
        <sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>\
        <selection pane="bottomLeft" activeCell="A2" sqref="A2"/></sheetView></sheetViews>\
        <sheetFormatPr defaultRowHeight="15"/><cols>\
        <col min="1" max="1" width="12" customWidth="1"/><col min="2" max="2" width="11" customWidth="1"/>\
        <col min="3" max="3" width="9" customWidth="1"/><col min="4" max="4" width="8" customWidth="1"/></cols>\
        <sheetData>\
        <row r="1"><c r="A1" t="inlineStr" s="3"><is><t>date</t></is></c><c r="B1" t="inlineStr" s="3"><is><t>amount</t></is></c>\
        <c r="C1" t="inlineStr" s="3"><is><t>note</t></is></c><c r="D1" t="inlineStr" s="3"><is><t>ok</t></is></c></row>\
        <row r="2"><c r="A2" s="1"><v>46334</v></c><c r="B2" s="2"><v>-803.1</v></c>\
        <c r="C2" t="inlineStr"><is><t>a &amp; &lt;b&gt;</t></is></c><c r="D2" t="b"><v>1</v></c></row>\
        <row r="3"><c r="A3" t="inlineStr"><is><t>not a day</t></is></c><c r="B3" t="inlineStr"><is><t>1E5</t></is></c>\
        <c r="D3" t="b"><v>0</v></c></row>\
        </sheetData></worksheet>
        """)
    }

    /// Numbers are the decimal text as given or text; dates are 1900-system serials.
    func testNumbersAndDates() {
        for good in ["0", "24.82", "-803.1", "2000", "0.123456789012", "123456789012345", "-0.5"] {
            XCTAssertTrue(XLSXWriter.isExactNumber(good), good)
        }
        for bad in ["", "-", "-0", "1.50", "007", "1E5", "+5", "1,000", "1234567890123456", ".5", "5.", "1.2.3", " 5", "٣"] {
            XCTAssertFalse(XLSXWriter.isExactNumber(bad), bad)
        }
        XCTAssertEqual(XLSXWriter.serial(ofDay: "1900-03-01"), 61)
        XCTAssertEqual(XLSXWriter.serial(ofDay: "2026-11-08"), 46334)
        XCTAssertEqual(XLSXWriter.serial(ofDay: "2024-02-29"), 45351)
        XCTAssertNil(XLSXWriter.serial(ofDay: "1900-02-28"), "before Excel's fictional 1900-02-29")
        XCTAssertNil(XLSXWriter.serial(ofDay: "2026-02-30"))
        XCTAssertNil(XLSXWriter.serial(ofDay: "2026-1-08"))
        for day in ["1900-03-01", "1999-12-31", "2026-11-08", "9999-12-31"] {
            let serial = XLSXWriter.serial(ofDay: day)!
            XCTAssertEqual(ExcelDates.isoDay(String(serial), date1904: false), day, "the reader's inverse")
        }
    }

    /// A text over Excel's 32,767-character cell limit is cut there (between characters); escapes.
    func testLongTextIsCutAtExcelsLimitAndEscapesRoundTrip() throws {
        let long = String(repeating: "é", count: 40_000)
        let tricky = "_x005F_ _x41 _xZZZZ_ \u{01}\u{1F}\u{FFFE} 😀"
        let sheet = XLSXWorksheet(name: "L", header: ["t"], rows: [[.text(long)], [.text(tricky)]])
        let rows = try readBack(XLSXWriter.workbook([sheet]))["L"]
        XCTAssertEqual(rows?[1][0].utf16.count, XLSXWriter.maxCellText)
        XCTAssertEqual(rows?[2][0], tricky)
        XCTAssertEqual(XLSXWriter.escapeText("_x0041_"), "_x005F_x0041_")
        XCTAssertEqual(XLSXReader.decodeEscapes("_x005F_x0041_"), "_x0041_")
        XCTAssertEqual(XLSXReader.decodeEscapes("a_x000D_b"), "a\rb")
    }

    /// A valid zip: every part listed with its CRC (the reader checks it), stored, deterministic.
    func testPackageIsAValidDeterministicZip() throws {
        let doc = document()
        XCTAssertEqual(FinanceWorkbook.data(document: doc, calendar: calendar, asOf: asOf),
                       FinanceWorkbook.data(document: doc, calendar: calendar, asOf: asOf), "same data, same bytes")
        let data = FinanceWorkbook.data(document: doc, calendar: calendar, asOf: asOf)
        guard case let .success(zip) = ZipArchive.open(data) else { return XCTFail() }
        XCTAssertEqual(Set(zip.entries.keys), Set(["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml",
                                                    "xl/_rels/workbook.xml.rels", "xl/styles.xml"]
                                                   + (1...7).map { "xl/worksheets/sheet\($0).xml" }))
        for name in zip.entries.keys {
            guard case let .success(bytes) = zip.contents(of: name) else { return XCTFail(name) }
            XCTAssertFalse(bytes.isEmpty, name)
        }
        XCTAssertEqual(data.prefix(4), Data([0x50, 0x4B, 0x03, 0x04]))
        // An empty workbook (no data at all) is still a valid package with every header.
        let empty = FinanceWorkbook.data(document: BackupDocument(), calendar: calendar, asOf: asOf)
        guard case let .success(emptyZip) = ZipArchive.open(empty) else { return XCTFail() }
        XCTAssertEqual(emptyZip.entries.count, 12)
        XCTAssertEqual(FinanceWorkbook.fileName(day: "2026-11-08"), "finance-2026-11-08.xlsx")
    }
}
