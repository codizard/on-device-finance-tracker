import XCTest
@testable import FinanceCore

/// Accounts & net worth A1 "See the trend" (docs/requirements/ACCOUNTS_NET_WORTH.md §5.5, ACC-1…8,
/// ACC-GR-18): the derivation rules (an account counts from its start, an archived one until its
/// last activity), the now point = the headline, the chart start, the change text. Fixed clock:
/// nothing here reads today's date.
final class BalanceTrendTests: XCTestCase {
    private let cal = TestSupport.calendar
    /// "Now" for these tests: Oct 24, 2026, 15:00 UTC.
    private let now = TestSupport.date(2026, 10, 24, 15)

    private func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 9) -> Date { TestSupport.date(y, m, day, h) }
    private func dec(_ s: String) -> Decimal { TestSupport.dec(s) }

    private func expense(_ amount: String, _ date: Date, _ account: Account) -> Transaction {
        Transaction(date: date, amount: dec(amount), type: .expense, accountId: account.id)
    }

    private func income(_ amount: String, _ date: Date, _ account: Account) -> Transaction {
        Transaction(date: date, amount: dec(amount), type: .income, accountId: account.id)
    }

    private func transfer(_ amount: String, _ date: Date, from: Account, to: Account) -> Transaction {
        Transaction(date: date, amount: dec(amount), type: .transfer, accountId: from.id, toAccountId: to.id)
    }

    private func value(_ account: Account, _ date: Date, _ amount: String) -> Valuation {
        Valuation(accountId: account.id, date: date, value: dec(amount), createdAt: date, updatedAt: date)
    }

    private var window: DateInterval { Reports.trendInterval(now: now, calendar: cal) }

    private func net(_ accounts: [Account], _ txs: [Transaction], _ values: [Valuation] = [],
                     in interval: DateInterval? = nil) -> [BalancePoint] {
        Reports.netWorthOverTime(accounts: accounts, transactions: txs, valuations: values, in: interval ?? window,
                                 now: now, calendar: cal)
    }

    private func months(_ points: [BalancePoint]) -> [String] {
        points.map { $0.isNow ? "now" : String(TestSupport.ymd($0.month).prefix(7)) }
    }

    // MARK: ACC-4 account start

    /// ACC-4 acceptance: an account created Oct 1 2026 with an opening balance of $10,000 and no
    /// earlier rows adds nothing to Sep 2026 (before A1 it added $10,000 to every past month).
    func testAccountCountsOnlyFromItsStart() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 1000, createdAt: d(2026, 1, 5))
        let savings = Account(name: "Savings", type: .savings, openingBalance: 10_000, createdAt: d(2026, 10, 1))
        let txs = [expense("100", d(2026, 3, 10), checking)]
        let points = net([checking, savings], txs)
        // Chart from Jan 2026 (the earliest start), month ends Jan…Sep, then now.
        XCTAssertEqual(months(points), ["2026-01", "2026-02", "2026-03", "2026-04", "2026-05", "2026-06", "2026-07",
                                        "2026-08", "2026-09", "now"])
        XCTAssertEqual(points.first { months([$0]) == ["2026-09"] }?.balance, 900, "Sep: savings not counted yet")
        XCTAssertEqual(points.last?.balance, 10_900, "now: both")
        // The account's own series starts in its own month: only the now point here.
        let series = Reports.accountBalancesOverTime(accounts: [checking, savings], transactions: txs, valuations: [],
                                                     in: window, now: now, calendar: cal)
        XCTAssertEqual(months(series[1].points), ["now"])
        XCTAssertEqual(series[0].points.count, 10)
    }

    /// ACC-4: imported rows from 2024 on an account created today → it counts from 2024. A first
    /// transfer INTO the account (the other side) or a first recorded value starts it too.
    func testEarliestRowOrValueStartsTheAccount() {
        let card = Account(name: "Card", type: .creditCard, createdAt: d(2026, 10, 20))
        let brokerage = Account(name: "Brokerage", type: .investment, createdAt: d(2026, 10, 20))
        let checking = Account(name: "Checking", type: .checking, openingBalance: 500, createdAt: d(2026, 10, 20))
        let txs = [expense("40", d(2024, 11, 3), card),
                   transfer("200", d(2026, 2, 14), from: card, to: checking)]
        let values = [value(brokerage, d(2025, 12, 31, 12), "1000")]
        let activity = Reports.activity(accounts: [card, brokerage, checking], transactions: txs, valuations: values,
                                        calendar: cal)
        XCTAssertEqual(activity[card.id]?.start, d(2024, 11, 3, 0))
        XCTAssertEqual(activity[brokerage.id]?.start, d(2025, 12, 31, 0))
        XCTAssertEqual(activity[checking.id]?.start, d(2026, 2, 14, 0), "the receiving side of a transfer counts")
        let all = Reports.trendInterval(monthEnds: 36, now: now, calendar: cal)
        let points = net([card, brokerage, checking], txs, values, in: all)
        XCTAssertEqual(months(points).first, "2024-11", "the chart starts at the earliest start")
        XCTAssertEqual(points.first?.balance, -40)
        // Dec 2025: card −40 + brokerage 1,000 (its value); checking not started.
        XCTAssertEqual(points.first { months([$0]) == ["2025-12"] }?.balance, 960)
        // Feb 2026: card −240, brokerage 1,000, checking 500 + 200.
        XCTAssertEqual(points.first { months([$0]) == ["2026-02"] }?.balance, 1460)
    }

    // MARK: ACC-5 archived accounts

    /// ACC-5 acceptance: a closed card (last row Mar 2026, balance 0) archived → present Jan–Mar,
    /// absent Apr+; the headline is unchanged (archived accounts never count now). Before A1 an
    /// archived account was dropped from EVERY month.
    func testArchivedAccountCountsUntilTheMonthOfItsLastActivity() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 2000, createdAt: d(2026, 1, 1))
        var card = Account(name: "Old card", type: .creditCard, createdAt: d(2026, 1, 1))
        let txs = [expense("300", d(2026, 1, 12), card),
                   transfer("300", d(2026, 3, 2), from: checking, to: card)]
        let interval = DateInterval(start: d(2026, 1, 1, 0), end: d(2026, 6, 1, 0))
        let series = { Reports.accountBalancesOverTime(accounts: [checking, card], transactions: txs, valuations: [],
                                                       in: interval, now: self.now, calendar: self.cal) }
        XCTAssertEqual(months(series()[1].points), ["2026-01", "2026-02", "2026-03", "2026-04", "2026-05"],
                       "not archived: every month")
        card.isArchived = true
        XCTAssertEqual(months(series()[1].points), ["2026-01", "2026-02", "2026-03"])
        XCTAssertEqual(series()[1].points.map(\.balance), [-300, -300, 0])
        let points = net([checking, card], txs, in: interval)
        XCTAssertEqual(points.map(\.balance), [1700, 1700, 1700, 1700, 1700])
        // The headline (now point of the full window) excludes the archived card, as before.
        XCTAssertEqual(net([checking, card], txs).last?.balance,
                       Balances.summary(accounts: [checking, card], transactions: txs, valuations: [], calendar: cal).total)
        XCTAssertEqual(net([checking, card], txs).last?.balance, 1700)
    }

    /// §5.5 / N4: an archived account whose balance was NOT zero at its last activity drops out after
    /// that month — the chart steps down by that balance. One with no activity at all counts only in
    /// the month it started.
    func testArchivedAccountWithMoneyLeftStepsDownAfterItsLastMonth() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 1000, createdAt: d(2026, 1, 1))
        var savings = Account(name: "Old savings", type: .savings, openingBalance: 250, createdAt: d(2026, 1, 1))
        savings.isArchived = true
        var empty = Account(name: "Never used", type: .cash, openingBalance: 40, createdAt: d(2026, 2, 10))
        empty.isArchived = true
        let txs = [income("50", d(2026, 2, 20), savings)]
        let interval = DateInterval(start: d(2026, 1, 1, 0), end: d(2026, 5, 1, 0))
        let points = net([checking, savings, empty], txs, in: interval)
        XCTAssertEqual(months(points), ["2026-01", "2026-02", "2026-03", "2026-04"])
        // Jan: 1000 + 250. Feb: + 50 income and the unused cash (its start month only). Mar: step down by 300.
        XCTAssertEqual(points.map(\.balance), [1250, 1340, 1000, 1000])
        XCTAssertEqual(Reports.activity(accounts: [empty], transactions: [], valuations: [], calendar: cal)[empty.id]?
            .lastActivity, nil)
    }

    // MARK: ACC-6 / ACC-GR-18 the last point is the headline

    /// The now point equals `Balances.summary(…).total` exactly — with archived accounts, values,
    /// a future-dated row (counted by the headline too) and for every subset of accounts (the
    /// person filter passes the accounts in view).
    func testLastPointIsNowAndEqualsTheHeadline() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: dec("1200.10"), createdAt: d(2026, 2, 1),
                               owner: .me)
        let card = Account(name: "Card", type: .creditCard, createdAt: d(2026, 3, 1), owner: .partner)
        let brokerage = Account(name: "Brokerage", type: .investment, createdAt: d(2026, 1, 1), owner: .joint)
        var closed = Account(name: "Closed", type: .savings, openingBalance: 75, createdAt: d(2025, 5, 1), owner: .me)
        closed.isArchived = true
        let txs = [expense("45.67", d(2026, 4, 3), card), transfer("300", d(2026, 9, 1), from: checking, to: brokerage),
                   expense("19.99", d(2026, 11, 2), checking), // future-dated: the headline counts it
                   transfer("75", d(2026, 6, 1), from: closed, to: checking)]
        let values = [value(brokerage, d(2026, 8, 31, 12), "20000"), value(brokerage, d(2026, 10, 1, 12), "21000.55")]
        let all = [checking, card, brokerage, closed]
        for mask in 1..<(1 << all.count) {
            let subset = all.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            let points = net(subset, txs, values)
            let headline = Balances.summary(accounts: subset, transactions: txs, valuations: values, calendar: cal).total
            XCTAssertEqual(points.last?.isNow, true, "subset \(mask)")
            XCTAssertEqual(points.last?.balance, headline, "subset \(mask): last point = headline")
            XCTAssertEqual(points.last?.periodEnd, now)
            // Every account's own now point is its row balance.
            let rows = Balances.balances(accounts: subset, transactions: txs, valuations: values, calendar: cal)
            for s in Reports.accountBalancesOverTime(accounts: subset, transactions: txs, valuations: values, in: window,
                                                     now: now, calendar: cal) {
                let account = subset.first { $0.id == s.accountId }!
                if account.isArchived {
                    XCTAssertFalse(s.points.contains(where: \.isNow), "archived: no now point")
                } else {
                    XCTAssertEqual(s.points.last?.balance, rows[s.accountId], "\(account.name) now = its balance")
                }
            }
        }
    }

    /// Every month-end point of a counted account equals `Balances` at the month's last instant
    /// (the derivation changes which months count, never a number).
    func testMonthEndsEqualBalancesAtTheMonthsLastInstant() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 800, createdAt: d(2025, 11, 1))
        let brokerage = Account(name: "Brokerage", type: .investment, createdAt: d(2025, 11, 1))
        let txs = [income("2500", d(2026, 1, 31, 23), checking), expense("60", d(2026, 2, 1, 0), checking),
                   transfer("500", d(2026, 5, 6), from: checking, to: brokerage)]
        let values = [value(brokerage, d(2026, 4, 30, 12), "9000"), value(brokerage, d(2026, 7, 15, 12), "9800")]
        for s in Reports.accountBalancesOverTime(accounts: [checking, brokerage], transactions: txs, valuations: values,
                                                 in: window, now: now, calendar: cal) {
            let account = s.accountId == checking.id ? checking : brokerage
            for p in s.points where !p.isNow {
                XCTAssertEqual(p.balance, Balances.balance(of: account, transactions: txs, valuations: values, calendar: cal,
                                                           asOf: p.periodEnd.addingTimeInterval(-0.001)),
                               "\(account.name) \(TestSupport.ymd(p.month))")
            }
        }
    }

    // MARK: Chart window, start, fewer than two points

    /// ACC-1: the last 12 month ends + now (13 points) when the history is long enough; the current
    /// month has no month-end point (it hasn't ended).
    func testTrendWindowIsTwelveMonthEndsAndNow() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 100, createdAt: d(2023, 1, 1))
        let points = net([checking], [])
        XCTAssertEqual(points.count, 13)
        XCTAssertEqual(months(points).first, "2025-10")
        XCTAssertEqual(months(points).dropLast().last, "2026-09")
        XCTAssertEqual(points.filter(\.isNow).count, 1)
        XCTAssertEqual(window.end, d(2026, 11, 1, 0))
    }

    /// ACC-3: a fresh store with one account (started this month) has one point → no trend; the line
    /// names the month the chart starts. No accounts → no points at all.
    func testFewerThanTwoPointsHasNoTrendButAStartLine() {
        let cash = Account(name: "Cash", type: .cash, openingBalance: 60, createdAt: d(2026, 10, 2))
        let points = net([cash], [])
        XCTAssertEqual(months(points), ["now"])
        XCTAssertNil(BalanceTrend(points: points))
        XCTAssertEqual(BalanceTrend.startsText(start: points[0].month, calendar: cal),
                       "Your net worth chart starts in October 2026. Each month and each balance update adds to it.")
        XCTAssertEqual(net([], []), [])
    }

    // MARK: ACC-2 text and summary

    func testChangeTextIsSignedWithWords() {
        let money: (Decimal) -> String = { "$\($0)" }
        func trend(_ a: Decimal, _ b: Decimal) -> BalanceTrend {
            BalanceTrend(points: [BalancePoint(month: d(2025, 10, 1, 0), periodEnd: d(2025, 11, 1, 0), balance: a),
                                  BalancePoint(month: d(2026, 10, 1, 0), periodEnd: now, balance: b, isNow: true)])!
        }
        XCTAssertEqual(trend(100, 12_500).text(money: money, calendar: cal), "Up $12400 since Oct 2025")
        XCTAssertEqual(trend(100, -210).text(money: money, calendar: cal), "Down $310 since Oct 2025")
        XCTAssertEqual(trend(5, 5).text(money: money, calendar: cal), "No change since Oct 2025")
        let spoken: (Decimal) -> String = { $0 < 0 ? "negative $\(-$0)" : "$\($0)" }
        XCTAssertEqual(trend(50_000, 54_210).summary(title: "Net worth", spoken: spoken, calendar: cal),
                       "Net worth, up $4210 over 12 months, from $50000 at the end of October 2025 to $54210 now.")
        XCTAssertEqual(trend(100, -210).summary(title: "Net worth", spoken: spoken, calendar: cal),
                       "Net worth, down $310 over 12 months, from $100 at the end of October 2025 to negative $210 now.")
        // The text of a real series: first point → last point.
        let checking = Account(name: "Checking", type: .checking, openingBalance: 1000, createdAt: d(2026, 4, 3))
        let real = BalanceTrend(points: net([checking], [income("240", d(2026, 6, 1), checking)]))!
        XCTAssertEqual(real.text(money: money, calendar: cal), "Up $240 since Apr 2026")
        XCTAssertEqual(real.months(calendar: cal), 6)
    }

    // MARK: ACC-8 recorded points

    /// A month end or now point whose balance comes from a value recorded in that month is marked
    /// (drawn filled); others are derived (hollow). Cash-flow accounts have no recorded points in A1.
    func testPointsFromARecordedValueAreMarked() {
        let brokerage = Account(name: "Brokerage", type: .investment, createdAt: d(2026, 6, 1))
        let checking = Account(name: "Checking", type: .checking, createdAt: d(2026, 6, 1))
        let values = [value(brokerage, d(2026, 7, 20, 12), "5000"), value(brokerage, d(2026, 10, 2, 12), "5300"),
                      value(checking, d(2026, 8, 1, 12), "999")] // stale value of a non-investment: never used
        let series = Reports.accountBalancesOverTime(accounts: [brokerage, checking], transactions: [], valuations: values,
                                                     in: window, now: now, calendar: cal)
        XCTAssertEqual(months(series[0].points), ["2026-06", "2026-07", "2026-08", "2026-09", "now"])
        XCTAssertEqual(series[0].points.map(\.isRecorded), [false, true, false, false, true])
        XCTAssertEqual(series[0].points.map(\.balance), [0, 5000, 5000, 5000, 5300])
        XCTAssertEqual(series[1].points.map(\.isRecorded), [false, false, false, false, false])
        XCTAssertEqual(series[1].points.map(\.balance), [0, 0, 0, 0, 0], "a checking account ignores values")
    }
}
