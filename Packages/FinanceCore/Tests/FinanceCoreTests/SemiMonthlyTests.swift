import XCTest
@testable import FinanceCore

/// Twice-a-month schedules (payroll on the 15th and the last day, or the 1st and 15th).
final class SemiMonthlyTests: XCTestCase {
    let engine = RecurrenceEngine(calendar: TestSupport.calendar)

    private func rule(_ a: Int, _ b: Int, start: Date, end: Date? = nil, lastProcessed: Date? = nil) -> RecurringRule {
        RecurringRule(name: "Payroll", amount: TestSupport.dec("2500"), type: .income, accountId: UUID(),
                      frequency: .semiMonthly(firstDay: a, secondDay: b), startDate: start, endDate: end,
                      lastProcessedDate: lastProcessed)
    }

    private func dates(_ r: RecurringRule, _ s: Date, _ e: Date) -> [String] {
        engine.occurrences(of: r, in: DateInterval(start: s, end: e)).map(TestSupport.ymd)
    }

    func testFifteenthAndLastDayClampsEveryMonth() {
        let r = rule(15, 31, start: TestSupport.date(2026, 1, 15))
        XCTAssertEqual(dates(r, TestSupport.date(2026, 1, 1), TestSupport.date(2026, 4, 30, 23)),
                       ["2026-01-15", "2026-01-31", "2026-02-15", "2026-02-28", "2026-03-15", "2026-03-31",
                        "2026-04-15", "2026-04-30"])
    }

    func testLeapFebruary() {
        let r = rule(15, 31, start: TestSupport.date(2028, 2, 1))
        XCTAssertEqual(dates(r, TestSupport.date(2028, 2, 1), TestSupport.date(2028, 2, 29, 23)),
                       ["2028-02-15", "2028-02-29"])
    }

    func testStartMidMonthSkipsEarlierDayOfThatMonth() {
        let r = rule(1, 15, start: TestSupport.date(2026, 10, 8))
        XCTAssertEqual(engine.occurrence(0, of: r).map(TestSupport.ymd), "2026-10-15")
        XCTAssertEqual(dates(r, TestSupport.date(2026, 10, 1), TestSupport.date(2026, 11, 30)),
                       ["2026-10-15", "2026-11-01", "2026-11-15"])
    }

    func testStartOnAPaydayIncludesIt() {
        let r = rule(1, 15, start: TestSupport.date(2026, 10, 1))
        XCTAssertEqual(engine.occurrence(0, of: r).map(TestSupport.ymd), "2026-10-01")
    }

    func testDayOrderAndRangeAreNormalised() {
        let r = rule(40, 0, start: TestSupport.date(2026, 6, 1))          // → 1 and 31
        XCTAssertEqual(dates(r, TestSupport.date(2026, 6, 1), TestSupport.date(2026, 6, 30, 23)),
                       ["2026-06-01", "2026-06-30"])
    }

    func testDaysThatCollideInShortMonthsGiveOneDate() {
        let r = rule(30, 31, start: TestSupport.date(2026, 2, 1))
        XCTAssertEqual(dates(r, TestSupport.date(2026, 2, 1), TestSupport.date(2026, 3, 31, 23)),
                       ["2026-02-28", "2026-03-30", "2026-03-31"])
    }

    func testEndDateAndAutoCreateIdempotence() {
        let r = rule(15, 31, start: TestSupport.date(2026, 1, 15), end: TestSupport.date(2026, 2, 20))
        let asOf = TestSupport.date(2026, 6, 1)
        let first = engine.transactionsToGenerate([r], existing: [], asOf: asOf)
        XCTAssertEqual(first.map { TestSupport.ymd($0.date) }, ["2026-01-15", "2026-01-31", "2026-02-15"])
        XCTAssertTrue(engine.transactionsToGenerate([r], existing: first, asOf: asOf).isEmpty)
    }

    /// Old rules cost the same as new ones (window-linear), and agree with `occurrence(n)`.
    func testOldRuleIsFastAndConsistent() {
        let r = rule(15, 31, start: TestSupport.date(2006, 1, 15))
        let window = DateInterval(start: TestSupport.date(2026, 10, 1), end: TestSupport.date(2026, 11, 30))
        let started = Date()
        for _ in 0..<200 { _ = engine.occurrences(of: r, in: window) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "200 lookups on a 20-year-old rule")
        XCTAssertEqual(engine.occurrences(of: r, in: window).map(TestSupport.ymd),
                       ["2026-10-15", "2026-10-31", "2026-11-15", "2026-11-30"])
        let recent = rule(1, 15, start: TestSupport.date(2026, 3, 8))
        let all = engine.occurrences(of: recent, in: DateInterval(start: TestSupport.date(2026, 1, 1), end: TestSupport.date(2026, 6, 30)))
        XCTAssertEqual(all, (0..<all.count).compactMap { engine.occurrence($0, of: recent) })
    }

    func testCodableRoundTrip() throws {
        let f = Frequency.semiMonthly(firstDay: 15, secondDay: 31)
        let data = try JSONEncoder().encode(f)
        XCTAssertEqual(try JSONDecoder().decode(Frequency.self, from: data), f)
    }
}

/// The detector tells twice-a-month pay apart from biweekly pay.
final class SemiMonthlyDetectionTests: XCTestCase {
    private let account = UUID()

    private func pay(_ y: Int, _ m: Int, _ d: Int) -> Transaction {
        Transaction(date: TestSupport.date(y, m, d), amount: TestSupport.dec("2500"), type: .income,
                    merchant: "Acme Payroll", accountId: account)
    }

    private func detect(_ txs: [Transaction], asOf: Date) -> [RecurringSuggestion] {
        RecurringDetector.detect(transactions: txs, existingRules: [], asOf: asOf, calendar: TestSupport.calendar)
    }

    /// 15th and last day, Apr–Sep 2026, with weekend paydays moved to the Friday before.
    func testFifteenthAndLastDayIsSemiMonthly() {
        let txs = [pay(2026, 4, 15), pay(2026, 4, 30), pay(2026, 5, 15), pay(2026, 5, 29),   // May 31 = Sun
                   pay(2026, 6, 15), pay(2026, 6, 30), pay(2026, 7, 15), pay(2026, 7, 31),
                   pay(2026, 8, 14), pay(2026, 8, 31),                                       // Aug 15 = Sat
                   pay(2026, 9, 15), pay(2026, 9, 30)]
        let s = detect(txs, asOf: TestSupport.date(2026, 10, 8))
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s.first?.frequency, .semiMonthly(firstDay: 15, secondDay: 31))
        XCTAssertEqual(s.first.map { TestSupport.ymd($0.nextExpectedDate) }, "2026-10-15")
    }

    /// True biweekly pay drifts through the month and stays biweekly.
    func testBiweeklyStaysBiweekly() {
        var txs: [Transaction] = []
        var d = TestSupport.date(2026, 4, 3)
        for _ in 0..<12 {
            txs.append(Transaction(date: d, amount: TestSupport.dec("2500"), type: .income, merchant: "Acme Payroll",
                                   accountId: account))
            d = TestSupport.calendar.date(byAdding: .day, value: 14, to: d)!
        }
        let s = detect(txs, asOf: TestSupport.date(2026, 9, 20))
        XCTAssertEqual(s.first?.frequency, .biweekly)
    }

    /// 1st and 15th (6 dates).
    func testFirstAndFifteenth() {
        let txs = [pay(2026, 6, 1), pay(2026, 6, 15), pay(2026, 7, 1), pay(2026, 7, 15), pay(2026, 8, 3), pay(2026, 8, 14)]
        XCTAssertEqual(detect(txs, asOf: TestSupport.date(2026, 8, 20)).first?.frequency,
                       .semiMonthly(firstDay: 1, secondDay: 15))
    }

    /// Two months of every-2-weeks pay stays on two days of the month: still biweekly (iteration-3
    /// sign-off regression).
    func testFewBiweeklyPaymentsAreNotSemiMonthly() {
        for start in [TestSupport.date(2026, 8, 14), TestSupport.date(2026, 9, 11), TestSupport.date(2026, 7, 3)] {
            var txs: [Transaction] = []
            var d = start
            for _ in 0..<4 {
                txs.append(Transaction(date: d, amount: TestSupport.dec("2500"), type: .income, merchant: "Acme Payroll",
                                       accountId: account))
                d = TestSupport.calendar.date(byAdding: .day, value: 14, to: d)!
            }
            XCTAssertEqual(detect(txs, asOf: d).first?.frequency, .biweekly, "4 paydays from \(TestSupport.ymd(start))")
        }
    }

    /// Sweep: every-14-days pay ending on any of 120 days, 4…8 payments: never twice a month.
    func testBiweeklySweepNeverSemiMonthly() {
        for offset in 0..<120 {
            for count in 4...8 {
                var txs: [Transaction] = []
                var d = TestSupport.calendar.date(byAdding: .day, value: offset, to: TestSupport.date(2026, 1, 2))!
                for _ in 0..<count {
                    txs.append(Transaction(date: d, amount: TestSupport.dec("2500"), type: .income, merchant: "Acme",
                                           accountId: account))
                    d = TestSupport.calendar.date(byAdding: .day, value: 14, to: d)!
                }
                if case .semiMonthly = detect(txs, asOf: d).first?.frequency {
                    XCTFail("offset \(offset), \(count) payments → semiMonthly")
                }
            }
        }
    }

    /// Four twice-a-month paydays are enough (their gaps aren't all 14).
    func testFourSemiMonthlyPaydays() {
        let txs = [pay(2026, 8, 14), pay(2026, 8, 31), pay(2026, 9, 15), pay(2026, 9, 30)]
        XCTAssertEqual(detect(txs, asOf: TestSupport.date(2026, 10, 5)).first?.frequency,
                       .semiMonthly(firstDay: 15, secondDay: 31))
    }

    /// Four biweekly paydays with one moved a day (holiday): still not twice a month.
    func testFourBiweeklyWithHolidayShift() {
        for offset in 0..<120 {
            var dates: [Date] = []
            var d = TestSupport.calendar.date(byAdding: .day, value: offset, to: TestSupport.date(2026, 1, 2))!
            for _ in 0..<4 { dates.append(d); d = TestSupport.calendar.date(byAdding: .day, value: 14, to: d)! }
            dates[2] = TestSupport.calendar.date(byAdding: .day, value: -1, to: dates[2])!
            let txs = dates.map { Transaction(date: $0, amount: TestSupport.dec("2500"), type: .income,
                                              merchant: "Acme", accountId: account) }
            if case .semiMonthly = detect(txs, asOf: d).first?.frequency { XCTFail("offset \(offset)") }
        }
    }
}
