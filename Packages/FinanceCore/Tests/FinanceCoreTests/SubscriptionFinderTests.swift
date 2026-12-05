import XCTest
@testable import FinanceCore

/// SUBS1 "Subscriptions": table tests of `SubscriptionFinder` (frequencies, totals, drift vs price
/// change, merchant folding, refunds, rules, cancelled hint, hidden list).
final class SubscriptionFinderTests: XCTestCase {
    let cal = TestSupport.calendar
    let card = UUID()
    let asOf = TestSupport.date(2026, 11, 8, 12)

    func d(_ y: Int, _ m: Int, _ day: Int) -> Date { TestSupport.date(y, m, day) }
    private func money(_ v: Decimal) -> String { "$\(v)" }

    private func charge(_ merchant: String, _ amount: String, _ date: Date, type: TransactionType = .expense,
                        rule: UUID? = nil) -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: type, merchant: merchant, accountId: card,
                    recurringRuleId: rule)
    }

    /// Monthly charges on the 3rd, Jun…Nov 2026, with these amounts.
    private func monthly(_ merchant: String, _ amounts: [String], fromMonth: Int = 6, day: Int = 3) -> [Transaction] {
        amounts.enumerated().map { i, a in charge(merchant, a, d(2026, fromMonth + i, day)) }
    }

    private func find(_ txs: [Transaction], rules: [RecurringRule] = [], hidden: Set<String> = []) -> SubscriptionList {
        SubscriptionFinder.find(transactions: txs, rules: rules, hidden: hidden, asOf: asOf, calendar: cal)
    }

    // MARK: Frequencies and totals

    func testMonthlyYearlyWeeklyAndTotals() throws {
        var txs = monthly("Netflix", ["15.49", "15.49", "15.49", "15.49", "15.49", "15.49"])
        txs += [charge("Amazon Prime", "139.00", d(2025, 2, 10)), charge("Amazon Prime", "139.00", d(2026, 2, 10))]
        txs += (0..<6).map { charge("Meal Kit", "60", cal.date(byAdding: .day, value: 7 * $0, to: d(2026, 9, 29))!) }
        let list = find(txs)
        let byName = Dictionary(uniqueKeysWithValues: list.items.map { ($0.name, $0) })

        let netflix = try XCTUnwrap(byName["Netflix"])
        XCTAssertEqual(netflix.frequency, .monthly)
        XCTAssertEqual(netflix.yearlyCost, TestSupport.dec("185.88"))
        XCTAssertEqual(netflix.lastCharged, d(2026, 11, 3))
        XCTAssertEqual(netflix.nextExpected.map(TestSupport.ymd), "2026-12-03")
        XCTAssertNil(netflix.ruleId)
        XCTAssertNotNil(netflix.suggestion)

        let prime = try XCTUnwrap(byName["Amazon Prime"])
        XCTAssertEqual(prime.frequency, .yearly)
        XCTAssertEqual(prime.yearlyCost, 139)
        XCTAssertEqual(prime.nextExpected.map(TestSupport.ymd), "2027-02-10")
        XCTAssertEqual(prime.missedCycles, 0)

        let kit = try XCTUnwrap(byName["Meal Kit"])
        XCTAssertEqual(kit.frequency, .weekly)
        XCTAssertEqual(kit.yearlyCost, 3120)
        XCTAssertEqual(kit.monthlyCost, 260)

        XCTAssertEqual(list.items.map(\.name), ["Meal Kit", "Netflix", "Amazon Prime"], "most expensive a month first")
        XCTAssertEqual(list.yearlyTotal, TestSupport.dec("3444.88"))
        XCTAssertEqual(list.monthlyTotal, TestSupport.dec("287.07"))
        XCTAssertEqual(list.cancelledCount, 0)
    }

    func testChargesPerYear() {
        let table: [(Frequency, Decimal)] = [(.weekly, 52), (.biweekly, 26), (.semiMonthly(firstDay: 1, secondDay: 15), 24),
                                             (.monthly, 12), (.quarterly, 4), (.yearly, 1),
                                             (.custom(every: 2, unit: .month), 6), (.custom(every: 4, unit: .week), 13),
                                             (.custom(every: 0, unit: .month), 12)]
        for (f, n) in table { XCTAssertEqual(SubscriptionFinder.chargesPerYear(f), n, "\(f)") }
    }

    // MARK: Drift vs price change

    func testPriceChangeTable() {
        let table: [(String, [String], String?)] = [
            ("Netflix 15.49 → 17.99 (+16 %)", ["15.49", "15.49", "15.49", "15.49", "17.99"], "15.49→17.99 on 2026-11-03"),
            ("electric bill drifting within 10 %", ["50.00", "53.00", "48.00", "52.00", "54.50"], nil),
            ("steady 10.99 → 11.99 (+9 %, after 3 equal charges)", ["10.99", "10.99", "10.99", "11.99"], "10.99→11.99 on 2026-11-03"),
            ("steady with a cent of tax drift (< 5 %)", ["10.99", "10.99", "10.99", "11.09"], nil),
            ("one prorated month in between", ["10.99", "10.99", "5.50", "10.99"], nil),
            ("a cut: 20 → 12", ["20.00", "20.00", "12.00", "12.00"], "20→12 on 2026-10-03"),
            ("two raises: the latest", ["8.99", "8.99", "9.99", "9.99", "9.99", "12.99"], "9.99→12.99 on 2026-11-03"),
        ]
        for (name, amounts, expected) in table {
            let charges = amounts.enumerated().map { (date: d(2026, 6 + $0.offset + (6 - amounts.count), 3),
                                                     amount: TestSupport.dec($0.element)) }
            let change = SubscriptionFinder.priceChange(charges)
            XCTAssertEqual(change.map { "\($0.from)→\($0.to) on \(TestSupport.ymd($0.date))" }, expected, name)
        }
    }

    func testPriceChangeOnTheListAndInWords() throws {
        let list = find(monthly("Netflix", ["15.49", "15.49", "15.49", "15.49", "17.99"], fromMonth: 7))
        let netflix = try XCTUnwrap(list.items.first)
        XCTAssertEqual(netflix.amount, TestSupport.dec("17.99"), "the latest price")
        XCTAssertEqual(netflix.priceChangeText(money: money, calendar: cal), "Netflix went from $15.49 to $17.99 on Nov 3")
    }

    // MARK: Folding, refunds

    func testMerchantFoldingAndRefundsIgnored() throws {
        var txs = [charge("NETFLIX", "15.49", d(2026, 8, 3)), charge("Netflix ", "15.49", d(2026, 9, 3)),
                   charge("netflix", "15.49", d(2026, 10, 3)), charge("Netflix", "15.49", d(2026, 11, 3))]
        txs.append(charge("Netflix", "15.49", d(2026, 10, 10), type: .income))   // a refund
        txs += [charge("Café Rio Club", "9.00", d(2026, 8, 20)), charge("Cafe Rio Club", "9.00", d(2026, 9, 20)),
                charge("CAFÉ RIO CLUB", "9.00", d(2026, 10, 20))]
        let list = find(txs)
        XCTAssertEqual(list.items.count, 2)
        let netflix = try XCTUnwrap(list.items.first { $0.id == "netflix|expense" })
        XCTAssertEqual(netflix.chargeCount, 4, "the refund is not a charge")
        XCTAssertEqual(netflix.name, "Netflix", "the latest spelling")
        XCTAssertNil(netflix.priceChange)
        XCTAssertNotNil(list.items.first { $0.id == "cafe rio club|expense" })
    }

    // MARK: Rules

    func testRulesAreIncludedAndNotDetectedTwice() throws {
        let rule = RecurringRule(name: "Netflix", amount: TestSupport.dec("17.99"), type: .expense, accountId: card,
                                 frequency: .monthly, startDate: d(2026, 1, 3))
        let paused = RecurringRule(name: "Gym", amount: 25, type: .expense, accountId: card, merchant: "Planet Fitness",
                                   frequency: .monthly, startDate: d(2026, 1, 5), isActive: false)
        let pay = RecurringRule(name: "Salary", amount: 3000, type: .income, accountId: card, frequency: .monthly,
                                startDate: d(2026, 1, 1))
        var txs = monthly("Netflix", ["15.49", "15.49", "15.49"]).map { t -> Transaction in
            var t = t; t.recurringRuleId = rule.id; return t
        }
        txs += [charge("Netflix", "17.99", d(2026, 9, 3)), charge("Netflix", "17.99", d(2026, 10, 3))]
        txs += monthly("Planet Fitness", ["25", "25", "25", "25"])
        let list = find(txs, rules: [rule, paused, pay])
        XCTAssertEqual(list.items.map(\.name), ["Netflix"], "a paused rule is not listed nor detected again; income is not a charge")
        let netflix = try XCTUnwrap(list.items.first)
        XCTAssertEqual(netflix.ruleId, rule.id)
        XCTAssertEqual(netflix.amount, TestSupport.dec("17.99"))
        XCTAssertEqual(netflix.lastCharged, d(2026, 10, 3))
        XCTAssertEqual(netflix.nextExpected.map(TestSupport.ymd), "2026-12-03")
        XCTAssertEqual(netflix.chargeCount, 5, "the rule's transactions and same-merchant ones")
        XCTAssertEqual(netflix.priceChange?.to, TestSupport.dec("17.99"))
        XCTAssertEqual(netflix.missedCycles, 0, "a rule never gets the cancelled hint")
        XCTAssertNil(netflix.suggestion)
    }

    // MARK: Cancelled?, hidden

    func testNotSeenForTwoCyclesIsFlaggedAndLeftOutOfTotals() throws {
        let gym = monthly("Planet Fitness", ["24.99", "24.99", "24.99"], fromMonth: 6)        // last Aug 3
        let old = monthly("Old Magazine", ["5", "5", "5"], fromMonth: 1)                      // last Mar 3
        let recent = monthly("Spotify", ["11.99", "11.99", "11.99"], fromMonth: 8, day: 1)   // last Oct 1
        let list = find(gym + old + recent)
        let pf = try XCTUnwrap(list.items.first { $0.name == "Planet Fitness" })
        XCTAssertEqual(pf.missedCycles, 2, "Sep 3 and Oct 3; Nov 3 is still within the 5-day grace")
        XCTAssertEqual(pf.cancelledHint, "Not seen for 2 cycles — cancelled?")
        let spotify = try XCTUnwrap(list.items.first { $0.name == "Spotify" })
        XCTAssertEqual(spotify.missedCycles, 1, "Nov 1 is late: one missed cycle is no hint yet")
        XCTAssertNil(spotify.cancelledHint)
        XCTAssertNil(list.items.first { $0.name == "Old Magazine" }, "4+ missed cycles: dropped")
        XCTAssertEqual(list.cancelledCount, 1)
        XCTAssertEqual(list.monthlyTotal, TestSupport.dec("11.99"))
    }

    func testHiddenAreLeftOutButKept() {
        let txs = monthly("Netflix", ["15.49", "15.49", "15.49"], fromMonth: 9) + monthly("Rent", ["1800", "1800", "1800"], fromMonth: 9, day: 1)
        let list = find(txs, hidden: ["rent|expense"])
        XCTAssertEqual(list.items.map(\.name), ["Netflix"])
        XCTAssertEqual(list.hidden.map(\.name), ["Rent"])
        XCTAssertEqual(list.monthlyTotal, TestSupport.dec("15.49"))
    }

    func testVariableSpendIsNotASubscription() {
        let txs = [charge("Costco", "60", d(2026, 8, 2)), charge("Costco", "240", d(2026, 9, 1)),
                   charge("Costco", "35", d(2026, 10, 3)), charge("Costco", "180", d(2026, 11, 2))]
        XCTAssertTrue(find(txs).items.isEmpty, "the detector's amount rule (CV ≤ 0.35) applies")
    }

    /// A metered bill whose newest level varies (104.49 → 140.39, 143.40) names no price change: the
    /// row shows the latest amount and a "went to $140.39" line would disagree with it.
    func testMeteredBillWithVaryingNewestLevelHasNoPriceChange() {
        let d = { (m: Int) in DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: m, day: 20).date! }
        let charges: [(date: Date, amount: Decimal)] = [(d(5), 104.49), (d(6), 104.49), (d(7), 104.49),
                                                       (d(9), 140.39), (d(10), 143.40)]
        XCTAssertNil(SubscriptionFinder.priceChange(charges))
        let steady: [(date: Date, amount: Decimal)] = [(d(5), 15.49), (d(6), 15.49), (d(7), 17.99), (d(8), 17.99)]
        XCTAssertEqual(SubscriptionFinder.priceChange(steady)?.to, 17.99)
    }
}
