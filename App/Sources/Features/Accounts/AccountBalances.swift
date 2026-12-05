import Foundation
import FinanceCore

/// Thin bridge from SwiftData records to FinanceCore's balance math. No arithmetic happens here:
/// it maps records to domain values and calls `Balances.balances` / `Balances.summary` (recorded
/// values of investment accounts included, PORTFOLIO.md §4.2).
struct AccountBalanceSnapshot {
    /// Balance per account id (archived accounts included, so their rows can show a balance too).
    let balances: [UUID: Decimal]
    /// Σ balances of non-archived accounts.
    var netWorth: Decimal { summary.total }
    /// Net worth split, and the data for "Investment values as of …".
    let summary: NetWorthSummary
    /// The point each account's balance starts from: an investment's latest value, any other
    /// account's latest balance update (A2); nil = none recorded yet.
    let anchors: [UUID: Valuation]
    /// Date of each account's latest transaction up to today ("Last transaction Oct 21").
    let latestTransactionDates: [UUID: Date]
    /// Net worth over the last 12 month ends + now (A1, `TrendSeries.netWorth`); the last point is
    /// `netWorth` (ACC-6).
    let netWorthPoints: [BalancePoint]

    init(accounts: [AccountRecord], transactions: [TransactionRecord], valuations: [ValuationRecord],
         now: Date = Date(), calendar: Calendar = DashboardSnapshot.calendar) {
        let domainAccounts = accounts.toDomain()
        let domainTransactions = transactions.toDomain()
        let domainValuations = valuations.toDomain()
        balances = Balances.balances(accounts: domainAccounts, transactions: domainTransactions,
                                     valuations: domainValuations, calendar: calendar)
        summary = Balances.summary(accounts: domainAccounts, transactions: domainTransactions,
                                   valuations: domainValuations, calendar: calendar)
        var anchors: [UUID: Valuation] = [:]
        for account in domainAccounts {
            // Its own family only: a value of an investment, a balance update of any other (A2).
            anchors[account.id] = ValueHistory.anchor(accountId: account.id, family: account.valuationFamily,
                                                      valuations: domainValuations, asOf: nil,
                                                      calendar: calendar)?.valuation
        }
        self.anchors = anchors
        netWorthPoints = TrendSeries.netWorth(accounts: domainAccounts, transactions: domainTransactions,
                                              valuations: domainValuations, now: now, calendar: calendar)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        latestTransactionDates = Balances.latestTransactionDates(transactions: domainTransactions,
                                                                 before: startOfTomorrow)
    }
}
