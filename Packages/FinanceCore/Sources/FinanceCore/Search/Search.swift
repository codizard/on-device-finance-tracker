import Foundation

/// Name lookups + calendar needed to evaluate a query against transactions.
public struct SearchContext: Sendable {
    public var calendar: Calendar
    public var accountNames: [UUID: String]
    public var categoriesById: [UUID: Category]

    public init(accounts: [Account], categories: [Category], calendar: Calendar) {
        self.calendar = calendar
        self.accountNames = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        self.categoriesById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public init(accountNames: [UUID: String], categories: [Category], calendar: Calendar) {
        self.calendar = calendar
        self.accountNames = accountNames
        self.categoriesById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public func accountName(for id: UUID?) -> String? { id.flatMap { accountNames[$0] } }

    /// The category's own name, plus its parent's name when it is a child.
    public func categoryNames(for id: UUID?) -> [String] {
        guard let id, let c = categoriesById[id] else { return [] }
        var names = [c.name]
        if let pid = c.parentId, let p = categoriesById[pid] { names.append(p.name) }
        return names
    }
}

/// A calendar date written in a query: a whole month (`day == nil`) or a single day.
public struct SearchDate: Hashable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int?

    public init(year: Int, month: Int, day: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// `[start, end)` of the month/day in `calendar`.
    public func interval(in calendar: Calendar) -> DateInterval? {
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day ?? 1
        guard let start = calendar.date(from: c) else { return nil }
        return calendar.dateInterval(of: day == nil ? .month : .day, for: start)
    }
}

public enum AmountFilter: Hashable, Sendable {
    case greaterThan(Decimal)
    case lessThan(Decimal)
    case atLeast(Decimal)
    case atMost(Decimal)
    case equal(Decimal)
    /// Inclusive; either bound may be open (`20..`, `..80`).
    case between(Decimal?, Decimal?)

    public func matches(_ amount: Decimal) -> Bool {
        switch self {
        case let .greaterThan(v): return amount > v
        case let .lessThan(v): return amount < v
        case let .atLeast(v): return amount >= v
        case let .atMost(v): return amount <= v
        case let .equal(v): return amount == v
        case let .between(lo, hi): return (lo.map { amount >= $0 } ?? true) && (hi.map { amount <= $0 } ?? true)
        }
    }
}

public enum SearchTerm: Hashable, Sendable {
    /// Substring over merchant, notes, category (incl. parent) name, account names, tags.
    case text(String)
    /// A bare number like `24.82`: matches the amount exactly OR the text.
    case number(Decimal, text: String)
    /// `#groceries` — tag equality (case-insensitive, leading `#` ignored on stored tags too).
    case tag(String)
    /// `account:chase` — substring of source or destination account name.
    case account(String)
    /// `category:food` — substring of the category or its parent's name.
    case category(String)
    case type(TransactionType)
    case amount(AmountFilter)
    /// `2026-10` or `2026-10-04`.
    case on(SearchDate)
    /// `after:2026-09-01` — on or after the start of that day/month.
    case after(SearchDate)
    /// `before:2026-10-01` — strictly before the start of that day/month.
    case before(SearchDate)
}

/// Parsed search text. All terms must match (AND). Empty query matches everything.
public struct SearchQuery: Hashable, Sendable {
    public var terms: [SearchTerm]

    public init(terms: [SearchTerm] = []) { self.terms = terms }

    public var isEmpty: Bool { terms.isEmpty }

    /// Never throws; anything it does not understand becomes free text.
    public static func parse(_ text: String) -> SearchQuery {
        SearchQuery(terms: tokenize(text).compactMap(term(for:)))
    }

    public func matches(_ txn: Transaction, context: SearchContext) -> Bool {
        terms.allSatisfy { Self.matches($0, txn, context) }
    }

    // MARK: - Tokenizing

    struct Token: Equatable {
        var text: String
        /// The token began with a quote: always a literal phrase.
        var quoted: Bool
    }

    /// Splits on whitespace, honouring `"quoted phrases"` and `key:"quoted value"`.
    /// An unterminated quote runs to the end of the input.
    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var inQuotes = false
        var quotedToken = false
        func flush() {
            if !current.isEmpty || quotedToken { tokens.append(Token(text: current, quoted: quotedToken)) }
            current = ""; quotedToken = false
        }
        for ch in text {
            if ch == "\"" || ch == "\u{201C}" || ch == "\u{201D}" {
                if inQuotes {
                    inQuotes = false
                } else {
                    inQuotes = true
                    if current.isEmpty { quotedToken = true } // `key:"value"` stays a key/value token
                }
            } else if ch.isWhitespace && !inQuotes {
                flush()
            } else {
                current.append(ch)
            }
        }
        flush()
        return tokens
    }

    static func term(for token: Token) -> SearchTerm? {
        let raw = token.text.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return nil }
        if token.quoted { return .text(raw.lowercased()) }
        if raw == "AND" || raw == "&&" { return nil }

        if raw.hasPrefix("#"), raw.count > 1 { return .tag(String(raw.dropFirst()).lowercased()) }

        if let colon = raw.firstIndex(of: ":") {
            let key = raw[..<colon].lowercased()
            let value = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty {
                switch key {
                case "account", "acct": return .account(value.lowercased())
                case "category", "cat": return .category(value.lowercased())
                case "tag": return .tag((value.hasPrefix("#") ? String(value.dropFirst()) : value).lowercased())
                case "type":
                    if let t = transactionType(value) { return .type(t) }
                case "after", "since":
                    if let d = searchDate(value) { return .after(d) }
                case "before", "until":
                    if let d = searchDate(value) { return .before(d) }
                case "amount", "amt":
                    if let f = amountFilter(value) { return .amount(f) }
                    if let v = TextParsing.decimal(value), v >= 0 { return .amount(.equal(v)) }
                default: break
                }
            }
            return .text(raw.lowercased())
        }

        if let f = amountFilter(raw) { return .amount(f) }
        if let d = searchDate(raw) { return .on(d) }
        if let v = TextParsing.decimal(raw), v >= 0, raw.first.map({ $0.isNumber || $0 == "$" }) == true {
            return .number(v, text: raw.lowercased())
        }
        return .text(raw.lowercased())
    }

    static func transactionType(_ s: String) -> TransactionType? {
        switch s.lowercased() {
        case "expense", "expenses", "spend", "spending", "debit": return .expense
        case "income", "credit": return .income
        case "transfer", "transfers": return .transfer
        default: return nil
        }
    }

    /// `>100`, `<50`, `>=`, `<=`, `=24.82`, `20..80`, `20..`, `..80` (with optional `$` and `,`).
    static func amountFilter(_ s: String) -> AmountFilter? {
        func num(_ x: Substring) -> Decimal? {
            guard let v = TextParsing.decimal(String(x)), v >= 0 else { return nil }
            return v
        }
        for (op, make) in [(">=", AmountFilter.atLeast), ("<=", AmountFilter.atMost),
                           (">", AmountFilter.greaterThan), ("<", AmountFilter.lessThan), ("=", AmountFilter.equal)] {
            if s.hasPrefix(op) {
                guard let v = num(s.dropFirst(op.count)) else { return nil }
                return make(v)
            }
        }
        if let r = s.range(of: "..") {
            let lhs = s[..<r.lowerBound], rhs = s[r.upperBound...]
            if lhs.isEmpty && rhs.isEmpty { return nil }
            let lo = lhs.isEmpty ? nil : num(lhs)
            let hi = rhs.isEmpty ? nil : num(rhs)
            if (!lhs.isEmpty && lo == nil) || (!rhs.isEmpty && hi == nil) { return nil }
            if let l = lo, let h = hi, l > h { return .between(h, l) }
            return .between(lo, hi)
        }
        return nil
    }

    /// `yyyy-MM` or `yyyy-MM-dd` with a valid month/day.
    static func searchDate(_ s: String) -> SearchDate? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, parts[0].count == 4,
              parts.dropFirst().allSatisfy({ (1...2).contains($0.count) }),
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), (1...12).contains(m) else { return nil }
        if parts.count == 2 { return SearchDate(year: y, month: m) }
        guard let d = Int(parts[2]) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC")!
        guard TextParsing.date(year: y, month: m, day: d, calendar: gregorian) != nil else { return nil }
        return SearchDate(year: y, month: m, day: d)
    }

    // MARK: - Matching

    static func normalizedTag(_ t: String) -> String {
        (t.hasPrefix("#") ? String(t.dropFirst()) : t).trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func textMatches(_ needle: String, _ txn: Transaction, _ ctx: SearchContext) -> Bool {
        var fields = [txn.merchant, txn.notes]
        fields += ctx.categoryNames(for: txn.categoryId)
        if let a = ctx.accountName(for: txn.accountId) { fields.append(a) }
        if let a = ctx.accountName(for: txn.toAccountId) { fields.append(a) }
        fields += txn.tags
        return fields.contains { $0.lowercased().contains(needle) }
    }

    static func matches(_ term: SearchTerm, _ txn: Transaction, _ ctx: SearchContext) -> Bool {
        switch term {
        case let .text(s):
            return textMatches(s, txn, ctx)
        case let .number(v, text):
            return txn.amount == v || textMatches(text, txn, ctx)
        case let .tag(t):
            return txn.tags.contains { normalizedTag($0) == t }
        case let .account(s):
            return [ctx.accountName(for: txn.accountId), ctx.accountName(for: txn.toAccountId)]
                .contains { $0?.lowercased().contains(s) == true }
        case let .category(s):
            return ctx.categoryNames(for: txn.categoryId).contains { $0.lowercased().contains(s) }
        case let .type(t):
            return txn.type == t
        case let .amount(f):
            return f.matches(txn.amount)
        case let .on(d):
            guard let i = d.interval(in: ctx.calendar) else { return false }
            return txn.date >= i.start && txn.date < i.end
        case let .after(d):
            guard let i = d.interval(in: ctx.calendar) else { return false }
            return txn.date >= i.start
        case let .before(d):
            guard let i = d.interval(in: ctx.calendar) else { return false }
            return txn.date < i.start
        }
    }
}

public enum Search {
    /// Transactions matching `query`, in their original order.
    public static func filter(_ txns: [Transaction], query: SearchQuery, context: SearchContext) -> [Transaction] {
        if query.isEmpty { return txns }
        return txns.filter { query.matches($0, context: context) }
    }

    public static func filter(_ txns: [Transaction], text: String, context: SearchContext) -> [Transaction] {
        filter(txns, query: SearchQuery.parse(text), context: context)
    }
}
