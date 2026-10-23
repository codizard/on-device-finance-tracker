import Foundation

/// How a file row says it moves money between the user's own accounts (IMP-20).
public enum TransferMarker: String, Hashable, Sendable {
    /// Mint / Monarch category "Transfer".
    case transfer
    /// Mint / Monarch category "Credit Card Payment".
    case cardPayment
    /// Monarch "Balance Adjustments": Monarch's own corrections — left out and counted (§12).
    case balanceAdjustment
}

/// One readable row of a transactions file, before it belongs to any account of the app.
public struct ImportedRow: Hashable, Sendable {
    /// Physical line in the file (header = its own line).
    public var line: Int
    /// Which file of a several-files import (IMP-45) the row comes from: its index in the import (0 for one file).
    public var file: Int = 0
    /// The day, at local noon (as the entry form stores dates).
    public var date: Date
    /// > 0. `type` gives the direction.
    public var amount: Decimal
    /// `.expense` / `.income`; `.transfer` only for this app's own format (it names both accounts).
    public var type: TransactionType
    public var description: String
    /// `Parent > Child` or one name; "" = none.
    public var categoryPath: String
    /// The file's account name, whitespace collapsed.
    public var accountName: String
    /// This app's format, transfers only: the money-in account.
    public var toAccountName: String
    public var notes: String
    public var tags: [String]
    public var marker: TransferMarker?
    /// An owner / card-member value when the file has such a column (IMP-8), else "".
    public var owner: String

    /// Income +, expense −; a transfer row counts from its own account's side (−).
    public var signedAmount: Decimal { type == .income ? amount : -amount }

    /// The row's identity in an import of one or several files (choices such as "Add anyway" use it).
    public var ref: Int { ImportRef.make(file: file, line: line) }
}

/// A row's identity across the files of one import: `file * 1,000,000 + line` (lines stay below the
/// 200,001 row limit, so refs never collide). For a single file the ref is the line.
public enum ImportRef {
    public static func make(file: Int, line: Int) -> Int { file * 1_000_000 + line }
}

/// One row of a Monarch balances file used for starting balances (IMP-38): the balance at the end of `date`.
public struct ImportBalanceRow: Hashable, Sendable {
    public var file: Int
    public var line: Int
    public var date: Date
    public var accountName: String
    /// Signed as the file writes it (liabilities negative).
    public var balance: Decimal

    public init(file: Int = 0, line: Int, date: Date, accountName: String, balance: Decimal) {
        self.file = file
        self.line = line
        self.date = date
        self.accountName = accountName
        self.balance = balance
    }
}

/// A row that can't be read, in the words of §6.3 ("Row 14: the date '31/13/2024' isn't a date.").
public struct ImportRowError: Error, Hashable, Sendable {
    public var line: Int
    /// Which file of the import (IMP-45).
    public var file: Int = 0
    /// Without the row prefix: "the date '31/13/2024' isn't a date".
    public var reason: String

    public var text: String { "Row \(line): \(reason)." }
}

public struct ImportParseResult: Hashable, Sendable {
    public var rows: [ImportedRow]
    public var errors: [ImportRowError]
    /// Required columns the header lacks (then `rows` is empty): "date", "amount", …
    public var missingColumns: [String]

    /// "This file needs the columns date and amount for the Monarch format."
    public func missingColumnsMessage(_ format: ImportFormat) -> String? {
        guard !missingColumns.isEmpty else { return nil }
        let list = missingColumns.count == 1 ? missingColumns[0]
            : missingColumns.dropLast().joined(separator: ", ") + " and " + missingColumns.last!
        return "This file doesn't have the column\(missingColumns.count == 1 ? "" : "s") \(list) that the "
            + "\(format.displayName) format needs. Choose another format, or check that it's the right file."
    }
}

/// IMP-12, -13, -16, -17, -20 for I1a's formats. Pure; never throws; every row either reads or has
/// a reason. Amounts are `Decimal` from the text (IMP-GR-11), never `Double`.
public enum ImportParser {
    public static func parse(_ table: ImportTable, format: ImportFormat, calendar: Calendar, now: Date,
                             file: Int = 0) -> ImportParseResult {
        guard let header = table.rows.first else { return ImportParseResult(rows: [], errors: [], missingColumns: []) }
        let columns = Columns(header.fields)
        let required: [(key: String, label: String)]
        switch format {
        case .native: required = [("date", "date"), ("type", "type"), ("amount", "amount"), ("account", "account")]
        case .monarch: required = [("date", "Date"), ("amount", "Amount"), ("account", "Account")]
        case .mint: required = [("date", "Date"), ("amount", "Amount"), ("transactiontype", "Transaction Type"),
                                ("accountname", "Account Name")]
        default: required = [("date", "date"), ("amount", "amount")]
        }
        let missing = required.filter { columns.index[$0.key] == nil }.map(\.label)
        if !missing.isEmpty { return ImportParseResult(rows: [], errors: [], missingColumns: missing) }

        let today = calendar.startOfDay(for: now)
        var rows: [ImportedRow] = []
        var errors: [ImportRowError] = []
        rows.reserveCapacity(table.rows.count)
        for record in table.rows.dropFirst() {
            let get = { (key: String) in columns.value(key, in: record.fields) }
            let raw = { (key: String) in columns.raw(key, in: record.fields) }
            switch row(get, raw: raw, line: record.line, format: format, calendar: calendar, now: now, today: today) {
            case var .success(r):
                r.file = file
                rows.append(r)
            case var .failure(e):
                e.file = file
                errors.append(e)
            }
        }
        return ImportParseResult(rows: rows, errors: errors, missingColumns: [])
    }

    private static func row(_ get: (String) -> String, raw: (String) -> String, line: Int, format: ImportFormat,
                            calendar: Calendar, now: Date, today: Date) -> Result<ImportedRow, ImportRowError> {
        func fail(_ reason: String) -> Result<ImportedRow, ImportRowError> { .failure(ImportRowError(line: line, reason: reason)) }

        let dateText = get("date")
        guard !dateText.isEmpty else { return fail("no date") }
        guard let date = day(dateText, calendar: calendar, now: now) else { return fail("the date '\(dateText)' isn't a date") }
        guard calendar.startOfDay(for: date) <= today else { return fail("the date \(dateText) is in the future") }

        let amountText = get("amount")
        guard !amountText.isEmpty else { return fail("no amount") }
        guard let parsed = amount(amountText) else { return fail("the amount '\(amountText)' isn't a number") }
        guard parsed != 0 else { return fail("the amount is 0") }

        var type: TransactionType
        var accountName: String
        var toAccountName = ""
        var description: String
        var tags: [String]
        let category = get("category")
        switch format {
        case .native:
            let typeText = get("type")
            guard let t = TransactionType(rawValue: typeText.lowercased()) else {
                return fail("the type '\(typeText)' isn't expense, income or transfer")
            }
            type = t
            accountName = MerchantSuggester.collapse(get("account"))
            description = get("merchant")
            tags = TransactionCSV.splitTags(get("tags"), separators: ";")
            if type == .transfer {
                toAccountName = MerchantSuggester.collapse(get("toaccount"))
                guard !toAccountName.isEmpty else { return fail("a transfer needs a to_account") }
                guard toAccountName.lowercased() != accountName.lowercased() else { return fail("a transfer to the same account") }
            }
        case .monarch:
            type = parsed < 0 ? .expense : .income
            accountName = MerchantSuggester.collapse(get("account"))
            description = get("merchant")
            if description.isEmpty { description = get("originalstatement") }
            tags = TransactionCSV.splitTags(get("tags"), separators: ",")
        case .mint:
            let typeText = get("transactiontype")
            switch typeText.lowercased() {
            case "debit": type = .expense
            case "credit": type = .income
            default: return fail("the transaction type '\(typeText)' isn't debit or credit")
            }
            accountName = MerchantSuggester.collapse(get("accountname"))
            description = get("description")
            if description.isEmpty { description = get("originaldescription") }
            tags = TransactionCSV.splitTags(get("labels"), separators: " ,;")
        default:
            return fail("this format can't be read")
        }
        guard !accountName.isEmpty else { return fail("no account") }

        var marker: TransferMarker?
        if format != .native {
            switch ImportTable.key(category) {
            case "transfer", "transfers": marker = .transfer
            case "creditcardpayment": marker = .cardPayment
            case "balanceadjustments", "balanceadjustment": marker = format == .monarch ? .balanceAdjustment : nil
            default: marker = nil
            }
        }
        return .success(ImportedRow(line: line, date: date, amount: abs(parsed), type: type,
                                    description: MerchantSuggester.collapse(description),
                                    categoryPath: type == .transfer || marker != nil ? "" : category,
                                    accountName: accountName, toAccountName: toAccountName,
                                    notes: note(raw("notes")), tags: tags, marker: marker,
                                    owner: MerchantSuggester.collapse(get("owner"))))
    }

    /// A note exactly as written; whitespace only = no note (as values notes, GR-14).
    static func note(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : raw
    }

    // MARK: - Balances (IMP-38)

    /// A Monarch balances file (`Date, Balance, Account`) read for the starting balances of accounts a
    /// transactions import creates. Negative balances are kept (liabilities); unreadable rows are listed.
    public static func balances(_ table: ImportTable, calendar: Calendar, now: Date, file: Int = 0)
        -> (rows: [ImportBalanceRow], errors: [ImportRowError]) {
        guard let header = table.rows.first else { return ([], []) }
        let columns = Columns(header.fields)
        guard columns.index["date"] != nil, columns.index["balance"] != nil, columns.index["account"] != nil else { return ([], []) }
        let today = calendar.startOfDay(for: now)
        var rows: [ImportBalanceRow] = []
        var errors: [ImportRowError] = []
        for record in table.rows.dropFirst() {
            let get = { (key: String) in columns.value(key, in: record.fields) }
            func fail(_ reason: String) { errors.append(ImportRowError(line: record.line, file: file, reason: reason)) }
            let dateText = get("date"), balanceText = get("balance")
            let account = MerchantSuggester.collapse(get("account"))
            guard let date = day(dateText, calendar: calendar, now: now) else { fail("the date '\(dateText)' isn't a date"); continue }
            guard calendar.startOfDay(for: date) <= today else { fail("the date \(dateText) is in the future"); continue }
            guard !account.isEmpty else { fail("no account"); continue }
            guard let balance = amount(balanceText) else { fail("the balance '\(balanceText)' isn't a number"); continue }
            rows.append(ImportBalanceRow(file: file, line: record.line, date: date, accountName: account, balance: balance))
        }
        return (rows, errors)
    }

    // MARK: - Amounts (IMP-12, IMP-GR-11)

    /// Exact amount from text: sign, `(x)`, trailing `-`, currency symbols (`$ € £ ¥`, `USD`) and
    /// grouping commas accepted. nil when it isn't a number. Never `Double`.
    public static func amount(_ raw: String) -> Decimal? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for code in ["USD", "US$", "EUR", "GBP"] where s.uppercased().hasPrefix(code) || s.uppercased().hasSuffix(code) {
            s = s.uppercased().replacingOccurrences(of: code, with: "")
        }
        s = s.replacingOccurrences(of: "€", with: "").replacingOccurrences(of: "£", with: "")
            .replacingOccurrences(of: "¥", with: "").replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        // Grouping commas only in thousands positions: "1,234.56" yes; "5,00" (a decimal comma, I2) no —
        // reading it as 500 would be a wrong number, which is worse than none.
        if s.contains(",") {
            let digits = s.filter { $0.isNumber || $0 == "," || $0 == "." }
            let whole = digits.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let groups = whole.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = groups.first, (1...3).contains(first.count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return nil
            }
        }
        return TextParsing.decimal(s)
    }

    // MARK: - Dates (IMP-13)

    /// `yyyy-MM-dd`, `yyyy/MM/dd`, `M/d/yyyy`, `M/d/yy` (two-digit years: ≤ now's year % 100 →
    /// 20xx, else 19xx), `d-MMM-yyyy`; at local noon. Month-first only in I1a (day-first is I2).
    public static func day(_ raw: String, calendar: Calendar, now: Date) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        // A time after the date ("2026-10-03 00:00:00", "10/03/2026 12:00 AM") is ignored.
        let datePart = s.split(separator: " ", maxSplits: 1).first.map(String.init) ?? s
        if let d = TextParsing.isoDay(datePart, calendar: calendar) { return d }
        let slash = datePart.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if slash.count == 3 {
            if slash[0].count == 4, let y = Int(slash[0]), let m = Int(slash[1]), let d = Int(slash[2]),
               slash[1].count <= 2, slash[2].count <= 2 {
                return TextParsing.date(year: y, month: m, day: d, calendar: calendar)
            }
            guard (1...2).contains(slash[0].count), (1...2).contains(slash[1].count),
                  let m = Int(slash[0]), let d = Int(slash[1]), var y = Int(slash[2]) else { return nil }
            if slash[2].count == 2 {
                let currentYear = calendar.component(.year, from: now)
                y += y <= currentYear % 100 ? (currentYear / 100) * 100 : (currentYear / 100 - 1) * 100
            } else if slash[2].count != 4 { return nil }
            return TextParsing.date(year: y, month: m, day: d, calendar: calendar)
        }
        let dash = datePart.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if dash.count == 3, (1...2).contains(dash[0].count), let d = Int(dash[0]),
           let m = PositionsCSV.monthNumber(dash[1]), dash[2].count == 4, let y = Int(dash[2]) {
            return TextParsing.date(year: y, month: m, day: d, calendar: calendar)
        }
        return nil
    }

    // MARK: - Columns

    struct Columns {
        var index: [String: Int] = [:]

        init(_ header: [String]) {
            for (i, raw) in header.enumerated() {
                let key = ImportTable.key(raw)
                if index[key] == nil { index[key] = i }
            }
        }

        /// The cell exactly as the file has it (notes keep their spaces and line breaks).
        func raw(_ key: String, in fields: [String]) -> String {
            guard let i = index[key], i < fields.count else { return "" }
            return fields[i]
        }

        func value(_ key: String, in fields: [String]) -> String {
            guard let i = index[key], i < fields.count else { return "" }
            return fields[i].trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
