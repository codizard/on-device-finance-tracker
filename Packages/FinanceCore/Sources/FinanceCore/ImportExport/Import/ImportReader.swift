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
    case excel
    case numbers
    case pdf
    case backup
    /// Binary or otherwise not a text file.
    case notText

    public var message: String {
        switch self {
        case .tooLarge, .tooManyRows:
            return "This file is too large to import at once (over 20 MB or 200,000 rows). Export a shorter date range "
                + "and import the parts — rows already imported won't be added twice."
        case .empty: return "There are no transactions in this file."
        case .excel:
            return "This is an Excel workbook. Open it in Numbers or Excel, choose Export → CSV, then import the CSV."
        case .numbers:
            return "This is a Numbers file. In Numbers, tap ⋯ More → Export → CSV, then import that file."
        case .pdf:
            return "Statements in PDF can't be imported. On your bank's website, download your activity as CSV "
                + "(sometimes called 'spreadsheet' or 'Excel')."
        case .backup:
            return "This is a My Private Tally backup. To use it, choose Restore from backup… (it replaces everything in the app)."
        case .notText:
            return "My Private Tally can't read this file. Choose a CSV file (text with columns separated by commas)."
        }
    }
}

/// The text encoding a file was read with (shown nowhere; tests and docs).
public enum ImportEncoding: String, Hashable, Sendable {
    case utf8, utf8BOM, utf16LE, utf16BE, windows1252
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
        if ext == "xlsx" || ext == "xls" || ext == "xlsm" { return .excel }
        if ext == "pdf" { return .pdf }
        if fileName.lowercased() == "backup.json" { return .backup }
        if let byteCount, byteCount > ImportLimits.maxBytes { return .tooLarge }
        return nil
    }

    /// Bytes → table. Order: size, kind by magic bytes, encoding, row count (before CSV parsing), rows.
    public static func read(_ data: Data, fileName: String = "") -> Result<ImportTable, ImportRefusal> {
        if let refused = refusal(fileName: fileName, byteCount: data.count) { return .failure(refused) }
        let head = [UInt8](data.prefix(8))
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .failure(.excel) }        // a zip: xlsx (or numbers)
        if head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return .failure(.excel) }        // old .xls
        if head.starts(with: Array("%PDF".utf8)) { return .failure(.pdf) }
        let (text, encoding) = decode(data)
        if text.unicodeScalars.contains(where: { $0.value == 0 }) { return .failure(.notText) }
        if lineCount(text) > ImportLimits.maxRows + 1 { return .failure(.tooManyRows) }
        if looksLikeBackup(text) { return .failure(.backup) }
        let rows = CSVCodec.records(text).compactMap { record -> ImportTable.Row? in
            var fields = record.fields
            while let last = fields.last, last.trimmingCharacters(in: .whitespaces).isEmpty, fields.count > 1 { fields.removeLast() }
            guard fields.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            return ImportTable.Row(line: record.line, fields: fields)
        }
        if rows.isEmpty { return .failure(.empty) }
        return .success(ImportTable(rows: rows, text: text, encoding: encoding))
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
