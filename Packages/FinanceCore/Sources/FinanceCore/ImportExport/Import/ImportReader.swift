import Foundation

// Import iteration I1a (docs/requirements/IMPORT.md §7.1, §10): bytes → text → rows.
// Pure and Linux-testable. Never throws, never crashes (IMP-GR-9): every problem is an `ImportRefusal`.

/// Limits checked BEFORE any parsing (IMP-6, IMP-GR-9).
public enum ImportLimits {
    /// 20 MB.
    public static let maxBytes = 20 * 1024 * 1024
    /// Lines after the header.
    public static let maxRows = 200_000
}

/// Why a file is not imported at all, with the words the user sees (§6.3).
public enum ImportRefusal: Error, Hashable, Sendable {
    case tooLarge
    case tooManyRows
    case empty
    /// An old binary Excel file (`.xls`) or a password-protected workbook (both OLE files).
    case excel
    /// I3: an `.xlsx` that can't be read — damaged, not really a workbook, or compressed like a zip bomb.
    case workbookUnreadable
    /// I3: a workbook with several sheets that have data: the user chooses one (`names`, workbook order).
    case severalSheets([String])
    case numbers
    case pdf
    case backup
    /// Binary or otherwise not a text file.
    case notText
    /// I4: an OFX / QFX / QIF bank download that can't be read (cut off, damaged, not really one).
    case bankFileUnreadable
    /// I4: an investment account's OFX without positions, or a QIF investment file (trades only). An OFX
    /// with positions goes to the positions preview (I4 part 2a).
    case investmentDownload
    /// I4: a bank download in another currency than the app's (`file`, `app`: ISO codes). Not converted.
    case otherCurrency(file: String, app: String)

    public var message: String {
        switch self {
        case .tooLarge, .tooManyRows:
            return "This file is too large to import at once (over 20 MB or 200,000 rows). Export a shorter date range "
                + "and import the parts — rows already imported won't be added twice."
        case .empty: return "There are no transactions in this file."
        case .excel:
            return "This is an older Excel file (.xls) or a password-protected workbook. Open it in Numbers or Excel, "
                + "choose Export → CSV (or save it as .xlsx without a password), then import that file."
        case .workbookUnreadable:
            return "This Excel workbook can't be read. It may be damaged. Open it in Numbers or Excel, choose Export → CSV, "
                + "then import the CSV."
        case let .severalSheets(names):
            return "This workbook has \(names.count) sheets with data. Choose the one to import."
        case .numbers:
            return "This is a Numbers file. In Numbers, tap ⋯ More → Export → CSV, then import that file."
        case .pdf:
            return "Statements in PDF can't be imported. On your bank's website, download your activity as CSV "
                + "(sometimes called 'spreadsheet' or 'Excel')."
        case .backup:
            return "This is a My Private Tally backup. To use it, choose Restore from backup… (it replaces everything in the app)."
        case .notText:
            return "My Private Tally can't read this file. Choose a CSV file (text with columns separated by commas)."
        case .bankFileUnreadable:
            return "This bank file can't be read. It may be incomplete or damaged. Download it again from your bank's "
                + "website (Quicken / QFX, OFX or QIF), or download the activity as CSV."
        case .investmentDownload:
            return "This investment file has no positions (holdings) in it, only trades. My Private Tally imports an "
                + "investment account's positions: download them on the brokerage's website (OFX / QFX with positions, "
                + "or a positions CSV) and import that."
        case let .otherCurrency(file, app):
            return "This bank file is in \(file), and My Private Tally keeps your money in \(app). Nothing was imported. "
                + "Download the account's activity in \(app), or as CSV."
        }
    }
}

/// The text encoding a file was read with (shown nowhere; tests and docs).
public enum ImportEncoding: String, Hashable, Sendable {
    case utf8, utf8BOM, utf16LE, utf16BE, windows1252
    /// An Excel workbook (I3, IMP-36): `text` is its sheet as CSV.
    case xlsx
    /// I4: an OFX / QFX bank download (`ImportTable.bankFile`; no rows).
    case ofx
    /// I4: a QIF file (`ImportTable.bankFile`; no rows).
    case qif
}

/// A file's rows: every non-blank CSV record with the physical line it starts on (the number a
/// spreadsheet or text editor shows). Trailing empty cells are dropped (Chase checking's extra comma).
public struct ImportTable: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public var line: Int
        public var fields: [String]
    }

    public var rows: [Row]
    /// The decoded text (BOM removed): positions and values files go to their own parsers with it.
    public var text: String
    public var encoding: ImportEncoding
    /// `,`, `;` or tab, from the header line (IMP-5, I2).
    public var delimiter: Character = ","
    /// Non-blank rows above the header that were dropped (a title or a bank's summary lines, IMP-5, I3).
    public var preambleRows = 0
    /// I4: an OFX / QFX / QIF download, read into statements (then `rows` is empty).
    public var bankFile: BankFile?

    public init(rows: [Row], text: String, encoding: ImportEncoding, delimiter: Character = ",") {
        self.rows = rows
        self.text = text
        self.encoding = encoding
        self.delimiter = delimiter
    }

    /// The first non-blank line as the user would read it (for "doesn't know this layout").
    public var firstLine: String {
        guard let first = rows.first else { return "" }
        return first.fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ", ")
    }

    /// Header cells as compared by detection and parsing: case-, space- and `_`-insensitive.
    public var headerKeys: [String] { rows.first?.fields.map(ImportTable.key) ?? [] }

    public static func key(_ raw: String) -> String {
        String(raw.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "_" })
    }
}

public enum ImportReader {
    /// Refuses by kind (from the name and the first bytes) and by size before reading the content.
    /// `fileName` is only used for its extension. A folder (`isDirectory`) is a backup or a Numbers package.
    public static func refusal(fileName: String, isDirectory: Bool = false, byteCount: Int?) -> ImportRefusal? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "numbers" { return .numbers }
        if isDirectory { return .backup }
        // I3: `.xlsx` / `.xlsm` are read (IMP-36); the old binary `.xls` is not.
        if ext == "xls" { return .excel }
        if ext == "pdf" { return .pdf }
        if fileName.lowercased() == "backup.json" { return .backup }
        if let byteCount, byteCount > ImportLimits.maxBytes { return .tooLarge }
        return nil
    }

    /// Bytes → table. Order: size, kind by magic bytes, encoding, row count (before CSV parsing), rows.
    /// `sheet`: a workbook's sheet the user chose (`ImportRefusal.severalSheets`); nil = the only one with data.
    public static func read(_ data: Data, fileName: String = "", sheet: String? = nil) -> Result<ImportTable, ImportRefusal> {
        if let refused = refusal(fileName: fileName, byteCount: data.count) { return .failure(refused) }
        let head = [UInt8](data.prefix(8))
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return workbook(data, sheet: sheet) }        // a zip: an .xlsx
        if head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return .failure(.excel) }        // old .xls
        if head.starts(with: Array("%PDF".utf8)) { return .failure(.pdf) }
        let (text, encoding) = decode(data)
        if text.unicodeScalars.contains(where: { $0.value == 0 }) { return .failure(.notText) }
        // I4: bank downloads by their content; a `.ofx` / `.qfx` / `.qif` name that isn't one is refused.
        if OFXReader.looksLikeOFX(text) { return bank(OFXReader.read(text)) }
        if QIFReader.looksLikeQIF(text) { return bank(QIFReader.read(text)) }
        if ["ofx", "qfx", "qif"].contains((fileName as NSString).pathExtension.lowercased()) { return .failure(.bankFileUnreadable) }
        if lineCount(text) > ImportLimits.maxRows + 1 { return .failure(.tooManyRows) }
        if looksLikeBackup(text) { return .failure(.backup) }
        let delimiter = Self.delimiter(of: text)
        let rows = CSVCodec.records(text, delimiter: delimiter).compactMap { record -> ImportTable.Row? in
            var fields = record.fields
            while let last = fields.last, last.trimmingCharacters(in: .whitespaces).isEmpty, fields.count > 1 { fields.removeLast() }
            guard fields.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            return ImportTable.Row(line: record.line, fields: fields)
        }
        return table(rows: rows, text: text, encoding: encoding, delimiter: Character(delimiter))
    }

    /// Non-blank rows → table, the header found in the first 50 rows (IMP-5, I3: a preamble above it is
    /// dropped). Shared by CSV / text and `.xlsx` (whose rows carry the spreadsheet's row numbers).
    static func table(rows: [ImportTable.Row], text: String, encoding: ImportEncoding, delimiter: Character) -> Result<ImportTable, ImportRefusal> {
        if rows.isEmpty { return .failure(.empty) }
        let start = headerIndex(rows)
        var table = ImportTable(rows: Array(rows[start...]), text: text, encoding: encoding, delimiter: delimiter)
        table.preambleRows = start
        return .success(table)
    }

    // MARK: - Bank downloads (IMP-44, I4)

    /// A bank file's statements as a table without rows (`bankFile`); refusals in the user's words.
    static func bank(_ result: Result<BankFile, BankFileError>) -> Result<ImportTable, ImportRefusal> {
        switch result {
        case .failure(.unreadable): return .failure(.bankFileUnreadable)
        case .failure(.investment): return .failure(.investmentDownload)
        case .failure(.tooManyRows): return .failure(.tooManyRows)
        case let .success(file):
            // I4 part 2a: investment positions count as content (they go to the positions preview).
            guard file.hasTransactions || file.hasInvestmentPositions else { return .failure(.empty) }
            var table = ImportTable(rows: [], text: "", encoding: file.kind == .ofx ? .ofx : .qif)
            table.bankFile = file
            return .success(table)
        }
    }

    // MARK: - Excel workbooks (IMP-36, I3)

    /// An `.xlsx`: the one visible sheet with data (or the chosen one), as rows with Excel's row
    /// numbers; anything unreadable, over the limits or bomb-like is refused calmly, nothing is kept.
    static func workbook(_ data: Data, sheet chosen: String?) -> Result<ImportTable, ImportRefusal> {
        switch XLSXReader.sheets(data) {
        case .failure(.tooLarge): return .failure(.tooLarge)
        case .failure(.tooManyRows): return .failure(.tooManyRows)
        case .failure(.unreadable): return .failure(.workbookUnreadable)
        case let .success(sheets):
            let picked: XLSXSheet
            if let chosen {
                guard let s = sheets.first(where: { $0.name == chosen }) else { return .failure(.workbookUnreadable) }
                picked = s
            } else {
                guard let first = sheets.first else { return .failure(.empty) }
                if sheets.count > 1 { return .failure(.severalSheets(sheets.map(\.name))) }
                picked = first
            }
            return table(rows: picked.rows, text: XLSXReader.csv(picked.rows), encoding: .xlsx, delimiter: ",")
        }
    }

    // MARK: - Header below a title or preamble (IMP-5, I3)

    /// Rows searched for the header (IMP-5).
    public static let headerSearchRows = 50

    /// Index of the header row: 0, unless row 0 isn't a header and a later row among the first 50 is
    /// one that the next row proves — a row of at least two words with a date column ("Date",
    /// "Posted Date", "Trans. Date", …), no number and no date in it, followed by a row with a date in
    /// that column. Bank of America's summary lines (`Beginning balance …,,"1,000.00"`) and a
    /// spreadsheet's title row above the header are dropped this way; a headerless file (Wells Fargo)
    /// and a header without a date column (positions) keep row 0.
    static func headerIndex(_ rows: [ImportTable.Row]) -> Int {
        let limit = min(headerSearchRows, rows.count)
        guard limit > 1, dateColumn(ofHeader: rows[0].fields) == nil else { return 0 }
        for i in 1..<limit {
            guard let column = dateColumn(ofHeader: rows[i].fields) else { continue }
            guard i + 1 < rows.count else { return 0 }
            let next = rows[i + 1].fields
            if next.indices.contains(column), isDateCell(next[column]) { return i }
        }
        return 0
    }

    /// The date column of a row that reads as a header (≥ 2 non-empty cells, none a number or a date), else nil.
    static func dateColumn(ofHeader fields: [String]) -> Int? {
        let cells = fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard cells.filter({ !$0.isEmpty }).count >= 2 else { return nil }
        var column: Int?
        for (i, cell) in cells.enumerated() where !cell.isEmpty {
            if ImportParser.amount(cell) != nil || isDateCell(cell) { return nil }
            let key = ImportTable.key(cell)
            if column == nil, key.hasSuffix("date") || ImportField.date.synonyms.contains(key) { column = i }
        }
        return column
    }

    /// A cell any known date rule reads (month first for `/`; header search only — never a row's date).
    static func isDateCell(_ cell: String) -> Bool {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let s = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        return ImportParser.day(s, calendar: calendar, now: now) != nil
            || ImportParser.day(s, calendar: calendar, now: now, order: .dayFirst) != nil
    }

    // MARK: - Delimiter (IMP-5, I2)

    /// The delimiter of the first non-blank line that has one (a title line above the header has
    /// none, I3): whichever of `,` `;` and tab appears most often
    /// outside quotes (a tie or none: `,`, then `;`). Excel writes `;` with a decimal comma; copied
    /// spreadsheet cells and "Unicode Text" are tab-separated.
    public static func delimiter(of text: String) -> Unicode.Scalar {
        var counts: [Unicode.Scalar: Int] = [",": 0, ";": 0, "\t": 0]
        var inQuotes = false
        var sawContent = false
        for c in text.unicodeScalars.prefix(100_000) {
            if c == "\"" { inQuotes.toggle(); sawContent = true; continue }
            if inQuotes { continue }
            if c == "\n" || c == "\r" {
                // A title line without any delimiter (a spreadsheet's title row) doesn't decide (I3).
                if sawContent && counts.values.contains(where: { $0 > 0 }) { break }
                sawContent = false
                continue
            }
            if c == "\u{FEFF}" { continue }
            if counts[c] != nil { counts[c]! += 1 }
            if !CharacterSet.whitespaces.contains(c) || c == "\t" { sawContent = true }
        }
        let comma = counts[","]!, semicolon = counts[";"]!, tab = counts["\t"]!
        if tab > comma && tab >= semicolon { return "\t" }
        if semicolon > comma { return ";" }
        return ","
    }

    // MARK: - Encodings (IMP-5)

    /// UTF-8 (BOM stripped), UTF-16 LE/BE with a BOM, else valid UTF-8, else Windows-1252 — never
    /// Latin-1, so Excel's curly quotes and `€` come out right.
    public static func decode(_ data: Data) -> (String, ImportEncoding) {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            let body = data.dropFirst(3)
            if let s = String(data: body, encoding: .utf8) { return (s, .utf8BOM) }
            return (windows1252(body), .windows1252)
        }
        if bytes.starts(with: [0xFF, 0xFE]) { return (utf16(data.dropFirst(2), littleEndian: true), .utf16LE) }
        if bytes.starts(with: [0xFE, 0xFF]) { return (utf16(data.dropFirst(2), littleEndian: false), .utf16BE) }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
        return (windows1252(data), .windows1252)
    }

    /// Own UTF-16 decoder (identical on every platform); unpaired surrogates become U+FFFD.
    static func utf16(_ data: Data, littleEndian: Bool) -> String {
        let bytes = [UInt8](data)
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var i = 0
        while i + 1 < bytes.count {
            let a = UInt16(bytes[i]), b = UInt16(bytes[i + 1])
            units.append(littleEndian ? (b << 8 | a) : (a << 8 | b))
            i += 2
        }
        var scalars = String.UnicodeScalarView()
        var it = units.makeIterator()
        var decoder = UTF16()
        loop: while true {
            switch decoder.decode(&it) {
            case let .scalarValue(s): scalars.append(s)
            case .emptyInput: break loop
            case .error: scalars.append("\u{FFFD}")
            }
        }
        return String(scalars)
    }

    /// Windows-1252: 0x80–0x9F through the code page's table; the five undefined bytes keep their
    /// Latin-1 value; everything else is Latin-1.
    static func windows1252(_ data: Data) -> String {
        let table: [UInt32] = [0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160,
                               0x2039, 0x0152, 0x8D, 0x017D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022,
                               0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178]
        var scalars = String.UnicodeScalarView()
        for byte in data {
            let value = (0x80...0x9F).contains(byte) ? table[Int(byte) - 0x80] : UInt32(byte)
            if let s = Unicode.Scalar(value) { scalars.append(s) }
        }
        return String(scalars)
    }

    /// Physical lines (CRLF, LF and lone CR each end one; a final line ending adds no line),
    /// counted without parsing CSV.
    static func lineCount(_ text: String) -> Int {
        var count = 0
        var previousCR = false
        var open = false
        for byte in text.utf8 {
            if byte == 0x0A {
                if !previousCR { count += 1 }
                previousCR = false
                open = false
            } else if byte == 0x0D {
                count += 1
                previousCR = true
                open = false
            } else {
                previousCR = false
                open = true
            }
        }
        return count + (open ? 1 : 0)
    }

    /// A `backup.json` picked by mistake: a JSON object with the backup's `schemaVersion` key.
    static func looksLikeBackup(_ text: String) -> Bool {
        guard text.drop(while: { $0.isWhitespace }).first == "{" else { return false }
        return text.contains("\"schemaVersion\"")
    }
}
