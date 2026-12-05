import Foundation

public struct MonthSummary: Hashable, Sendable {
    public var income: Decimal
    public var expense: Decimal
    public var net: Decimal { income - expense }

    public init(income: Decimal = 0, expense: Decimal = 0) {
        self.income = income
        self.expense = expense
    }
}

/// Net worth split for captions ("Investment values as of Sep 1", PORTFOLIO.md §4.2).
public struct NetWorthSummary: Hashable, Sendable {
    public var total: Decimal
    /// Checking, savings, cards, cash, other (and a type from a newer build, read as Other).
    public var cashAndCredit: Decimal
    public var investments: Decimal
    /// A3 (§5.4, ACC-26): the Property and Loans sections' subtotals (a loan's is negative).
    public var property: Decimal = 0
    public var loans: Decimal = 0
    /// "Assets $A · Debts −$D" (§5.4): Σ of the positive balances and Σ of the negative ones (≤ 0) —
    /// a card owing money and an overdraft are debts too. `assets + debts == total`.
    public var assets: Decimal = 0
    public var debts: Decimal = 0
    /// The oldest anchor date among the non-archived value-tracked accounts that have a value.
    public var oldestValueDate: Date?
    /// Non-archived value-tracked accounts with no value yet (shown with the old formula).
    public var accountsWithoutValue: Int
    public var investmentAccounts: Int
}

/// The sections of the Accounts page and the Dashboard Accounts card (§7.1, ACC-26), in this order.
public enum NetWorthSection: String, CaseIterable, Hashable, Sendable {
    case cashAndCredit
    case investments
    case property
    case loans

    public static func of(_ account: Account) -> NetWorthSection {
        switch account.type {
        case .investment: return .investments
        case .property: return .property
        case .loan: return .loans
        case .checking, .savings, .creditCard, .cash, .other: return .cashAndCredit
        }
    }

    public var title: String {
        switch self {
        case .cashAndCredit: return "Cash & credit"
        case .investments: return "Investments"
        case .property: return "Property"
        case .loans: return "Loans"
        }
    }
}

public enum Balances {
    /// Balance of one account (ACCOUNTS_NET_WORTH.md §5.2, generalising PORTFOLIO.md §4.2): the latest
    /// recorded point of the account's FAMILY (`Account.valuationFamily`: values for an investment
    /// account, balance updates for every other) on or before `asOf`'s day + transactions dated after
    /// that day; without one, the ordinary formula openingBalance + income − expense − transfersOut
    /// + transfersIn (a negative credit-card balance is the amount owed). Points of the other family
    /// are kept and never used (rule 3: stale values never anchor a checking account). `asOf`
    /// (inclusive) limits to past transactions. `valuations` and `calendar` are required so no call
    /// site can forget them.
    public static func balance(of account: Account, transactions: [Transaction], valuations: [Valuation],
                               calendar: Calendar, asOf: Date? = nil) -> Decimal {
        balances(accounts: [account], transactions: transactions, valuations: valuations,
                 calendar: calendar, asOf: asOf)[account.id] ?? account.openingBalance
    }

    /// Balance for every account keyed by account id (single pass over transactions).
    public static func balances(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                                calendar: Calendar, asOf: Date? = nil) -> [UUID: Decimal] {
        var result: [UUID: Decimal] = [:]
        /// First instant whose transactions count, per anchored account.
        var countsFrom: [UUID: Date] = [:]
        for a in accounts {
            if let anchor = ValueHistory.anchor(accountId: a.id, family: a.valuationFamily, valuations: valuations,
                                                asOf: asOf, calendar: calendar) {
                result[a.id] = anchor.valuation.value
                countsFrom[a.id] = anchor.nextDayStart
            } else {
                result[a.id] = a.openingBalance
            }
        }
        func add(_ amount: Decimal, to id: UUID, at date: Date) {
            guard result[id] != nil else { return }
            if let from = countsFrom[id], date < from { return }
            result[id]! += amount
        }
        for t in transactions {
            if let asOf, t.date > asOf { continue }
            switch t.type {
            case .income:
                add(t.amount, to: t.accountId, at: t.date)
            case .expense:
                add(-t.amount, to: t.accountId, at: t.date)
            case .transfer:
                add(-t.amount, to: t.accountId, at: t.date)
                if let to = t.toAccountId { add(t.amount, to: to, at: t.date) }
            }
        }
        return result
    }

    /// Σ balances of non-archived accounts.
    public static func netWorth(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                                calendar: Calendar, asOf: Date? = nil) -> Decimal {
        summary(accounts: accounts, transactions: transactions, valuations: valuations,
                calendar: calendar, asOf: asOf).total
    }

    /// Net worth with its cash/investment split and the data behind the "as of" caption.
    public static func summary(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                               calendar: Calendar, asOf: Date? = nil) -> NetWorthSummary {
        let active = accounts.filter { !$0.isArchived }
        let map = balances(accounts: active, transactions: transactions, valuations: valuations,
                           calendar: calendar, asOf: asOf)
        var s = NetWorthSummary(total: 0, cashAndCredit: 0, investments: 0, oldestValueDate: nil,
                                accountsWithoutValue: 0, investmentAccounts: 0)
        for a in active {
            let b = map[a.id] ?? 0
            s.total += b
            if b > 0 { s.assets += b } else { s.debts += b }
            switch NetWorthSection.of(a) {
            case .cashAndCredit: s.cashAndCredit += b; continue
            case .property: s.property += b; continue
            case .loans: s.loans += b; continue
            case .investments: break
            }
            s.investments += b
            s.investmentAccounts += 1
            if let anchor = ValueHistory.anchor(accountId: a.id, family: .value, valuations: valuations, asOf: asOf,
                                                calendar: calendar) {
                s.oldestValueDate = min(s.oldestValueDate ?? anchor.valuation.date, anchor.valuation.date)
            } else {
                s.accountsWithoutValue += 1
            }
        }
        return s
    }

    /// `ids` ordered by balance, most money first; debts (negative balances) last. Equal balances keep
    /// their order in `ids` (the list order). An id without a balance counts as 0. Display order
    /// only: nothing is stored.
    public static func orderedByBalance(_ ids: [UUID], balances: [UUID: Decimal]) -> [UUID] {
        ids.enumerated()
            .sorted { a, b in
                let x = balances[a.element] ?? 0, y = balances[b.element] ?? 0
                if x != y { return x > y }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    /// The date of each account's latest transaction (as from- or to-account) before `before`
    /// (exclusive; nil = no limit), for "Last transaction Oct 21" on an account row. Accounts with no such
    /// transaction have no entry. A future-dated transaction is not an update: pass the start of
    /// tomorrow.
    public static func latestTransactionDates(transactions: [Transaction], before: Date? = nil) -> [UUID: Date] {
        var result: [UUID: Date] = [:]
        func note(_ id: UUID, _ date: Date) {
            if let current = result[id], current >= date { return }
            result[id] = date
        }
        for t in transactions {
            if let before, t.date >= before { continue }
            note(t.accountId, t.date)
            if let to = t.toAccountId { note(to, t.date) }
        }
        return result
    }

    /// Income/expense for the calendar month containing `month`. Transfers are excluded.
    public static func monthSummary(transactions: [Transaction], month: Date, calendar: Calendar) -> MonthSummary {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return MonthSummary() }
        return summary(transactions: transactions, in: interval)
    }

    /// Income/expense for `[interval.start, interval.end)`. Transfers are excluded.
    public static func summary(transactions: [Transaction], in interval: DateInterval) -> MonthSummary {
        var s = MonthSummary()
        for t in transactions where t.date >= interval.start && t.date < interval.end {
            switch t.type {
            case .income: s.income += t.amount
            case .expense: s.expense += t.amount
            case .transfer: break
            }
        }
        return s
    }

    static func delta(of t: Transaction, for accountId: UUID) -> Decimal {
        var d: Decimal = 0
        switch t.type {
        case .income:
            if t.accountId == accountId { d += t.amount }
        case .expense:
            if t.accountId == accountId { d -= t.amount }
        case .transfer:
            if t.accountId == accountId { d -= t.amount }
            if t.toAccountId == accountId { d += t.amount }
        }
        return d
    }
}
