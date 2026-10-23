import XCTest
@testable import FinanceCore

final class RecurringDetectorTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let account = UUID()
    private let subs = UUID()

    private func tx(_ y: Int, _ m: Int, _ d: Int, _ amount: String, _ merchant: String,
                    type: TransactionType = .expense, ruleId: UUID? = nil) -> Transaction {
        Transaction(date: TestSupport.date(y, m, d), amount: TestSupport.dec(amount), type: type,
                    categoryId: type == .transfer ? nil : subs, merchant: merchant, accountId: account,
                    toAccountId: type == .transfer ? UUID() : nil, recurringRuleId: ruleId)
    }

    private func detect(_ txs: [Transaction], rules: [RecurringRule] = [], asOf: Date) -> [RecurringSuggestion] {
        RecurringDetector.detect(transactions: txs, existingRules: rules, asOf: asOf, calendar: cal)
    }

    func testFindsMonthlyNetflixWithFourHits() throws {
        let txs = [tx(2026, 6, 5, "15.49", "Netflix"), tx(2026, 7, 5, "15.49", "NETFLIX "),
                   tx(2026, 8, 5, "15.49", "netflix"), tx(2026, 9, 5, "15.49", "Netflix")]
        let result = detect(txs, asOf: TestSupport.date(2026, 9, 20))
        XCTAssertEqual(result.count, 1)
        let s = try XCTUnwrap(result.first)
        XCTAssertEqual(s.id, "netflix|expense")
        XCTAssertEqual(s.merchant, "Netflix")
        XCTAssertEqual(s.frequency, .monthly)
        XCTAssertEqual(s.typicalAmount, TestSupport.dec("15.49"))
        XCTAssertEqual(s.occurrenceCount, 4)
        XCTAssertEqual(s.categoryId, subs)
        XCTAssertEqual(s.accountId, account)
        XCTAssertEqual(TestSupport.ymd(s.lastDate), "2026-09-05")
        XCTAssertEqual(TestSupport.ymd(s.nextExpectedDate), "2026-10-05")
        XCTAssertEqual(s.confidence, 1, accuracy: 1e-9) // perfectly regular, constant amount, 4 hits
    }

    func testIgnoresTwoHitMerchant() {
        let txs = [tx(2026, 8, 5, "9.99", "Hulu"), tx(2026, 9, 5, "9.99", "Hulu")]
        XCTAssertTrue(detect(txs, asOf: TestSupport.date(2026, 9, 20)).isEmpty)
    }

    func testToleratesFebruaryShortMonthAndReanchorsNextDate() throws {
        // Anchored on the 31st: Jan 31, Feb 28, Mar 31, Apr 30 -> gaps 28, 31, 30.
        let txs = [tx(2026, 1, 31, "50.00", "Gym"), tx(2026, 2, 28, "50.00", "Gym"),
                   tx(2026, 3, 31, "50.00", "Gym"), tx(2026, 4, 30, "50.00", "Gym")]
        let s = try XCTUnwrap(detect(txs, asOf: TestSupport.date(2026, 5, 10)).first)
        XCTAssertEqual(s.frequency, .monthly)
        XCTAssertEqual(TestSupport.ymd(s.nextExpectedDate), "2026-05-31")
    }

    func testExcludesMerchantCoveredByActiveRuleButNotInactiveOrOtherType() {
        let txs = [tx(2026, 6, 5, "15.49", "Netflix"), tx(2026, 7, 5, "15.49", "Netflix"),
                   tx(2026, 8, 5, "15.49", "Netflix"), tx(2026, 9, 5, "15.49", "Netflix")]
        let asOf = TestSupport.date(2026, 9, 20)
        let active = RecurringRule(name: "Netflix", amount: 15, type: .expense, accountId: account,
                                   merchant: " netflix", frequency: .monthly, startDate: TestSupport.date(2026, 1, 5))
        XCTAssertTrue(detect(txs, rules: [active], asOf: asOf).isEmpty)

        // Rule with empty merchant falls back to its name.
        var byName = active
        byName.merchant = ""
        XCTAssertTrue(detect(txs, rules: [byName], asOf: asOf).isEmpty)

        var paused = active
        paused.isActive = false
        XCTAssertEqual(detect(txs, rules: [paused], asOf: asOf).count, 1)

        var income = active
        income.type = .income
        XCTAssertEqual(detect(txs, rules: [income], asOf: asOf).count, 1)
    }

    func testExcludesGroupLinkedToActiveRuleEvenWithDifferentMerchantName() {
        let rule = RecurringRule(name: "Rent", amount: 2000, type: .expense, accountId: account, merchant: "Landlord",
                                 frequency: .monthly, startDate: TestSupport.date(2026, 1, 1))
        let txs = [tx(2026, 6, 1, "2000", "Rent Co", ruleId: rule.id), tx(2026, 7, 1, "2000", "Rent Co", ruleId: rule.id),
                   tx(2026, 8, 1, "2000", "Rent Co", ruleId: rule.id)]
        XCTAssertTrue(detect(txs, rules: [rule], asOf: TestSupport.date(2026, 8, 10)).isEmpty)
    }

    func testDropsStaleCancelledSubscription() {
        let txs = [tx(2026, 3, 5, "11.99", "Spotify"), tx(2026, 4, 5, "11.99", "Spotify"),
                   tx(2026, 5, 5, "11.99", "Spotify")]
        XCTAssertEqual(detect(txs, asOf: TestSupport.date(2026, 6, 20)).count, 1)   // 1.5 intervals: still live
        XCTAssertTrue(detect(txs, asOf: TestSupport.date(2026, 7, 20)).isEmpty)     // > 2 intervals: cancelled
    }

    func testInfersWeeklyBiweeklyQuarterlyYearly() {
        var txs: [Transaction] = []
        for i in 0..<5 {
            let w = cal.date(byAdding: .day, value: 7 * i, to: TestSupport.date(2026, 8, 3))!
            txs.append(Transaction(date: w, amount: 20, type: .expense, merchant: "Dog Walker", accountId: account))
            let b = cal.date(byAdding: .day, value: 14 * i, to: TestSupport.date(2026, 7, 3))!
            txs.append(Transaction(date: b, amount: 2850, type: .income, merchant: "Payroll", accountId: account))
        }
        txs += [tx(2025, 12, 15, "120", "Water District"), tx(2026, 3, 15, "120", "Water District"),
                tx(2026, 6, 15, "120", "Water District")]
        txs += [tx(2024, 9, 1, "99", "Amazon Prime"), tx(2025, 9, 1, "99", "Amazon Prime")]
        let byId = Dictionary(uniqueKeysWithValues: detect(txs, asOf: TestSupport.date(2026, 9, 2)).map { ($0.id, $0) })
        XCTAssertEqual(byId["dog walker|expense"]?.frequency, .weekly)
        XCTAssertEqual(byId["payroll|income"]?.frequency, .biweekly)
        XCTAssertEqual(byId["payroll|income"]?.type, .income)
        XCTAssertEqual(byId["water district|expense"]?.frequency, .quarterly)
        XCTAssertEqual(byId["amazon prime|expense"]?.frequency, .yearly)
        XCTAssertEqual(byId["amazon prime|expense"].map { TestSupport.ymd($0.nextExpectedDate) }, "2026-09-01")
        XCTAssertEqual(byId["dog walker|expense"].map { TestSupport.ymd($0.nextExpectedDate) }, "2026-09-07")
    }

    func testIgnoresTransfersFutureDatesAndVariableSpend() {
        var txs = [tx(2026, 6, 2, "500", "To Savings", type: .transfer), tx(2026, 7, 2, "500", "To Savings", type: .transfer),
                   tx(2026, 8, 2, "500", "To Savings", type: .transfer)]
        // Weekly groceries with wildly varying amounts: not a bill.
        let amounts = ["20", "180", "45", "260", "30"]
        for (i, a) in amounts.enumerated() {
            txs.append(Transaction(date: cal.date(byAdding: .day, value: 7 * i, to: TestSupport.date(2026, 7, 4))!,
                                   amount: TestSupport.dec(a), type: .expense, merchant: "Costco", accountId: account))
        }
        // Third hit is after asOf -> only 2 counted.
        txs += [tx(2026, 7, 9, "10", "Later"), tx(2026, 8, 9, "10", "Later"), tx(2026, 9, 9, "10", "Later")]
        XCTAssertTrue(detect(txs, asOf: TestSupport.date(2026, 8, 20)).isEmpty)
    }

    func testIrregularGapsRejectedAndMedianAmountAndSorting() throws {
        // Irregular: 5, 40, 10, 70 day gaps.
        let irregular = [tx(2026, 1, 1, "10", "Random"), tx(2026, 1, 6, "10", "Random"), tx(2026, 2, 15, "10", "Random"),
                         tx(2026, 2, 25, "10", "Random"), tx(2026, 5, 6, "10", "Random")]
        // Utilities with mild variation -> lower confidence than a fixed subscription.
        let utility = [tx(2026, 5, 20, "100.00", "PG&E"), tx(2026, 6, 20, "120.00", "PG&E"),
                       tx(2026, 7, 20, "110.00", "PG&E"), tx(2026, 8, 20, "130.01", "PG&E")]
        let fixed = [tx(2026, 5, 22, "11.99", "Spotify"), tx(2026, 6, 22, "11.99", "Spotify"), tx(2026, 7, 22, "11.99", "Spotify"),
                     tx(2026, 8, 22, "11.99", "Spotify")]
        let result = detect(irregular + utility + fixed, asOf: TestSupport.date(2026, 8, 25))
        XCTAssertEqual(result.map(\.id), ["spotify|expense", "pg&e|expense"])
        let pge = try XCTUnwrap(result.last)
        XCTAssertEqual(pge.typicalAmount, TestSupport.dec("115.00")) // median of 100,110,120,130.01
        XCTAssertLessThan(pge.confidence, result[0].confidence)
        XCTAssertGreaterThanOrEqual(pge.confidence, RecurringDetector.minimumConfidence)
    }

    func testDeterministicAcrossInputOrder() {
        let txs = [tx(2026, 6, 5, "15.49", "Netflix"), tx(2026, 7, 5, "15.49", "Netflix"), tx(2026, 8, 5, "15.49", "Netflix"),
                   tx(2026, 6, 22, "11.99", "Spotify"), tx(2026, 7, 22, "11.99", "Spotify"), tx(2026, 8, 22, "11.99", "Spotify")]
        let asOf = TestSupport.date(2026, 8, 25)
        XCTAssertEqual(detect(txs, asOf: asOf), detect(txs.reversed(), asOf: asOf))
        XCTAssertEqual(detect(txs, asOf: asOf).map(\.id), ["netflix|expense", "spotify|expense"]) // tie -> id order
    }

    func testMakeRule() throws {
        let txs = [tx(2026, 6, 5, "15.49", "Netflix"), tx(2026, 7, 5, "15.49", "Netflix"), tx(2026, 8, 5, "15.49", "Netflix")]
        let s = try XCTUnwrap(detect(txs, asOf: TestSupport.date(2026, 8, 10)).first)
        let rule = s.makeRule(mode: .remind, calendar: cal)
        XCTAssertEqual(rule.name, "Netflix")
        XCTAssertEqual(rule.merchant, "Netflix")
        XCTAssertEqual(rule.amount, TestSupport.dec("15.49"))
        XCTAssertEqual(rule.type, .expense)
        XCTAssertEqual(rule.categoryId, subs)
        XCTAssertEqual(rule.accountId, account)
        XCTAssertEqual(rule.frequency, .monthly)
        XCTAssertEqual(rule.startDate, s.nextExpectedDate)
        XCTAssertEqual(rule.mode, .remind)
        XCTAssertTrue(rule.isActive)
        XCTAssertNil(rule.lastProcessedDate)
        XCTAssertTrue(Validation.isValid(rule))
        // Accepting the suggestion makes the detector stop suggesting it.
        XCTAssertTrue(detect(txs, rules: [rule], asOf: TestSupport.date(2026, 8, 10)).isEmpty)
    }
}
