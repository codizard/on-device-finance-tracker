import XCTest
@testable import FinanceCore

/// Accounts & net worth A2 "Correct any balance" (docs/requirements/ACCOUNTS_NET_WORTH.md §5.2, §5.3,
/// §7.3): balance updates are `Valuation`s of the balance family (`sourceRaw` starting with
/// "balance"). Examples E1–E9 of §5.2, the family rule (ACC-GR-7, -16), signs (ACC-37) and the
/// sheet's / history's numbers. Fixed dates only (no "today").
final class BalanceUpdatesTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let t0 = TestSupport.date(2026, 1, 1)
    private lazy var checking = Account(name: "Checking", type: .checking, openingBalance: 1000, createdAt: t0)
    private lazy var savings = Account(name: "Savings", type: .savings, createdAt: t0)
    private lazy var card = Account(name: "Visa", type: .creditCard, createdAt: t0)

    private func update(_ account: Account, _ y: Int, _ m: Int, _ d: Int, _ amount: String,
                        source: String = Valuation.balanceSource, updated h: Int = 12) -> Valuation {
        Valuation(accountId: account.id, date: TestSupport.date(y, m, d, 12), value: TestSupport.dec(amount),
                  sourceRaw: source, createdAt: TestSupport.date(y, m, d, 12), updatedAt: TestSupport.date(y, m, d, h))
    }

    private func expense(_ account: Account, _ amount: String, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Transaction {
        Transaction(date: TestSupport.date(y, m, d, h), amount: TestSupport.dec(amount), type: .expense, accountId: account.id)
    }

    private func balance(_ a: Account, _ txs: [Transaction], _ vs: [Valuation], asOf: Date? = nil) -> Decimal {
        Balances.balance(of: a, transactions: txs, valuations: vs, calendar: cal, asOf: asOf)
    }

    // MARK: - The balance rule (§5.2, E1–E7)

    /// E1 + E2: an update anchors the balance; later transactions add on top; a transaction dated on
    /// or before the update's day, entered later, changes nothing (it is assumed included) — the
    /// update's "Not in your transactions" shrinks instead.
    func testUpdateAnchorsAndLaterTransactionsAdd() {
        var txs = [expense(checking, "400", 2026, 10, 5)]
        XCTAssertEqual(balance(checking, txs, []), 600, "old formula without an update")
        let u = update(checking, 2026, 10, 22, "558")
        XCTAssertEqual(balance(checking, txs, [u]), 558)
        let first = ValueHistory.entries(account: checking, valuations: [u], transactions: txs, calendar: cal)[0]
        XCTAssertEqual(first.appBalance, 600)
        XCTAssertEqual(first.otherChange, TestSupport.dec("-42"), "Not in your transactions: −$42.00")
        XCTAssertEqual(first.loggedFlows, 0)
        txs.append(expense(checking, "20", 2026, 10, 23))
        XCTAssertEqual(balance(checking, txs, [u]), 538, "E1: $20 dated Oct 23 → $538")
        // E2: $30 dated Oct 20, entered after the update: still $538 (the Oct 23 one counts).
        txs.append(expense(checking, "30", 2026, 10, 20))
        XCTAssertEqual(balance(checking, txs, [u]), 538)
        // An expense ON the update's day (late evening) is inside it too.
        txs.append(expense(checking, "7", 2026, 10, 22, 23))
        XCTAssertEqual(balance(checking, txs, [u]), 538)
        let shrunk = ValueHistory.entries(account: checking, valuations: [u], transactions: txs, calendar: cal)[0]
        XCTAssertEqual(shrunk.appBalance, 563, "1000 − 400 − 30 − 7")
        XCTAssertEqual(shrunk.otherChange, TestSupport.dec("-5"))
        // asOf before the update: the old formula for that day.
        XCTAssertEqual(balance(checking, txs, [u], asOf: TestSupport.date(2026, 10, 21, 23)), 570)
    }

    /// E3: a card owing $750 updated to "owe $803.10" (stored −803.10); a payment transfer of $803.10
    /// on Oct 25 → card $0.00, checking −$803.10, net worth unchanged by the transfer.
    func testCreditCardOweAndPayment() {
        var txs = [expense(card, "1250", 2026, 10, 3),
                   Transaction(date: TestSupport.date(2026, 10, 10), amount: 500, type: .transfer, accountId: checking.id,
                               toAccountId: card.id)]
        XCTAssertEqual(balance(card, txs, []), -750)
        let owe = BalanceUpdate.storedBalance(typed: TestSupport.dec("803.10"), type: .creditCard)
        XCTAssertEqual(owe, TestSupport.dec("-803.10"))
        let u = Valuation(accountId: card.id, date: TestSupport.date(2026, 10, 22, 12), value: owe,
                          sourceRaw: Valuation.balanceSource, createdAt: t0, updatedAt: t0)
        XCTAssertEqual(balance(card, txs, [u]), TestSupport.dec("-803.10"))
        let before = Balances.netWorth(accounts: [checking, card], transactions: txs, valuations: [u], calendar: cal)
        txs.append(Transaction(date: TestSupport.date(2026, 10, 25), amount: TestSupport.dec("803.10"), type: .transfer,
                               accountId: checking.id, toAccountId: card.id))
        XCTAssertEqual(balance(card, txs, [u]), 0)
        XCTAssertEqual(balance(checking, txs, [u]), TestSupport.dec("1000") - 500 - TestSupport.dec("803.10"))
        XCTAssertEqual(Balances.netWorth(accounts: [checking, card], transactions: txs, valuations: [u], calendar: cal), before)
    }

    /// E4 / ACC-GR-2 / ACC-GR-7 (rule 3): points of the other family are kept and never used — an
    /// investment changed to checking keeps exactly the old formula (stale values never anchor), and
    /// a checking account changed to investment doesn't turn its balance updates into market values.
    /// Changing back uses them again, to the cent.
    func testTypeChangedAccountUsesOnlyItsFamily() {
        var account = Account(name: "Was investment", type: .investment, openingBalance: 100, createdAt: t0)
        let values = [update(account, 2026, 9, 1, "50000", source: Valuation.manualSource),
                      update(account, 2026, 9, 2, "51000", source: Valuation.positionsFileSource),
                      update(account, 2026, 9, 3, "52000", source: Valuation.valuesFileSource),
                      update(account, 2026, 9, 4, "53000", source: "brokerFeedV9")]   // unknown = value family
        let txs = [expense(account, "10", 2026, 9, 10)]
        XCTAssertEqual(balance(account, txs, values), 52990)
        account.type = .checking
        XCTAssertEqual(balance(account, txs, values), 90, "values ignored: opening 100 − 10")
        let both = values + [update(account, 2026, 9, 20, "777")]
        XCTAssertEqual(balance(account, txs, both), 777, "its own balance update anchors")
        account.type = .investment
        XCTAssertEqual(balance(account, txs, both), 52990, "back: the values again; the update is unused")
        // The holdings view and the value history see only values.
        XCTAssertEqual(ValueHistory.entries(account: account, valuations: both, transactions: txs, calendar: cal).count, 4)
        account.type = .savings
        XCTAssertEqual(ValueHistory.entries(account: account, valuations: both, transactions: txs, calendar: cal)
            .map(\.valuation.value), [777])
    }

    /// E5: two updates on one day are one point, updated in place (same id, createdAt); the sheet
    /// says what it replaces.
    func testSameDayUpdateReplacesInPlace() {
        let u = update(checking, 2026, 10, 22, "558")
        let now = TestSupport.date(2026, 10, 22, 18)
        let again = ValueHistory.upsert(value: TestSupport.dec("560.004"), day: TestSupport.date(2026, 10, 22, 20),
                                        accountId: checking.id, source: Valuation.balanceSource, existing: [u],
                                        calendar: cal, now: now)
        XCTAssertEqual(again.id, u.id)
        XCTAssertEqual(again.createdAt, u.createdAt)
        XCTAssertEqual(again.value, 560)
        XCTAssertEqual(again.sourceRaw, Valuation.balanceSource)
        let facts = UpdateRowFacts.make(account: checking, transactions: [], valuations: [u],
                                        day: TestSupport.date(2026, 10, 22, 7), calendar: cal)
        XCTAssertEqual(facts.replaces?.id, u.id, "Replaces $558.00 you entered for Oct 22")
        XCTAssertNil(facts.difference(storedBalance: 560), "the replace line, not a difference")
    }

    /// E6: deleting the only update gives back the old formula exactly.
    func testDeletingTheOnlyUpdateRestoresTheOldFormula() {
        let txs = [expense(checking, "400", 2026, 10, 5)]
        let u = update(checking, 2026, 10, 22, "558")
        XCTAssertEqual(balance(checking, txs, [u]), 558)
        XCTAssertEqual(balance(checking, txs, [u].filter { $0.id != u.id }), 600)
    }

    /// E7: a transfer Checking → Savings dated Oct 22, both updated on Oct 22: inside both updates.
    func testTransferInsideBothUpdates() {
        let txs = [Transaction(date: TestSupport.date(2026, 10, 22, 15), amount: 200, type: .transfer,
                               accountId: checking.id, toAccountId: savings.id)]
        let vs = [update(checking, 2026, 10, 22, "800"), update(savings, 2026, 10, 22, "1200")]
        XCTAssertEqual(balance(checking, txs, vs), 800)
        XCTAssertEqual(balance(savings, txs, vs), 1200)
    }

    /// E9 / ACC-37 (N7): "What you owe" is stored as −owe EXACTLY; a typed negative is a credit.
    /// Every other type stores the balance as typed (an overdraft is negative).
    func testOweSignIsExact() {
        XCTAssertEqual(BalanceUpdate.storedBalance(typed: TestSupport.dec("-25.00"), type: .creditCard), 25)
        XCTAssertEqual(BalanceUpdate.storedBalance(typed: TestSupport.dec("803.10"), type: .creditCard),
                       TestSupport.dec("-803.10"))
        XCTAssertEqual(BalanceUpdate.storedBalance(typed: 0, type: .creditCard), 0)
        for type in [AccountType.checking, .savings, .cash, .other] {
            XCTAssertEqual(BalanceUpdate.storedBalance(typed: TestSupport.dec("-12.34"), type: type), TestSupport.dec("-12.34"))
            XCTAssertEqual(BalanceUpdate.storedBalance(typed: 50, type: type), 50)
        }
        XCTAssertEqual(BalanceUpdate.typedEquivalent(of: TestSupport.dec("-803.10"), type: .creditCard), TestSupport.dec("803.10"))
        XCTAssertTrue(BalanceUpdate.asksWhatYouOwe(.creditCard))
        XCTAssertFalse(BalanceUpdate.asksWhatYouOwe(.checking))
    }

    // MARK: - Family (§5.2 rule 1)

    /// Every `balance…` source is the balance family; every other source — also an unknown one
    /// (PORT-GR-9: unknown = manual) — is a value.
    func testFamilyIsTheSourcePrefix() {
        XCTAssertEqual(Valuation.family(ofSource: "balance"), .balance)
        XCTAssertEqual(Valuation.family(ofSource: "balanceScreenshot"), .balance)
        XCTAssertEqual(Valuation.family(ofSource: "balancesFile"), .balance)
        for source in ["manual", "positionsFile", "valuesFile", "valueScreenshot", "brokerFeedV9", "", "Balance"] {
            XCTAssertEqual(Valuation.family(ofSource: source), .value, source)
        }
        XCTAssertEqual(Account(name: "a", type: .investment).valuationFamily, .value)
        for type in AccountType.allCases where type != .investment {
            XCTAssertEqual(Account(name: "a", type: type).valuationFamily, .balance, "\(type)")
        }
    }

    // MARK: - History (§5.3, ACC-15)

    /// The first update is compared with the app's balance that day; later ones with the previous
    /// update, split into Logged and "Not in your transactions".
    func testHistoryEntriesOfBalanceUpdates() {
        let txs = [expense(checking, "400", 2026, 10, 5), expense(checking, "50", 2026, 10, 25),
                   Transaction(date: TestSupport.date(2026, 10, 28), amount: 300, type: .income, accountId: checking.id)]
        let vs = [update(checking, 2026, 10, 22, "558"), update(checking, 2026, 11, 1, "790")]
        let e = ValueHistory.entries(account: checking, valuations: vs, transactions: txs, calendar: cal)
        XCTAssertEqual(e.map(\.valuation.value), [790, 558])
        XCTAssertNil(e[0].appBalance)
        XCTAssertEqual(e[0].change, 232)
        XCTAssertEqual(e[0].loggedFlows, 250)
        XCTAssertEqual(e[0].otherChange, -18)
        XCTAssertEqual(e[1].appBalance, 600)
        XCTAssertEqual(e[1].otherChange, -42)
        // An investment's first value keeps no comparison (PORT-11 unchanged).
        let brokerage = Account(name: "B", type: .investment, createdAt: t0)
        let v = update(brokerage, 2026, 10, 1, "100", source: Valuation.manualSource)
        let first = ValueHistory.entries(account: brokerage, valuations: [v], transactions: [], calendar: cal)[0]
        XCTAssertNil(first.change)
        XCTAssertNil(first.appBalance)
    }

    /// ACC-13: the sheet's numbers. "In the app" is the balance for the END of the chosen day (later
    /// rows don't count); the difference is typed − that; a value of the other family that day is
    /// never what a Save replaces.
    func testSheetFactsDifferenceAndReplace() {
        let txs = [expense(checking, "400", 2026, 10, 5), expense(checking, "99", 2026, 10, 30)]
        let staleValue = update(checking, 2026, 10, 22, "50000", source: Valuation.manualSource)
        let facts = UpdateRowFacts.make(account: checking, transactions: txs, valuations: [staleValue],
                                        day: TestSupport.date(2026, 10, 22, 8), calendar: cal)
        XCTAssertEqual(facts.family, .balance)
        XCTAssertEqual(facts.appBalance, 600)
        XCTAssertNil(facts.replaces, "a value of that day is not this family's point")
        XCTAssertNil(facts.last)
        XCTAssertEqual(facts.difference(storedBalance: TestSupport.dec("557.999")), -42)
        let card = UpdateRowFacts.make(account: self.card, transactions: [expense(self.card, "803.10", 2026, 10, 1)],
                                       valuations: [], day: TestSupport.date(2026, 10, 22), calendar: cal)
        XCTAssertEqual(card.appBalance, TestSupport.dec("-803.10"))
        XCTAssertEqual(card.difference(storedBalance: BalanceUpdate.storedBalance(typed: 800, type: .creditCard)),
                       TestSupport.dec("3.10"))
        // An investment row: no difference line (its value is a market value).
        let brokerage = Account(name: "B", type: .investment, createdAt: t0)
        let inv = UpdateRowFacts.make(account: brokerage, transactions: [], valuations: [], day: TestSupport.date(2026, 10, 22),
                                      calendar: cal)
        XCTAssertNil(inv.difference(storedBalance: 5))
    }

    // MARK: - Net worth and charts (ACC-16, ACC-GR-18)

    /// ACC-16: an updated cash-flow account counts in Cash & credit; the "values as of" caption
    /// covers value-tracked accounts only (unchanged meaning).
    func testNetWorthSummaryCountsUpdatedCashAccounts() {
        let brokerage = Account(name: "B", type: .investment, createdAt: t0)
        let vs = [update(checking, 2026, 10, 22, "558"), update(brokerage, 2026, 9, 1, "1000", source: Valuation.manualSource)]
        let s = Balances.summary(accounts: [checking, brokerage, card], transactions: [], valuations: vs, calendar: cal)
        XCTAssertEqual(s.cashAndCredit, 558)
        XCTAssertEqual(s.investments, 1000)
        XCTAssertEqual(s.total, 1558)
        XCTAssertEqual(s.oldestValueDate, vs[1].date, "the balance update is not an investment value")
        XCTAssertEqual(s.investmentAccounts, 1)
        XCTAssertEqual(s.accountsWithoutValue, 0)
    }

    /// ACC-GR-18: balance updates flow into the ONE derivation — month ends are `Balances` at the
    /// month's last instant, the updated months are "recorded" (filled), the now point = the row.
    func testChartsFollowBalanceUpdates() {
        let now = TestSupport.date(2026, 12, 10, 12)
        let txs = [expense(checking, "400", 2026, 9, 5), expense(checking, "20", 2026, 11, 3)]
        let vs = [update(checking, 2026, 10, 22, "558")]
        let series = Reports.accountBalancesOverTime(accounts: [checking], transactions: txs, valuations: vs,
                                                     in: Reports.trendInterval(monthEnds: 6, now: now, calendar: cal),
                                                     now: now, calendar: cal)[0].points
        let byMonth = Dictionary(series.filter { !$0.isNow }.map { (TestSupport.ymd($0.month), $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byMonth["2026-09-01"]?.balance, 600)
        XCTAssertEqual(byMonth["2026-10-01"]?.balance, 558)
        XCTAssertEqual(byMonth["2026-10-01"]?.isRecorded, true)
        XCTAssertEqual(byMonth["2026-11-01"]?.balance, 538)
        XCTAssertEqual(byMonth["2026-11-01"]?.isRecorded, false)
        XCTAssertEqual(series.last?.isNow, true)
        XCTAssertEqual(series.last?.balance, balance(checking, txs, vs))
        for p in series where !p.isNow {
            XCTAssertEqual(p.balance, balance(checking, txs, vs, asOf: p.periodEnd.addingTimeInterval(-0.001)))
        }
        let net = Reports.netWorthOverTime(accounts: [checking], transactions: txs, valuations: vs,
                                           in: Reports.trendInterval(monthEnds: 6, now: now, calendar: cal), now: now,
                                           calendar: cal)
        XCTAssertEqual(net.last?.balance, 538)
        // A stale VALUE on the checking account changes no point (family rule in the series too).
        let stale = vs + [update(checking, 2026, 11, 20, "99999", source: Valuation.manualSource)]
        let withStale = Reports.accountBalancesOverTime(accounts: [checking], transactions: txs, valuations: stale,
                                                        in: Reports.trendInterval(monthEnds: 6, now: now, calendar: cal),
                                                        now: now, calendar: cal)[0].points
        XCTAssertEqual(withStale.map(\.balance), series.map(\.balance))
    }

    // MARK: - Chart scale (A2 NIT)

    /// One y-domain rule for every balance chart: near the data (not from $0), room on both sides,
    /// 0 only when the data reaches it; flat and single series get a visible band.
    func testChartDomainIsNearTheData() {
        func points(_ values: [Int]) -> [BalancePoint] {
            values.enumerated().map { i, v in
                BalancePoint(month: TestSupport.date(2026, i + 1, 1), periodEnd: TestSupport.date(2026, i + 2, 1),
                             balance: Decimal(v))
            }
        }
        let high = BalanceTrend.chartDomain(points([50_000, 52_000, 51_000, 54_000]))
        XCTAssertGreaterThan(high.lowerBound, 40_000, "near the data, not from $0")
        XCTAssertLessThanOrEqual(high.lowerBound, 50_000)
        XCTAssertGreaterThanOrEqual(high.upperBound, 54_000)
        XCTAssertLessThan(high.upperBound, 60_000)
        let crossing = BalanceTrend.chartDomain(points([-500, 1_000]))
        XCTAssertLessThan(crossing.lowerBound, -500)
        XCTAssertGreaterThan(crossing.upperBound, 1_000)
        let positiveFromNearZero = BalanceTrend.chartDomain(points([10, 10_000]))
        XCTAssertEqual(positiveFromNearZero.lowerBound, 0, "never below 0 for positive data")
        let negative = BalanceTrend.chartDomain(points([-9_000, -10]))
        XCTAssertEqual(negative.upperBound, 0, "never above 0 for negative data")
        let flat = BalanceTrend.chartDomain(points([1_000, 1_000]))
        XCTAssertLessThan(flat.lowerBound, 1_000)
        XCTAssertGreaterThan(flat.upperBound, 1_000)
        let zero = BalanceTrend.chartDomain(points([0, 0]))
        XCTAssertLessThan(zero.lowerBound, zero.upperBound)
        XCTAssertEqual(BalanceTrend.chartDomain([]), 0...1)
        XCTAssertEqual(BalanceTrend.niceStep(3), 5)
        XCTAssertEqual(BalanceTrend.niceStep(1_200), 2_000)
        XCTAssertEqual(BalanceTrend.niceStep(0.2), 0.2, accuracy: 1e-12)
    }

    /// A2 polish (sign-off NIT): a card's difference reads in what-you-owe terms — a higher balance
    /// is LESS owed; every other type keeps "Not in your transactions: ±$X".
    func testDifferenceTextSpeaksInOweTermsForCards() {
        let money: (Decimal) -> String = { "$\($0)" }
        let signed: (Decimal) -> String = { ($0 > 0 ? "+" : $0 < 0 ? "−" : "") + "$\(abs($0))" }
        XCTAssertEqual(BalanceUpdate.differenceText(TestSupport.dec("1245.58"), type: .creditCard, money: money, signed: signed),
                       "You owe $1245.58 less than the app shows")
        XCTAssertEqual(BalanceUpdate.differenceText(-3, type: .creditCard, than: "the app showed", money: money, signed: signed),
                       "You owe $3 more than the app showed")
        XCTAssertEqual(BalanceUpdate.differenceText(-42, type: .checking, money: money, signed: signed),
                       "Not in your transactions: −$42")
        XCTAssertEqual(BalanceUpdate.differenceText(0, type: .creditCard, money: money, signed: signed), "Matches your transactions.")
        XCTAssertEqual(BalanceUpdate.oweChangeText(710, since: "Oct 1", money: money), "Owe $710 less since Oct 1")
        XCTAssertEqual(BalanceUpdate.oweChangeText(-5, since: "Oct 1", money: money), "Owe $5 more since Oct 1")
        // The sheet's number for E3: the app owes 803.10, the bank says 750 → owe $53.10 less.
        let facts = UpdateRowFacts.make(account: card, transactions: [expense(card, "803.10", 2026, 10, 1)], valuations: [],
                                        day: TestSupport.date(2026, 10, 22), calendar: cal)
        let d = facts.difference(storedBalance: BalanceUpdate.storedBalance(typed: 750, type: .creditCard))!
        XCTAssertEqual(BalanceUpdate.differenceText(d, type: .creditCard, money: money, signed: signed),
                       "You owe $53.1 less than the app shows")
    }
}
