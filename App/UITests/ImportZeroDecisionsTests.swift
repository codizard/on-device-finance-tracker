import XCTest

/// Import I3 "Zero decisions" (docs/requirements/IMPORT.md §12; PRODUCT.md I3 as built): the one-line
/// "Purchases are" check of an unverified sign rule (Copilot, Discover) re-reads the file when answered;
/// Copilot's excluded rows are left out, listed and added back with "Add anyway"; an `.xlsx` with two
/// sheets that have data asks "Which sheet?". Files are written by the test (dated 2025: no test
/// depends on today's date); the workbook is a minimal stored zip built here (`TestWorkbook`).
final class ImportZeroDecisionsTests: FinanceUITestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("UITestI3-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    private func write(_ name: String, _ text: String) -> String {
        let url = folder.appendingPathComponent(name)
        XCTAssertNoThrow(try Data(text.utf8).write(to: url))
        return url.path
    }

    private func write(_ name: String, _ data: Data) -> String {
        let url = folder.appendingPathComponent(name)
        XCTAssertNoThrow(try data.write(to: url))
        return url.path
    }

    /// Polls until `condition` holds (a value that changes after a re-plan).
    private func waitFor(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    /// The import preview ("Import from Copilot", "Import your file", …).
    private func waitPreview() { wait(id("importPreview.cancel"), timeout: 15) }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func openImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
    }

    private func importAFile() {
        let row = id("importExport.importFile")
        scrollTo(row)
        wait(row).tap()
    }

    /// A menu picker in a Form: open it, choose the option whose label begins with `option`.
    private func choose(_ picker: XCUIElement, _ option: String) {
        scrollTo(picker)
        wait(picker).tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", option)).firstMatch).tap()
        sleep(1)
    }

    static let copilot = """
        date,name,amount,status,category,parent category,excluded,tags,type,account,account mask,note,recurring
        2025-09-02,Blue Bottle,4.50,posted,Coffee,Food,false,,regular,Chase Sapphire,1234,,
        2025-09-07,Amazon Refund,-19.99,posted,Shopping,,false,,regular,Chase Sapphire,1234,,
        2025-09-09,Rent split with roommate,-600.00,posted,Rent,Housing,true,,regular,Checking,5678,,
        2025-09-15,Acme Corp,-2500.00,posted,Paycheck,Income,false,work,income,Checking,5678,payday,

        """

    // MARK: IMP-12: the sign check (Copilot)

    func testCopilotSignCheckReReadsTheFile() {
        launch(importFile: write("copilot-transactions.csv", Self.copilot))
        openImportExport()
        importAFile()
        waitPreview()
        let sign = id("importPreview.sign")
        scrollTo(sign)
        XCTAssertTrue(wait(sign).label.contains("Purchases are"), sign.label)
        let example = id("importPreview.signExample")
        XCTAssertTrue(example.label.hasPrefix("Copilot's sign isn't checked against a real file yet."), example.label)
        XCTAssertTrue(example.label.contains("“Blue Bottle” 4.50 in the file is read as spending."), example.label)
        snap("01-copilot-sign-check")
        // Answered the other way: the same bytes are read again; the refund is now the spending example.
        choose(sign, "Negative")
        let reread = id("importPreview.signExample")
        scrollTo(reread)
        XCTAssertTrue(waitFor { reread.label.contains("“Amazon Refund” -19.99 in the file is read as spending.") }, reread.label)
        snap("02-copilot-sign-negative")
        id("importPreview.cancel").tap()
        waitGone(id("importPreview.cancel"), timeout: 10)
    }

    // MARK: IMP-12: the sign check (Discover, a single-account file)

    func testDiscoverSignCheckAfterWhichAccount() {
        let discover = """
            Trans. Date,Post Date,Description,Amount,Category
            09/02/2025,09/02/2025,SAFEWAY 1234,45.10,Supermarkets
            09/07/2025,09/07/2025,REI REFUND,-20.00,Merchandise

            """
        launch(importFile: write("Discover-Statement.csv", discover))
        openImportExport()
        importAFile()
        wait(app.navigationBars["Which account?"], timeout: 15)
        choose(id("importAccount.target.0"), "New account")
        id("importAccount.continue").tap()
        waitPreview()
        let sign = id("importPreview.sign")
        scrollTo(sign)
        XCTAssertTrue(wait(sign).label.contains("Purchases are"), sign.label)
        let example = id("importPreview.signExample")
        XCTAssertTrue(example.label.contains("“SAFEWAY 1234” 45.10 in the file is read as spending."), example.label)
        snap("03-discover-sign-check")
        id("importPreview.cancel").tap()
    }

    // MARK: §12: excluded rows — left out, listed, Add anyway

    func testExcludedRowsAreListedAndAddAnywayAddsOne() {
        launch(importFile: write("copilot-transactions.csv", Self.copilot))
        openImportExport()
        importAFile()
        waitPreview()
        let count = id("importPreview.count")
        let before = wait(count).label
        XCTAssertTrue(before.hasPrefix("3 transactions to add"), before)
        let excluded = id("importPreview.excluded")
        scrollTo(excluded)
        XCTAssertTrue(wait(excluded).label.contains("1 you had excluded in Copilot"), excluded.label)
        snap("04-excluded-line")
        excluded.tap()
        wait(app.navigationBars["Excluded"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Rent split with roommate")).firstMatch.exists)
        let add = id("importExcluded.add.0")
        let toggle = add.switches.firstMatch.exists ? add.switches.firstMatch : add
        XCTAssertEqual(toggle.value as? String, "0", "left out by default")
        snap("05-excluded-list")
        toggle.tap()
        XCTAssertTrue(waitFor { toggle.value as? String == "1" })
        app.navigationBars["Excluded"].buttons.firstMatch.tap()
        waitPreview()
        XCTAssertTrue(waitFor { count.label.hasPrefix("4 transactions to add") }, count.label)
        snap("06-excluded-added")
        id("importPreview.cancel").tap()
    }

    // MARK: IMP-36: "Which sheet?"

    func testWorkbookWithTwoSheetsAsksWhichSheet() {
        let header = ["Date", "Merchant", "Category", "Account", "Original Statement", "Notes", "Amount", "Tags"]
        let jan = [header, ["2025-01-03", "Blue Bottle", "Coffee Shops", "Chase Sapphire", "", "", "-4.50", ""],
                   ["2025-01-04", "Safeway", "Groceries", "Chase Sapphire", "", "", "-45.10", ""]]
        let feb = [header, ["2025-02-03", "Shell", "Gas", "Chase Sapphire", "", "", "-40.00", ""]]
        let book = TestWorkbook.xlsx(sheets: [("Jan", jan), ("Feb", feb)])
        launch(importFile: write("Budget.xlsx", book))
        openImportExport()
        importAFile()
        let dialog = app.sheets.firstMatch
        XCTAssertTrue(wait(app.staticTexts["Which sheet?"], timeout: 15).exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "This workbook has 2 sheets with data.")).firstMatch.exists)
        XCTAssertTrue(id("importFlow.sheet.0").label == "Jan" && id("importFlow.sheet.1").label == "Feb",
                      dialog.debugDescription)
        snap("07-which-sheet")
        id("importFlow.sheet.1").tap()
        waitPreview()
        XCTAssertTrue(wait(id("importPreview.count")).label.hasPrefix("1 transaction to add, February 2025"), id("importPreview.count").label)
        snap("08-sheet-feb-preview")
        id("importPreview.cancel").tap()
    }
}

/// A minimal `.xlsx` (stored zip, inline strings, numbers as numbers) for UI tests: the app's own
/// reader (IMP-36) reads stored entries on every platform.
enum TestWorkbook {
    static func xlsx(sheets: [(name: String, rows: [[String]])]) -> Data {
        var entries: [(String, Data)] = []
        var sheetTags = "", rels = ""
        for (i, sheet) in sheets.enumerated() {
            sheetTags += "<sheet name=\"\(sheet.name)\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
            rels += "<Relationship Id=\"rId\(i + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" "
                + "Target=\"worksheets/sheet\(i + 1).xml\"/>"
            entries.append(("xl/worksheets/sheet\(i + 1).xml", Data(worksheet(sheet.rows).utf8)))
        }
        let ns = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
        entries.append(("xl/workbook.xml", Data(("<?xml version=\"1.0\"?><workbook \(ns) "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>\(sheetTags)</sheets></workbook>").utf8)))
        entries.append(("xl/_rels/workbook.xml.rels", Data(("<?xml version=\"1.0\"?><Relationships "
            + "xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(rels)</Relationships>").utf8)))
        entries.append(("[Content_Types].xml", Data("<Types/>".utf8)))
        return zip(entries)
    }

    /// Cells with references (A1, B1, …): empty cells are left out, as Excel does.
    private static func worksheet(_ rows: [[String]]) -> String {
        func column(_ n: Int) -> String { String(UnicodeScalar(UInt8(65 + n))) }
        var xml = ""
        for (r, row) in rows.enumerated() {
            xml += "<row r=\"\(r + 1)\">"
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                let ref = "\(column(c))\(r + 1)"
                // Amounts as numbers; dates ("2025-01-03") and text as inline strings.
                if r > 0, Double(cell) != nil {
                    xml += "<c r=\"\(ref)\"><v>\(cell)</v></c>"
                } else {
                    xml += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(cell)</t></is></c>"
                }
            }
            xml += "</row>"
        }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><worksheet "
            + "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>\(xml)</sheetData></worksheet>"
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
        return ~crc
    }

    /// Stored (method 0) entries, local headers + central directory + end record.
    private static func zip(_ entries: [(String, Data)]) -> Data {
        var out = Data(), directory = Data()
        func u16(_ v: Int, _ d: inout Data) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func u32(_ v: UInt32, _ d: inout Data) { d.append(contentsOf: (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) }) }
        for (name, body) in entries {
            let nameBytes = Data(name.utf8), crc = crc32(body), offset = UInt32(out.count)
            u32(0x0403_4B50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(UInt32(body.count), &out); u32(UInt32(body.count), &out); u16(nameBytes.count, &out); u16(0, &out)
            out.append(nameBytes); out.append(body)
            u32(0x0201_4B50, &directory); u16(20, &directory); u16(20, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory); u32(crc, &directory); u32(UInt32(body.count), &directory)
            u32(UInt32(body.count), &directory); u16(nameBytes.count, &directory); u16(0, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory); u32(0, &directory); u32(offset, &directory)
            directory.append(nameBytes)
        }
        let cdOffset = UInt32(out.count)
        out.append(directory)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(UInt32(directory.count), &out); u32(cdOffset, &out); u16(0, &out)
        return out
    }
}
