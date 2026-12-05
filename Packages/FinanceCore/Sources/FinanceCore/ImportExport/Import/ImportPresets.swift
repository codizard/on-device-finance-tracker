import Foundation

// Import I3 "Zero decisions" (docs/requirements/IMPORT.md §3, IMP-4, -12, -13, -14, -16, -17, -20):
// the household's banks and cards and four more money apps, recognised with no mapping. Every layout
// here is a "best known layout" (IMP-40): written from the sources in §3, not yet checked against a
// real file, so every row it imports goes to the review queue (IMP-29), and where the sign rule itself
// is unverified the preview shows the one-line sign check prefilled with the best known rule (IMP-12).
// Pure; never throws; amounts are `Decimal` from the text (IMP-GR-11).

/// How a preset tells money out from money in (IMP-12).
public enum ImportSignRule: Hashable, Sendable {
    /// One amount column; `purchases` says which sign is a purchase.
    case signed(ImportPurchaseSign)
    /// Two positive columns (Debit / Credit, Outflow / Inflow).
    case twoColumns
}

/// What the app knows about one preset (fixed, reviewed table).
public struct ImportPresetInfo: Hashable, Sendable {
    public var name: String
    /// A money app's export (accounts on every row; categories created, IMP-18 rule 4).
    public var migration: Bool
    public var multiAccount: Bool
    public var sign: ImportSignRule
    /// The sign rule itself is unverified (§3 "U"): the preview shows the one-line sign check (IMP-12).
    public var signUnverified: Bool
    /// A card's download: payments come in, purchases go out ("Which account?" → New account: credit card).
    public var isCard: Bool
    /// "New account…" name for a single-account file ("Chase card" → "Chase card …1234").
    public var accountName: String
    /// IMP-39, from §3's sources; never a link.
    public var howToGet: String
}

extension ImportFormat {
    // Ids are pinned (`WireFormatGoldenTests.testImportFormatIdsAreStable`): stored in the undo record
    // and in `importAccountMap` source keys (`chaseCard:1234`).
    public static let chaseCard = ImportFormat(id: "chaseCard")
    public static let chaseChecking = ImportFormat(id: "chaseChecking")
    public static let wellsFargo = ImportFormat(id: "wellsFargo")
    public static let amex = ImportFormat(id: "amex")
    public static let citi = ImportFormat(id: "citi")
    public static let bofaChecking = ImportFormat(id: "bofaChecking")
    public static let bofaCard = ImportFormat(id: "bofaCard")
    public static let capitalOne = ImportFormat(id: "capitalOne")
    public static let discover = ImportFormat(id: "discover")
    public static let ynab = ImportFormat(id: "ynab")
    public static let copilot = ImportFormat(id: "copilot")
    public static let rocketMoney = ImportFormat(id: "rocketMoney")
    public static let empower = ImportFormat(id: "empower")

    /// I3's presets, in the order the format list shows them (apps first: the move-in job).
    public static let presets: [ImportFormat] = [.ynab, .copilot, .rocketMoney, .empower, .chaseCard, .chaseChecking,
                                                 .wellsFargo, .amex, .citi, .bofaChecking, .bofaCard, .capitalOne, .discover]

    /// The preset's facts; nil for I1a's formats and a mapped layout.
    public var preset: ImportPresetInfo? { ImportPresets.info[id] }

    /// The rule the rows are read with: the user's answer, else the best known one.
    public var signRule: ImportSignRule? {
        guard let sign = preset?.sign else { return nil }
        if case .signed = sign, let purchases { return .signed(purchases) }
        return sign
    }

    /// The preview shows "Purchases are: negative / positive" for this format (IMP-12).
    public var showsSignCheck: Bool {
        guard let p = preset, p.signUnverified, case .signed = p.sign else { return false }
        return true
    }
}

public enum ImportPresets {
    static let info: [String: ImportPresetInfo] = {
        func bank(_ name: String, card: Bool, _ sign: ImportSignRule, unverified: Bool = false, account: String,
                  _ how: String) -> ImportPresetInfo {
            ImportPresetInfo(name: name, migration: false, multiAccount: false, sign: sign, signUnverified: unverified,
                             isCard: card, accountName: account, howToGet: how)
        }
        func app(_ name: String, _ sign: ImportSignRule, unverified: Bool, _ how: String) -> ImportPresetInfo {
            ImportPresetInfo(name: name, migration: true, multiAccount: true, sign: sign, signUnverified: unverified,
                             isCard: false, accountName: "", howToGet: how)
        }
        return [
            "chaseCard": bank("Chase credit card", card: true, .signed(.negative), account: "Chase card",
                              "Chase: on chase.com, the card → download account activity as CSV."),
            "chaseChecking": bank("Chase checking", card: false, .signed(.negative), account: "Chase checking",
                                  "Chase: on chase.com, the checking or savings account → download account activity as CSV."),
            "wellsFargo": bank("Wells Fargo", card: false, .signed(.negative), account: "Wells Fargo",
                               "Wells Fargo: on wellsfargo.com, Download Account Activity → comma delimited (CSV)."),
            "amex": bank("American Express", card: true, .signed(.positive), account: "Amex",
                         "American Express: on americanexpress.com, Statements & Activity → download as CSV."),
            "citi": bank("Citi", card: true, .twoColumns, account: "Citi card",
                         "Citi: on citi.com, the card's activity → Download → CSV."),
            "bofaChecking": bank("Bank of America checking", card: false, .signed(.negative), account: "Bank of America",
                                 "Bank of America: on bankofamerica.com, the account → Download → Microsoft Excel format (CSV)."),
            "bofaCard": bank("Bank of America credit card", card: true, .signed(.negative), account: "Bank of America card",
                             "Bank of America: on bankofamerica.com, the card → Download → Microsoft Excel format (CSV)."),
            "capitalOne": bank("Capital One card", card: true, .twoColumns, account: "Capital One card",
                               "Capital One: on capitalone.com, the card → View more transactions → Download Transactions (CSV)."),
            "discover": bank("Discover", card: true, .signed(.positive), unverified: true, account: "Discover card",
                             "Discover: on discover.com, Activity → Download → CSV."),
            "ynab": app("YNAB", .twoColumns, unverified: false,
                        "YNAB (web only): the plan name → Export Plan; import the transactions (register) file."),
            "copilot": app("Copilot", .signed(.positive), unverified: true,
                           "Copilot: Settings → Account → Export your transactions."),
            "rocketMoney": app("Rocket Money", .signed(.positive), unverified: true,
                               "Rocket Money: Transactions → CSV Download — the link comes by email; open it on a computer, "
                                   + "then AirDrop the file."),
            "empower": app("Empower", .signed(.negative), unverified: true,
                           "Empower: Transactions → choose the dates → download CSV (web: Overview → Transactions → CSV)."),
        ]
    }()

    // MARK: - Detection (IMP-4)

    /// Header signatures (folded keys, any order, extra columns allowed) and Wells Fargo's shape.
    static func detect(_ table: ImportTable, keys: Set<String>, fileName: String) -> [ImportCandidate] {
        func has(_ names: String...) -> Bool { names.allSatisfy { keys.contains($0) } }
        func any(_ names: String...) -> Bool { names.contains { keys.contains($0) } }
        func strong(_ format: ImportFormat, _ reason: String) -> ImportCandidate {
            ImportCandidate(kind: .transactions(format), strong: true, reason: reason)
        }
        var result: [ImportCandidate] = []
        if has("transactiondate", "postdate", "description", "type", "amount") {
            result.append(strong(.chaseCard, "Has the columns Transaction Date, Post Date, Description, Type and Amount"))
        }
        if has("details", "postingdate", "description", "amount", "type") {
            result.append(strong(.chaseChecking, "Has the columns Details, Posting Date, Description, Amount and Type"))
        }
        // Amex: Date, Description, Amount (+ its own columns). The plain three columns are any bank's, so
        // they make only a weak candidate, and only when the file name says Amex (its downloads are
        // "activity.csv"): the sign (charges positive) differs from most banks, so the user chooses.
        let amexColumns: Set<String> = ["date", "description", "amount", "extendeddetails", "appearsonyourstatementas",
                                        "address", "city/state", "zipcode", "country", "reference", "category",
                                        "cardmember", "account#"]
        if has("date", "description", "amount"), keys.isSubset(of: amexColumns) {
            if any("extendeddetails", "appearsonyourstatementas", "cardmember", "account#") {
                result.append(strong(.amex, "Has the columns Date, Description, Amount and American Express's own columns"))
            } else {
                let name = ImportTable.key((fileName as NSString).deletingPathExtension)
                if name.contains("amex") || name.contains("americanexpress") || name == "activity" {
                    result.append(ImportCandidate(kind: .transactions(.amex), strong: false,
                                                  reason: "Has the columns Date, Description and Amount"))
                }
            }
        }
        if has("status", "date", "description", "debit", "credit") {
            result.append(strong(.citi, "Has the columns Status, Date, Description, Debit and Credit"))
        }
        if has("date", "description", "amount", "runningbal.") {
            result.append(strong(.bofaChecking, "Has the columns Date, Description, Amount and Running Bal."))
        }
        if has("posteddate", "referencenumber", "payee", "amount") {
            result.append(strong(.bofaCard, "Has the columns Posted Date, Reference Number, Payee and Amount"))
        }
        if has("transactiondate", "posteddate", "cardno.", "description", "debit", "credit") {
            result.append(strong(.capitalOne, "Has the columns Transaction Date, Posted Date, Card No., Description, Debit and Credit"))
        }
        if has("trans.date", "postdate", "description", "amount") {
            result.append(strong(.discover, "Has the columns Trans. Date, Post Date, Description and Amount"))
        }
        if has("account", "date", "payee", "outflow", "inflow") {
            result.append(strong(.ynab, "Has the columns Account, Date, Payee, Outflow and Inflow"))
        }
        if has("date", "name", "amount", "account", "type"), any("excluded", "parentcategory", "accountmask") {
            result.append(strong(.copilot, "Has the columns date, name, amount, account, type and excluded"))
        }
        if has("date", "accountname", "name", "amount"), any("customname", "ignoredfrom", "institutionname", "originaldate") {
            result.append(strong(.rocketMoney, "Has the columns Date, Account Name, Name, Custom Name and Amount"))
        }
        if has("date", "account", "description", "category", "tags", "amount"), !any("merchant", "type", "transactiontype") {
            result.append(strong(.empower, "Has the columns Date, Account, Description, Category, Tags and Amount"))
        }
        if result.isEmpty, table.preambleRows == 0, isWellsFargoShape(table) {
            result.append(strong(.wellsFargo, "No header; five columns: date, amount, *, check number, description"))
        }
        return result
    }

    /// Wells Fargo (no header): date, signed amount, `*`, empty or a check number, text — on ≥ 90 % of
    /// the rows (the first 1,000 are looked at).
    static func isWellsFargoShape(_ table: ImportTable) -> Bool {
        let sample = table.rows.prefix(1_000)
        guard !sample.isEmpty else { return false }
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let matching = sample.filter { row in
            let f = row.fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard f.count == 5, ImportParser.day(f[0], calendar: calendar, now: now) != nil, f[0].contains("/"),
                  ImportParser.amount(f[1]) != nil, f[2] == "*", f[3].allSatisfy(\.isNumber), !f[4].isEmpty else { return false }
            return true
        }.count
        return matching * 10 >= sample.count * 9
    }

    // MARK: - Last 4 (IMP-9 source key)

    /// The card or account number's last 4 from the file's own column (Capital One `Card No.`, Chase's
    /// older `Card`, Amex `Account #`) when every row has the same one; nil otherwise (then the file name's).
    public static func lastFour(_ table: ImportTable, format: ImportFormat) -> String? {
        let key: String
        switch format.id {
        case "capitalOne": key = "cardno."
        case "chaseCard": key = "card"
        case "amex": key = "account#"
        default: return nil
        }
        guard let i = table.headerKeys.firstIndex(of: key) else { return nil }
        var values = Set<String>()
        for row in table.rows.dropFirst() where row.fields.indices.contains(i) {
            let digits = row.fields[i].filter { $0.isASCII && $0.isNumber }
            guard digits.count >= 4 else { continue }
            values.insert(String(digits.suffix(4)))
        }
        return values.count == 1 ? values.first : nil
    }

    // MARK: - Transfer markers (IMP-20, bank descriptions I3)

    /// A row's description in capitals, words only: "PAYMENT - THANK YOU" → "PAYMENT THANK YOU".
    static func words(_ s: String) -> String {
        s.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    /// Bank and card files: "AUTOPAY", "PAYMENT THANK YOU", "ONLINE TRANSFER" (and Bank of America's
    /// "ONLINE BANKING TRANSFER"). On a card file only money coming in is a payment (a purchase named
    /// "NETFLIX AUTOPAY" stays a purchase); on a checking file "AUTOPAY" marks only a card's payment
    /// (a word like CARD, CRD, CREDIT or a card issuer next to it) — "COMCAST AUTOPAY" is a bill.
    static func bankMarker(description: String, type: TransactionType, isCard: Bool) -> TransferMarker? {
        let w = " " + words(description) + " "
        if w.contains(" ONLINE TRANSFER ") || w.contains(" ONLINE BANKING TRANSFER ") { return .transfer }
        let autopay = w.contains(" AUTOPAY ") || w.contains(" AUTO PAY ")
        let thankYou = w.contains(" PAYMENT THANK YOU ")
        if isCard { return type == .income && (autopay || thankYou) ? .cardPayment : nil }
        guard type == .expense, autopay || thankYou else { return nil }
        let cardWords = [" CARD ", " CRD ", " CREDIT ", " AMEX ", " AMERICAN EXPRESS ", " DISCOVER ", " CITI ", " CAPITAL ONE "]
        return cardWords.contains(where: w.contains) ? .cardPayment : nil
    }

    /// App exports' category markers (Mint/Monarch's words, Empower, Copilot, Rocket Money).
    static func categoryMarker(_ category: String) -> TransferMarker? {
        switch ImportTable.key(category) {
        case "transfer", "transfers", "internaltransfer", "internaltransfers": return .transfer
        case "creditcardpayment", "creditcardpayments": return .cardPayment
        default: return nil
        }
    }

    // MARK: - Parsing (IMP-12, -13, -14, -16, -17)

    /// A file of preset `format`. Single-account presets put every row on `singleAccountName` (the
    /// "Which account?" answer decides where it goes). YNAB's "Starting Balance" rows become the
    /// starting balances of the accounts the import creates (IMP-38 rules), never income.
    static func parse(_ table: ImportTable, format: ImportFormat, singleAccountName: String, calendar: Calendar,
                      now: Date, file: Int) -> ImportParseResult {
        guard let p = format.preset else { return ImportParseResult(rows: [], errors: [], missingColumns: []) }
        let headerless = format.id == "wellsFargo"
        let columns = ImportParser.Columns(headerless ? [] : (table.rows.first?.fields ?? []))
        let records = headerless ? Array(table.rows) : Array(table.rows.dropFirst())
        func first(_ keys: [String]) -> String? { keys.first { columns.index[$0] != nil } }

        // Required columns, in the words of the file (IMP-4 "missing columns").
        let dateKey: String?, descriptionKey: String?
        var amountKey: String?, outKey: String?, inKey: String?
        var required: [(String?, String)] = []
        switch format.id {
        case "chaseCard": dateKey = "transactiondate"; descriptionKey = "description"; amountKey = "amount"
        case "chaseChecking": dateKey = "postingdate"; descriptionKey = "description"; amountKey = "amount"
        case "amex": dateKey = "date"; descriptionKey = "description"; amountKey = "amount"
        case "citi": dateKey = "date"; descriptionKey = "description"; outKey = "debit"; inKey = "credit"
        case "bofaChecking": dateKey = "date"; descriptionKey = "description"; amountKey = "amount"
        case "bofaCard": dateKey = "posteddate"; descriptionKey = "payee"; amountKey = "amount"
        case "capitalOne": dateKey = first(["transactiondate", "posteddate"]) ?? "transactiondate"; descriptionKey = "description"
            outKey = "debit"; inKey = "credit"
        case "discover": dateKey = first(["trans.date", "postdate"]) ?? "trans.date"; descriptionKey = "description"; amountKey = "amount"
        case "ynab": dateKey = "date"; descriptionKey = "payee"; outKey = "outflow"; inKey = "inflow"
        case "copilot": dateKey = "date"; descriptionKey = "name"; amountKey = "amount"
        case "rocketMoney": dateKey = "date"; descriptionKey = first(["name", "customname"]) ?? "name"; amountKey = "amount"
        case "empower": dateKey = "date"; descriptionKey = "description"; amountKey = "amount"
        default: dateKey = nil; descriptionKey = nil
        }
        if !headerless {
            required = [(dateKey, "Date"), (descriptionKey, "Description")]
            if let amountKey { required.append((amountKey, "Amount")) } else { required += [(outKey, "Debit"), (inKey, "Credit")] }
            if p.multiAccount { required.append(("account" + (format.id == "rocketMoney" ? "name" : ""), "Account")) }
            let missing = required.filter { key, _ in key.map { columns.index[$0] == nil } ?? true }.map(\.1)
            if !missing.isEmpty { return ImportParseResult(rows: [], errors: [], missingColumns: missing) }
        }

        // YNAB: dates follow the user's YNAB setting, decided over the whole column (IMP-13); an
        // ambiguous column is read with the user's answer, else the prefill (month first; `.`-dates day
        // first) — and the preview asks (`dateQuestion`). Amounts may carry a decimal comma (TSV export).
        var order: ImportDateOrder?
        var dateQuestion: String?
        var mark = ImportDecimalMark.point
        if format.id == "ynab", let dateKey {
            let texts = records.map { columns.value(dateKey, in: $0.fields) }
            switch ImportDates.decide(texts) {
            case let .decided(o): order = o
            case .notNeeded: order = nil
            case let .ask(example):
                dateQuestion = example
                order = format.dateOrder ?? prefilledDateOrder(example: example)
            }
            mark = ImportNumbers.decideMark(records.flatMap { [columns.value("outflow", in: $0.fields), columns.value("inflow", in: $0.fields)] })
        }

        let today = calendar.startOfDay(for: now)
        var rows: [ImportedRow] = []
        var errors: [ImportRowError] = []
        var balances: [ImportBalanceRow] = []
        rows.reserveCapacity(records.count)
        for record in records {
            let f = record.fields
            func get(_ key: String?) -> String { key.map { columns.value($0, in: f) } ?? "" }
            func at(_ i: Int) -> String { f.indices.contains(i) ? f[i].trimmingCharacters(in: .whitespacesAndNewlines) : "" }
            func fail(_ reason: String) { errors.append(ImportRowError(line: record.line, file: file, reason: reason)) }

            let dateText = headerless ? at(0) : get(dateKey)
            let description = MerchantSuggester.collapse(headerless ? at(4) : rowDescription(format, get: get, fallback: get(descriptionKey)))
            // Bank of America's balance rows ("Beginning balance as of 09/01/2025", no amount) are a
            // known part of the file: skipped without a message (IMP-5's known footers).
            if format.id == "bofaChecking", get("amount").isEmpty,
               ["BEGINNING BALANCE AS OF", "ENDING BALANCE AS OF"].contains(where: { words(description).hasPrefix($0) }) { continue }
            guard !dateText.isEmpty else { fail("no date"); continue }
            guard let date = ImportParser.day(dateText, calendar: calendar, now: now, order: order) else {
                fail("the date '\(dateText)' isn't a date"); continue
            }
            guard calendar.startOfDay(for: date) <= today else { fail("the date \(dateText) is in the future"); continue }

            // Amount and direction (IMP-12).
            var type: TransactionType
            var amount: Decimal
            switch format.signRule ?? .twoColumns {
            case let .signed(purchases):
                let text = headerless ? at(1) : get(amountKey)
                guard !text.isEmpty else { fail("no amount"); continue }
                guard let parsed = ImportParser.amount(text) else { fail("the amount '\(text)' isn't a number"); continue }
                guard parsed != 0 else { fail("the amount is 0"); continue }
                type = (purchases == .negative ? parsed < 0 : parsed > 0) ? .expense : .income
                amount = abs(parsed)
            case .twoColumns:
                let outText = get(outKey), inText = get(inKey)
                let out = outText.isEmpty ? nil : ImportNumbers.amount(outText, mark: mark)
                let inn = inText.isEmpty ? nil : ImportNumbers.amount(inText, mark: mark)
                if !outText.isEmpty && out == nil { fail("the amount '\(outText)' isn't a number"); continue }
                if !inText.isEmpty && inn == nil { fail("the amount '\(inText)' isn't a number"); continue }
                let outValue = abs(out ?? 0), inValue = abs(inn ?? 0)
                if outValue != 0 && inValue != 0 { fail("it has both money out and money in"); continue }
                if outValue == 0 && inValue == 0 { fail(outText.isEmpty && inText.isEmpty ? "no amount" : "the amount is 0"); continue }
                type = outValue != 0 ? .expense : .income
                amount = outValue != 0 ? outValue : inValue
            }

            var accountName = singleAccountName
            if p.multiAccount {
                accountName = MerchantSuggester.collapse(get(format.id == "rocketMoney" ? "accountname" : "account"))
                guard !accountName.isEmpty else { fail("no account"); continue }
            }

            // YNAB "Starting Balance": the account's balance before its first row — a starting balance
            // for an account the import creates (as a Monarch balances file's row), never income.
            if format.id == "ynab", words(description) == "STARTING BALANCE" {
                if let dayBefore = calendar.date(byAdding: .day, value: -1, to: date) {
                    balances.append(ImportBalanceRow(file: file, line: record.line, date: dayBefore, accountName: accountName,
                                                     balance: type == .income ? amount : -amount))
                }
                continue
            }

            var category = ""
            var marker: TransferMarker?
            var notes = ""
            var tags: [String] = []
            var owner = ""
            var pending = false
            var excluded = false
            var balanceAfter: Decimal?
            switch format.id {
            case "chaseCard":
                category = get("category")
                notes = ImportParser.note(columns.raw("memo", in: f))
                if ImportTable.key(get("type")) == "payment" { marker = .cardPayment }
            case "chaseChecking":
                switch get("type").uppercased() {
                case "LOAN_PAY": marker = .cardPayment
                case "ACCT_XFER": marker = .transfer
                default: break
                }
                balanceAfter = ImportParser.amount(get("balance"))
            case "amex":
                category = get("category")
                owner = MerchantSuggester.collapse(get("cardmember"))
            case "citi":
                owner = MerchantSuggester.collapse(get("membername"))
                pending = ImportTable.key(get("status")).hasPrefix("pending")
            case "bofaChecking":
                balanceAfter = ImportParser.amount(get("runningbal."))
            case "capitalOne", "discover":
                category = get("category")
            case "ynab":
                // Two levels kept (IMP-18): "Category Group > Category"; YNAB's own "Inflow: Ready to
                // Assign" (or YNAB4 "To be Budgeted") is not a category. Splits stay rows, memo → notes.
                let group = get(columns.index["categorygroup"] != nil ? "categorygroup" : "mastercategory")
                let name = get(columns.index["category"] != nil ? "category" : "subcategory")
                if ImportTable.key(group) == "inflow" || ImportTable.key(name).hasPrefix("inflow") {
                    category = ""
                } else if !group.isEmpty && !name.isEmpty {
                    category = "\(group) > \(name)"
                } else {
                    category = name
                }
                if description.lowercased().hasPrefix("transfer :") || description.lowercased().hasPrefix("transfer:") {
                    marker = .transfer
                }
                notes = ImportParser.note(columns.raw("memo", in: f))
                let flag = ImportTable.key(get("flag"))
                if !flag.isEmpty { tags = ["flag-" + flag] }
            case "copilot":
                let parent = get("parentcategory"), name = get("category")
                category = !parent.isEmpty && !name.isEmpty && ImportTable.key(parent) != ImportTable.key(name) ? "\(parent) > \(name)" : name
                if ImportTable.key(get("type")) == "internaltransfer" { marker = .transfer }
                marker = marker ?? categoryMarker(name)
                notes = ImportParser.note(columns.raw("note", in: f))
                tags = TransactionCSV.splitTags(get("tags"), separators: ",")
                pending = ImportTable.key(get("status")).hasPrefix("pending")
                excluded = ["true", "yes", "1"].contains(ImportTable.key(get("excluded")))
            case "rocketMoney":
                category = get("category")
                marker = categoryMarker(category)
                notes = ImportParser.note(columns.raw("note", in: f))
                excluded = !get("ignoredfrom").isEmpty
            case "empower":
                category = get("category")
                marker = categoryMarker(category)
                tags = TransactionCSV.splitTags(get("tags"), separators: ",")
            default:
                break
            }
            if !p.migration, marker == nil {
                marker = bankMarker(description: description, type: type, isCard: p.isCard)
            }
            rows.append(ImportedRow(line: record.line, file: file, date: date, amount: amount, type: type,
                                    description: description, categoryPath: marker != nil ? "" : category,
                                    accountName: accountName, toAccountName: "", notes: notes, tags: tags, marker: marker,
                                    owner: owner, pending: pending, balanceAfter: balanceAfter, excluded: excluded))
        }
        var result = ImportParseResult(rows: rows, errors: errors, missingColumns: [])
        result.balances = balances
        result.dateQuestion = dateQuestion
        return result
    }

    /// YNAB's prefill for a date column that reads both ways: `.`-dates (Europe) day first, else month
    /// first (US). Shown, changeable, and every row is flagged (best known layout) — never silent.
    public static func prefilledDateOrder(example: String) -> ImportDateOrder {
        example.contains(".") ? .dayFirst : .monthFirst
    }

    /// Rocket Money: the user's own name for the row ("Custom Name") wins over the bank's.
    private static func rowDescription(_ format: ImportFormat, get: (String?) -> String, fallback: String) -> String {
        if format.id == "rocketMoney" {
            let custom = get("customname")
            return custom.isEmpty ? get("name") : custom
        }
        return fallback
    }
}
