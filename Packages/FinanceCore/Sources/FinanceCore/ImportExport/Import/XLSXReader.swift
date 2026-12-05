import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// Import I3, IMP-36: an Excel workbook (`.xlsx`) read with no dependency — `ZipArchive` for the
// container, `XMLParser` for the parts (`xl/workbook.xml` + its relationships, `xl/sharedStrings.xml`,
// `xl/styles.xml` for which cells are dates, `xl/worksheets/*.xml`). Cached cell values only (never a
// formula); dates from date-formatted cells as `yyyy-MM-dd` (1900 or 1904 date system); numbers as
// written, at most Excel's own 15 significant digits, never through `Double`. The rows then go to the
// same pipeline as a CSV file. Pure; never throws; never crashes (fuzzed).

public struct XLSXSheet: Hashable, Sendable {
    public var name: String
    /// Non-blank rows; `line` = the row number Excel shows.
    public var rows: [ImportTable.Row]
}

public enum XLSXReader {
    /// At most this many cells (empty ones up to each row's last value included) in a workbook: a sheet
    /// with one value in column XFD on every row would otherwise need billions.
    public static let maxCells = 5_000_000

    public enum Failure: Error, Hashable, Sendable {
        case unreadable
        case tooLarge
        case tooManyRows
    }

    /// The visible sheets that have data (a header and at least one row), in workbook order.
    public static func sheets(_ data: Data, limits: ZipArchive.Limits = ZipArchive.Limits()) -> Result<[XLSXSheet], Failure> {
        let zip: ZipArchive
        switch ZipArchive.open(data, limits: limits) {
        case let .success(z): zip = z
        case .failure(.tooLarge): return .failure(.tooLarge)
        case .failure: return .failure(.unreadable)
        }
        func part(_ name: String) -> Result<[UInt8], Failure>? {
            guard zip.entries[name] != nil else { return nil }
            switch zip.contents(of: name) {
            case let .success(bytes):
                // Workbook parts never have a DTD: refusing one avoids any entity expansion.
                if contains(bytes, "<!DOCTYPE") || contains(bytes, "<!ENTITY") { return .failure(.unreadable) }
                return .success(bytes)
            case .failure(.tooLarge): return .failure(.tooLarge)
            case .failure: return .failure(.unreadable)
            }
        }
        guard case let .success(workbookBytes)? = part("xl/workbook.xml") else { return .failure(.unreadable) }
        let workbook = WorkbookParser.parse(workbookBytes)
        var relationships: [String: String] = [:]
        if let r = part("xl/_rels/workbook.xml.rels") {
            guard case let .success(bytes) = r else { return .failure(.unreadable) }
            relationships = RelationshipsParser.parse(bytes)
        }
        var shared: [String] = []
        if let s = part("xl/sharedStrings.xml") {
            guard case let .success(bytes) = s else { return .failure(.unreadable) }
            guard let strings = SharedStringsParser.parse(bytes) else { return .failure(.unreadable) }
            shared = strings
        }
        var dateStyles = Set<Int>()
        if let s = part("xl/styles.xml") {
            guard case let .success(bytes) = s else { return .failure(.unreadable) }
            dateStyles = StylesParser.parse(bytes)
        }
        var result: [XLSXSheet] = []
        var cellBudget = maxCells
        for sheet in workbook.sheets where sheet.visible {
            guard let target = relationships[sheet.relationshipId], let path = resolve(target) else { continue }
            guard let p = part(path) else { continue }
            guard case let .success(bytes) = p else { return .failure(.unreadable) }
            let parser = SheetParser(shared: shared, dateStyles: dateStyles, date1904: workbook.date1904, cellBudget: cellBudget)
            switch parser.parse(bytes) {
            case let .success(rows):
                cellBudget -= rows.reduce(0) { $0 + $1.fields.count }
                if rows.count >= 2 { result.append(XLSXSheet(name: sheet.name, rows: rows)) }
            case let .failure(f): return .failure(f)
            }
        }
        return .success(result)
    }

    /// A relationship target → its zip entry name: relative to `xl/`, or from the package root when
    /// it starts with `/`. `..` and anything else outside the package: nil.
    static func resolve(_ target: String) -> String? {
        let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        return ZipArchive.isSafe(path) ? path : nil
    }

    static func contains(_ bytes: [UInt8], _ text: String) -> Bool {
        let needle = Array(text.utf8)
        guard bytes.count >= needle.count else { return false }
        var i = 0
        let last = bytes.count - needle.count
        while i <= last {
            if bytes[i] == needle[0], Array(bytes[i..<(i + needle.count)]) == needle { return true }
            i += 1
        }
        return false
    }

    /// The CSV text of rows (for the positions and values readers, which take text).
    public static func csv(_ rows: [ImportTable.Row]) -> String {
        rows.map { $0.fields.map(CSVCodec.escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: - Escapes

    /// Whether `_xHHHH_` (4 hex digits) starts at `i`: Excel's escape for a character XML can't hold
    /// (ECMA-376 ST_Xstring), `_x005F_` being a literal underscore.
    static func isEscape(_ scalars: [Unicode.Scalar], at i: Int) -> Bool {
        guard i + 6 < scalars.count, scalars[i] == "_", scalars[i + 1] == "x", scalars[i + 6] == "_" else { return false }
        return scalars[(i + 2)...(i + 5)].allSatisfy { $0.properties.isASCIIHexDigit }
    }

    /// Text with Excel's `_xHHHH_` escapes decoded (left to right, once: `_x005F_x0041_` is `_x0041_`).
    public static func decodeEscapes(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            if isEscape(scalars, at: i), let value = UInt32(String(String.UnicodeScalarView(scalars[(i + 2)...(i + 5)])), radix: 16),
               let scalar = Unicode.Scalar(value) {
                out.append(scalar)
                i += 7
            } else {
                out.append(scalars[i])
                i += 1
            }
        }
        return String(out)
    }

    // MARK: - Numbers

    /// A cached number as text: `-4.5`, `1.2345678901234E-2` → `0.012345678901234`; more than 15
    /// significant digits (binary floating-point noise, `0.30000000000000004`) are rounded half up to 15,
    /// as Excel shows them. Not a number: the text unchanged.
    public static func number(_ raw: String) -> String {
        var s = Substring(raw.trimmingCharacters(in: .whitespaces))
        var negative = false
        if s.first == "-" { negative = true; s = s.dropFirst() } else if s.first == "+" { s = s.dropFirst() }
        var exponent = 0
        if let e = s.firstIndex(where: { $0 == "E" || $0 == "e" }) {
            guard let x = Int(s[s.index(after: e)...]), abs(x) < 400 else { return raw }
            exponent = x
            s = s[..<e]
        }
        let parts = s.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard !s.isEmpty, parts.count <= 2, parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              !(parts[0].isEmpty && (parts.count == 1 || parts[1].isEmpty)) else { return raw }
        var digits = Array(parts[0] + (parts.count == 2 ? parts[1] : ""))
        // value = digits × 10^(pointShift)
        var pointShift = exponent - (parts.count == 2 ? parts[1].count : 0)
        while digits.count > 1, digits.first == "0" { digits.removeFirst() }
        if digits.allSatisfy({ $0 == "0" }) { return "0" }
        if digits.count > 15 {
            let drop = digits.count - 15
            var kept = Array(digits[0..<15])
            if let next = digits[15].wholeNumberValue, next >= 5 {
                var i = kept.count - 1
                while i >= 0 {
                    if kept[i] == "9" { kept[i] = "0"; i -= 1 } else { kept[i] = Character(String(kept[i].wholeNumberValue! + 1)); break }
                }
                if i < 0 { kept.insert("1", at: 0) }
            }
            digits = kept
            pointShift += drop
        }
        while digits.count > 1, digits.last == "0", pointShift < 0 { digits.removeLast(); pointShift += 1 }
        var text: String
        if pointShift >= 0 {
            text = String(digits) + String(repeating: "0", count: pointShift)
        } else {
            let fraction = -pointShift
            if fraction >= digits.count {
                text = "0." + String(repeating: "0", count: fraction - digits.count) + String(digits)
            } else {
                text = String(digits[0..<(digits.count - fraction)]) + "." + String(digits[(digits.count - fraction)...])
            }
        }
        return (negative ? "-" : "") + text
    }

    // MARK: - Dates

    /// Built-in number formats that show a date (ECMA-376 §18.8.30; 18–21 and 45–47 are times only).
    static let builtInDateFormats: Set<Int> = Set([14, 15, 16, 17, 22]).union(27...36).union(50...58)

    /// A custom format code shows a date when, outside quotes, brackets and escapes, it has `d` or `y`.
    static func isDateFormat(_ code: String) -> Bool {
        var inQuotes = false, inBracket = false, escaped = false
        for ch in code.lowercased() {
            if escaped { escaped = false; continue }
            switch ch {
            case "\\": escaped = true
            case "\"": inQuotes.toggle()
            case "[" where !inQuotes: inBracket = true
            case "]" where !inQuotes: inBracket = false
            case "d", "y": if !inQuotes && !inBracket { return true }
            default: break
            }
        }
        return false
    }

    // MARK: - Cell references

    /// "BC12" → column index 54 (0-based); nil when it isn't a cell reference or is beyond XFD.
    static func column(ofReference ref: String) -> Int? {
        var col = 0
        var letters = 0
        for ch in ref.uppercased() {
            guard let a = ch.asciiValue else { return nil }
            if (65...90).contains(a) {
                letters += 1
                col = col * 26 + Int(a - 64)
                if col > 16_384 { return nil }
            } else { break }
        }
        return letters == 0 ? nil : col - 1
    }
}

// MARK: - Part parsers

/// `local name` of a possibly prefixed element or attribute ("x:row" → "row").
private func local(_ name: String) -> String {
    name.split(separator: ":").last.map(String.init) ?? name
}

private func attribute(_ attributes: [String: String], _ name: String) -> String? {
    if let v = attributes[name] { return v }
    return attributes.first { local($0.key) == name }?.value
}

private final class WorkbookParser: NSObject, XMLParserDelegate {
    struct Sheet { var name: String; var relationshipId: String; var visible: Bool }
    var sheets: [Sheet] = []
    var date1904 = false

    static func parse(_ bytes: [UInt8]) -> WorkbookParser {
        let p = WorkbookParser()
        let parser = XMLParser(data: Data(bytes))
        parser.shouldResolveExternalEntities = false
        parser.delegate = p
        _ = parser.parse()
        return p
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch local(elementName) {
        case "workbookPr":
            let v = attribute(attributes, "date1904")?.lowercased() ?? ""
            date1904 = v == "1" || v == "true"
        case "sheet":
            // The relationship id is `r:id` (any prefix bound to the relationships namespace).
            let rid = attributes.first { $0.key.hasSuffix(":id") }?.value ?? attributes["id"] ?? ""
            let state = attribute(attributes, "state") ?? "visible"
            sheets.append(Sheet(name: attribute(attributes, "name") ?? "Sheet \(sheets.count + 1)", relationshipId: rid,
                                visible: state == "visible"))
        default: break
        }
    }
}

private final class RelationshipsParser: NSObject, XMLParserDelegate {
    var targets: [String: String] = [:]

    static func parse(_ bytes: [UInt8]) -> [String: String] {
        let p = RelationshipsParser()
        let parser = XMLParser(data: Data(bytes))
        parser.shouldResolveExternalEntities = false
        parser.delegate = p
        _ = parser.parse()
        return p.targets
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        guard local(elementName) == "Relationship", let id = attribute(attributes, "Id"),
              let target = attribute(attributes, "Target"), attribute(attributes, "TargetMode") != "External" else { return }
        targets[id] = target
    }
}

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    var strings: [String] = []
    var current = ""
    var inItem = false, inText = false, phonetic = 0
    var failed = false

    static func parse(_ bytes: [UInt8]) -> [String]? {
        let p = SharedStringsParser()
        let parser = XMLParser(data: Data(bytes))
        parser.shouldResolveExternalEntities = false
        parser.delegate = p
        guard parser.parse(), !p.failed else { return nil }
        return p.strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch local(elementName) {
        case "si": inItem = true; current = ""
        case "rPh": phonetic += 1
        case "t": inText = inItem && phonetic == 0
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        switch local(elementName) {
        case "si":
            inItem = false
            strings.append(XLSXReader.decodeEscapes(current))
            if strings.count > XLSXReader.maxCells { failed = true; parser.abortParsing() }
        case "rPh": phonetic -= 1
        case "t": inText = false
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }
}

private final class StylesParser: NSObject, XMLParserDelegate {
    var customDates = Set<Int>()
    var xfFormats: [Int] = []
    var inCellXfs = false

    /// Style (xf) indexes whose number format is a date.
    static func parse(_ bytes: [UInt8]) -> Set<Int> {
        let p = StylesParser()
        let parser = XMLParser(data: Data(bytes))
        parser.shouldResolveExternalEntities = false
        parser.delegate = p
        _ = parser.parse()
        var result = Set<Int>()
        for (i, id) in p.xfFormats.enumerated() where XLSXReader.builtInDateFormats.contains(id) || p.customDates.contains(id) {
            result.insert(i)
        }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch local(elementName) {
        case "numFmt":
            if let id = attribute(attributes, "numFmtId").flatMap(Int.init), let code = attribute(attributes, "formatCode"),
               XLSXReader.isDateFormat(code) { customDates.insert(id) }
        case "cellXfs": inCellXfs = true
        case "xf":
            if inCellXfs { xfFormats.append(attribute(attributes, "numFmtId").flatMap(Int.init) ?? 0) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if local(elementName) == "cellXfs" { inCellXfs = false }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    let shared: [String]
    let dateStyles: Set<Int>
    let date1904: Bool
    var cellBudget: Int

    var rows: [ImportTable.Row] = []
    var failure: XLSXReader.Failure?

    // Current row / cell.
    var rowNumber = 0
    var cells: [Int: String] = [:]
    var nextColumn = 0
    var cellColumn = 0
    var cellType = ""
    var cellStyle = 0
    var value = ""
    var inlineText = ""
    var inValue = false, inInlineText = false, inCell = false, phonetic = 0

    init(shared: [String], dateStyles: Set<Int>, date1904: Bool, cellBudget: Int) {
        self.shared = shared
        self.dateStyles = dateStyles
        self.date1904 = date1904
        self.cellBudget = cellBudget
    }

    func parse(_ bytes: [UInt8]) -> Result<[ImportTable.Row], XLSXReader.Failure> {
        let parser = XMLParser(data: Data(bytes))
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        let ok = parser.parse()
        if let failure { return .failure(failure) }
        return ok ? .success(rows) : .failure(.unreadable)
    }

    func fail(_ f: XLSXReader.Failure, _ parser: XMLParser) {
        if failure == nil { failure = f }
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch local(elementName) {
        case "row":
            let r = attribute(attributes, "r").flatMap(Int.init) ?? rowNumber + 1
            guard r > rowNumber, r <= 1_048_576 else { return fail(.unreadable, parser) }
            rowNumber = r
            cells = [:]
            nextColumn = 0
        case "c":
            inCell = true
            if let ref = attribute(attributes, "r") {
                guard let c = XLSXReader.column(ofReference: ref) else { return fail(.unreadable, parser) }
                cellColumn = c
            } else {
                cellColumn = nextColumn
            }
            guard cellColumn < 16_384 else { return fail(.unreadable, parser) }
            nextColumn = cellColumn + 1
            cellType = attribute(attributes, "t") ?? "n"
            cellStyle = attribute(attributes, "s").flatMap(Int.init) ?? 0
            value = ""
            inlineText = ""
        case "v": inValue = inCell
        case "rPh": phonetic += 1
        case "t": inInlineText = inCell && phonetic == 0
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        switch local(elementName) {
        case "v": inValue = false
        case "t": inInlineText = false
        case "rPh": phonetic -= 1
        case "c":
            inCell = false
            let text = cellText()
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cells[cellColumn] = text }
        case "row":
            guard let last = cells.keys.max() else { return }
            cellBudget -= last + 1
            guard cellBudget >= 0 else { return fail(.tooLarge, parser) }
            var fields = [String](repeating: "", count: last + 1)
            for (c, v) in cells { fields[c] = v }
            rows.append(ImportTable.Row(line: rowNumber, fields: fields))
            if rows.count > ImportLimits.maxRows + 1 { return fail(.tooManyRows, parser) }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue { value += string } else if inInlineText { inlineText += string }
    }

    /// The cached value as the pipeline reads it (never the formula).
    func cellText() -> String {
        switch cellType {
        case "s":
            guard let i = Int(value.trimmingCharacters(in: .whitespaces)), shared.indices.contains(i) else { return "" }
            return shared[i]
        case "inlineStr": return XLSXReader.decodeEscapes(inlineText)
        case "str", "e": return value
        case "b": return value.trimmingCharacters(in: .whitespaces) == "1" ? "TRUE" : "FALSE"
        case "d":
            // ISO 8601 date (rare: "Strict" workbooks): the day part.
            let day = String(value.prefix(10))
            return day.count == 10 && day.dropFirst(4).first == "-" ? day : value
        default:
            let v = value.trimmingCharacters(in: .whitespaces)
            if dateStyles.contains(cellStyle), let iso = ExcelDates.isoDay(v, date1904: date1904) { return iso }
            return XLSXReader.number(v)
        }
    }
}
