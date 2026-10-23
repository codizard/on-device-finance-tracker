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
    /// The value each value-tracked account's balance starts from (nil = none recorded yet).
    let anchors: [UUID: Valuation]

    init(accounts: [AccountRecord], transactions: [TransactionRecord], valuations: [ValuationRecord],
         calendar: Calendar = DashboardSnapshot.calendar) {
        let domainAccounts = accounts.toDomain()
        let domainTransactions = transactions.toDomain()
        let domainValuations = valuations.toDomain()
        balances = Balances.balances(accounts: domainAccounts, transactions: domainTransactions,
                                     valuations: domainValuations, calendar: calendar)
        summary = Balances.summary(accounts: domainAccounts, transactions: domainTransactions,
                                   valuations: domainValuations, calendar: calendar)
        var anchors: [UUID: Valuation] = [:]
        for account in domainAccounts where account.isValueTracked {
            anchors[account.id] = ValueHistory.anchor(accountId: account.id, valuations: domainValuations, asOf: nil,
                                                      calendar: calendar)?.valuation
        }
        self.anchors = anchors
    }
}
