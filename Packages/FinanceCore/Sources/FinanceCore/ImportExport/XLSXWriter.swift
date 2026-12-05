import Foundation

// XLSX1 "One Excel workbook": a minimal, valid `.xlsx` written with no dependency. The package is a zip
// of STORED entries (no compression: nothing to inflate, byte-for-byte predictable) with CRC-32
// (`CRC32`, shared with the reader) and a central directory; the parts are `[Content_Types].xml`,
// `_rels/.rels`, `xl/workbook.xml`, `xl/_rels/workbook.xml.rels`, `xl/styles.xml` and one
// `xl/worksheets/sheetN.xml` per sheet. Text is an INLINE string (`t="inlineStr"`), so no
// `sharedStrings.xml` and never a formula: a note starting with `=`, `+`, `-` or `@` stays text.
// Numbers are written as their decimal TEXT (never through `Double`); dates as Excel serials (1900
// system) with a `yyyy-mm-dd` style. Header row bold and frozen; column widths from the content.
// Deterministic: the same sheets give the same bytes (fixed zip timestamps). Pure; never throws.

/// One cell of a sheet.
public enum XLSXCell: Hashable, Sendable {
    case empty
    /// Free text (an inline string; never a formula).
    case text(String)
    /// A plain decimal (`-803.1`, `0.123456789012`) written as the number exactly as given. A text
    /// that isn't a canonical decimal or has more than 15 significant digits (Excel keeps 15) is
    /// written as text instead, so the exact value is never lost.
    case number(String)
    /// Like `number`, shown with 2 decimals (`#,##0.00`).
    case money(String)
    /// A `yyyy-MM-dd` day, written as an Excel serial shown `yyyy-mm-dd`. Anything else (or a day
    /// before 1900-03-01, where Excel's 1900 calendar is wrong) is written as text.
    case day(String)
    case bool(Bool)
}

/// One worksheet: a header row and data rows.
public struct XLSXWorksheet: Hashable, Sendable {
    public var name: String
    public var header: [String]
    public var rows: [[XLSXCell]]

    public init(name: String, header: [String], rows: [[XLSXCell]]) {
        self.name = name
        self.header = header
        self.rows = rows
    }
}

public enum XLSXWriter {
    /// Excel's limit for one cell's text (UTF-16 code units). Longer text is cut in the workbook (the
    /// CSVs and `backup.json` keep all of it).
    public static let maxCellText = 32_767
    /// Excel keeps at most 15 significant digits of a number.
    public static let maxNumberDigits = 15

    /// Style indexes (`cellXfs` in `styles.xml`).
    enum Style: Int {
        case general = 0, day = 1, money = 2, header = 3
    }

    // MARK: - Workbook

    /// The `.xlsx` bytes of `sheets` (in this order; names should be unique, ≤ 31 characters, without
    /// `[]:*?/\` — this app's names are fixed).
    public static func workbook(_ sheets: [XLSXWorksheet]) -> Data {
        var parts: [(String, [UInt8])] = []
        parts.append(("[Content_Types].xml", Array(contentTypesXML(sheetCount: sheets.count).utf8)))
        parts.append(("_rels/.rels", Array(rootRelsXML.utf8)))
        parts.append(("xl/workbook.xml", Array(workbookXML(sheetNames: sheets.map(\.name)).utf8)))
        parts.append(("xl/_rels/workbook.xml.rels", Array(workbookRelsXML(sheetCount: sheets.count).utf8)))
        parts.append(("xl/styles.xml", Array(stylesXML.utf8)))
        for (i, sheet) in sheets.enumerated() {
            parts.append(("xl/worksheets/sheet\(i + 1).xml", Array(sheetXML(sheet).utf8)))
        }
        return storedZip(parts)
    }

    static let xmlHeader = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    static let mainNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    static func contentTypesXML(sheetCount: Int) -> String {
        var s = xmlHeader + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
        s += "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
        s += "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        s += "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
        s += "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
        for i in 0..<sheetCount {
            s += "<Override PartName=\"/xl/worksheets/sheet\(i + 1).xml\" "
                + "ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        return s + "</Types>"
    }

    static let rootRelsXML = xmlHeader
        + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        + "<Relationship Id=\"rId1\" Type=\"\(relNS)/officeDocument\" Target=\"xl/workbook.xml\"/>"
        + "</Relationships>"

    static func workbookXML(sheetNames: [String]) -> String {
        var s = xmlHeader + "<workbook xmlns=\"\(mainNS)\" xmlns:r=\"\(relNS)\">"
        s += "<bookViews><workbookView/></bookViews><sheets>"
        for (i, name) in sheetNames.enumerated() {
            s += "<sheet name=\"\(escapeAttribute(name))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
        }
        return s + "</sheets></workbook>"
    }

    static func workbookRelsXML(sheetCount: Int) -> String {
        var s = xmlHeader + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for i in 0..<sheetCount {
            s += "<Relationship Id=\"rId\(i + 1)\" Type=\"\(relNS)/worksheet\" Target=\"worksheets/sheet\(i + 1).xml\"/>"
        }
        s += "<Relationship Id=\"rId\(sheetCount + 1)\" Type=\"\(relNS)/styles\" Target=\"styles.xml\"/>"
        return s + "</Relationships>"
    }

    /// 0 general · 1 date `yyyy-mm-dd` (custom 164) · 2 money `#,##0.00` (built-in 4) · 3 bold header.
    static let stylesXML = xmlHeader
        + "<styleSheet xmlns=\"\(mainNS)\">"
        + "<numFmts count=\"1\"><numFmt numFmtId=\"164\" formatCode=\"yyyy-mm-dd\"/></numFmts>"
        + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font>"
        + "<font><b/><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font></fonts>"
        + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
        + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
        + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
        + "<cellXfs count=\"4\">"
        + "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
        + "<xf numFmtId=\"164\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        + "<xf numFmtId=\"4\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        + "<xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/>"
        + "</cellXfs>"
        + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
        + "</styleSheet>"

    // MARK: - Sheet

    /// One worksheet part: frozen bold header row, column widths, then the rows (empty cells left out).
    public static func sheetXML(_ sheet: XLSXWorksheet) -> String {
        let columnCount = max(sheet.header.count, sheet.rows.map(\.count).max() ?? 0, 1)
        let lastRow = sheet.rows.count + 1
        var s = xmlHeader + "<worksheet xmlns=\"\(mainNS)\" xmlns:r=\"\(relNS)\">"
        s += "<dimension ref=\"A1:\(columnName(columnCount - 1))\(lastRow)\"/>"
        s += "<sheetViews><sheetView workbookViewId=\"0\">"
        s += "<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>"
        s += "<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/>"
        s += "</sheetView></sheetViews>"
        s += "<sheetFormatPr defaultRowHeight=\"15\"/><cols>"
        for (i, width) in columnWidths(sheet, count: columnCount).enumerated() {
            s += "<col min=\"\(i + 1)\" max=\"\(i + 1)\" width=\"\(width)\" customWidth=\"1\"/>"
        }
        s += "</cols><sheetData>"
        s += row(1, sheet.header.map { .text($0) }, header: true)
        for (i, cells) in sheet.rows.enumerated() { s += row(i + 2, cells, header: false) }
        return s + "</sheetData></worksheet>"
    }

    static func row(_ number: Int, _ cells: [XLSXCell], header: Bool) -> String {
        var s = "<row r=\"\(number)\">"
        for (i, cell) in cells.enumerated() {
            let ref = "\(columnName(i))\(number)"
            switch cell {
            case .empty:
                continue
            case let .text(text):
                s += inlineString(ref, text, style: header ? .header : .general)
            case let .number(text):
                s += numberCell(ref, text, style: .general)
            case let .money(text):
                s += numberCell(ref, text, style: .money)
            case let .day(text):
                if let serial = serial(ofDay: text) {
                    s += "<c r=\"\(ref)\" s=\"\(Style.day.rawValue)\"><v>\(serial)</v></c>"
                } else {
                    s += inlineString(ref, text, style: .general)
                }
            case let .bool(value):
                s += "<c r=\"\(ref)\" t=\"b\"><v>\(value ? 1 : 0)</v></c>"
            }
        }
        return s + "</row>"
    }

    static func inlineString(_ ref: String, _ text: String, style: Style) -> String {
        guard !text.isEmpty else { return "" }
        let styleAttribute = style == .general ? "" : " s=\"\(style.rawValue)\""
        let cut = truncated(text)
        let preserve = cut.first?.isWhitespace == true || cut.last?.isWhitespace == true
            || cut.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\t" }
        return "<c r=\"\(ref)\" t=\"inlineStr\"\(styleAttribute)><is><t\(preserve ? " xml:space=\"preserve\"" : "")>"
            + escapeText(cut) + "</t></is></c>"
    }

    static func numberCell(_ ref: String, _ text: String, style: Style) -> String {
        guard isExactNumber(text) else { return inlineString(ref, text, style: .general) }
        let styleAttribute = style == .general ? "" : " s=\"\(style.rawValue)\""
        return "<c r=\"\(ref)\"\(styleAttribute)><v>\(text)</v></c>"
    }

    // MARK: - Values

    /// A canonical plain decimal Excel holds exactly as written: `-?(0|[1-9][0-9]*)(\.[0-9]*[1-9])?`, at
    /// most 15 significant digits. (Not `-0`; no exponent, grouping, `+` or trailing fractional zero.)
    public static func isExactNumber(_ text: String) -> Bool {
        var s = Substring(text)
        if s.first == "-" { s = s.dropFirst() }
        let parts = s.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let whole = parts.first, !whole.isEmpty, whole.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        if whole.count > 1, whole.first == "0" { return false }
        var digits = String(whole)
        if parts.count == 2 {
            let fraction = parts[1]
            guard !fraction.isEmpty, fraction.allSatisfy({ $0.isASCII && $0.isNumber }), fraction.last != "0" else { return false }
            digits += fraction
        }
        if text.first == "-", digits.allSatisfy({ $0 == "0" }) { return false }
        let significant = digits.drop { $0 == "0" }
        return significant.count <= maxNumberDigits
    }

    /// The Excel serial (1900 date system) of `yyyy-MM-dd`: 1900-03-01 = 61, 2026-11-08 = 46334. Nil for
    /// anything else, an invalid day, or a day before 1900-03-01 (Excel's fictional 1900-02-29).
    public static func serial(ofDay text: String) -> Int? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        let days = ExcelDates.daysFromCivil(y, m, d)
        // Round trip rejects 2026-02-30.
        let back = ExcelDates.civilFromDays(days)
        guard back.year == y, back.month == m, back.day == d else { return nil }
        let serial = days - ExcelDates.daysFromCivil(1899, 12, 30)
        guard serial >= 61, serial <= 2_958_465 else { return nil }
        return serial
    }

    /// At most `maxCellText` UTF-16 units, cut between characters.
    static func truncated(_ text: String) -> String {
        guard text.utf16.count > maxCellText else { return text }
        var count = 0
        var out = ""
        for ch in text {
            let n = ch.utf16.count
            if count + n > maxCellText { break }
            count += n
            out.append(ch)
        }
        return out
    }

    // MARK: - XML escaping

    /// Element text: `& < >` as entities; CR as `&#13;` (an XML reader turns a raw CR LF into LF);
    /// characters XML 1.0 can't hold (controls other than tab / LF / CR, U+FFFE, U+FFFF) as Excel's
    /// `_xHHHH_`; and a literal `_xHHHH_` in the text with its underscore escaped (`_x005F_`), so
    /// Excel shows it as typed. `XLSXReader` decodes both.
    public static func escapeText(_ text: String) -> String {
        var out = ""
        out.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\r": out += "&#13;"
            case "\t", "\n": out.unicodeScalars.append(c)
            case "_":
                out += XLSXReader.isEscape(scalars, at: i) ? "_x005F_" : "_"
            default:
                if c.value < 0x20 || c.value == 0xFFFE || c.value == 0xFFFF {
                    out += String(format: "_x%04X_", c.value)
                } else {
                    out.unicodeScalars.append(c)
                }
            }
            i += 1
        }
        return out
    }

    /// An attribute value in double quotes.
    static func escapeAttribute(_ text: String) -> String {
        escapeText(text).replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "&#10;").replacingOccurrences(of: "\t", with: "&#9;")
    }

    /// 0 → `A`, 25 → `Z`, 26 → `AA`.
    static func columnName(_ index: Int) -> String {
        var n = index + 1
        var name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(UInt8(65 + r))) + name
            n = (n - 1) / 26
        }
        return name
    }

    /// Characters of the longest value per column (a day counts 10, a money value its digits + 3),
    /// + 2, between 8 and 60. Only the first 1,000 rows are measured.
    static func columnWidths(_ sheet: XLSXWorksheet, count: Int) -> [Int] {
        var widths = (0..<count).map { i in i < sheet.header.count ? sheet.header[i].count : 0 }
        for cells in sheet.rows.prefix(1000) {
            for (i, cell) in cells.enumerated() where i < count {
                let length: Int
                switch cell {
                case .empty: length = 0
                case let .text(t): length = t.split(separator: "\n").map(\.count).max() ?? 0
                case let .number(t): length = t.count
                case let .money(t): length = t.count + 3
                case .day: length = 10
                case .bool: length = 5
                }
                widths[i] = max(widths[i], length)
            }
        }
        return widths.map { min(60, max(8, $0 + 2)) }
    }

    // MARK: - Zip (STORED)

    /// A zip of `entries` in this order, every entry stored (method 0) with its CRC-32, a fixed
    /// timestamp (1980-01-01 00:00) and a central directory. No ZIP64: the caller keeps it under 4 GB.
    static func storedZip(_ entries: [(name: String, bytes: [UInt8])]) -> Data {
        var out: [UInt8] = []
        var central: [UInt8] = []
        func u16(_ v: Int, _ into: inout [UInt8]) { into.append(UInt8(v & 0xFF)); into.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32, _ into: inout [UInt8]) { for k in 0..<4 { into.append(UInt8((v >> (8 * UInt32(k))) & 0xFF)) } }
        let dosTime = 0
        let dosDate = (0 << 9) | (1 << 5) | 1 // 1980-01-01
        for (name, bytes) in entries {
            let nameBytes = Array(name.utf8)
            let crc = CRC32.checksum(bytes)
            let offset = UInt32(out.count)
            // Local file header.
            u32(0x0403_4B50, &out); u16(20, &out); u16(0, &out); u16(0, &out)
            u16(dosTime, &out); u16(dosDate, &out)
            u32(crc, &out); u32(UInt32(bytes.count), &out); u32(UInt32(bytes.count), &out)
            u16(nameBytes.count, &out); u16(0, &out)
            out += nameBytes
            out += bytes
            // Central directory header.
            u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0, &central); u16(0, &central)
            u16(dosTime, &central); u16(dosDate, &central)
            u32(crc, &central); u32(UInt32(bytes.count), &central); u32(UInt32(bytes.count), &central)
            u16(nameBytes.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
            u32(0, &central); u32(offset, &central)
            central += nameBytes
        }
        let centralOffset = UInt32(out.count)
        out += central
        // End of central directory.
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out)
        u16(entries.count, &out); u16(entries.count, &out)
        u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
        return Data(out)
    }
}
