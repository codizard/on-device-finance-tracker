import XCTest
@testable import FinanceCore

/// Portfolio P3 — Performance: gains only from the file's cost basis (N of M, never a guessed
/// basis), the conservative asset-class mapping, the change split between two recorded values,
/// and Reports' "Investments over time" (one derivation).
final class PerformanceTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let checking = Account(name: "Checking", type: .checking)
    private let brokerage = Account(name: "Brokerage", type: .investment, investmentKindRaw: "brokerage")
    private let roth = Account(name: "Roth", type: .investment, investmentKindRaw: "rothIRA")
    private let valuationId = UUID()

    private func dec(_ s: String) -> Decimal { TestSupport.dec(s) }

    private func holding(_ symbol: String, _ name: String = "", value: String, basis: String = "",
                         kind: String = HoldingKind.security.rawValue, account: Account? = nil,
                         valuation: UUID? = nil, order: Int = 0) -> Holding {
        Holding(valuationId: valuation ?? valuationId, accountId: (account ?? brokerage).id, symbol: symbol, name: name,
                value: dec(value), costBasisText: basis, kindRaw: kind, sortOrder: order,
                createdAt: TestSupport.date(2026, 10, 1))
    }

    private func value(_ account: Account, _ y: Int, _ m: Int, _ d: Int, _ amount: String, id: UUID = UUID(),
                       updated h: Int = 12, source: String = Valuation.manualSource) -> Valuation {
        Valuation(id: id, accountId: account.id, date: TestSupport.date(y, m, d, 12), value: dec(amount), sourceRaw: source,
                  createdAt: TestSupport.date(y, m, d, 12), updatedAt: TestSupport.date(y, m, d, h))
    }

    // MARK: Gains (table)

    func testHoldingGainTable() {
        // (value, stored basis text, expected gain, expected percent text; nil = no gain shown)
        let rows: [(String, String, String?, String?)] = [
            ("52104.10", "42000", "10104.1", "+24.1%"),               // with basis
            ("100", "", nil, nil),                                      // no basis: "—"
            ("900.00", "1000", "-100", "\u{2212}10.0%"),                // a loss
            ("-120.50", "-100", "-20.5", "\u{2212}20.5%"),             // negative value and basis (short)
            ("250", "0", "250", nil),                                   // zero basis: gain, no percent
            ("10", "not a number", nil, nil),                           // unreadable stored text: never guessed
            ("1000.00", "3999.999999999999", "-2999.999999999999", "\u{2212}75.0%"),
        ]
        for (v, basis, gain, percent) in rows {
            let g = Performance.gain(of: holding("X", value: v, basis: basis))
            XCTAssertEqual(g.gain, gain.map(dec), "\(v) / \(basis)")
            XCTAssertEqual(g.gainFraction.map { Performance.percentText($0) }, percent, "\(v) / \(basis)")
            if gain == nil { XCTAssertNil(g.gainFraction) }
        }
    }

    /// The v0.5 fixture's 38-digit basis is read exactly (never through Double) and the gain is exact.
    func testThirtyEightDigitBasisIsExact() throws {
        let basisText = "98765432109876543210.123456789012345678"
        XCTAssertEqual(DecimalText.significantDigits(basisText), 38)
        let g = Performance.gain(of: holding("VTI", value: "52104.10", basis: basisText))
        let basis = try XCTUnwrap(g.costBasis)
        XCTAssertEqual(basis.description, basisText, "exact to the last digit")
        XCTAssertEqual(g.gain?.description, "-98765432109876491106.023456789012345678")
        XCTAssertEqual(try XCTUnwrap(g.gain) + basis, dec("52104.10"), "gain + basis = value, exactly")
        XCTAssertEqual(g.gainFraction.map { Performance.percentText($0) }, "\u{2212}100.0%")
        // The other fixture value, also 38 digits.
        let other = Performance.gain(of: holding("VTI", value: "1", basis: "12345678901234567890.123456789012345678"))
        XCTAssertEqual(other.costBasis?.description, "12345678901234567890.123456789012345678")
    }

    /// Mixed: N of M counts only securities; cash and pending lines are never in M and never in the
    /// totals; the account gain is over the N holdings with a basis only.
    func testSummaryCountsNOfMAndNeverGuesses() {
        let hs = [
            holding("VTI", value: "52104.10", basis: "42000"),
            holding("VXUS", value: "20310.55", basis: "21000.55"),
            holding("AAPL", value: "9876.00"),                                   // no basis
            holding("", "Some Bond", value: "5000", basis: "abc"),                // unreadable → no basis
            holding("SPAXX", "Government Money Market", value: "4210.11", basis: "4210.11",
                    kind: HoldingKind.cash.rawValue),
            holding("", "Pending activity", value: "-120.00", kind: HoldingKind.pending.rawValue),
        ]
        let s = Performance.summary(hs)
        XCTAssertEqual(s.holdingsWithBasis, 2)
        XCTAssertEqual(s.holdingsCounted, 4)
        XCTAssertEqual(s.costBasis, dec("63000.55"))
        XCTAssertEqual(s.value, dec("72414.65"))
        XCTAssertEqual(s.gain, dec("9414.1"))
        XCTAssertEqual(s.gainFraction.map { Performance.percentText($0) }, "+14.9%")
        XCTAssertFalse(s.isComplete)
        XCTAssertEqual(s.coverageText, "Gain for 2 of 4 holdings")
        XCTAssertFalse(Performance.gain(of: hs[4]).countsForGain)
        XCTAssertNil(Performance.gain(of: hs[4]).gain, "cash never has a gain")

        XCTAssertEqual(Performance.summary([hs[0]]).coverageText, "Gain for 1 holding")
        XCTAssertEqual(Performance.summary(Array(hs[0...1])).coverageText, "Gain for all 2 holdings")
        let none = Performance.summary([hs[2], hs[4]])
        XCTAssertFalse(none.hasGain)
        XCTAssertNil(none.gainFraction)
        XCTAssertEqual(none.coverageText, "No cost basis in your positions files")
        XCTAssertEqual(Performance.summary([]), .empty)
    }

    /// Across accounts: only each non-archived investment account's LATEST positions count.
    func testSummaryAcrossAccountsUsesLatestPositions() {
        let oldV = value(brokerage, 2026, 9, 1, "1000", source: Valuation.positionsFileSource)
        let newV = value(brokerage, 2026, 10, 1, "1500", source: Valuation.positionsFileSource)
        let rothV = value(roth, 2026, 10, 2, "300", source: Valuation.positionsFileSource)
        var archived = Account(name: "Old", type: .investment)
        archived.isArchived = true
        let archivedV = value(archived, 2026, 10, 1, "99", source: Valuation.positionsFileSource)
        let hs = [
            holding("VTI", value: "1000", basis: "1", valuation: oldV.id),   // older day: not used
            holding("VTI", value: "1500", basis: "1200", valuation: newV.id),
            holding("VOO", value: "300", valuation: rothV.id).with(account: roth),
            holding("X", value: "99", basis: "1", valuation: archivedV.id).with(account: archived),
        ]
        let s = Performance.summary(accounts: [brokerage, roth, archived, checking], valuations: [oldV, newV, rothV, archivedV],
                                    holdings: hs, calendar: cal)
        XCTAssertEqual(s.holdingsWithBasis, 1)
        XCTAssertEqual(s.holdingsCounted, 2)
        XCTAssertEqual(s.gain, 300)
        XCTAssertEqual(s.coverageText, "Gain for 1 of 2 holdings")
    }

    func testPercentTextRoundsForDisplayOnly() {
        XCTAssertEqual(Performance.percentText(dec("0.12345")), "+12.3%")
        XCTAssertEqual(Performance.percentText(dec("0.12355")), "+12.4%")
        XCTAssertEqual(Performance.percentText(dec("-0.0004")), "0.0%", "rounds to zero: no sign")
        XCTAssertEqual(Performance.percentText(dec("2")), "+200.0%")
        XCTAssertEqual(Performance.percentText(dec("0.5"), digits: 0), "+50%")
        XCTAssertEqual(Performance.shareText(dec("0.25")), "25.0%")
    }

    // MARK: Allocation mapping (table)

    func testAssetClassMappingIsConservative() {
        let rows: [(String, String, String, AssetClass)] = [
            ("VTI", "Vanguard Total Stock Market ETF", "security", .etfs),
            ("BND", "Vanguard Total Bond Market ETF", "security", .bonds),
            ("", "ISHARES 20+ YEAR TREASURY BOND ETF", "security", .bonds),
            ("AAPL", "Apple Inc", "security", .stocks),
            ("MSFT", "MICROSOFT CORP COM", "security", .stocks),
            ("BABA", "Alibaba Group Holding Ltd ADR", "security", .stocks),
            ("GOOGL", "Alphabet Inc Class A", "security", .stocks),
            ("AGTHX", "American Funds Growth Fund of America Class A", "security", .other),   // a fund, never a stock
            ("VFIAX", "Vanguard 500 Index Admiral", "security", .other),                      // mutual fund: not guessed
            ("", "Vanguard Target Retirement 2050", "security", .other),
            ("COWZ", "PACER US CASH COWS ETF", "security", .etfs),                            // cash words, still an ETF
            ("SPAXX", "Fidelity Government Money Market", "security", .cash),
            ("", "Schwab Value Advantage Money Market", "security", .cash),
            ("SPAXX", "Held in money market", "cash", .cash),
            ("", "Pending activity", "pending", .cash),
            ("BTC", "Bitcoin", "security", .other),
            ("ZZZZ", "", "security", .other),                                                 // symbol only: unknown
            ("", "", "futureKind", .other),                                                   // unknown kind reads as a security
            ("XYZ", "Bond Street Holdings", "security", .other),                             // "bond" alone: not guessed
            ("", "US TREASURY BILL 0.000% 11/14/2026", "security", .bonds),
            ("", "PIMCO Income Fund Institutional", "security", .other),
            ("VOO", "", "security", .etfs),
            ("", "Muni fund", "security", .other),
        ]
        for (symbol, name, kind, expected) in rows {
            XCTAssertEqual(Performance.assetClass(of: holding(symbol, name, value: "1", kind: kind)), expected,
                           "\(symbol) \(name) \(kind)")
        }
        XCTAssertEqual(AssetClass.allCases.map(\.title), ["Stocks", "ETFs", "Bonds", "Cash", "Other"])
    }

    func testAllocationSlicesCashAndPendingCountAsCash() {
        let hs = [
            holding("VTI", "Vanguard Total Stock Market ETF", value: "600"),
            holding("AAPL", "Apple Inc", value: "200"),
            holding("SPAXX", "Money Market", value: "250", kind: HoldingKind.cash.rawValue),
            holding("", "Pending activity", value: "-50", kind: HoldingKind.pending.rawValue),
        ]
        let (slices, total) = Performance.slices(hs)
        XCTAssertEqual(total, 1000)
        XCTAssertEqual(slices.map(\.assetClass), [.stocks, .etfs, .cash], "non-empty classes, fixed order")
        XCTAssertEqual(slices.map(\.value), [200, 600, 200])
        XCTAssertEqual(slices.map(\.holdings), [1, 1, 2])
        XCTAssertEqual(slices.compactMap(\.fraction), [dec("0.2"), dec("0.6"), dec("0.2")])
        XCTAssertEqual(slices.map(\.value).reduce(0, +), total, "the parts add up to the total")
        // A total ≤ 0 has no shares.
        XCTAssertNil(Performance.slices([holding("", "Pending activity", value: "-5", kind: "pending")]).slices[0].fraction)
    }

    func testAllocationAcrossAccountsCountsAccountsWithoutHoldings() {
        let b = value(brokerage, 2026, 10, 1, "1000", source: Valuation.positionsFileSource)
        let bLater = value(brokerage, 2026, 10, 15, "1100")     // newer value, no holdings
        let r = value(roth, 2026, 9, 30, "500", source: Valuation.positionsFileSource)
        let k401 = Account(name: "401(k)", type: .investment)
        let kValue = value(k401, 2026, 10, 1, "9000")           // value only
        let hs = [
            holding("VTI", "Vanguard Total Stock Market ETF", value: "1000", valuation: b.id),
            holding("BND", "", value: "500", valuation: r.id).with(account: roth),
        ]
        let a = Performance.allocation(accounts: [brokerage, roth, k401, checking], valuations: [b, bLater, r, kValue],
                                       holdings: hs, calendar: cal)
        XCTAssertEqual(a.total, 1500)
        XCTAssertEqual(a.slices.map(\.assetClass), [.etfs, .bonds])
        XCTAssertEqual(a.accountsCovered, 2)
        XCTAssertEqual(a.accountsWithoutHoldings, 1)
        XCTAssertEqual(a.accountsWithNewerValue, 1)
        XCTAssertEqual(a.oldestDate, r.date)
        XCTAssertEqual(a.newestDate, b.date)
        let one = Performance.allocation(of: ValueHistory.holdingsAsOf(accountId: brokerage.id, valuations: [b, bLater],
                                                                        holdings: hs, calendar: cal)!)
        XCTAssertEqual(one.total, 1000)
        XCTAssertEqual(one.accountsWithNewerValue, 1)
        XCTAssertTrue(Performance.allocation(accounts: [k401], valuations: [kValue], holdings: [], calendar: cal).isEmpty)
    }

    // MARK: Change over time (table)

    func testValueChangeSplitsMoneyInOutAndMarket() throws {
        let v1 = value(brokerage, 2026, 7, 1, "10000")
        let v2 = value(brokerage, 2026, 8, 1, "10500")
        let v3 = value(brokerage, 2026, 10, 1, "12000")
        let txs = [
            Transaction(date: TestSupport.date(2026, 7, 1, 20), amount: 999, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),        // on the start's day: in the start value
            Transaction(date: TestSupport.date(2026, 7, 6), amount: 500, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),        // in
            Transaction(date: TestSupport.date(2026, 8, 6), amount: 500, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),        // in
            Transaction(date: TestSupport.date(2026, 9, 2), amount: 200, type: .transfer,
                        accountId: brokerage.id, toAccountId: checking.id),        // out
            Transaction(date: TestSupport.date(2026, 9, 3), amount: 40, type: .expense, accountId: brokerage.id), // out (fee / HSA bill)
            Transaction(date: TestSupport.date(2026, 10, 1, 22), amount: 100, type: .income, accountId: brokerage.id), // end day: in
            Transaction(date: TestSupport.date(2026, 10, 2), amount: 7777, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),        // after the end: not counted
            Transaction(date: TestSupport.date(2026, 9, 1), amount: 55, type: .expense, accountId: checking.id), // other account
        ]
        // (start day, change, in, out, market)
        let rows: [(Date?, String, String, String, String)] = [
            (nil, "2000", "1100", "-240", "1140"),                         // earliest → latest
            (v2.date, "1500", "600", "-240", "1140"),
            (TestSupport.date(2026, 7, 1, 8), "2000", "1100", "-240", "1140"),  // any time of the day
        ]
        for (start, change, moneyIn, moneyOut, market) in rows {
            let c = try XCTUnwrap(Performance.valueChange(accountId: brokerage.id, startDay: start, valuations: [v3, v1, v2],
                                                          transactions: txs, calendar: cal).change)
            XCTAssertEqual(c.change, dec(change))
            XCTAssertEqual(c.moneyIn, dec(moneyIn))
            XCTAssertEqual(c.moneyOut, dec(moneyOut))
            XCTAssertEqual(c.marketChange, dec(market))
            XCTAssertEqual(c.netFlows + c.marketChange, c.change, "the parts add up")
            XCTAssertEqual(c.end.id, v3.id)
        }
        // A negative market change (a fall bigger than the money put in).
        let fall = try XCTUnwrap(Performance.valueChange(accountId: brokerage.id, valuations: [v1, value(brokerage, 2026, 7, 31, "9800")],
                                                         transactions: txs, calendar: cal).change)
        XCTAssertEqual(fall.change, -200)
        XCTAssertEqual(fall.moneyIn, 500)
        XCTAssertEqual(fall.marketChange, -700)
    }

    func testValueChangeExplainsMissingEnds() {
        XCTAssertEqual(Performance.valueChange(accountId: brokerage.id, valuations: [], transactions: [], calendar: cal),
                       .noValues)
        let only = value(brokerage, 2026, 10, 1, "1000")
        XCTAssertEqual(Performance.valueChange(accountId: brokerage.id, valuations: [only], transactions: [], calendar: cal),
                       .oneValue(only))
        // Balance updates (another family) and other accounts' values are never ends.
        let balancePoint = value(brokerage, 2026, 9, 1, "1", source: Valuation.balanceSource)
        let rothValue = value(roth, 2026, 9, 1, "5")
        XCTAssertEqual(Performance.valueChange(accountId: brokerage.id, valuations: [only, balancePoint, rothValue],
                                               transactions: [], calendar: cal), .oneValue(only))
        // Two values of the SAME day are one recorded value (the tie winner).
        let sameDay = value(brokerage, 2026, 10, 1, "1100", updated: 15)
        XCTAssertEqual(Performance.valueChange(accountId: brokerage.id, valuations: [only, sameDay], transactions: [],
                                               calendar: cal), .oneValue(sameDay))
        // A start day without a recorded value (deleted since it was chosen), or the end day itself.
        let earlier = value(brokerage, 2026, 9, 1, "900")
        let missing = TestSupport.date(2026, 9, 15)
        XCTAssertEqual(Performance.valueChange(accountId: brokerage.id, startDay: missing, valuations: [only, earlier],
                                               transactions: [], calendar: cal), .noValueOnStartDay(missing))
        XCTAssertEqual(Performance.valueChange(accountId: brokerage.id, startDay: only.date, valuations: [only, earlier],
                                               transactions: [], calendar: cal), .noValueOnStartDay(only.date))
        XCTAssertEqual(Performance.recordedValues(accountId: brokerage.id, valuations: [sameDay, earlier, only], calendar: cal)
                        .map(\.id), [earlier.id, sameDay.id])
    }

    // MARK: Investments over time

    /// One derivation: exactly `netWorthOverTime` over the investment accounts; the now point is the
    /// Investments subtotal of `Balances.summary`.
    func testInvestmentsOverTimeIsNetWorthOfInvestmentAccounts() {
        let now = TestSupport.date(2026, 10, 20, 15)
        let interval = Reports.trendInterval(monthEnds: 6, now: now, calendar: cal)
        var archived = Account(name: "Closed IRA", type: .investment, createdAt: TestSupport.date(2026, 1, 1))
        archived.isArchived = true
        let accounts = [checking, brokerage, roth, archived]
        let valuations = [value(brokerage, 2026, 6, 30, "10000"), value(brokerage, 2026, 9, 30, "11000"),
                          value(roth, 2026, 8, 31, "3000"), value(archived, 2026, 7, 31, "800"),
                          value(checking, 2026, 8, 1, "4000", source: Valuation.balanceSource)]
        let txs = [Transaction(date: TestSupport.date(2026, 10, 6), amount: 300, type: .transfer,
                               accountId: checking.id, toAccountId: brokerage.id)]
        let points = Reports.investmentsOverTime(accounts: accounts, transactions: txs, valuations: valuations,
                                                 in: interval, now: now, calendar: cal)
        let expected = Reports.netWorthOverTime(accounts: [brokerage, roth, archived], transactions: txs,
                                                valuations: valuations, in: interval, now: now, calendar: cal)
        XCTAssertEqual(points, expected)
        XCTAssertEqual(points.last?.isNow, true)
        XCTAssertEqual(points.last?.balance, Balances.summary(accounts: accounts, transactions: txs, valuations: valuations,
                                                              calendar: cal).investments)
        XCTAssertEqual(points.last?.balance, 14300)
        XCTAssertTrue(Reports.investmentsOverTime(accounts: [checking], transactions: txs, valuations: valuations,
                                                  in: interval, now: now, calendar: cal).isEmpty)
    }
}

private extension Holding {
    func with(account: Account) -> Holding {
        var h = self
        h.accountId = account.id
        return h
    }
}
