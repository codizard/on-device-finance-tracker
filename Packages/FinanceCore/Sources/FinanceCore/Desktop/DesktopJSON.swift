import Foundation

// DESKTOP1: the JSON the desktop page reads and posts (DATA_FORMAT.md "Open on desktop JSON" —
// internal and unstable: only this app's own page reads it; it may change in any build). Pure.
// Amounts are decimal TEXT ("1234.5") plus the phone's formatted text ("$1,234.50"), never floats.

public struct DesktopMoney: Codable, Hashable, Sendable {
    /// Canonical decimal text, e.g. "-12.5".
    public var value: String
    /// "$1,234.56" in the user's currency.
    public var text: String

    public init(_ value: Decimal, format: (Decimal) -> String) {
        self.value = "\(value)"
        self.text = format(value)
    }
}

public struct DesktopBudgetLine: Codable, Hashable, Sendable {
    public var category: String
    public var limit: DesktopMoney
    public var spent: DesktopMoney
    public var remaining: DesktopMoney
    /// "$42.10 left" / "$12.00 over".
    public var remainingText: String
    /// spent / limit, 0…1 (bar width only).
    public var fraction: Double
    /// under, approaching, over.
    public var status: String
}

public struct DesktopDashboard: Codable, Hashable, Sendable {
    /// "2026-11".
    public var month: String
    /// "November 2026".
    public var monthTitle: String
    public var spentThisMonth: DesktopMoney
    public var spentLastMonthToDate: DesktopMoney
    public var comparisonText: String
    public var budgets: [DesktopBudgetLine]
    public var netWorth: DesktopMoney
    public var reviewCount: Int
    public var isSample: Bool
}

public struct DesktopTransactionRow: Codable, Hashable, Sendable {
    public var id: String
    /// "2026-11-08" (the user's calendar day).
    public var date: String
    /// expense, income, transfer (a stored type this build doesn't know reads as expense).
    public var type: String
    /// Signed for display ("-$12.00", "+$1,250.00", "$300.00" for a transfer).
    public var amountText: String
    public var amount: String
    public var merchant: String
    public var category: String?
    public var account: String
    public var toAccount: String?
    public var notes: String
    public var tags: [String]
    public var needsReview: Bool
}

public struct DesktopTransactionList: Codable, Hashable, Sendable {
    public var month: String
    public var monthTitle: String
    public var rows: [DesktopTransactionRow]
    /// Rows matching the filter (rows holds at most `DesktopViews.maxRows`).
    public var matching: Int
    public var truncated: Bool
    public var spent: DesktopMoney
    public var received: DesktopMoney
}

public struct DesktopAccountRow: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// The stored raw type ("checking", "creditCard", …).
    public var type: String
    public var typeName: String
    public var owner: String
    public var institution: String
    public var balance: DesktopMoney
}

public struct DesktopAccountList: Codable, Hashable, Sendable {
    public var accounts: [DesktopAccountRow]
    public var netWorth: DesktopMoney
}

public struct DesktopBudgetList: Codable, Hashable, Sendable {
    public var month: String
    public var monthTitle: String
    public var budgets: [DesktopBudgetLine]
    public var totalLimit: DesktopMoney
    public var totalSpent: DesktopMoney
}

/// What the add form and the filters offer: active accounts and categories only.
public struct DesktopFormOptions: Codable, Hashable, Sendable {
    public struct Option: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        /// For categories: the top-level group's name ("Food"), nil for a top-level one / accounts.
        public var group: String?
        /// For categories: "expense", "income" or both — the types whose picker lists it first
        /// (`CategoryScope`). Empty for accounts.
        public var fits: [String]
    }

    public var accounts: [Option]
    public var categories: [Option]
    /// Today, "2026-11-08", for the form's date field.
    public var today: String
    public var currencyCode: String
    /// The months that have transactions, newest first ("2026-11"), for the month filter.
    public var months: [String]
}

/// The add form's POST body.
public struct DesktopAddTransaction: Hashable, Sendable {
    public var date: DateComponents
    public var amount: Decimal
    public var type: TransactionType
    public var merchant: String
    public var categoryId: UUID?
    public var accountId: UUID
    public var notes: String
    /// The browser already showed "Already saved on …" and the user chose to save anyway.
    public var confirmDuplicate: Bool

    public static let maxMerchantLength = 200
    public static let maxNotesLength = 2000

    public enum DecodeError: Error, Hashable, Sendable {
        case invalid(String)
        public var message: String { if case .invalid(let m) = self { return m }; return "" }
    }

    private struct Wire: Decodable {
        var date: String?
        var amount: String?
        var type: String?
        var merchant: String?
        var categoryId: String?
        var accountId: String?
        var notes: String?
        var confirmDuplicate: Bool?
    }

    /// Strict decode: every message is the one the browser shows next to the form.
    public static func decode(_ body: [UInt8]) -> Result<DesktopAddTransaction, DecodeError> {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(body)) else {
            return .failure(.invalid("The form couldn't be read. Reload the page and try again."))
        }
        guard let dateText = wire.date, let date = DesktopViews.parseDay(dateText) else {
            return .failure(.invalid("Enter a date."))
        }
        guard let amountText = wire.amount, let amount = parseAmount(amountText) else {
            return .failure(.invalid("Enter an amount, like 12.50."))
        }
        let type: TransactionType
        switch wire.type {
        case "expense": type = .expense
        case "income": type = .income
        default: return .failure(.invalid("Choose Expense or Income."))
        }
        guard let accountText = wire.accountId, let accountId = UUID(uuidString: accountText) else {
            return .failure(.invalid("Choose an account."))
        }
        var categoryId: UUID?
        if let c = wire.categoryId, !c.isEmpty {
            guard let id = UUID(uuidString: c) else { return .failure(.invalid("Choose a category.")) }
            categoryId = id
        }
        let merchant = (wire.merchant ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard merchant.count <= maxMerchantLength else { return .failure(.invalid("The merchant name is too long.")) }
        let notes = (wire.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard notes.count <= maxNotesLength else { return .failure(.invalid("The notes are too long.")) }
        return .success(DesktopAddTransaction(date: date, amount: amount, type: type, merchant: merchant,
                                              categoryId: categoryId, accountId: accountId, notes: notes,
                                              confirmDuplicate: wire.confirmDuplicate ?? false))
    }

    /// "12", "12.5", "12.50", "1,234.50" (commas as grouping only) → Decimal; > 0, ≤ 2 decimals, < 1e9.
    public static func parseAmount(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        let chars = Array(trimmed)
        guard !chars.isEmpty, chars.count <= 13 else { return nil }
        var seenDot = false, decimals = 0, intDigits = 0
        for c in chars {
            if c == "." {
                guard !seenDot else { return nil }
                seenDot = true
            } else if c.isASCII, c.isNumber {
                if seenDot { decimals += 1 } else { intDigits += 1 }
            } else {
                return nil
            }
        }
        guard intDigits >= 1 || decimals >= 1, intDigits <= 9, decimals <= 2, trimmed.last != "." || decimals > 0 else { return nil }
        guard let value = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
        return value
    }
}

/// What the add endpoint answers (the app's add path decides; the router maps it to JSON).
public enum DesktopAddOutcome: Hashable, Sendable {
    case saved(id: UUID, message: String)
    /// "Already saved on Oct 4 in Checking." — nothing saved; the browser asks, then posts again
    /// with `confirmDuplicate`.
    case duplicate(message: String)
    case invalid(message: String)
    /// App Lock is engaged on the phone.
    case locked
    /// A restore, import or erase is running (DataOperationGate held).
    case busy
    case failed(message: String)
}

/// Builds the JSON values from domain data (the same FinanceCore maths as the phone's screens).
public enum DesktopViews {
    public static let maxRows = 1000

    public struct Input {
        public var transactions: [Transaction]
        public var accounts: [Account]
        public var categories: [Category]
        public var budgets: [Budget]
        public var valuations: [Valuation]
        public var hasSampleData: Bool
        public var now: Date
        public var calendar: Calendar
        public var currencyCode: String
        public var format: (Decimal) -> String

        public init(transactions: [Transaction], accounts: [Account], categories: [Category], budgets: [Budget],
                    valuations: [Valuation], hasSampleData: Bool, now: Date, calendar: Calendar,
                    currencyCode: String, format: @escaping (Decimal) -> String) {
            self.transactions = transactions
            self.accounts = accounts
            self.categories = categories
            self.budgets = budgets
            self.valuations = valuations
            self.hasSampleData = hasSampleData
            self.now = now
            self.calendar = calendar
            self.currencyCode = currencyCode
            self.format = format
        }
    }

    public static func dashboard(_ input: Input) -> DesktopDashboard {
        let month = monthInterval(containing: input.now, calendar: input.calendar)
        let comparison = MonthComparison.compare(transactions: input.transactions, month: input.now, calendar: input.calendar)
        let net = Balances.summary(accounts: input.accounts, transactions: input.transactions,
                                   valuations: input.valuations, calendar: input.calendar).total
        return DesktopDashboard(
            month: monthKey(month.start, calendar: input.calendar),
            monthTitle: monthTitle(month.start, calendar: input.calendar),
            spentThisMonth: DesktopMoney(comparison.currentExpense, format: input.format),
            spentLastMonthToDate: DesktopMoney(comparison.previousExpense, format: input.format),
            comparisonText: comparison.previousExpense > 0
                ? "vs \(input.format(comparison.previousExpense)) by this day last month" : "Nothing by this day last month",
            budgets: budgetLines(input, month: input.now),
            netWorth: DesktopMoney(net, format: input.format),
            reviewCount: input.transactions.filter(\.needsReview).count,
            isSample: input.hasSampleData)
    }

    public struct TransactionFilter: Hashable, Sendable {
        /// The month's first day (any day in it).
        public var month: Date
        public var accountId: UUID?
        public var categoryId: UUID?
        /// Case-insensitive, every word must appear in the merchant, notes, category, account or tags.
        public var text: String

        public init(month: Date, accountId: UUID? = nil, categoryId: UUID? = nil, text: String = "") {
            self.month = month
            self.accountId = accountId
            self.categoryId = categoryId
            self.text = text
        }

        /// From the query string (`month=2026-11&account=<uuid>&category=<uuid>&q=text`); an
        /// invalid or missing month is this month, an invalid id is ignored... except that an id
        /// that doesn't parse filters to nothing (never "everything" by mistake).
        public static func from(query: [String: String], now: Date, calendar: Calendar) -> TransactionFilter {
            let month = query["month"].flatMap { DesktopViews.parseMonth($0, calendar: calendar) } ?? now
            func id(_ key: String) -> UUID? {
                guard let raw = query[key], !raw.isEmpty else { return nil }
                return UUID(uuidString: raw) ?? UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            }
            return TransactionFilter(month: month, accountId: id("account"), categoryId: id("category"),
                                     text: String((query["q"] ?? "").prefix(200)))
        }
    }

    public static func transactions(_ input: Input, filter: TransactionFilter) -> DesktopTransactionList {
        let cal = input.calendar
        let month = monthInterval(containing: filter.month, calendar: cal)
        let accountNames = Dictionary(input.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let categoryNames = Dictionary(input.categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // A parent category's filter includes its children (like the phone's category filter).
        var categoryIds: Set<UUID>?
        if let c = filter.categoryId {
            categoryIds = Set([c] + input.categories.filter { $0.parentId == c }.map(\.id))
        }
        let words = filter.text.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let matching = input.transactions.filter { t in
            guard t.date >= month.start, t.date < month.end else { return false }
            if let a = filter.accountId, t.accountId != a, t.toAccountId != a { return false }
            if let ids = categoryIds { guard let c = t.categoryId, ids.contains(c) else { return false } }
            if !words.isEmpty {
                let hay = ([t.merchant, t.notes, t.categoryId.flatMap { categoryNames[$0] } ?? "",
                            accountNames[t.accountId] ?? "", t.toAccountId.flatMap { accountNames[$0] } ?? ""] + t.tags)
                    .joined(separator: " ").lowercased()
                guard words.allSatisfy({ hay.contains($0) }) else { return false }
            }
            return true
        }.sorted { ($0.date, $0.createdAt, $0.id.uuidString) > ($1.date, $1.createdAt, $1.id.uuidString) }

        var spent: Decimal = 0, received: Decimal = 0
        for t in matching {
            if t.type == .expense { spent += t.amount }
            if t.type == .income { received += t.amount }
        }
        let rows = matching.prefix(maxRows).map { t -> DesktopTransactionRow in
            let magnitude = input.format(t.amount)
            let signed: String
            switch t.type {
            case .expense: signed = "-" + magnitude
            case .income: signed = "+" + magnitude
            case .transfer: signed = magnitude
            }
            return DesktopTransactionRow(
                id: t.id.uuidString, date: dayKey(t.date, calendar: cal), type: t.type.rawValue,
                amountText: signed, amount: "\(t.amount)", merchant: t.merchant,
                category: t.categoryId.flatMap { categoryNames[$0] }, account: accountNames[t.accountId] ?? "",
                toAccount: t.toAccountId.flatMap { accountNames[$0] }, notes: t.notes, tags: t.tags,
                needsReview: t.needsReview)
        }
        return DesktopTransactionList(month: monthKey(month.start, calendar: cal), monthTitle: monthTitle(month.start, calendar: cal),
                                      rows: Array(rows), matching: matching.count, truncated: matching.count > maxRows,
                                      spent: DesktopMoney(spent, format: input.format),
                                      received: DesktopMoney(received, format: input.format))
    }

    public static func accounts(_ input: Input) -> DesktopAccountList {
        let active = input.accounts.filter { !$0.isArchived }
            .sorted { ($0.sortOrder, $0.createdAt, $0.id.uuidString) < ($1.sortOrder, $1.createdAt, $1.id.uuidString) }
        let balances = Balances.balances(accounts: active, transactions: input.transactions, valuations: input.valuations,
                                         calendar: input.calendar)
        let net = Balances.summary(accounts: input.accounts, transactions: input.transactions,
                                   valuations: input.valuations, calendar: input.calendar).total
        let rows = active.map { a in
            DesktopAccountRow(id: a.id.uuidString, name: a.name, type: a.typeRaw, typeName: typeName(a.type),
                              owner: a.owner.rawValue, institution: a.institution,
                              balance: DesktopMoney(balances[a.id] ?? a.openingBalance, format: input.format))
        }
        return DesktopAccountList(accounts: rows, netWorth: DesktopMoney(net, format: input.format))
    }

    public static func budgets(_ input: Input, month: Date) -> DesktopBudgetList {
        let interval = monthInterval(containing: month, calendar: input.calendar)
        let lines = budgetLines(input, month: month, limit: nil)
        var limit: Decimal = 0, spent: Decimal = 0
        let active = Set(input.categories.filter { !$0.isArchived }.map(\.id))
        let calculator = BudgetCalculator(calendar: input.calendar)
        for b in input.budgets where active.contains(b.categoryId) {
            limit += b.monthlyLimit
            spent += calculator.progress(for: b, categories: input.categories, transactions: input.transactions, month: month).spent
        }
        return DesktopBudgetList(month: monthKey(interval.start, calendar: input.calendar),
                                 monthTitle: monthTitle(interval.start, calendar: input.calendar), budgets: lines,
                                 totalLimit: DesktopMoney(limit, format: input.format),
                                 totalSpent: DesktopMoney(spent, format: input.format))
    }

    public static func formOptions(_ input: Input) -> DesktopFormOptions {
        let accounts = input.accounts.filter { !$0.isArchived }
            .sorted { ($0.sortOrder, $0.createdAt, $0.id.uuidString) < ($1.sortOrder, $1.createdAt, $1.id.uuidString) }
            .map { DesktopFormOptions.Option(id: $0.id.uuidString, name: $0.name, group: nil, fits: []) }
        let active = input.categories.filter { !$0.isArchived }
        let byId = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let expense = Set(CategoryScope.split(categories: active, type: .expense, history: input.transactions).fitting)
        let income = Set(CategoryScope.split(categories: active, type: .income, history: input.transactions).fitting)
        func groupId(_ c: Category) -> UUID { c.parentId.flatMap { byId[$0] != nil ? $0 : nil } ?? c.id }
        let ordered = active.sorted { a, b in
            let ga = byId[groupId(a)]!, gb = byId[groupId(b)]!
            if ga.id != gb.id { return (ga.sortOrder, ga.name, ga.id.uuidString) < (gb.sortOrder, gb.name, gb.id.uuidString) }
            if a.parentId == nil || b.parentId == nil { return a.parentId == nil && b.parentId != nil }
            return (a.sortOrder, a.name, a.id.uuidString) < (b.sortOrder, b.name, b.id.uuidString)
        }
        let categories = ordered.map { c -> DesktopFormOptions.Option in
            let g = groupId(c)
            var fits: [String] = []
            if expense.contains(g) { fits.append("expense") }
            if income.contains(g) { fits.append("income") }
            return DesktopFormOptions.Option(id: c.id.uuidString, name: c.name, group: g == c.id ? nil : byId[g]?.name, fits: fits)
        }
        var monthSet = Set<String>()
        for t in input.transactions { monthSet.insert(monthKey(t.date, calendar: input.calendar)) }
        monthSet.insert(monthKey(input.now, calendar: input.calendar))
        return DesktopFormOptions(accounts: accounts, categories: categories, today: dayKey(input.now, calendar: input.calendar),
                                  currencyCode: input.currencyCode, months: monthSet.sorted(by: >))
    }

    // MARK: Helpers

    static func budgetLines(_ input: Input, month: Date, limit: Int? = 3) -> [DesktopBudgetLine] {
        let active = Dictionary(input.categories.filter { !$0.isArchived }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let calculator = BudgetCalculator(calendar: input.calendar)
        let progress = input.budgets.filter { active[$0.categoryId] != nil }
            .map { calculator.progress(for: $0, categories: input.categories, transactions: input.transactions, month: month) }
            .sorted { l, r in
                if l.fraction != r.fraction { return l.fraction > r.fraction }
                return (active[l.budget.categoryId]?.name ?? "", l.budget.id.uuidString)
                    < (active[r.budget.categoryId]?.name ?? "", r.budget.id.uuidString)
            }
        let shown = limit.map { Array(progress.prefix($0)) } ?? progress
        return shown.map { p in
            DesktopBudgetLine(
                category: active[p.budget.categoryId]?.name ?? "",
                limit: DesktopMoney(p.budget.monthlyLimit, format: input.format),
                spent: DesktopMoney(p.spent, format: input.format),
                remaining: DesktopMoney(p.remaining, format: input.format),
                remainingText: p.remaining < 0 ? "\(input.format(-p.remaining)) over" : "\(input.format(p.remaining)) left",
                fraction: min(max(NSDecimalNumber(decimal: p.fraction).doubleValue, 0), 1),
                status: p.status.rawValue)
        }
    }

    static func typeName(_ type: AccountType) -> String {
        switch type {
        case .checking: return "Checking"
        case .savings: return "Savings"
        case .creditCard: return "Credit card"
        case .cash: return "Cash"
        case .investment: return "Investment"
        case .loan: return "Loan"
        case .property: return "Property"
        case .other: return "Other"
        }
    }

    public static func monthInterval(containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: calendar.startOfDay(for: date), duration: 86_400)
    }

    public static func monthKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func monthTitle(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        let names = calendar.standaloneMonthSymbols
        let index = (c.month ?? 1) - 1
        return "\(names.indices.contains(index) ? names[index] : "") \(c.year ?? 0)"
    }

    /// "2026-11" → a date in that month (the 1st, noon) in `calendar`; nil when invalid.
    public static func parseMonth(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), (1900...9999).contains(y), (1...12).contains(m) else { return nil }
        return calendar.date(from: DateComponents(year: y, month: m, day: 1, hour: 12))
    }

    /// "2026-11-08" → year / month / day components (validated as a real day); nil when invalid.
    public static func parseDay(_ text: String) -> DateComponents? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1900...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(identifier: "UTC")!
        let comps = DateComponents(year: y, month: m, day: d)
        guard let date = gregorian.date(from: comps),
              gregorian.dateComponents([.year, .month, .day], from: date) == DateComponents(year: y, month: m, day: d)
        else { return nil }
        return comps
    }

    public static func encode<T: Encodable>(_ value: T) -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Array((try? encoder.encode(value)) ?? Data("{}".utf8))
    }
}
