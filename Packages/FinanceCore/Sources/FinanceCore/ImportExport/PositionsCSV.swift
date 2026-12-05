import Foundation

/// Which brokerage layout a positions file has (docs/requirements/PORTFOLIO.md §14.6). Raw values
/// are pinned (`WireFormatGoldenTests`): they are part of `Account.positionsImportKey`.
public enum PositionsPreset: String, Hashable, Sendable, CaseIterable {
    case fidelity
    case schwab
    case vanguard
    /// Header names matched from a synonyms table: less common brokers, 401(k), HSA, crypto, spreadsheets.
    case generic
    /// The user's brokers (2026-10-15). Their real export layouts aren't known yet, so they read with
    /// the generic rules under their own id — the id keeps the remembered mapping per broker
    /// (`positionsImportKey`). Give them their own layout once a real export has been seen.
    case wellsFargo
    case chase
    /// I4 part 2a: an investment account's OFX / QFX download (`PositionsOFX`), never a CSV layout and never
    /// offered in "Which brokerage?". Its key `ofx:<last 4>` is the bank downloads' source key scheme.
    case ofx

    public var displayName: String {
        switch self {
        case .fidelity: return "Fidelity"
        case .schwab: return "Schwab"
        case .vanguard: return "Vanguard"
        case .wellsFargo: return "Wells Fargo"
        case .chase: return "Chase"
        case .generic: return "Other"
        case .ofx: return "OFX download"
        }
    }

    /// Matched by header names (the synonyms table), not a fixed layout.
    public var usesGenericRules: Bool {
        switch self {
        case .generic, .wellsFargo, .chase: return true
        case .fidelity, .schwab, .vanguard, .ofx: return false
        }
    }

    /// A CSV layout ("Which brokerage?", the brokerage-name match); `.ofx` is read from OFX only.
    public var isCSVLayout: Bool { self != .ofx }
}

/// One holding read from a file, before it belongs to any valuation (a draft of `Holding`).
public struct PositionRow: Hashable, Sendable {
    /// 1-based line in the file where the row starts.
    public var line: Int
    public var symbol: String
    public var name: String
    /// Canonical decimal text (`DecimalText`), "" when the file has none.
    public var quantityText: String
    public var priceText: String
    /// The file's value, else quantity × price; 2 decimal places.
    public var value: Decimal
    public var costBasisText: String
    public var kind: HoldingKind
}

/// A preview warning with its amounts, so the app formats them in its own currency
/// (`text(money:)`); `PositionsFile.warnings` keeps the same lines formatted with "$".
public enum PositionsWarning: Hashable, Sendable {
    /// "…5678 BRK.B: shares × price differs from the value by $1.00 (file value used)".
    case priceMismatch(account: String, holding: String, difference: Decimal)
    /// "…5678: Rows add up to $X; the file says $Y".
    case totalMismatch(account: String, rows: Decimal, fileTotal: Decimal)
    /// Generic: a date cell that couldn't be read.
    case unreadableDate(text: String, line: Int)
    /// OFX (I4 part 2a): a position whose security isn't in the file's security list: named by its id.
    case notInSecurityList(account: String, id: String)

    public func text(money: (Decimal) -> String = PositionsCSV.money) -> String {
        switch self {
        case let .priceMismatch(account, holding, difference):
            return "\(account.isEmpty ? "" : account + " ")\(holding): shares × price differs from the value by \(money(difference)) (file value used)"
        case let .totalMismatch(account, rows, fileTotal):
            return "\(account.isEmpty ? "" : account + ": ")Rows add up to \(money(rows)); the file says \(money(fileTotal))"
        case let .unreadableDate(text, line):
            return "Couldn't read the date '\(text)' in line \(line); choose the date in the preview."
        case let .notInSecurityList(account, id):
            return "\(account.isEmpty ? "" : account + " ")\(id): not in the file's security list, so it is named by its id (CUSIP). Check it."
        }
    }
}

/// One brokerage account of a positions file.
public struct PositionsFileAccount: Hashable, Sendable, Identifiable {
    /// Unique within the file: the account id when the file has one, else `#<block>`. Import targets
    /// are keyed by it.
    public var id: String
    /// As in the file ("Z12345678", Schwab's digits after "..."); "" when the file has none.
    public var fileAccountId: String
    public var fileAccountName: String
    /// File order.
    public var rows: [PositionRow]
    /// The file's own total row, if it has one (not a holding).
    public var fileTotal: Decimal?
    /// Row and total warnings of this account (also listed in `PositionsFile.warnings`).
    public var warnings: [String] { warningItems.map { $0.text() } }
    public var warningItems: [PositionsWarning]
    /// The "id" came from a name column (Generic `Account` / `Plan` with "Acme 401k Plan"): it is not
    /// an account number, so it is never masked or used for an import key (two plans ending in
    /// "Plan" would share one) — only the unique-name match pre-selects.
    public var idIsName: Bool = false

    /// Σ row values (all kinds): the value the import records, so the parts shown add up to it.
    public var total: Decimal { rows.reduce(Decimal(0)) { $0 + $1.value } }

    /// "…5678": the only form of the id the preview shows.
    public var maskedId: String { fileAccountId.isEmpty || idIsName ? "" : "…" + String(fileAccountId.suffix(4)) }

    /// Set when the account can't be imported (P1: values are never below zero).
    public var blockedReason: String? {
        let t = total
        if t.isNaN { return "The values in this account are too large to add up." }
        return t < 0 ? "The total is negative (\(PositionsCSV.money(t))); a value can't be below zero." : nil
    }
}

/// Where the as-of date came from. `parse` only reads the content; the file name is a separate,
/// weaker fallback (`PositionsCSV.dateFromFileName`) because renamed files lie.
public enum PositionsDateSource: String, Hashable, Sendable {
    case content
    case fileName
    case none
}

/// "Value ← Balance": which file column feeds which field (shown in the preview for Generic).
public struct PositionsColumnMatch: Hashable, Sendable {
    public var field: String
    public var header: String
}

/// The result of reading a positions file. Writes nothing; the import plan decides what changes.
public struct PositionsFile: Hashable, Sendable {
    public var preset: PositionsPreset
    /// Only accounts with at least one row.
    public var accounts: [PositionsFileAccount]
    public var asOfDate: Date?
    public var asOfDateSource: PositionsDateSource
    /// Lines that were not used, with the reason (line = 1-based line in the file).
    public var skipped: [SkippedRow]
    /// Every warning, prefixed with its account ("$" amounts; the app uses `warningItems`).
    public var warnings: [String] { warningItems.map { $0.text() } }
    public var warningItems: [PositionsWarning]
    /// The columns of the first block's header.
    public var columnMapping: [PositionsColumnMatch]
    /// Rows with a zero value and zero quantity, skipped silently.
    public var emptyRowCount: Int
    /// Why nothing could be used (no header, too large); nil when there is at least one account.
    public var failure: String?
    /// Lines the preview shows under everything (I4 part 2a OFX: investment transactions not imported, no
    /// cost basis, a mixed file's bank part).
    public var footnotes: [String] = []
}

/// Positions CSV parser (docs/requirements/PORTFOLIO.md §14.6). Pure; never throws, never crashes:
/// a file it can't use returns zero accounts and a `failure` reason.
public enum PositionsCSV {
    /// P2-GR-15: refused before parsing.
    public static let maxBytes = 5 * 1024 * 1024
    public static let maxRows = 20_000
    /// Header search reaches this far into the file.
    static let headerSearchLines = 50

    /// Decodes like the transactions import (UTF-8 with the BOM stripped, Latin-1 fallback), then parses.
    public static func parse(data: Data, preset: PositionsPreset,
                             calendar: Calendar = TransactionCSV.defaultCalendar) -> PositionsFile {
        if data.count > maxBytes { return refused(preset, tooLargeMessage) }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return parse(text: text, preset: preset, calendar: calendar)
    }

    public static func parse(text: String, preset: PositionsPreset,
                             calendar: Calendar = TransactionCSV.defaultCalendar) -> PositionsFile {
        if text.utf8.count > maxBytes { return refused(preset, tooLargeMessage) }
        let records = CSVCodec.records(text)
        if records.count > maxRows {
            return refused(preset, "This file has more than 20,000 rows, too many to import as positions.")
        }
        var parser = Parser(preset: preset, records: records, calendar: calendar)
        return parser.run()
    }

    /// A date in a file name (`Portfolio_Positions_Oct-12-2026.csv`, `…-2026-10-12-….csv`,
    /// `10-12-2026`), at local noon. Only a fallback suggestion when the content has no date; the
    /// preview must say "From the file name" (`PositionsDateSource.fileName`).
    public static func dateFromFileName(_ fileName: String, calendar: Calendar = TransactionCSV.defaultCalendar) -> Date? {
        var stem = Substring(fileName)
        if let dot = stem.lastIndex(of: "."), dot != stem.startIndex { stem = stem[..<dot] }
        let parts = stem.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard parts.count >= 3 else { return nil }
        for i in 0...(parts.count - 3) {
            let a = parts[i], b = parts[i + 1], c = parts[i + 2]
            if let m = monthNumber(a), let d = Int(b), b.count <= 2, c.count == 4, let y = Int(c),
               let date = TextParsing.date(year: y, month: m, day: d, calendar: calendar) { return date }
            if a.count == 4, let y = Int(a), b.count <= 2, let m = Int(b), c.count <= 2, let d = Int(c),
               let date = TextParsing.date(year: y, month: m, day: d, calendar: calendar) { return date }
            if a.count <= 2, let m = Int(a), b.count <= 2, let d = Int(b), c.count == 4, let y = Int(c),
               let date = TextParsing.date(year: y, month: m, day: d, calendar: calendar) { return date }
        }
        return nil
    }

    // MARK: - Shared helpers

    /// Shown when a file is refused for its size (the app checks the size before reading it).
    public static let tooLargeMessage = "This file is too large to import (over 5 MB). A positions file is much smaller; check that you chose the right file."

    static func refused(_ preset: PositionsPreset, _ message: String) -> PositionsFile {
        PositionsFile(preset: preset, accounts: [], asOfDate: nil, asOfDateSource: .none, skipped: [], warningItems: [],
                      columnMapping: [], emptyRowCount: 0, failure: message)
    }

    /// "$1,234.50" / "-$120.00" for preview text (exact; no `Double`).
    public static func money(_ value: Decimal) -> String {
        if value.isNaN { return "$?" }
        let text = TextParsing.string(Valuation.normalize(value))
        let negative = text.hasPrefix("-")
        let body = negative ? String(text.dropFirst()) : text
        let parts = body.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let cents = parts.count > 1 ? String(parts[1]) : ""
        let padded = cents.count >= 2 ? cents : cents + String(repeating: "0", count: 2 - cents.count)
        let grouped = DecimalText.display(String(parts[0]), maxFractionDigits: 0, groupingSeparator: ",")
        return (negative ? "-$" : "$") + grouped + "." + padded
    }

    static let monthAbbreviations = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august",
                             "september", "october", "november", "december"]

    /// `Oct`, `oct`, `October` → 10 (a 3-letter abbreviation or the full English name only).
    static func monthNumber(_ s: String) -> Int? {
        let key = s.lowercased()
        if let i = monthAbbreviations.firstIndex(of: key) ?? monthNames.firstIndex(of: key) { return i + 1 }
        if key == "sept" { return 9 }
        return nil
    }

    /// `Oct-12-2026` (Fidelity's "Date downloaded").
    static func monDayYear(_ s: String, calendar: Calendar) -> Date? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let m = monthNumber(parts[0]), parts[1].count <= 2, let d = Int(parts[1]),
              parts[2].count == 4, let y = Int(parts[2]) else { return nil }
        return TextParsing.date(year: y, month: m, day: d, calendar: calendar)
    }

    /// Header cell as compared: trimmed, case-folded, `_` = space, inner whitespace collapsed.
    /// Known cash / core money-market symbols (a holding with one is cash).
    static let cashSymbols: Set<String> = ["SPAXX", "FDRXX", "FCASH", "SWVXX", "VMFXX", "CORE", "CASH"]

    /// PORT-P2-5: the file's value and shares × price differ by more than max($0.05, 0.1 %) — the
    /// difference, else nil (prices in files are rounded, so a cent or two is not a mismatch). Shared by
    /// the CSV and OFX readers.
    static func mismatch(fileValue: Decimal, computed: Decimal) -> Decimal? {
        let diff = abs(fileValue - computed)
        let limit = max(Decimal(string: "0.05")!, abs(fileValue) * Decimal(string: "0.001")!)
        return diff > limit ? diff : nil
    }

    static func headerKey(_ raw: String) -> String {
        raw.lowercased().replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

// MARK: - Parser

private enum Field: CaseIterable {
    case accountId, accountName, symbol, name, quantity, price, value, costBasis, date

    var label: String {
        switch self {
        case .accountId: return "Account"
        case .accountName: return "Account name"
        case .symbol: return "Symbol"
        case .name: return "Name"
        case .quantity: return "Quantity"
        case .price: return "Price"
        case .value: return "Value"
        case .costBasis: return "Cost basis"
        case .date: return "Date"
        }
    }
}

private struct Layout {
    /// Accepted header names per field, in priority order (already `headerKey`-normalized).
    let synonyms: [Field: [String]]
    let required: (Set<Field>) -> Bool
    let requiredDescription: String

    static func of(_ preset: PositionsPreset) -> Layout {
        switch preset {
        case .fidelity:
            return Layout(synonyms: [
                .accountId: ["account number"], .accountName: ["account name"], .symbol: ["symbol"],
                .name: ["description"], .quantity: ["quantity"], .price: ["last price"],
                .value: ["current value"], .costBasis: ["cost basis total"],
            ], required: { $0.isSuperset(of: [.accountId, .symbol, .value]) },
            requiredDescription: "Account Number, Symbol and Current Value")
        case .schwab:
            return Layout(synonyms: [
                .symbol: ["symbol"], .name: ["description"], .quantity: ["quantity", "qty (quantity)"],
                .price: ["price"], .value: ["market value", "mkt val (market value)"], .costBasis: ["cost basis"],
            ], required: { $0.isSuperset(of: [.symbol, .value]) },
            requiredDescription: "Symbol and Market Value")
        case .vanguard:
            return Layout(synonyms: [
                .accountId: ["account number"], .name: ["investment name"], .symbol: ["symbol"],
                .quantity: ["shares"], .price: ["share price"], .value: ["total value"],
            ], required: { $0.isSuperset(of: [.accountId, .value]) && ($0.contains(.symbol) || $0.contains(.name)) },
            requiredDescription: "Account Number, Total Value and Symbol or Investment Name")
        case .generic, .wellsFargo, .chase, .ofx:
            // `.ofx` never reaches the CSV parser (`PositionsOFX`); the generic rules keep it total.
            return Layout(synonyms: [
                .symbol: ["symbol", "ticker", "asset", "fund symbol", "code"],
                .name: ["name", "description", "security", "security name", "investment", "investment name",
                        "fund", "fund name", "holding"],
                .quantity: ["quantity", "shares", "units", "qty", "share balance", "shares held"],
                .price: ["price", "last price", "share price", "unit price", "closing price", "price per share", "nav"],
                .value: ["value", "market value", "current value", "total value", "balance", "ending balance", "amount"],
                .costBasis: ["cost basis", "cost basis total", "total cost", "cost"],
                .accountId: ["account number", "account", "plan", "account name", "plan name"],
                .accountName: ["account name", "plan name", "account", "plan"],
                .date: ["date", "as of", "as of date"],
            ], required: { cols in
                (cols.contains(.symbol) || cols.contains(.name))
                    && (cols.contains(.value) || (cols.contains(.quantity) && cols.contains(.price)))
            }, requiredDescription: "a symbol or name column and a value column (or quantity and price)")
        }
    }

    /// Column index per field for `header`, nil when the row isn't this layout's header.
    func columns(_ header: [String]) -> [Field: (index: Int, header: String)]? {
        let keys = header.map(PositionsCSV.headerKey)
        var result: [Field: (Int, String)] = [:]
        for field in Field.allCases {
            guard let names = synonyms[field] else { continue }
            for name in names {
                if let i = keys.firstIndex(of: name) {
                    result[field] = (i, header[i].trimmingCharacters(in: .whitespacesAndNewlines))
                    break
                }
            }
        }
        return required(Set(result.keys)) ? result : nil
    }
}

private struct Parser {
    let preset: PositionsPreset
    let records: [CSVCodec.Record]
    let calendar: Calendar
    let layout: Layout

    var accounts: [PositionsFileAccount] = []
    var accountIndex: [String: Int] = [:]
    var looseTotals: [Decimal] = []
    var skipped: [SkippedRow] = []
    var emptyRows = 0
    var asOf: Date?
    var dateWarning: PositionsWarning?

    init(preset: PositionsPreset, records: [CSVCodec.Record], calendar: Calendar) {
        self.preset = preset
        self.records = records
        self.calendar = calendar
        layout = Layout.of(preset)
    }

    static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func isBlank(_ r: CSVCodec.Record) -> Bool { r.fields.allSatisfy { trimmed($0).isEmpty } }

    /// Only the first cell is filled, with a long text that isn't a number: a disclaimer paragraph.
    static func isProse(_ r: CSVCodec.Record) -> Bool {
        guard let first = r.fields.first.map(trimmed), first.count >= 40, nonEmptyCount(r) == 1 else { return false }
        if case .invalid = DecimalText.cell(first) { return true }
        return false
    }

    static func nonEmptyCount(_ r: CSVCodec.Record) -> Int { r.fields.filter { !trimmed($0).isEmpty }.count }

    /// The row as one line of text (a title line split at its commas comes back whole).
    static func joined(_ r: CSVCodec.Record) -> String {
        var cells = r.fields.map(trimmed)
        while cells.last?.isEmpty == true { cells.removeLast() }
        return cells.joined(separator: ", ")
    }

    mutating func run() -> PositionsFile {
        // 1. First header within the first 50 lines; what's before it is preamble.
        var i = 0
        var found: (index: Int, columns: [Field: (index: Int, header: String)])?
        while i < records.count, records[i].line <= PositionsCSV.headerSearchLines {
            if let cols = layout.columns(records[i].fields) { found = (i, cols); break }
            i += 1
        }
        guard let first = found else {
            let message = preset.usesGenericRules
                ? "No positions found in this file. The header row needs \(layout.requiredDescription)."
                : "No positions found in this file for the \(preset.displayName) format. Try Other."
            var file = PositionsCSV.refused(preset, message)
            file.skipped = [SkippedRow(row: 1, reason: "No header row with \(layout.requiredDescription) in the first \(PositionsCSV.headerSearchLines) lines")]
            return file
        }
        // One line per column: Generic's account id and name can be the same column ("Plan_Name").
        let mapping = Field.allCases.compactMap { f -> PositionsColumnMatch? in
            if f == .accountName, let id = first.columns[.accountId], first.columns[.accountName]?.index == id.index { return nil }
            return first.columns[f].map { PositionsColumnMatch(field: f.label, header: $0.header) }
        }

        var block = (start: first.index, columns: first.columns, preamble: Array(records[0..<first.index]))
        var blockNumber = 0
        while true {
            blockNumber += 1
            let blockAccount = startBlock(number: blockNumber, preamble: block.preamble, columns: block.columns)
            var j = block.start + 1
            while j < records.count {
                let r = records[j]
                if Self.isBlank(r) { break }
                // A lone prose cell (a disclaimer without a blank line before it) ends the block too.
                if Self.isProse(r), !isTotalOrPending(r, block.columns) { break }
                handle(r, columns: block.columns, blockAccount: blockAccount)
                j += 1
            }
            guard let next = nextBlock(after: j) else { break }
            block = next
        }

        findContentDate()
        return finish(mapping: mapping)
    }

    /// After a block: blank lines, then (Schwab) title lines, then a header of the same layout starts
    /// another block. Anything else — another header shape, prose, more data — ends the file.
    func nextBlock(after end: Int) -> (start: Int, columns: [Field: (index: Int, header: String)], preamble: [CSVCodec.Record])? {
        var j = end
        var preamble: [CSVCodec.Record] = []
        var seen = 0
        while j < records.count, seen < 6 {
            let r = records[j]
            j += 1
            if Self.isBlank(r) { continue }
            seen += 1
            if let cols = layout.columns(r.fields) { return (j - 1, cols, preamble) }
            guard preset == .schwab, Self.nonEmptyCount(r) <= 1 || Self.schwabTitle(Self.joined(r)) != nil
                    || Self.joined(r).lowercased().hasPrefix("positions for") else { return nil }
            preamble.append(r)
        }
        return nil
    }

    /// The account rows of a block go to when the file has no account column (Schwab title, or
    /// one account for the whole file). Nil when rows carry their own account id.
    mutating func startBlock(number: Int, preamble: [CSVCodec.Record],
                             columns: [Field: (index: Int, header: String)]) -> String? {
        if preset == .schwab {
            for r in preamble {
                let text = Self.joined(r)
                if asOf == nil, let d = Self.slashDate(in: text, calendar: calendar) { asOf = d }
            }
            if let title = preamble.reversed().lazy.compactMap({ Self.schwabTitle(Self.joined($0)) }).first {
                return account(id: title.id, name: title.name, fallbackKey: "#\(number)")
            }
            return account(id: "", name: "", fallbackKey: "#\(number)")
        }
        if columns[.accountId] == nil { return account(id: "", name: "", fallbackKey: "#\(number)") }
        return nil
    }

    /// Index key of the account, creating it on first use.
    /// Generic only: an account cell from any header but "Account Number" is a name unless it looks
    /// like an account number (has a digit, no spaces: "A1", "X1234").
    static func idIsName(_ cell: String, header: String, preset: PositionsPreset) -> Bool {
        guard preset.usesGenericRules, PositionsCSV.headerKey(header) != "account number" else { return false }
        return !(cell.contains { $0.isNumber } && !cell.contains { $0.isWhitespace })
    }

    mutating func account(id: String, name: String, fallbackKey: String, idIsName: Bool = false) -> String {
        let key = id.isEmpty ? fallbackKey : id
        if let i = accountIndex[key] {
            if accounts[i].fileAccountName.isEmpty, !name.isEmpty { accounts[i].fileAccountName = name }
            return key
        }
        var displayName = name
        if preset == .vanguard, displayName.isEmpty, !id.isEmpty { displayName = "Vanguard …" + String(id.suffix(4)) }
        accountIndex[key] = accounts.count
        if idIsName, displayName.isEmpty { displayName = id }
        accounts.append(PositionsFileAccount(id: key, fileAccountId: id, fileAccountName: displayName, rows: [],
                                             fileTotal: nil, warningItems: [], idIsName: idIsName))
        return key
    }

    /// `Individual ...123` / `Positions for account Individual ...123 as of …` → (id "123", name "Individual").
    static func schwabTitle(_ text: String) -> (id: String, name: String)? {
        let normalized = text.replacingOccurrences(of: "…", with: "...")
        guard let dots = normalized.range(of: "...") else { return nil }
        let digits = normalized[dots.upperBound...].prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        var name = trimmed(String(normalized[..<dots.lowerBound]))
        if name.lowercased().hasPrefix("positions for account") {
            name = trimmed(String(name.dropFirst("positions for account".count)))
        }
        return (String(digits), name)
    }

    /// First `M/d/yyyy` token in a line.
    static func slashDate(in text: String, calendar: Calendar) -> Date? {
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
            let parts = token.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[2].count == 4 else { continue }
            if let d = TextParsing.usSlashDay(String(token), calendar: calendar) { return d }
        }
        return nil
    }

    static func text(_ s: String) -> String { s == "--" || s == "-" ? "" : s }

    func cell(_ field: Field, _ r: CSVCodec.Record, _ columns: [Field: (index: Int, header: String)]) -> String {
        guard let c = columns[field], c.index < r.fields.count else { return "" }
        return Self.trimmed(r.fields[c.index])
    }

    static let totalLabels: Set<String> = ["account total", "total", "totals", "grand total"]
    static let pendingLabels: Set<String> = ["pending activity", "pending"]

    func isTotalOrPending(_ r: CSVCodec.Record, _ columns: [Field: (index: Int, header: String)]) -> Bool {
        let labels = [cell(.symbol, r, columns), cell(.name, r, columns), r.fields.map(Self.trimmed).first { !$0.isEmpty } ?? ""]
            .map { $0.lowercased() }
        return labels.contains { Self.totalLabels.contains($0) || Self.pendingLabels.contains($0) }
    }

    mutating func handle(_ r: CSVCodec.Record, columns: [Field: (index: Int, header: String)], blockAccount: String?) {
        // Text cells use `--` for "nothing" too.
        let rawSymbol = Self.text(cell(.symbol, r, columns))
        let name = Self.text(cell(.name, r, columns))
        let firstCell = r.fields.map(Self.trimmed).first { !$0.isEmpty } ?? ""
        let accountIdCell = cell(.accountId, r, columns)
        let valueHeader = columns[.value]?.header ?? "Value"

        // 1. Total rows: the file's total, not a holding.
        if [firstCell, rawSymbol, name].contains(where: { Self.totalLabels.contains($0.lowercased()) }) {
            switch DecimalText.cell(cell(.value, r, columns)) {
            case let .number(text):
                guard let v = DecimalText.decimal(text) else { return }
                let total = Valuation.normalize(v)
                let key: String? = !accountIdCell.isEmpty ? accountIdCell : blockAccount
                if let key, let i = accountIndex[key] {
                    if accounts[i].fileTotal == nil { accounts[i].fileTotal = total }
                } else {
                    looseTotals.append(total)
                }
            case .none: break
            case let .invalid(reason): skipped.append(SkippedRow(row: r.line, reason: "\(valueHeader): \(reason)"))
            }
            return
        }

        // Which account the row belongs to.
        let key: String
        if let blockAccount {
            key = blockAccount
        } else {
            guard !accountIdCell.isEmpty else {
                skipped.append(SkippedRow(row: r.line, reason: "No account number"))
                return
            }
            key = account(id: accountIdCell, name: cell(.accountName, r, columns), fallbackKey: accountIdCell,
                          idIsName: Self.idIsName(accountIdCell, header: columns[.accountId]?.header ?? "", preset: preset))
        }

        if preset.usesGenericRules, asOf == nil, dateWarning == nil, columns[.date] != nil {
            let text = cell(.date, r, columns)
            if !text.isEmpty {
                if let d = TextParsing.isoDay(text, calendar: calendar) ?? TextParsing.usSlashDay(text, calendar: calendar) {
                    asOf = d
                } else {
                    dateWarning = .unreadableDate(text: text, line: r.line)
                }
            }
        }

        // 2.–4. Kind.
        let starred = rawSymbol.hasSuffix("**")
        var symbol = rawSymbol
        while symbol.hasSuffix("*") { symbol.removeLast() }
        symbol = Self.trimmed(symbol)
        var kind: HoldingKind
        if Self.pendingLabels.contains(rawSymbol.lowercased()) || Self.pendingLabels.contains(name.lowercased()) {
            kind = .pending
        } else if starred || isCash(symbol: symbol, name: name) {
            kind = .cash
        } else {
            kind = .security
        }

        // Numbers.
        func number(_ field: Field) throws -> String? {
            switch DecimalText.cell(cell(field, r, columns)) {
            case .none: return nil
            case let .number(text): return text
            case let .invalid(reason): throw ReasonError(reason: "\(columns[field]?.header ?? field.label): \(reason)")
            }
        }
        var quantity: String?, price: String?, cost: String?
        let fileValue: String?
        do {
            fileValue = try number(.value)
            if kind != .pending {
                quantity = try number(.quantity)
                price = try number(.price)
                cost = try number(.costBasis)
            }
        } catch {
            skipped.append(SkippedRow(row: r.line, reason: (error as? ReasonError)?.reason ?? "Invalid number"))
            return
        }
        // Description words ("… CASH …", "Sweep") only make a row cash when it has no shares × price
        // (or a $1 price, like a money market): "PACER US CASH COWS 100 ETF" at $55 is a security.
        if kind == .security, isCashDescription(name) {
            let p = price.flatMap(DecimalText.decimal)
            if quantity == nil || p == nil || p == 1 { kind = .cash }
        }

        if kind == .security, symbol.isEmpty, name.isEmpty {
            skipped.append(SkippedRow(row: r.line, reason: "No symbol or name"))
            return
        }
        var computed: Decimal?
        if let q = quantity.flatMap(DecimalText.decimal), let p = price.flatMap(DecimalText.decimal) {
            let product = q * p
            if !product.isNaN { computed = Valuation.normalize(product) }
        }
        let fileDecimal = fileValue.flatMap(DecimalText.decimal).map(Valuation.normalize)
        guard let value = fileDecimal ?? computed, !value.isNaN else {
            skipped.append(SkippedRow(row: r.line, reason: kind == .security ? "No value or quantity and price" : "No value"))
            return
        }
        let quantityValue = quantity.flatMap(DecimalText.decimal)
        if value == 0, quantityValue == nil || quantityValue == 0 {
            emptyRows += 1
            return
        }

        guard let index = accountIndex[key] else { return }
        if let fileDecimal, let computed {
            if let diff = PositionsCSV.mismatch(fileValue: fileDecimal, computed: computed) {
                let who = accounts[index].maskedId.isEmpty ? accounts[index].fileAccountName : accounts[index].maskedId
                let label = symbol.isEmpty ? name : symbol
                accounts[index].warningItems.append(.priceMismatch(account: who, holding: label, difference: diff))
            }
        }
        accounts[index].rows.append(PositionRow(line: r.line, symbol: symbol, name: name, quantityText: quantity ?? "",
                                                priceText: price ?? "", value: value, costBasisText: cost ?? "",
                                                kind: kind))
    }

    /// Certain cash: a known cash symbol or Schwab's "Cash & Cash Investments" row.
    func isCash(symbol: String, name: String) -> Bool {
        if PositionsCSV.cashSymbols.contains(symbol.uppercased()) { return true }
        return symbol.lowercased() == "cash & cash investments" || name.lowercased() == "cash & cash investments"
    }

    /// Words of a cash description; used only for rows without a real share price (see `handle`).
    func isCashDescription(_ name: String) -> Bool {
        let n = name.lowercased()
        if ["held in money market", "core position", "sweep", "settlement fund"].contains(where: n.contains) { return true }
        if preset == .vanguard, n.contains("money market") { return true }
        let words = Set(n.split(whereSeparator: { !$0.isLetter }).map(String.init))
        return words.contains("cash")
    }

    mutating func findContentDate() {
        guard preset == .fidelity, asOf == nil else { return }
        for r in records {
            let text = Self.joined(r)
            guard let range = text.range(of: "date downloaded", options: .caseInsensitive) else { continue }
            for token in text[range.upperBound...].split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
                let t = String(token)
                if let d = PositionsCSV.monDayYear(t, calendar: calendar) ?? TextParsing.usSlashDay(t, calendar: calendar) {
                    asOf = d
                    return
                }
            }
        }
    }

    mutating func finish(mapping: [PositionsColumnMatch]) -> PositionsFile {
        var used = accounts.filter { !$0.rows.isEmpty }
        if used.count == 1, used[0].fileTotal == nil, let loose = looseTotals.first { used[0].fileTotal = loose }
        var warnings: [PositionsWarning] = []
        if let dateWarning { warnings.append(dateWarning) }
        for i in used.indices {
            let total = used[i].total
            if let fileTotal = used[i].fileTotal, !total.isNaN,
               abs(total - fileTotal) > Decimal(string: "0.01")! * Decimal(used[i].rows.count) {
                let who = used[i].maskedId.isEmpty ? used[i].fileAccountName : used[i].maskedId
                used[i].warningItems.append(.totalMismatch(account: who, rows: total, fileTotal: fileTotal))
            }
            warnings += used[i].warningItems
        }
        var failure: String?
        if used.isEmpty {
            failure = preset.usesGenericRules
                ? "No positions found in this file."
                : "No positions found in this file for the \(preset.displayName) format. Try Other."
        }
        return PositionsFile(preset: preset, accounts: used, asOfDate: asOf, asOfDateSource: asOf == nil ? .none : .content,
                             skipped: skipped, warningItems: warnings, columnMapping: mapping, emptyRowCount: emptyRows,
                             failure: failure)
    }
}

private struct ReasonError: Error { var reason: String }

// MARK: - Detection (import I1a, IMP-37)

extension PositionsCSV {
    /// Is `text` a positions file, and from which brokerage? A positions file has, within the first
    /// 50 lines, a header the generic layout reads that names a security column (symbol / ticker) or a
    /// quantity column (shares / units). The brokerage is known only when exactly one of the fixed
    /// layouts (Fidelity, Schwab, Vanguard) reads it; else nil ("Which brokerage?", today's dialog —
    /// Wells Fargo and Chase use the generic rules under their own ids). Never throws.
    static func detect(text: String) -> (preset: PositionsPreset?, line: Int)? {
        let records = CSVCodec.records(String(text.prefix(256 * 1024)))
        let generic = Layout.of(.generic)
        let specific: [PositionsPreset] = [.fidelity, .schwab, .vanguard]
        for record in records where record.line <= headerSearchLines {
            guard let columns = generic.columns(record.fields),
                  columns[.symbol] != nil || columns[.quantity] != nil else { continue }
            let matches = specific.filter { Layout.of($0).columns(record.fields) != nil }
            return (matches.count == 1 ? matches[0] : nil, record.line)
        }
        return nil
    }
}
