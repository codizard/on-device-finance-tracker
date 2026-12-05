import Foundation

// Import I4 part 1 "Bank download files" (docs/requirements/IMPORT.md IMP-44, IMP-10, IMP-24): OFX 1.x
// (SGML) / 2.x (XML) — QFX is OFX — and QIF, read by FinanceCore's own small readers (`OFXReader`,
// `QIFReader`) into a `BankFile`, then into the same `ImportedRow`s every other file becomes. Pure,
// Foundation only, Linux-tested; never throws, never crashes (IMP-GR-9). Amounts are exact `Decimal`s
// from the text (IMP-GR-11). Account numbers: only the last 4 are ever kept (the reader drops the rest).

/// What a bank download is.
public enum BankFileKind: String, Hashable, Sendable {
    /// OFX 1.x / 2.x or Quicken's QFX ("Web Connect").
    case ofx
    /// Quicken Interchange Format.
    case qif
}

/// One account's statement in a bank file (an OFX `STMTRS` / `CCSTMTRS`, a QIF account section).
public struct BankStatement: Hashable, Sendable {
    public enum AccountKind: String, Hashable, Sendable {
        case checking, savings, creditCard, cash, other
    }

    public var kind: AccountKind
    /// The account number's last 4 (OFX `ACCTID`); nil when the file has none. The full number is never kept.
    public var lastFour: String?
    /// QIF `!Account` name ("" = none, a single-account QIF).
    public var accountName: String
    /// OFX `CURDEF` (upper-cased), nil when the file doesn't say.
    public var currency: String?
    /// OFX `LEDGERBAL`: the balance at the end of `ledgerDate` (`yyyy-MM-dd`), signed from the account's view.
    public var ledgerBalance: Decimal?
    public var ledgerDate: String?
    public var transactions: [BankTransaction]

    public init(kind: AccountKind, lastFour: String? = nil, accountName: String = "", currency: String? = nil,
                ledgerBalance: Decimal? = nil, ledgerDate: String? = nil, transactions: [BankTransaction] = []) {
        self.kind = kind
        self.lastFour = lastFour
        self.accountName = accountName
        self.currency = currency
        self.ledgerBalance = ledgerBalance
        self.ledgerDate = ledgerDate
        self.transactions = transactions
    }

    /// What it would be called in the app ("Chase card …1234"); the "Which account?" New account prefill.
    public func defaultName(institution: String, fileName: String) -> String {
        if !accountName.isEmpty { return accountName }
        let word: String
        switch kind {
        case .creditCard: word = "card"
        case .savings: word = "savings"
        case .checking: word = "checking"
        case .cash: word = "cash"
        case .other: word = "account"
        }
        let bank = institution.trimmingCharacters(in: .whitespacesAndNewlines)
        var name: String
        if !bank.isEmpty {
            name = "\(bank) \(word)"
        } else if lastFour == nil {
            return ImportAccountMap.defaultAccountName(fileName: fileName, lastFour: nil)
        } else {
            name = word.prefix(1).uppercased() + word.dropFirst()
        }
        if let lastFour { name += " …\(lastFour)" }
        return name
    }

    /// The app's account type for "New account…".
    public var accountType: AccountType {
        switch kind {
        case .checking: return .checking
        case .savings: return .savings
        case .creditCard: return .creditCard
        case .cash: return .cash
        case .other: return .other
        }
    }
}

/// One transaction (or one split part of a QIF record) as the file writes it.
public struct BankTransaction: Hashable, Sendable {
    /// OFX: the transaction's number in the file (1, 2, …: an OFX file may be one long line);
    /// QIF: the line its record (or its split's `S` line) starts on.
    public var line: Int
    /// OFX: `yyyy-MM-dd` (the day the bank writes; time and `[timezone]` are read past).
    /// QIF: as written, `'` years made 4 digits (`1/15'26` → `1/15/2026`); "" = none.
    public var dateText: String
    /// As written ("" = none); signed from the account's view (− = money out / a charge).
    public var amountText: String
    /// OFX `NAME` (or `PAYEE/NAME`), QIF `P`.
    public var payee: String
    /// OFX `MEMO`, QIF `M` (a split's `E`).
    public var memo: String
    /// OFX `CHECKNUM`, QIF `N`.
    public var checkNumber: String
    /// QIF `L` / `S`: `Category:Sub[/Class]`; `[Account]` is a transfer (`transferAccount`).
    public var category: String
    /// QIF `[Account]` in `L` / `S`.
    public var transferAccount: String?
    /// OFX `TRNTYPE` (upper-cased): `DEBIT`, `CREDIT`, `XFER`, `PAYMENT`, …
    public var type: String
    /// OFX `FITID`: the bank's own id for the transaction ("" = none).
    public var fitId: String
    /// QIF: why this split row goes to review (its record's parts don't add up to its `T`); nil = none.
    public var reviewReason: String? = nil

    public init(line: Int, dateText: String, amountText: String, payee: String = "", memo: String = "", checkNumber: String = "",
                category: String = "", transferAccount: String? = nil, type: String = "", fitId: String = "") {
        self.line = line
        self.dateText = dateText
        self.amountText = amountText
        self.payee = payee
        self.memo = memo
        self.checkNumber = checkNumber
        self.category = category
        self.transferAccount = transferAccount
        self.type = type
        self.fitId = fitId
    }
}

/// One position of an OFX investment statement (`INVPOSLIST` → `POSSTOCK` / `POSMF` / `POSDEBT` / `POSOPT` /
/// `POSOTHER`), as the file writes it (I4 part 2a). Numbers are the file's text; nothing is computed here.
public struct InvestmentPosition: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case stock, mutualFund, debt, option, other
    }

    /// The line of the file its `POS…` element starts on.
    public var line: Int
    public var kind: Kind
    /// `SECID/UNIQUEID` (a CUSIP, usually) and `UNIQUEIDTYPE`.
    public var uniqueId: String
    public var uniqueIdType: String
    /// From the file's `SECLIST` (`SECINFO/TICKER`, `SECNAME`); "" when the list doesn't have it.
    public var ticker: String
    public var securityName: String
    /// The security is in the file's `SECLIST`.
    public var inSecurityList: Bool
    /// `UNITS`, `UNITPRICE`, `MKTVAL` as written ("" = none).
    public var unitsText: String
    public var unitPriceText: String
    public var marketValueText: String
    /// `DTPRICEASOF` → `yyyy-MM-dd`.
    public var priceDate: String?
    /// The position's own `CURRENCY/CURSYM` (prices in another currency than the statement's).
    public var currency: String?
    /// `POSTYPE SHORT`.
    public var isShort: Bool
    /// Options: `OPTINFO/SHPERCTRCT` ("" = not given; 100 is the usual).
    public var sharesPerContract: String

    public init(line: Int, kind: Kind, uniqueId: String, uniqueIdType: String = "CUSIP", ticker: String = "",
                securityName: String = "", inSecurityList: Bool = true, unitsText: String = "", unitPriceText: String = "",
                marketValueText: String = "", priceDate: String? = nil, currency: String? = nil, isShort: Bool = false,
                sharesPerContract: String = "") {
        self.line = line
        self.kind = kind
        self.uniqueId = uniqueId
        self.uniqueIdType = uniqueIdType
        self.ticker = ticker
        self.securityName = securityName
        self.inSecurityList = inSecurityList
        self.unitsText = unitsText
        self.unitPriceText = unitPriceText
        self.marketValueText = marketValueText
        self.priceDate = priceDate
        self.currency = currency
        self.isShort = isShort
        self.sharesPerContract = sharesPerContract
    }
}

/// One brokerage account's OFX investment statement (`INVSTMTRS`, I4 part 2a): its positions and cash for
/// the positions import (`PositionsOFX`). Investment transactions (`INVTRANLIST`) are only counted.
public struct InvestmentStatement: Hashable, Sendable {
    /// `INVACCTFROM/ACCTID`'s last 4; nil when shorter. The full number is never kept.
    public var lastFour: String?
    /// `CURDEF` (upper-cased), nil when the file doesn't say.
    public var currency: String?
    /// `DTASOF` → `yyyy-MM-dd`: the day of the positions.
    public var asOfDate: String?
    public var positions: [InvestmentPosition]
    /// `INVBAL/AVAILCASH` as written; nil when the file has none.
    public var availableCashText: String?
    /// The line `INVBAL` starts on (0 = none).
    public var cashLine: Int
    /// Investment transactions in `INVTRANLIST` (buys, sells, dividends…): not imported, only counted.
    public var transactionCount: Int

    public init(lastFour: String? = nil, currency: String? = nil, asOfDate: String? = nil, positions: [InvestmentPosition] = [],
                availableCashText: String? = nil, cashLine: Int = 0, transactionCount: Int = 0) {
        self.lastFour = lastFour
        self.currency = currency
        self.asOfDate = asOfDate
        self.positions = positions
        self.availableCashText = availableCashText
        self.cashLine = cashLine
        self.transactionCount = transactionCount
    }

    /// Something to import as positions: a position or a cash line.
    public var hasPositions: Bool { !positions.isEmpty || availableCashText != nil }
}

/// A bank download read into statements (one per account).
public struct BankFile: Hashable, Sendable {
    public var kind: BankFileKind
    /// OFX `FI/ORG` ("" = none): the bank's name for "New account…".
    public var institution: String
    public var statements: [BankStatement]
    /// I4 part 2a: OFX investment statements with positions or cash (none for QIF). A file with only these
    /// goes to the positions preview; a mixed file's bank part to the transactions import.
    public var investments: [InvestmentStatement]

    public init(kind: BankFileKind, institution: String = "", statements: [BankStatement], investments: [InvestmentStatement] = []) {
        self.kind = kind
        self.institution = institution
        self.statements = statements
        self.investments = investments
    }

    /// Has bank or card transactions to import.
    public var hasTransactions: Bool { statements.contains { !$0.transactions.isEmpty } }

    /// Has investment positions (or cash) to import as positions.
    public var hasInvestmentPositions: Bool { investments.contains(where: \.hasPositions) }

    /// The currency the investment part is in when it isn't the app's: a statement's `CURDEF`, or a position
    /// priced in another currency. Such a file's positions are refused, not converted (like the bank part).
    public func investmentForeignCurrency(appCurrency: String) -> String? {
        let app = appCurrency.uppercased()
        for statement in investments {
            if let c = statement.currency, !c.isEmpty, c != app { return c }
            if let c = statement.positions.compactMap(\.currency).first(where: { !$0.isEmpty && $0 != app }) { return c }
        }
        return nil
    }

    /// The currency a statement is in when it isn't the app's (`appCurrency`); nil when every statement
    /// is in the app's currency or doesn't say. Such a file is refused, not converted (I4 part 1).
    public func foreignCurrency(appCurrency: String) -> String? {
        let app = appCurrency.uppercased()
        return statements.compactMap(\.currency).first { !$0.isEmpty && $0 != app }
    }

    /// The format a file of this kind is read with.
    public var format: ImportFormat { kind == .ofx ? .ofx : .qif }

    /// `ofx:<last 4>` / `qif:<account name>` (IMP-9); without either, the file name's last 4 (as a CSV).
    public func sourceKey(_ statement: BankStatement, fileName: String) -> String {
        if kind == .qif, !statement.accountName.isEmpty {
            return "qif:" + ImportPlan.fileAccountKey(statement.accountName)
        }
        return ImportAccountMap.sourceKey(formatId: format.id,
                                          lastFour: statement.lastFour ?? ImportAccountMap.lastFour(fileName: fileName))
    }
}

/// Why a bank download can't be read at all.
public enum BankFileError: Error, Hashable, Sendable {
    /// Truncated, damaged, or not really OFX / QIF.
    case unreadable
    /// Only investment statements without positions or cash (OFX `INVSTMTRS`), or QIF `!Type:Invst`.
    case investment
    /// Over `ImportLimits.maxRows` transactions.
    case tooManyRows
}

// MARK: - Formats

extension ImportFormat {
    /// OFX / QFX bank and card downloads (I4). Ids are pinned (`WireFormatGoldenTests`): source keys
    /// `ofx:1234` and the undo record use them.
    public static let ofx = ImportFormat(id: "ofx")
    /// QIF (Quicken's export, some banks' "Quicken (QIF)" download).
    public static let qif = ImportFormat(id: "qif")

    /// A bank download file (OFX / QFX / QIF): recognised by its content, never chosen from the list.
    public var isBankFile: Bool { id == "ofx" || id == "qif" }
}

extension ImportKind {
    /// IMP-39 hints for the bank download files (onboarding's "How to get the file"); best known
    /// wording of the banks' download menus (never a link — no network).
    public static let bankFileHints: [(name: String, text: String)] = [
        ("Bank or card download (QFX / OFX)",
         "Chase, Wells Fargo, Bank of America, Citi, Capital One and most banks: on the website, the account → Download "
             + "activity → choose “Quicken (QFX)” / “Quicken Web Connect” or “OFX” / “Microsoft Money”."),
        ("Quicken (QIF)",
         "Quicken: File → Export → QIF file (one account or all). Some banks list “Quicken (QIF)” in Download too."),
    ]
}

// MARK: - Rows

public enum BankFileParser {
    /// The statements' transactions as rows of the import. `accountNames[i]`: the file account the rows
    /// of statement `i` carry (the "Which account?" answer decides where they go); missing → its default name.
    /// - OFX amounts are signed from the account's view (a card's charge is −): − = expense, + = income.
    /// - QIF dates are decided over the whole file (IMP-13): an order the file doesn't prove is read with
    ///   `format.dateOrder` (the user's answer), else the prefill (month first; `.` dates day first), and asked in the preview (`dateQuestion`).
    /// - `FITID` (OFX): a transaction the file lists twice under the same id in one account — same date,
    ///   amount and payee — is added once; the repeat is listed. The same id with other details: both
    ///   kept, both flagged for review (`sameIdDifferentDetails`, Guardrails B2). (Not kept after the import: that needs the stored history, §9.2.)
    /// - `LEDGERBAL` (OFX) → the balance at the end of its day (IMP-10a starting balance of a created
    ///   account, IMP-11 balance check of an existing one).
    /// - QIF splits (`S`/`E`/`$`): each split is one row (IMP-16); `[Account]` marks a transfer (IMP-20).
    ///   Parts that don't add up to the record's `T`: every part flagged for review, with the reason.
    public static func parse(_ bank: BankFile, format: ImportFormat, accountNames: [String] = [], fileName: String = "",
                             calendar: Calendar, now: Date, file: Int = 0) -> ImportParseResult {
        let today = calendar.startOfDay(for: now)
        var order: ImportDateOrder?
        var dateQuestion: String?
        if bank.kind == .qif {
            switch ImportDates.decide(bank.statements.flatMap { $0.transactions.map(\.dateText) }) {
            case let .decided(o): order = o
            case .notNeeded: order = nil
            case let .ask(example):
                dateQuestion = example
                order = format.dateOrder ?? ImportPresets.prefilledDateOrder(example: example)
            }
        }
        var rows: [ImportedRow] = []
        var errors: [ImportRowError] = []
        var balances: [ImportBalanceRow] = []
        for (index, statement) in bank.statements.enumerated() {
            let name = accountNames.indices.contains(index) && !accountNames[index].isEmpty ? accountNames[index]
                : statement.defaultName(institution: bank.institution, fileName: fileName)
            let isCard = statement.kind == .creditCard
            // FITID → every transaction kept under it (and its row, once it has one). Banks reuse ids
            // (per-day sequences, pending → posted, reversals): only a twin with the same date, amount
            // and payee is the same transaction (Guardrails B2).
            var seenIds: [String: [(t: BankTransaction, row: Int?)]] = [:]
            let firstRow = rows.count
            for t in statement.transactions {
                func fail(_ reason: String) { errors.append(ImportRowError(line: t.line, file: file, reason: reason)) }
                var idConflict = false
                if !t.fitId.isEmpty {
                    let earlier = seenIds[t.fitId] ?? []
                    if let twin = earlier.first(where: { sameDetails($0.t, t, calendar: calendar, now: now, order: order) }) {
                        fail("the bank lists this transaction twice (the same id as row \(twin.t.line)) — it's added once")
                        continue
                    }
                    if !earlier.isEmpty {
                        idConflict = true
                        for e in earlier { if let i = e.row { rows[i].reviewReason = sameIdDifferentDetails } }
                    }
                    seenIds[t.fitId, default: []].append((t, nil))
                }
                guard !t.dateText.isEmpty else { fail("no date"); continue }
                guard let date = ImportParser.day(t.dateText, calendar: calendar, now: now, order: order) else {
                    fail("the date '\(t.dateText)' isn't a date"); continue
                }
                guard calendar.startOfDay(for: date) <= today else { fail("the date \(t.dateText) is in the future"); continue }
                guard !t.amountText.isEmpty else { fail("no amount"); continue }
                guard let signed = amount(t.amountText) else { fail("the amount '\(t.amountText)' isn't a number"); continue }
                guard signed != 0 else { fail("the amount is 0"); continue }
                let type: TransactionType = signed < 0 ? .expense : .income

                var description = MerchantSuggester.collapse(t.payee)
                var notes = ImportParser.note(t.memo)
                if description.isEmpty {
                    description = MerchantSuggester.collapse(t.memo)
                    notes = ""
                } else if MerchantSuggester.collapse(t.memo).caseInsensitiveCompare(description) == .orderedSame {
                    notes = ""
                }
                let check = t.checkNumber.trimmingCharacters(in: .whitespacesAndNewlines)
                if !check.isEmpty {
                    if description.isEmpty { description = "Check \(check)" }
                    else { notes = notes.isEmpty ? "Check \(check)" : "\(notes) · Check \(check)" }
                }

                var marker: TransferMarker?
                var category = ""
                switch bank.kind {
                case .ofx:
                    if t.type == "XFER" { marker = .transfer }
                    // On a card, money in that is a payment (TRNTYPE PAYMENT, or a "PAYMENT" in the name:
                    // Chase writes "AUTOMATIC PAYMENT - THANK" as CREDIT) is the card's payment.
                    if isCard, type == .income,
                       t.type == "PAYMENT" || (" " + ImportPresets.words(description) + " ").contains(" PAYMENT ") {
                        marker = .cardPayment
                    }
                case .qif:
                    if t.transferAccount != nil {
                        marker = isCard && type == .income ? .cardPayment : .transfer
                    } else {
                        category = categoryPath(t.category)
                    }
                }
                if marker == nil, bank.kind == .ofx || category.isEmpty {
                    marker = ImportPresets.bankMarker(description: description, type: type, isCard: isCard)
                }
                rows.append(ImportedRow(line: t.line, file: file, date: date, amount: abs(signed), type: type,
                                        description: description, categoryPath: marker != nil ? "" : category,
                                        accountName: name, toAccountName: "", notes: notes, tags: [], marker: marker,
                                        owner: ""))
                if let reason = t.reviewReason { rows[rows.count - 1].reviewReason = reason }
                if !t.fitId.isEmpty, var list = seenIds[t.fitId] {
                    list[list.count - 1].row = rows.count - 1
                    seenIds[t.fitId] = list
                    if idConflict || list.count > 1 { rows[rows.count - 1].reviewReason = sameIdDifferentDetails }
                }
            }
            // LEDGERBAL: the balance at the end of its day. On the newest row's day (or later) it is that
            // row's balance after (IMP-10a / IMP-11 read it like a balance column); else a balance row.
            if let balance = statement.ledgerBalance, let dayText = statement.ledgerDate,
               let day = ImportParser.day(dayText, calendar: calendar, now: now) {
                let mine = rows.indices.dropFirst(firstRow)
                if let newest = mine.max(by: { (rows[$0].date, $0) < (rows[$1].date, $1) }),
                   calendar.startOfDay(for: rows[newest].date) <= calendar.startOfDay(for: day) {
                    rows[newest].balanceAfter = balance
                } else {
                    balances.append(ImportBalanceRow(file: file, line: 0, date: day, accountName: name, balance: balance))
                }
            }
        }
        var result = ImportParseResult(rows: rows, errors: errors, missingColumns: [])
        result.balances = balances
        result.dateQuestion = dateQuestion
        return result
    }

    /// Guardrails B2: the review reason of rows that share a bank id (FITID) but not their details.
    public static let sameIdDifferentDetails = "Same bank id as another row, different details — check it"

    /// Two transactions under one FITID are the same one only when date, amount and payee are equal.
    static func sameDetails(_ a: BankTransaction, _ b: BankTransaction, calendar: Calendar, now: Date,
                            order: ImportDateOrder?) -> Bool {
        let dayA = ImportParser.day(a.dateText, calendar: calendar, now: now, order: order)
        let dayB = ImportParser.day(b.dateText, calendar: calendar, now: now, order: order)
        let sameDay = dayA != nil && dayB != nil ? calendar.isDate(dayA!, inSameDayAs: dayB!)
            : a.dateText.trimmingCharacters(in: .whitespacesAndNewlines) == b.dateText.trimmingCharacters(in: .whitespacesAndNewlines)
        let amountA = amount(a.amountText), amountB = amount(b.amountText)
        let sameAmount = amountA != nil && amountB != nil ? amountA == amountB
            : a.amountText.trimmingCharacters(in: .whitespacesAndNewlines) == b.amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        return sameDay && sameAmount && MerchantSuggester.collapse(a.payee) == MerchantSuggester.collapse(b.payee)
    }

    /// An amount as a bank file writes it: `-45.10`, `+1,234.56`; a decimal comma (`-45,10`, some
    /// European banks' OFX) only when it is the one separator with 1–2 digits after it.
    static func amount(_ text: String) -> Decimal? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comma = s.lastIndex(of: ","), !s.contains("."), s.filter({ $0 == "," }).count == 1 {
            let after = s[s.index(after: comma)...]
            if (1...2).contains(after.count), after.allSatisfy(\.isNumber) {
                return ImportParser.amount(s.replacingOccurrences(of: ",", with: "."))
            }
        }
        return ImportParser.amount(s)
    }

    /// QIF `Category:Sub/Class` → `Category > Sub` (the class is left out).
    static func categoryPath(_ raw: String) -> String {
        let withoutClass = raw.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? raw
        return withoutClass.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " > ")
    }
}
