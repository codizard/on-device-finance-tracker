import Foundation

// Import I2 "Any file" (docs/requirements/IMPORT.md IMP-33, -34, -9, -46): the user tells the app
// which column is which; the confirmed mapping is remembered per header signature (UserDefaults
// `importLayouts`) and the account a single-account file goes into per source key
// (`importAccountMap`). Both JSON shapes are pinned (`WireFormatGoldenTests`, IMP-GR-7); a stored
// value this build can't read is ignored and never rewritten on read. Pure.

/// A field the mapping screen asks for (raw values are stored in `importLayouts`: pinned).
public enum ImportField: String, Codable, Hashable, Sendable, CaseIterable {
    case date, amount, moneyOut, moneyIn, description, category, account, notes, tags, balance, status

    public var label: String {
        switch self {
        case .date: return "Date"
        case .amount: return "Amount"
        case .moneyOut: return "Money out"
        case .moneyIn: return "Money in"
        case .description: return "Description"
        case .category: return "Category"
        case .account: return "Account"
        case .notes: return "Notes"
        case .tags: return "Tags"
        case .balance: return "Balance"
        case .status: return "Status (pending rows are left out)"
        }
    }

    /// Header names that suggest the field (PositionsCSV §14.6.5 style), folded by `ImportTable.key`.
    /// A suggestion is a GUESS: the screen marks it, and rows stay flagged for review until the user
    /// picks the column themselves (IMP-29).
    public var synonyms: [String] {
        switch self {
        case .date: return ["date", "transactiondate", "transdate", "trans.date", "posteddate", "postingdate", "postdate",
                            "bookingdate", "valuedate", "datum", "fecha", "rundate"]
        case .amount: return ["amount", "amt", "transactionamount", "value", "betrag", "montant", "importe", "amount($)"]
        case .moneyOut: return ["debit", "debits", "withdrawal", "withdrawals", "moneyout", "outflow", "paidout", "spent",
                                "debitamount", "charges", "charge"]
        case .moneyIn: return ["credit", "credits", "deposit", "deposits", "moneyin", "inflow", "paidin", "received",
                               "creditamount", "payments"]
        case .description: return ["description", "payee", "merchant", "name", "details", "memo", "narrative",
                                   "transactiondescription", "originaldescription", "beschreibung", "libelle", "concepto"]
        case .category: return ["category", "categories"]
        case .account: return ["account", "accountname", "accountnumber", "card", "cardno.", "cardnumber"]
        case .notes: return ["notes", "note", "comment", "comments", "memo", "reference"]
        case .tags: return ["tags", "tag", "labels", "label"]
        case .balance: return ["balance", "runningbalance", "runningbal.", "availablebalance", "ledgerbalance"]
        case .status: return ["status", "transactionstatus", "state", "pending"]
        }
    }
}

/// How a single amount column is signed (IMP-33's one sign control). Never prefilled: the user
/// chooses it with the file's own example rows in front of them.
public enum ImportPurchaseSign: String, Codable, Hashable, Sendable {
    /// `-4.50` is a purchase.
    case negative
    /// `4.50` is a purchase (Amex, Discover style).
    case positive
}

/// What a mapped file holds.
public enum ImportLayoutKind: String, Codable, Hashable, Sendable {
    case transactions
    /// IMP-46 (a): a date column, one column per account (header = account name).
    case valuesByAccount
    /// IMP-46 (b): one row per account, one column per date (header = a date).
    case valuesByDate
}

/// A column mapping (IMP-33, IMP-46), as confirmed by the user. Stored in `importLayouts` (pinned JSON).
public struct ImportLayout: Codable, Hashable, Sendable {
    /// `ImportLayout.signature(of:)` of the header it was made for.
    public var signature: String
    public var kind: ImportLayoutKind
    /// Seconds since 2001 when it was confirmed by an import (the preview says "your layout from Oct 16").
    public var savedAt: Double
    /// Field raw value → column index (transactions).
    public var columns: [String: Int]
    /// Single amount column only.
    public var purchases: ImportPurchaseSign?
    /// nil = the dates don't need an order (ISO, month names).
    public var dateOrder: ImportDateOrder?
    public var decimalMark: ImportDecimalMark
    /// A month-only date column ("Jan 2026"): the day the user chose. nil = not a month column.
    public var monthDay: ImportMonthDay?
    /// Fields still as the app guessed them from the header (rows flagged for review, IMP-29).
    public var guessed: [String]
    /// Values sheets: the date column (by account) or the account-name column (by date).
    public var labelColumn: Int?
    /// Values sheets: account names (column headers or row labels) the user switched off ("Total").
    public var skipped: [String]

    public init(signature: String, kind: ImportLayoutKind, savedAt: Date = Date(timeIntervalSinceReferenceDate: 0),
                columns: [String: Int] = [:], purchases: ImportPurchaseSign? = nil, dateOrder: ImportDateOrder? = nil,
                decimalMark: ImportDecimalMark = .point, guessed: [String] = [], labelColumn: Int? = nil, skipped: [String] = []) {
        self.signature = signature
        self.kind = kind
        self.savedAt = savedAt.timeIntervalSinceReferenceDate
        self.columns = columns
        self.purchases = purchases
        self.dateOrder = dateOrder
        self.decimalMark = decimalMark
        self.guessed = guessed.sorted()
        self.labelColumn = labelColumn
        self.skipped = skipped
        monthDay = nil
    }

    public var savedDate: Date { Date(timeIntervalSinceReferenceDate: savedAt) }

    public func column(_ field: ImportField) -> Int? { columns[field.rawValue] }

    public var hasGuesses: Bool { !guessed.isEmpty }

    /// Several accounts in the file (an Account column), else a single-account file ("Which account?").
    public var isMultiAccount: Bool { column(.account) != nil }

    /// Date, Amount (or Money out / Money in) and Description are mapped; one amount column has its sign.
    public var isComplete: Bool {
        switch kind {
        case .transactions:
            guard column(.date) != nil, column(.description) != nil else { return false }
            if column(.amount) != nil { return purchases != nil }
            return column(.moneyOut) != nil || column(.moneyIn) != nil
        case .valuesByAccount, .valuesByDate:
            return labelColumn != nil
        }
    }

    // MARK: Signature (IMP-34)

    /// Normalised header names + delimiter: `,|date|description|amount`. A values sheet laid out by
    /// date ignores its date headers (`by-date|,|account`): next month's extra column is the same sheet.
    public static func signature(of table: ImportTable, kind: ImportLayoutKind = .transactions,
                                 calendar: Calendar = Calendar(identifier: .gregorian), now: Date = Date()) -> String {
        let delimiter = table.delimiter == "\t" ? "tab" : String(table.delimiter)
        guard let header = table.rows.first?.fields else { return delimiter }
        if kind == .valuesByDate {
            let names = header.filter { ImportDates.monthOnly($0) == nil
                && ImportParser.day($0, calendar: calendar, now: now, order: .monthFirst) == nil
                && ImportParser.day($0, calendar: calendar, now: now, order: .dayFirst) == nil }
            return "by-date|" + delimiter + "|" + names.map(ImportTable.key).joined(separator: "|")
        }
        return delimiter + "|" + header.map(ImportTable.key).joined(separator: "|")
    }

    /// A short, stable id of a signature (FNV-1a 64, hex) — used in source keys. Same on every platform and run.
    public static func shortId(_ signature: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in signature.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16).leftPadded(to: 16)
    }

    // MARK: Suggestions (IMP-33, IMP-46)

    /// The mapping screen's starting point: each field the header names by a synonym (first column
    /// wins, a column used once) — every one marked as a guess. Sign: never. Date order: only from the
    /// column's own evidence. Decimal mark: from the amount cells.
    public static func suggest(for table: ImportTable, calendar: Calendar, now: Date) -> ImportLayout {
        let keys = table.headerKeys
        var used = Set<Int>()
        var columns: [String: Int] = [:]
        // Money out / in before Amount (a "Debit" column is never the single amount); Description before
        // Category (Chase's "Type" stays a category guess only when nothing better).
        for field in [ImportField.date, .moneyOut, .moneyIn, .amount, .description, .account, .balance, .status, .notes,
                      .tags, .category] {
            for synonym in field.synonyms {
                if let i = keys.firstIndex(where: { $0 == synonym }), !used.contains(i) {
                    columns[field.rawValue] = i
                    used.insert(i)
                    break
                }
            }
        }
        // A lone "Debit" or "Credit" column next to an Amount column is not a second amount.
        if columns[ImportField.amount.rawValue] != nil, (columns[ImportField.moneyOut.rawValue] == nil) != (columns[ImportField.moneyIn.rawValue] == nil) {
            columns[ImportField.moneyOut.rawValue] = nil
            columns[ImportField.moneyIn.rawValue] = nil
        }
        if columns[ImportField.moneyOut.rawValue] != nil, columns[ImportField.moneyIn.rawValue] != nil {
            columns[ImportField.amount.rawValue] = nil
        }
        var layout = ImportLayout(signature: signature(of: table), kind: .transactions, columns: columns,
                                  guessed: Array(columns.keys))
        layout.dateOrder = decidedOrder(table, layout: layout)
        layout.decimalMark = decidedMark(table, layout: layout)
        return layout
    }

    /// The date order the date column itself proves (nil = ask or not needed).
    public static func decidedOrder(_ table: ImportTable, layout: ImportLayout) -> ImportDateOrder? {
        if case let .decided(order) = dateDecision(table, layout: layout) { return order }
        return nil
    }

    public static func dateDecision(_ table: ImportTable, layout: ImportLayout) -> ImportDateOrderDecision {
        if needsMonthDay(table, layout: layout) { return .notNeeded }
        switch layout.kind {
        case .transactions:
            guard let i = layout.column(.date) else { return .notNeeded }
            return ImportDates.decide(table.rows.dropFirst().map { $0.fields.indices.contains(i) ? $0.fields[i] : "" })
        case .valuesByAccount:
            guard let i = layout.labelColumn else { return .notNeeded }
            return ImportDates.decide(table.rows.dropFirst().map { $0.fields.indices.contains(i) ? $0.fields[i] : "" })
        case .valuesByDate:
            let header = table.rows.first?.fields ?? []
            return ImportDates.decide(header.enumerated().filter { $0.offset != layout.labelColumn }.map(\.element))
        }
    }

    /// The layout's date cells (the date column, or the header dates of a by-date sheet).
    public static func dateTexts(_ table: ImportTable, layout: ImportLayout) -> [String] {
        switch layout.kind {
        case .transactions:
            guard let i = layout.column(.date) else { return [] }
            return table.rows.dropFirst().map { $0.fields.indices.contains(i) ? $0.fields[i] : "" }
        case .valuesByAccount:
            guard let i = layout.labelColumn else { return [] }
            return table.rows.dropFirst().map { $0.fields.indices.contains(i) ? $0.fields[i] : "" }
        case .valuesByDate:
            let header = table.rows.first?.fields ?? []
            return header.enumerated().filter { $0.offset != layout.labelColumn }.map(\.element)
        }
    }

    /// The dates are months only: the user must choose first or last day (IMP-13, I2).
    public static func needsMonthDay(_ table: ImportTable, layout: ImportLayout) -> Bool {
        ImportDates.isMonthColumn(dateTexts(table, layout: layout))
    }

    /// The layout's number cells (amount columns, or a sheet's value cells).
    public static func numberTexts(_ table: ImportTable, layout: ImportLayout) -> [String] {
        var cells: [String] = []
        switch layout.kind {
        case .transactions:
            let indexes = [ImportField.amount, .moneyOut, .moneyIn, .balance].compactMap(layout.column)
            for row in table.rows.dropFirst() { for i in indexes where row.fields.indices.contains(i) { cells.append(row.fields[i]) } }
        case .valuesByAccount, .valuesByDate:
            for row in table.rows.dropFirst() {
                for (i, f) in row.fields.enumerated() where i != layout.labelColumn { cells.append(f) }
            }
        }
        return cells
    }

    /// IMP-5: the decimal mark the numbers prove, or a question (`;` file, every number ambiguous).
    public static func markDecision(_ table: ImportTable, layout: ImportLayout) -> ImportNumbers.MarkDecision {
        ImportNumbers.markDecision(numberTexts(table, layout: layout), delimiter: table.delimiter)
    }

    /// Header names that say nothing about one bank (IMP-34 review): a remembered layout of only these
    /// asks the sign again unless the source (last 4) matches too.
    public static let genericHeaderKeys: Set<String> = ["date", "description", "amount", "memo", "notes", "note", "category",
                                                        "balance", "payee", "name", "details", "type", "account"]

    public static func isGeneric(_ table: ImportTable) -> Bool {
        let keys = table.headerKeys.filter { !$0.isEmpty }
        return !keys.isEmpty && keys.allSatisfy(genericHeaderKeys.contains)
    }

    public static func decidedMark(_ table: ImportTable, layout: ImportLayout) -> ImportDecimalMark {
        var cells: [String] = []
        switch layout.kind {
        case .transactions:
            let indexes = [ImportField.amount, .moneyOut, .moneyIn, .balance].compactMap(layout.column)
            for row in table.rows.dropFirst() { for i in indexes where row.fields.indices.contains(i) { cells.append(row.fields[i]) } }
        case .valuesByAccount, .valuesByDate:
            for row in table.rows.dropFirst() {
                for (i, f) in row.fields.enumerated() where i != layout.labelColumn { cells.append(f) }
            }
        }
        return ImportNumbers.decideMark(cells)
    }
}

extension String {
    fileprivate func leftPadded(to n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}

// MARK: - Remembered layouts (`importLayouts`, IMP-34)

/// UserDefaults `importLayouts`: `{"layouts":[…],"version":1}`, at most 50 (oldest dropped).
public struct ImportLayoutStore: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public static let maxLayouts = 50

    public var version: Int
    public var layouts: [ImportLayout]

    public init(layouts: [ImportLayout] = []) {
        version = Self.currentVersion
        self.layouts = layouts
    }

    /// The layout confirmed for this header (a by-date values sheet also by its by-date signature).
    public func layout(for table: ImportTable, calendar: Calendar, now: Date) -> ImportLayout? {
        let plain = ImportLayout.signature(of: table)
        if let l = layouts.last(where: { $0.signature == plain }) { return l }
        let byDate = ImportLayout.signature(of: table, kind: .valuesByDate, calendar: calendar, now: now)
        return layouts.last(where: { $0.kind == .valuesByDate && $0.signature == byDate })
    }

    /// Adds or replaces the layout for its signature; keeps the newest 50.
    public func remembering(_ layout: ImportLayout) -> ImportLayoutStore {
        var copy = self
        copy.layouts.removeAll { $0.signature == layout.signature }
        copy.layouts.append(layout)
        copy.layouts.sort { $0.savedAt < $1.savedAt }
        if copy.layouts.count > Self.maxLayouts { copy.layouts.removeFirst(copy.layouts.count - Self.maxLayouts) }
        return copy
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    public static func read(_ data: Data?) -> ImportStoredRead<ImportLayoutStore> { StoredJSON.read(data, current: currentVersion) }
}

// MARK: - Remembered accounts (`importAccountMap`, IMP-9)

/// UserDefaults `importAccountMap`: `{"entries":{"<source key>":"<account id>"},"version":1}`. Source
/// keys hold a format or layout id and at most the last 4 characters of an account number (IMP-42).
public struct ImportAccountMap: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var entries: [String: UUID]

    public init(entries: [String: UUID] = [:]) {
        version = Self.currentVersion
        self.entries = entries
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    public static func read(_ data: Data?) -> ImportStoredRead<ImportAccountMap> { StoredJSON.read(data, current: currentVersion) }

    /// `<format or layout id>[:<last 4>]` (IMP-9): `layout-0123456789abcdef:1234`.
    public static func sourceKey(formatId: String, lastFour: String?) -> String {
        guard let lastFour, !lastFour.isEmpty else { return formatId }
        return "\(formatId):\(lastFour)"
    }

    /// The last 4 digits of an account number in a file name ("Chase1234_Activity_20261001.CSV" → 1234):
    /// a run of exactly four digits that isn't a year (1900–2099); nil when there is none or more than one.
    public static func lastFour(fileName: String) -> String? {
        let base = (fileName as NSString).deletingPathExtension
        var runs: [String] = []
        var current = ""
        for ch in base + " " {
            if ch.isASCII && ch.isNumber { current.append(ch); continue }
            if current.count == 4, let n = Int(current), !(1900...2099).contains(n) { runs.append(current) }
            current = ""
        }
        return runs.count == 1 ? runs[0] : nil
    }

    /// The account to preselect (IMP-9): the remembered one if it is still there and not archived; else
    /// the ONE non-archived account whose name contains the last 4; else none (never a guess).
    public static func preselect(sourceKey: String, lastFour: String?, map: ImportAccountMap?, accounts: [Account])
        -> (accountId: UUID, reason: Preselection)? {
        let active = accounts.filter { !$0.isArchived }
        if let id = map?.entries[sourceKey], active.contains(where: { $0.id == id }) { return (id, .remembered) }
        if let lastFour {
            let matches = active.filter { $0.name.contains(lastFour) }
            if matches.count == 1 { return (matches[0].id, .lastFour) }
        }
        return nil
    }

    /// "New account…"'s name for a single-account file: "Account …1234", else the file's name without
    /// its extension ("Pasted rows" stays). Editable; never used to pick an existing account.
    public static func defaultAccountName(fileName: String, lastFour: String?) -> String {
        // Words of the name without digit runs (dates, account numbers) and download words:
        // "Chase1234_Activity_20261001.CSV" → "Chase …1234".
        let base = (fileName as NSString).deletingPathExtension
        var words: [String] = []
        var current = ""
        var currentIsDigits = false
        func flush() {
            if !current.isEmpty && !currentIsDigits { words.append(current) }
            current = ""
        }
        for ch in base {
            if ch.isLetter || ch.isNumber {
                let digit = ch.isASCII && ch.isNumber
                if !current.isEmpty && digit != currentIsDigits { flush() }
                currentIsDigits = digit
                current.append(ch)
            } else {
                flush()
            }
        }
        flush()
        let noise: Set<String> = Set(["activity", "export", "exported", "transactions", "transaction", "statement", "stmt",
                                  "download", "history", "csv", "data", "report"]).union(ImportDates.monthNames.map { $0.lowercased() })
            .union(["jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"])
        let kept = words.filter { !noise.contains($0.lowercased()) }.joined(separator: " ")
        let name = kept.isEmpty ? (lastFour == nil ? (base.isEmpty ? "Imported account" : "Account") : "Account") : kept
        guard let lastFour else { return name }
        return "\(name) …\(lastFour)"
    }

    /// Its type from the file's and the account's name ("card", "visa", … → credit card; else other).
    public static func guessedType(forFileNamed fileName: String, accountName: String) -> AccountType {
        // "Credit union" is a bank, not a credit card (a wrong type would be a wrong suggestion).
        func clean(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "credit union", with: "")
        }
        let byFile = TransactionCSV.guessAccount(clean((fileName as NSString).deletingPathExtension)).type
        if byFile != .other && byFile != .investment { return byFile }
        let byName = TransactionCSV.guessAccount(clean(accountName)).type
        return byName == .investment ? .other : byName
    }

    public enum Preselection: Hashable, Sendable {
        /// "Last time this file went into …".
        case remembered
        /// "Its name has …1234".
        case lastFour
    }
}

/// What reading a stored remembered-choices value found (IMP-GR-7): readable, absent, unreadable
/// (damaged — replaced only at the user's next import) or from a newer build (never rewritten here).
public enum ImportStoredRead<Value: Hashable & Sendable>: Hashable, Sendable {
    case absent
    case readable(Value)
    case unreadable
    case newer

    public var value: Value? {
        if case let .readable(v) = self { return v }
        return nil
    }

    /// This build may write the key: nothing stored, ours, or damaged. A newer build's value is kept.
    public var mayReplace: Bool { self != .newer }
}

protocol VersionedJSON: Decodable {
    var version: Int { get }
}

extension ImportLayoutStore: VersionedJSON {}
extension ImportAccountMap: VersionedJSON {}

enum StoredJSON {
    private struct Versioned: Decodable { var version: Int }

    static func read<T: VersionedJSON & Hashable & Sendable>(_ data: Data?, current: Int) -> ImportStoredRead<T> {
        guard let data else { return .absent }
        if let v = try? JSONDecoder().decode(Versioned.self, from: data), v.version > current { return .newer }
        guard let value = try? JSONDecoder().decode(T.self, from: data), value.version == current else { return .unreadable }
        return .readable(value)
    }
}
