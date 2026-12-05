import Foundation
import XCTest
#if canImport(Compression)
import Compression
#endif
@testable import FinanceCore

/// Builds `.xlsx` test workbooks in memory (no fixture binaries in the repo): a minimal zip writer,
/// entries stored or raw-DEFLATE compressed (Compression framework, where it exists).
enum TestZip {
    struct Entry {
        var name: String
        var bytes: [UInt8]
        var deflate = true
        /// Lie about the uncompressed size in the directory (zip-bomb fixtures).
        var declaredSize: Int?
        var crc: UInt32?
        var flags: UInt16 = 0
    }

    static func deflate(_ bytes: [UInt8]) -> [UInt8]? {
        #if canImport(Compression)
        var out = [UInt8](repeating: 0, count: bytes.count + 1024)
        let n = bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                compression_encode_buffer(dst.baseAddress!, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? Array(out[0..<n]) : nil
        #else
        return nil
        #endif
    }

    static func make(_ entries: [Entry]) -> Data {
        var out: [UInt8] = []
        var directory: [UInt8] = []
        func u16(_ v: Int, _ a: inout [UInt8]) { a += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int, _ a: inout [UInt8]) { a += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)] }
        for e in entries {
            let packed = e.deflate ? deflate(e.bytes) : nil
            let method = packed == nil ? 0 : 8
            let body = packed ?? e.bytes
            let crc = Int(e.crc ?? CRC32.checksum(e.bytes))
            let name = Array(e.name.utf8)
            let offset = out.count
            u32(0x0403_4B50, &out); u16(20, &out); u16(Int(e.flags), &out); u16(method, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(body.count, &out); u32(e.declaredSize ?? e.bytes.count, &out); u16(name.count, &out); u16(0, &out)
            out += name + body
            u32(0x0201_4B50, &directory); u16(20, &directory); u16(20, &directory); u16(Int(e.flags), &directory)
            u16(method, &directory); u16(0, &directory); u16(0, &directory); u32(crc, &directory); u32(body.count, &directory)
            u32(e.declaredSize ?? e.bytes.count, &directory); u16(name.count, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory); u32(0, &directory); u32(offset, &directory)
            directory += name
        }
        let cdOffset = out.count
        out += directory
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(directory.count, &out); u32(cdOffset, &out); u16(0, &out)
        return Data(out)
    }

    /// A workbook: `sheets` = (name, sheet XML body rows, state).
    static func workbook(sheets: [(String, String, String)], shared: [String] = [], styles: String? = nil,
                         date1904: Bool = false, absoluteTargets: Bool = false, deflate: Bool = true,
                         prefix: String = "") -> Data {
        let ns = "xmlns\(prefix.isEmpty ? "" : ":" + prefix)=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
        let p = prefix.isEmpty ? "" : prefix + ":"
        var sheetTags = ""
        var rels = ""
        var entries: [Entry] = []
        for (i, s) in sheets.enumerated() {
            sheetTags += "<\(p)sheet name=\"\(s.0)\" sheetId=\"\(i + 1)\" state=\"\(s.2)\" r:id=\"rId\(i + 1)\"/>"
            rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" "
                + "Target=\"\(absoluteTargets ? "/xl/" : "")worksheets/sheet\(i + 1).xml\"/>"
            let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><\(p)worksheet \(ns)><\(p)sheetData>\(s.1)</\(p)sheetData></\(p)worksheet>"
            entries.append(Entry(name: "xl/worksheets/sheet\(i + 1).xml", bytes: Array(xml.utf8), deflate: deflate))
        }
        let wb = "<?xml version=\"1.0\"?><\(p)workbook \(ns) xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
            + "<\(p)workbookPr\(date1904 ? " date1904=\"1\"" : "")/><\(p)sheets>\(sheetTags)</\(p)sheets></\(p)workbook>"
        entries.append(Entry(name: "xl/workbook.xml", bytes: Array(wb.utf8), deflate: deflate))
        entries.append(Entry(name: "xl/_rels/workbook.xml.rels",
                             bytes: Array("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>".utf8),
                             deflate: deflate))
        if !shared.isEmpty {
            let items = shared.map { "<si><t xml:space=\"preserve\">\($0)</t></si>" }.joined()
            entries.append(Entry(name: "xl/sharedStrings.xml",
                                 bytes: Array("<?xml version=\"1.0\"?><sst \(ns.replacingOccurrences(of: ":" + prefix, with: "")) count=\"\(shared.count)\">\(items)</sst>".utf8),
                                 deflate: deflate))
        }
        if let styles { entries.append(Entry(name: "xl/styles.xml", bytes: Array(styles.utf8), deflate: deflate)) }
        entries.append(Entry(name: "[Content_Types].xml", bytes: Array("<Types/>".utf8), deflate: deflate))
        return make(entries)
    }

    /// Style 0 general, 1 built-in date (14), 2 custom date "yyyy-mm-dd", 3 a currency format.
    static let styles = """
        <?xml version="1.0"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\
        <numFmts count="2"><numFmt numFmtId="164" formatCode="yyyy\\-mm\\-dd"/><numFmt numFmtId="165" formatCode="&quot;$&quot;#,##0.00;[Red]\\-&quot;$&quot;#,##0.00"/></numFmts>\
        <cellStyleXfs count="1"><xf numFmtId="14"/></cellStyleXfs>\
        <cellXfs count="4"><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="164"/><xf numFmtId="165"/></cellXfs></styleSheet>
        """
}

/// IMP-36: `.xlsx` read with no dependency, then the same pipeline as CSV; zip bombs and damaged
/// files refused calmly; IMP-13 Excel serial dates (1900 / 1904).
final class ImportXLSXTests: XCTestCase {
    /// Excel-style: shared strings, date-formatted serials, a formula's cached value, a sparse row, an
    /// inline string, a boolean, a title row above the header — read like the same CSV.
    static func monarchWorkbook(deflate: Bool = true, prefix: String = "", absolute: Bool = false, date1904: Bool = false) -> Data {
        let d = date1904 ? 44_440 : 45_902 // 2025-09-02 in each system
        let rows = """
            <row r="1"><c r="A1" t="inlineStr"><is><t>My Monarch export</t></is></c></row>\
            <row r="3"><c r="A3" t="s"><v>0</v></c><c r="B3" t="s"><v>1</v></c><c r="C3" t="s"><v>2</v></c><c r="D3" t="s"><v>3</v></c>\
            <c r="E3" t="s"><v>4</v></c><c r="F3" t="s"><v>5</v></c><c r="G3" t="s"><v>6</v></c><c r="H3" t="s"><v>7</v></c></row>\
            <row r="4"><c r="A4" s="1"><v>\(d)</v></c><c r="B4" t="s"><v>8</v></c><c r="C4" t="s"><v>9</v></c><c r="D4" t="s"><v>10</v></c>\
            <c r="G4" s="3"><f>-4.5</f><v>-4.5</v></c></row>\
            <row r="5"><c r="A5" s="2"><v>\(d + 1).75</v></c><c r="B5" t="str"><f>"Acme"</f><v>Acme Corp</v></c><c r="D5" t="s"><v>10</v></c>\
            <c r="F5" t="inlineStr"><is><r><t>pay</t></r><r><t>day</t></r><rPh><t>ignored</t></rPh></is></c><c r="G5"><v>2500.0000000000005</v></c>\
            <c r="I5" t="b"><v>1</v></c></row>
            """
        let p = prefix.isEmpty ? "" : prefix + ":"
        let prefixed = prefix.isEmpty ? rows : rows.replacingOccurrences(of: "<row", with: "<\(p)row").replacingOccurrences(of: "</row", with: "</\(p)row")
            .replacingOccurrences(of: "<c ", with: "<\(p)c ").replacingOccurrences(of: "</c>", with: "</\(p)c>")
            .replacingOccurrences(of: "<v>", with: "<\(p)v>").replacingOccurrences(of: "</v>", with: "</\(p)v>")
        return TestZip.workbook(sheets: [("Transactions", prefixed, "visible"), ("Empty", "", "visible"),
                                         ("Lookup", "<row r=\"1\"><c><v>1</v></c></row><row r=\"2\"><c><v>2</v></c></row>", "hidden")],
                                shared: ["Date", "Merchant", "Category", "Account", "Original Statement", "Notes", "Amount", "Tags",
                                         "Blue Bottle", "Coffee Shops", "Chase Sapphire"],
                                styles: TestZip.styles, date1904: date1904, absoluteTargets: absolute, deflate: deflate, prefix: prefix)
    }

    func table(_ data: Data, sheet: String? = nil) -> Result<ImportTable, ImportRefusal> {
        ImportReader.read(data, fileName: "Budget.xlsx", sheet: sheet)
    }

    func testWorkbookReadsLikeTheSameCSV() throws {
        #if !canImport(Compression)
        throw XCTSkip("raw DEFLATE needs the Compression framework")
        #endif
        // Excel (deflate), Numbers-style (stored, prefixed elements), Google Sheets-style (absolute targets), 1904 system.
        for data in [Self.monarchWorkbook(), Self.monarchWorkbook(deflate: false, prefix: "x"), Self.monarchWorkbook(absolute: true),
                     Self.monarchWorkbook(date1904: true)] {
            guard case let .success(t) = table(data) else { return XCTFail("refused: \(table(data))") }
            XCTAssertEqual(t.encoding, .xlsx)
            XCTAssertEqual(t.preambleRows, 1, "the title row above the header")
            XCTAssertEqual(t.headerKeys, ["date", "merchant", "category", "account", "originalstatement", "notes", "amount", "tags"])
            XCTAssertEqual(t.rows.map(\.line), [3, 4, 5], "Excel's row numbers")
            XCTAssertEqual(t.rows[1].fields, ["2025-09-02", "Blue Bottle", "Coffee Shops", "Chase Sapphire", "", "", "-4.5"])
            XCTAssertEqual(t.rows[2].fields, ["2025-09-03", "Acme Corp", "", "Chase Sapphire", "", "payday", "2500", "", "TRUE"])
            XCTAssertEqual(ImportDetector.decide(ImportDetector.detect(t, fileName: "Budget.xlsx")), .use(.transactions(.monarch)))
            let parsed = ImportParser.parse(t, format: .monarch, calendar: ImportFixtures.calendar, now: ImportFixtures.now)
            XCTAssertEqual(parsed.errors, [])
            XCTAssertEqual(parsed.rows.map(\.amount), [Decimal(string: "4.5")!, 2500])
            XCTAssertEqual(parsed.rows.map(\.type), [.expense, .income])
            XCTAssertEqual(parsed.rows.map(\.date), [ImportFixtures.day(2025, 9, 2), ImportFixtures.day(2025, 9, 3)])
            // The CSV text the positions / values readers get.
            XCTAssertTrue(t.text.hasPrefix("My Monarch export\r\nDate,Merchant,"))
        }
        XCTAssertEqual(ImportReader.refusal(fileName: "Budget.xlsx", byteCount: 10), nil)
    }

    func testSheetsHiddenEmptyAndSeveral() throws {
        #if !canImport(Compression)
        throw XCTSkip("raw DEFLATE needs the Compression framework")
        #endif
        let two = "<row r=\"1\"><c t=\"inlineStr\"><is><t>Date</t></is></c><c t=\"inlineStr\"><is><t>Amount</t></is></c></row>"
            + "<row r=\"2\"><c><v>45902</v></c><c><v>-4.5</v></c></row>"
        let several = TestZip.workbook(sheets: [("Jan", two, "visible"), ("Feb", two, "visible"), ("Old", two, "veryHidden")])
        XCTAssertEqual(refusal(table(several)), .severalSheets(["Jan", "Feb"]))
        guard case let .success(feb) = table(several, sheet: "Feb") else { return XCTFail() }
        XCTAssertEqual(feb.rows.count, 2)
        XCTAssertEqual(refusal(table(several, sheet: "Old")), .workbookUnreadable)
        // General-format serials in a date column are still dates (IMP-13).
        XCTAssertEqual(ImportParser.day(feb.rows[1].fields[0], calendar: ImportFixtures.calendar, now: ImportFixtures.now),
                       ImportFixtures.day(2025, 9, 2))
        // Only a title, or nothing: no transactions.
        let empty = TestZip.workbook(sheets: [("Sheet1", "<row r=\"1\"><c t=\"inlineStr\"><is><t>Title</t></is></c></row>", "visible")])
        XCTAssertEqual(refusal(table(empty)), .empty)
        XCTAssertFalse(ImportRefusal.severalSheets(["a", "b"]).message.isEmpty)
    }

    func testNumbersAndDateFormats() {
        XCTAssertEqual(XLSXReader.number("-4.5"), "-4.5")
        XCTAssertEqual(XLSXReader.number("12.50"), "12.5")
        XCTAssertEqual(XLSXReader.number("0.30000000000000004"), "0.3")
        XCTAssertEqual(XLSXReader.number("1.2345678901234E-2"), "0.012345678901234")
        XCTAssertEqual(XLSXReader.number("1E3"), "1000")
        XCTAssertEqual(XLSXReader.number("99999999999999999"), "100000000000000000")
        XCTAssertEqual(XLSXReader.number("0"), "0")
        XCTAssertEqual(XLSXReader.number("n/a"), "n/a")
        XCTAssertTrue(XLSXReader.isDateFormat("yyyy\\-mm\\-dd"))
        XCTAssertTrue(XLSXReader.isDateFormat("[$-409]mmm d, yyyy"))
        XCTAssertFalse(XLSXReader.isDateFormat("\"$\"#,##0.00;[Red]\\-\"$\"#,##0.00"))
        XCTAssertFalse(XLSXReader.isDateFormat("h:mm:ss"))
        XCTAssertEqual(XLSXReader.column(ofReference: "A1"), 0)
        XCTAssertEqual(XLSXReader.column(ofReference: "BC12"), 54)
        XCTAssertEqual(XLSXReader.column(ofReference: "XFD1"), 16_383)
        XCTAssertNil(XLSXReader.column(ofReference: "XFE1"))
        XCTAssertNil(XLSXReader.column(ofReference: "12"))
    }

    /// Zip bombs, damage, encryption, unsafe names and DTDs are refused calmly; nothing crashes.
    func testMalformedAndBombsAreRefused() throws {
        let sheet = "<row r=\"1\"><c t=\"inlineStr\"><is><t>Date</t></is></c></row><row r=\"2\"><c><v>1</v></c></row>"
        func book(_ extra: [TestZip.Entry] = [], sheetEntry: TestZip.Entry? = nil) -> Data {
            let wb = "<workbook xmlns:r=\"r\"><sheets><sheet name=\"S\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
            let rels = "<Relationships><Relationship Id=\"rId1\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
            return TestZip.make([TestZip.Entry(name: "xl/workbook.xml", bytes: Array(wb.utf8), deflate: false),
                                 TestZip.Entry(name: "xl/_rels/workbook.xml.rels", bytes: Array(rels.utf8), deflate: false),
                                 sheetEntry ?? TestZip.Entry(name: "xl/worksheets/sheet1.xml",
                                                             bytes: Array("<worksheet><sheetData>\(sheet)</sheetData></worksheet>".utf8),
                                                             deflate: false)] + extra)
        }
        guard case .success = table(book()) else { return XCTFail("the plain book reads") }
        // Declared sizes over 100 MB in total → too large, before anything is inflated.
        let huge = TestZip.Entry(name: "xl/media/a.bin", bytes: [1, 2, 3], deflate: false, declaredSize: 101 * 1024 * 1024)
        XCTAssertEqual(refusal(table(book([huge]))), .tooLarge)
        // Ratio > 100:1 on a big entry → refused as unreadable (zip bomb).
        let zeros = [UInt8](repeating: 0x20, count: 3 * 1024 * 1024)
        if TestZip.deflate(zeros) != nil {
            let bomb = TestZip.Entry(name: "xl/worksheets/sheet1.xml", bytes: zeros)
            XCTAssertEqual(refusal(table(book(sheetEntry: bomb))), .workbookUnreadable)
        }
        // A wrong CRC, an encrypted entry, a lying size, a DTD (entity expansion), an unsafe target.
        let body = Array("<worksheet><sheetData>\(sheet)</sheetData></worksheet>".utf8)
        XCTAssertEqual(refusal(table(book(sheetEntry: .init(name: "xl/worksheets/sheet1.xml", bytes: body, deflate: false, crc: 1)))),
                       .workbookUnreadable)
        XCTAssertEqual(refusal(table(book(sheetEntry: .init(name: "xl/worksheets/sheet1.xml", bytes: body, deflate: false, flags: 1)))),
                       .workbookUnreadable)
        XCTAssertEqual(refusal(table(book(sheetEntry: .init(name: "xl/worksheets/sheet1.xml", bytes: body, deflate: false,
                                                            declaredSize: body.count + 5)))), .workbookUnreadable)
        let dtd = Array("<!DOCTYPE x [<!ENTITY a \"aaaa\">]><worksheet><sheetData>\(sheet)</sheetData></worksheet>".utf8)
        XCTAssertEqual(refusal(table(book(sheetEntry: .init(name: "xl/worksheets/sheet1.xml", bytes: dtd, deflate: false)))),
                       .workbookUnreadable)
        XCTAssertFalse(ZipArchive.isSafe("../evil.xml"))
        XCTAssertFalse(ZipArchive.isSafe("/etc/passwd"))
        XCTAssertFalse(ZipArchive.isSafe("C:/x"))
        XCTAssertFalse(ZipArchive.isSafe("xl/../../x"))
        XCTAssertTrue(ZipArchive.isSafe("xl/worksheets/sheet1.xml"))
        XCTAssertNil(XLSXReader.resolve("../../worksheets/sheet1.xml"))
        // Not a workbook / truncated / garbage after the zip signature.
        XCTAssertEqual(refusal(table(Data([0x50, 0x4B, 0x03, 0x04, 1, 2]))), .workbookUnreadable)
        let good = book()
        XCTAssertEqual(refusal(table(good.prefix(good.count - 10))), .workbookUnreadable)
        // A cell far to the right on many rows can't make billions of empty cells.
        let wide = (1...400).map { "<row r=\"\($0)\"><c r=\"XFD\($0)\"><v>1</v></c></row>" }.joined()
        let wideBody = Array("<worksheet><sheetData>\(wide)</sheetData></worksheet>".utf8)
        XCTAssertEqual(refusal(table(book(sheetEntry: .init(name: "xl/worksheets/sheet1.xml", bytes: wideBody, deflate: false)))),
                       .tooLarge)
        // Old binary Excel / password-protected: the OLE refusal with its own words.
        XCTAssertEqual(refusal(table(Data([0xD0, 0xCF, 0x11, 0xE0, 0, 0, 0, 0]))), .excel)
        XCTAssertEqual(ImportReader.refusal(fileName: "old.xls", byteCount: 10), .excel)
    }

    func testTooManyRowsInASheet() {
        var rows = "<row r=\"1\"><c t=\"inlineStr\"><is><t>Date</t></is></c></row>"
        rows.reserveCapacity(8_000_000)
        for r in 2...(ImportLimits.maxRows + 3) { rows += "<row r=\"\(r)\"><c><v>1</v></c></row>" }
        let data = TestZip.workbook(sheets: [("S", rows, "visible")], deflate: false)
        XCTAssertEqual(refusal(table(data)), .tooManyRows)
    }

    /// Byte flips anywhere in a valid workbook never crash or hang (IMP-GR-9).
    func testFuzzNeverCrashes() {
        let base = [UInt8](Self.monarchWorkbook())
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var b = base
            for _ in 0..<Int.random(in: 1...8, using: &generator) {
                b[Int.random(in: 0..<b.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            _ = table(Data(b))
            _ = table(Data(b.prefix(Int.random(in: 0..<b.count, using: &generator))))
        }
    }

    private func refusal(_ r: Result<ImportTable, ImportRefusal>) -> ImportRefusal? {
        if case let .failure(e) = r { return e }
        return nil
    }
}
