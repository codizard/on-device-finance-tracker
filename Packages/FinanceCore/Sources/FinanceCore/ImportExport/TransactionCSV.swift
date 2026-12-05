import Foundation

public enum CSVPreset: String, Hashable, Sendable, CaseIterable {
    /// This app's own format: `date,type,amount,merchant,category,account,to_account,notes,tags`.
    case native
    /// Monarch export: `Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags`
    /// (signed amount, negative = expense; dates `yyyy-MM-dd`, tags comma-separated).
    case monarch
    /// Mint export: `Date,Description,Original Description,Amount,Transaction Type,Category,Account Name,Labels,Notes`
    /// (positive amount, type debit/credit, dates `M/d/yyyy`, labels space-separated).
    case mint
}

public struct SkippedRow: Hashable, Sendable {
    /// 1-based line in the file as a spreadsheet shows it (header = row 1, first data row = 2).
    public var row: Int
    public var reason: String

    public init(row: Int, reason: String) {
        self.row = row
        self.reason = reason
    }
}

public enum TransactionCSV {
    public static let header = ["date", "type", "amount", "merchant", "category", "account", "to_account", "notes", "tags"]

    /// Gregorian in the device time zone; pass the app's calendar to be explicit.
    public static var defaultCalendar: Calendar { Calendar(identifier: .gregorian) }

    // MARK: - Export

    /// Native-format CSV (RFC 4180, CRLF, header row). Rows follow the input order.
    /// Category is `Parent > Child` for children; tags are `;`-joined; amounts are positive.
    public static func export(transactions: [Transaction], accounts: [Account], categories: [Category],
                              calendar: Calendar = defaultCalendar) -> String {
        CSVCodec.encode(rows(transactions: transactions, accounts: accounts, categories: categories, calendar: calendar))
    }

    /// The export's rows as text, header first (the CSV and the workbook's Transactions sheet, XLSX1).
    public static func rows(transactions: [Transaction], accounts: [Account], categories: [Category],
                            calendar: Calendar = defaultCalendar) -> [[String]] {
        let accountNames = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func categoryPath(_ id: UUID?) -> String {
            guard let id, let c = byId[id] else { return "" }
            if let pid = c.parentId, let p = byId[pid] { return "\(p.name) > \(c.name)" }
            return c.name
        }
        var rows = [header]
        for t in transactions {
            rows.append([
                TextParsing.ymdString(t.date, calendar: calendar),
                t.type.rawValue,
                TextParsing.string(t.amount),
                t.merchant,
                t.type == .transfer ? "" : categoryPath(t.categoryId),
                accountNames[t.accountId] ?? "",
                t.toAccountId.flatMap { accountNames[$0] } ?? "",
                t.notes,
                t.tags.joined(separator: ";"),
            ])
        }
        return rows
    }

    static func splitTags(_ s: String, separators: String) -> [String] {
        let seps = Set(separators)
        var seen = Set<String>()
        return s.split(whereSeparator: { seps.contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func guessAccountType(_ name: String) -> AccountType { guessAccount(name).type }

    /// Type (and for investments / loans the kind) of an account an import creates, from its name.
    /// Only new accounts: an import never changes an existing one (PORT-GR-16, ACC-GR-13).
    /// Loans (A3, ACC-28) only from WHOLE words — "mortgage", "heloc", "loan(s)" — so "Loandepot" and
    /// "Home Depot Card" are not loans; "auto"/"car" → auto, "student" → student, else other. A loan
    /// word wins over a card issuer ("Discover Student Loans"). Property is never guessed (too vague).
    static func guessAccount(_ name: String) -> (type: AccountType, kind: InvestmentKind?, loanKind: LoanKind?) {
        let n = name.lowercased()
        let words = Set(n.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if words.contains("mortgage") { return (.loan, nil, .mortgage) }
        if words.contains("heloc") { return (.loan, nil, .heloc) }
        if words.contains("loan") || words.contains("loans") {
            if words.contains("auto") || words.contains("car") { return (.loan, nil, .auto) }
            if words.contains("student") { return (.loan, nil, .student) }
            if words.contains("personal") { return (.loan, nil, .personal) }
            return (.loan, nil, .other)
        }
        if ["credit", "card", "visa", "mastercard", "amex", "american express", "discover"].contains(where: n.contains) {
            return (.creditCard, nil, nil)
        }
        if n.contains("saving") { return (.savings, nil, nil) }
        if n.contains("checking") { return (.checking, nil, nil) }
        if n.contains("cash") || n.contains("wallet") { return (.cash, nil, nil) }
        // Whole words for the short new ones ("hsa", "roth", "529"), so "Marshall's" stays other.
        let kind: InvestmentKind?
        if ["401k", "401(k)", "403b", "403(b)"].contains(where: n.contains) { kind = .retirement401k }
        else if words.contains("roth") { kind = .rothIRA }
        else if words.contains("hsa") { kind = .hsa }
        else if words.contains("529") { kind = .plan529 }
        else if ["crypto", "coinbase", "bitcoin"].contains(where: n.contains) { kind = .crypto }
        else if n.contains("ira") { kind = .ira }
        else if n.contains("brokerage") { kind = .brokerage }
        else if n.contains("invest") { kind = nil; return (.investment, nil, nil) }
        else { return (.other, nil, nil) }
        return (.investment, kind, nil)
    }
}
