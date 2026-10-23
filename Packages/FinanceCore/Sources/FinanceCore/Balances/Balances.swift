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
    public var cashAndCredit: Decimal
    public var investments: Decimal
    /// The oldest anchor date among the non-archived value-tracked accounts that have a value.
    public var oldestValueDate: Date?
    /// Non-archived value-tracked accounts with no value yet (shown with the old formula).
    public var accountsWithoutValue: Int
    public var investmentAccounts: Int
}

public enum Balances {
    /// Balance of one account. Ordinary accounts: openingBalance + income − expense − transfersOut
    /// + transfersIn (a negative credit-card balance is the amount owed). A value-tracked account
    /// with a recorded value on or before `asOf`'s day: that value + transactions dated after its
    /// day (PORTFOLIO.md §4.2); without one, the ordinary formula. `asOf` (inclusive) limits to past
    /// transactions. `valuations` and `calendar` are required so no call site can forget them.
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
            if a.isValueTracked,
               let anchor = ValueHistory.anchor(accountId: a.id, valuations: valuations, asOf: asOf, calendar: calendar) {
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
            guard a.isValueTracked else { s.cashAndCredit += b; continue }
            s.investments += b
            s.investmentAccounts += 1
            if let anchor = ValueHistory.anchor(accountId: a.id, valuations: valuations, asOf: asOf, calendar: calendar) {
                s.oldestValueDate = min(s.oldestValueDate ?? anchor.valuation.date, anchor.valuation.date)
            } else {
                s.accountsWithoutValue += 1
            }
        }
        return s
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
