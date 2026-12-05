import XCTest
@testable import FinanceCore

/// Portfolio P1 — balances with recorded values (docs/requirements/PORTFOLIO.md §4.2 examples 1–9).
final class PortfolioBalancesTests: XCTestCase {
    private let cal = TestSupport.calendar
    // Fixed `createdAt` (2026-01-01): derived series count an account from its start (ACC-4), so
    // a default `Date()` would make the report tests depend on today's date.
    private let checking = Account(name: "Checking", type: .checking, openingBalance: 1000,
                                   createdAt: TestSupport.date(2026, 1, 1))
    private let brokerage = Account(name: "Brokerage", type: .investment, createdAt: TestSupport.date(2026, 1, 1),
                                    investmentKindRaw: "brokerage")

    private func value(_ account: Account, _ y: Int, _ m: Int, _ d: Int, _ amount: String,
                       updated: Date? = nil) -> Valuation {
        let date = TestSupport.date(y, m, d, 12)
        return Valuation(accountId: account.id, date: date, value: TestSupport.dec(amount),
                         createdAt: date, updatedAt: updated ?? date)
    }

    private func transfer(_ amount: String, _ y: Int, _ m: Int, _ d: Int, h: Int = 9,
                          from: Account, to: Account) -> Transaction {
        Transaction(date: TestSupport.date(y, m, d, h), amount: TestSupport.dec(amount), type: .transfer,
                    accountId: from.id, toAccountId: to.id)
    }

    private func balances(_ accounts: [Account], _ txs: [Transaction], _ values: [Valuation],
                          asOf: Date? = nil) -> [UUID: Decimal] {
        Balances.balances(accounts: accounts, transactions: txs, valuations: values, calendar: cal, asOf: asOf)
    }

    /// 1. No value yet: the old formula.
    func testNoValueUsesTheOrdinaryFormula() {
        let txs = [transfer("500", 2026, 10, 5, from: checking, to: brokerage)]
        XCTAssertEqual(balances([checking, brokerage], txs, [])[brokerage.id], 500)
    }

    /// 2. A transfer after the value raises it; net worth and spending don't move.
    func testTransferAfterValueAddsOnTop() {
        let values = [value(brokerage, 2026, 10, 1, "50000")]
        let base = Balances.netWorth(accounts: [checking, brokerage], transactions: [], valuations: values, calendar: cal)
        let txs = [transfer("500", 2026, 10, 5, from: checking, to: brokerage)]
        let map = balances([checking, brokerage], txs, values)
        XCTAssertEqual(map[brokerage.id], 50500)
        XCTAssertEqual(map[checking.id], 500)
        XCTAssertEqual(Balances.netWorth(accounts: [checking, brokerage], transactions: txs, valuations: values,
                                         calendar: cal), base)
        XCTAssertEqual(Balances.monthSummary(transactions: txs, month: TestSupport.date(2026, 10, 1), calendar: cal).expense, 0)
    }

    /// 3. A transfer on the value's own day is included in the value (end of day), even late that day.
    func testSameDayTransferIsIncluded() {
        let values = [value(brokerage, 2026, 10, 1, "50000")]
        let txs = [transfer("500", 2026, 10, 1, h: 23, from: checking, to: brokerage)]
        XCTAssertEqual(balances([checking, brokerage], txs, values)[brokerage.id], 50000)
        // The next day's first minute counts.
        var early = transfer("200", 2026, 10, 2, h: 0, from: checking, to: brokerage)
        early.date = TestSupport.date(2026, 10, 2, 0).addingTimeInterval(60)
        XCTAssertEqual(balances([checking, brokerage], txs + [early], values)[brokerage.id], 50200)
    }

    /// 4. HSA spending after its value lowers it and is spending.
    func testHSAExpenseAfterValue() {
        let hsa = Account(name: "HSA", type: .investment, investmentKindRaw: "hsa")
        let values = [value(hsa, 2026, 9, 30, "8000")]
        let bill = Transaction(date: TestSupport.date(2026, 10, 3), amount: 120, type: .expense, accountId: hsa.id)
        XCTAssertEqual(balances([hsa], [bill], values)[hsa.id], 7880)
        XCTAssertEqual(Balances.monthSummary(transactions: [bill], month: TestSupport.date(2026, 10, 1), calendar: cal).expense, 120)
    }

    /// 6. Archived accounts stay out of net worth, values or not.
    func testArchivedAccountExcluded() {
        var old = brokerage
        old.isArchived = true
        let values = [value(old, 2026, 10, 1, "50000")]
        XCTAssertEqual(Balances.netWorth(accounts: [checking, old], transactions: [], valuations: values, calendar: cal), 1000)
    }

    /// 7. asOf between two values: the earlier value + flows up to asOf.
    func testAsOfBetweenValues() {
        let values = [value(brokerage, 2026, 9, 1, "48000"), value(brokerage, 2026, 10, 1, "50000")]
        let txs = [transfer("300", 2026, 9, 10, from: checking, to: brokerage),
                   transfer("300", 2026, 9, 20, from: checking, to: brokerage)]
        let map = balances([checking, brokerage], txs, values, asOf: TestSupport.date(2026, 9, 15, 23))
        XCTAssertEqual(map[brokerage.id], 48300)
        XCTAssertEqual(balances([brokerage], txs, values)[brokerage.id], 50000)
        // Before the first value: the ordinary formula up to then.
        XCTAssertEqual(balances([brokerage], txs, values, asOf: TestSupport.date(2026, 8, 31))[brokerage.id], 0)
    }

    /// 8. Two values on one day: the later updatedAt wins; ties on updatedAt fall to the id.
    func testSameDayTieIsDeterministic() {
        let a = value(brokerage, 2026, 10, 1, "50000", updated: TestSupport.date(2026, 10, 1, 13))
        let b = value(brokerage, 2026, 10, 1, "51000", updated: TestSupport.date(2026, 10, 1, 14))
        XCTAssertEqual(balances([brokerage], [], [a, b])[brokerage.id], 51000)
        XCTAssertEqual(balances([brokerage], [], [b, a])[brokerage.id], 51000)
        var c = a; c.updatedAt = b.updatedAt
        let expected = c.id.uuidString > b.id.uuidString ? c.value : b.value
        XCTAssertEqual(balances([brokerage], [], [c, b])[brokerage.id], expected)
        XCTAssertEqual(balances([brokerage], [], [b, c])[brokerage.id], expected)
    }

    func testLoggedSinceTheValue() {
        let values = [value(brokerage, 2026, 10, 1, "50000")]
        let txs = [transfer("500", 2026, 10, 1, h: 22, from: checking, to: brokerage),
                   transfer("300", 2026, 10, 5, from: checking, to: brokerage),
                   Transaction(date: TestSupport.date(2026, 10, 6), amount: 20, type: .expense, accountId: brokerage.id)]
        let anchor = ValueHistory.anchor(accountId: brokerage.id, family: .value, valuations: values, asOf: nil, calendar: cal)!
        XCTAssertEqual(ValueHistory.loggedSince(anchor, accountId: brokerage.id, transactions: txs), 280)
    }

    /// 9. Values of an account that isn't an investment are ignored (and kept by the caller).
    func testNonInvestmentIgnoresValues() {
        var changed = brokerage
        changed.type = .checking
        let values = [value(changed, 2026, 10, 1, "50000")]
        XCTAssertEqual(balances([changed], [], values)[changed.id], 0)
        XCTAssertEqual(balances([brokerage], [], values)[brokerage.id], 50000)
    }

    /// Existing data is unchanged: with no values every balance is the old formula.
    func testNoValuesNoChange() {
        let card = Account(name: "Card", type: .creditCard)
        let txs = [transfer("250", 2026, 10, 2, from: checking, to: card),
                   Transaction(date: TestSupport.date(2026, 10, 3), amount: 40, type: .expense, accountId: card.id)]
        let map = balances([checking, card, brokerage], txs, [])
        XCTAssertEqual(map[checking.id], 750)
        XCTAssertEqual(map[card.id], 210)
        XCTAssertEqual(map[brokerage.id], 0)
    }

    func testSummarySplitsAndOldestValueDate() {
        let roth = Account(name: "Roth", type: .investment, owner: .partner, investmentKindRaw: "rothIRA")
        let ira = Account(name: "IRA", type: .investment)
        let values = [value(brokerage, 2026, 10, 1, "50000"), value(roth, 2026, 9, 1, "20000")]
        let s = Balances.summary(accounts: [checking, brokerage, roth, ira], transactions: [], valuations: values, calendar: cal)
        XCTAssertEqual(s.total, 71000)
        XCTAssertEqual(s.cashAndCredit, 1000)
        XCTAssertEqual(s.investments, 70000)
        XCTAssertEqual(s.investmentAccounts, 3)
        XCTAssertEqual(s.accountsWithoutValue, 1)
        XCTAssertEqual(s.oldestValueDate, TestSupport.date(2026, 9, 1, 12))
    }

    func testNormalizeRoundsToCents() {
        XCTAssertEqual(Valuation.normalize(TestSupport.dec("50000.004999")), TestSupport.dec("50000"))
        XCTAssertEqual(Valuation.normalize(TestSupport.dec("50000.005")), TestSupport.dec("50000.01"))
        XCTAssertEqual(Valuation.normalize(TestSupport.dec("999999999999.99")), TestSupport.dec("999999999999.99"))
    }

    func testKindIsKeptVerbatim() {
        let future = Account(name: "X", type: .investment, investmentKindRaw: "futureKind")
        XCTAssertNil(future.investmentKind)
        XCTAssertEqual(future.investmentKindRaw, "futureKind")
        XCTAssertEqual(brokerage.investmentKind, .brokerage)
    }

    /// Report series: a step between values, flows added after each value's day.
    func testReportsUseValues() {
        let values = [value(brokerage, 2026, 8, 31, "48000"), value(brokerage, 2026, 10, 1, "50000")]
        let txs = [transfer("300", 2026, 9, 6, from: checking, to: brokerage),
                   transfer("300", 2026, 10, 6, from: checking, to: brokerage)]
        let interval = DateInterval(start: TestSupport.date(2026, 7, 1, 0), end: TestSupport.date(2026, 11, 1, 0))
        let now = TestSupport.date(2026, 11, 1, 0) // every month of the interval has ended
        let series = Reports.accountBalancesOverTime(accounts: [checking, brokerage], transactions: txs, valuations: values,
                                                     in: interval, now: now, calendar: cal)
        // Jul: before any value → ordinary formula (0). Aug 31 value. Sep: + Sep 6. Oct: Oct 1 value + Oct 6.
        XCTAssertEqual(series[1].points.map(\.balance), [0, 48000, 48300, 50300])
        XCTAssertEqual(series[0].points.map(\.balance), [1000, 1000, 700, 400])
        let net = Reports.netWorthOverTime(accounts: [checking, brokerage], transactions: txs, valuations: values,
                                           in: interval, now: now, calendar: cal)
        XCTAssertEqual(net.map(\.balance), [1000, 49000, 49000, 50700])
        // Each point equals Balances at the month's last instant.
        for (i, p) in series[1].points.enumerated() {
            XCTAssertEqual(p.balance, Balances.balance(of: brokerage, transactions: txs, valuations: values, calendar: cal,
                                                       asOf: p.periodEnd.addingTimeInterval(-0.001)), "month \(i)")
        }
    }
}
