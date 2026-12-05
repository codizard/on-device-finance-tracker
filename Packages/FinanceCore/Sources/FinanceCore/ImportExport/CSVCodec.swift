import Foundation

/// RFC 4180 CSV. Writer quotes only when needed and uses CRLF. Reader accepts CRLF/LF/CR,
/// strips a UTF-8 BOM, handles quoted fields with embedded commas, newlines and `""` quotes,
/// and is lenient (never throws): a stray quote inside an unquoted field is kept literally and
/// an unterminated quoted field runs to end of input.
public enum CSVCodec {
    public static func encode(_ rows: [[String]]) -> String {
        var out = ""
        for row in rows {
            out += row.map(escape).joined(separator: ",")
            out += "\r\n"
        }
        return out
    }

    public static func escape(_ field: String) -> String {
        let needsQuotes = field.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
            || field.first?.isWhitespace == true || field.last?.isWhitespace == true
        guard needsQuotes else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Rows of fields. Blank lines (no characters at all) are skipped.
    public static func decode(_ text: String) -> [[String]] {
        records(text).filter(\.hasContent).map(\.fields)
    }

    /// One CSV record with the 1-based physical line it starts on. `hasContent` is false for a line
    /// with no characters at all (its `fields` is `[""]`). Positions files need both: a blank line
    /// ends a block, and skipped rows are reported by the line a text editor shows.
    struct Record {
        var line: Int
        var fields: [String]
        var hasContent: Bool
    }

    /// Every record, blank lines included, with the same field rules as `decode`. `delimiter`: `,`
    /// (default), `;` or tab (Import I2, IMP-5 — detected by `ImportReader.delimiter(of:)`).
    static func records(_ text: String, delimiter: Unicode.Scalar = ",") -> [Record] {
        var scalars = Array(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }

        var rows: [Record] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var fieldStarted = false // true once the current row has any content
        var line = 1
        var rowLine = 1
        var i = 0

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
        }
        func endRow() {
            endField()
            rows.append(Record(line: rowLine, fields: row, hasContent: fieldStarted))
            row = []
            fieldStarted = false
            rowLine = line
        }

        while i < scalars.count {
            let c = scalars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < scalars.count, scalars[i + 1] == "\"" {
                        field.append("\""); i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    if c == "\n" || (c == "\r" && !(i + 1 < scalars.count && scalars[i + 1] == "\n")) { line += 1 }
                    field.append(c)
                }
            } else {
                switch c {
                case "\"":
                    fieldStarted = true
                    if field.isEmpty { inQuotes = true } else { field.append(c) }
                case delimiter:
                    fieldStarted = true
                    endField()
                case "\r":
                    if i + 1 < scalars.count, scalars[i + 1] == "\n" { i += 1 }
                    line += 1
                    endRow()
                case "\n":
                    line += 1
                    endRow()
                default:
                    fieldStarted = true
                    field.append(c)
                }
            }
            i += 1
        }
        if fieldStarted || !field.isEmpty || !row.isEmpty { fieldStarted = true; endRow() }
        return rows
    }
}
