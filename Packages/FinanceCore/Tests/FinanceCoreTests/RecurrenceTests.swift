import XCTest
@testable import FinanceCore

final class RecurrenceTests: XCTestCase {
    let engine = RecurrenceEngine(calendar: TestSupport.calendar)
    let account = UUID()
    let year = DateInterval(start: TestSupport.date(2000, 1, 1, 0), end: TestSupport.date(2100, 1, 1, 0))

    private func rule(_ f: Frequency, start: Date, end: Date? = nil, mode: RecurrenceMode = .autoCreate,
                      lastProcessed: Date? = nil, active: Bool = true) -> RecurringRule {
        RecurringRule(name: "Rent", amount: TestSupport.dec("1500"), type: .expense, categoryId: UUID(),
                      accountId: account, frequency: f, startDate: start, endDate: end, mode: mode,
                      lastProcessedDate: lastProcessed, isActive: active)
    }

    private func dates(_ r: RecurringRule, _ s: Date, _ e: Date) -> [String] {
        engine.occurrences(of: r, in: DateInterval(start: s, end: e)).map(TestSupport.ymd)
    }

    func testMonthlyJan31ClampsAndReanchorsNonLeap() {
        let r = rule(.monthly, start: TestSupport.date(2025, 1, 31))
        XCTAssertEqual(dates(r, TestSupport.date(2025, 1, 1), TestSupport.date(2025, 6, 30)),
                       ["2025-01-31", "2025-02-28", "2025-03-31", "2025-04-30", "2025-05-31", "2025-06-30"])
    }

    func testMonthlyJan31LeapYear() {
        let r = rule(.monthly, start: TestSupport.date(2024, 1, 31))
        XCTAssertEqual(dates(r, TestSupport.date(2024, 1, 1), TestSupport.date(2024, 3, 31, 23)),
                       ["2024-01-31", "2024-02-29", "2024-03-31"])
    }

    func testMonthly30thAndPreservesTimeOfDay() {
        let r = rule(.monthly, start: TestSupport.date(2025, 1, 30, 14))
        let occ = engine.occurrences(of: r, in: DateInterval(start: TestSupport.date(2025, 1, 1), end: TestSupport.date(2025, 3, 31)))
        XCTAssertEqual(occ.map(TestSupport.ymd), ["2025-01-30", "2025-02-28", "2025-03-30"])
        XCTAssertEqual(occ.map { TestSupport.calendar.component(.hour, from: $0) }, [14, 14, 14])
    }

    func testYearlyFeb29() {
        let r = rule(.yearly, start: TestSupport.date(2024, 2, 29))
        XCTAssertEqual(dates(r, TestSupport.date(2024, 1, 1), TestSupport.date(2028, 12, 31)),
                       ["2024-02-29", "2025-02-28", "2026-02-28", "2027-02-28", "2028-02-29"])
    }

    func testCenturyLeapRules() {
        // 2100 is not a leap year; 2000 is.
        let r = rule(.yearly, start: TestSupport.date(2096, 2, 29))
        XCTAssertEqual(dates(r, TestSupport.date(2096, 1, 1), TestSupport.date(2100, 12, 31)),
                       ["2096-02-29", "2097-02-28", "2098-02-28", "2099-02-28", "2100-02-28"])
        let r2 = rule(.yearly, start: TestSupport.date(1996, 2, 29))
        XCTAssertTrue(dates(r2, TestSupport.date(2000, 1, 1), TestSupport.date(2000, 12, 31)) == ["2000-02-29"])
    }

    func testQuarterlyFromNov30() {
        let r = rule(.quarterly, start: TestSupport.date(2024, 11, 30))
        XCTAssertEqual(dates(r, TestSupport.date(2024, 1, 1), TestSupport.date(2025, 12, 31)),
                       ["2024-11-30", "2025-02-28", "2025-05-30", "2025-08-30", "2025-11-30"])
    }

    func testWeekly() {
        let r = rule(.weekly, start: TestSupport.date(2025, 12, 25))
        XCTAssertEqual(dates(r, TestSupport.date(2025, 12, 1), TestSupport.date(2026, 1, 15)),
                       ["2025-12-25", "2026-01-01", "2026-01-08", "2026-01-15"])
    }

    func testBiweeklyAcrossLeapDay() {
        let r = rule(.biweekly, start: TestSupport.date(2024, 2, 16))
        XCTAssertEqual(dates(r, TestSupport.date(2024, 2, 1), TestSupport.date(2024, 3, 31)),
                       ["2024-02-16", "2024-03-01", "2024-03-15", "2024-03-29"])
    }

    func testCustomEveryThreeWeeks() {
        let r = rule(.custom(every: 3, unit: .week), start: TestSupport.date(2026, 1, 5))
        XCTAssertEqual(dates(r, TestSupport.date(2026, 1, 1), TestSupport.date(2026, 3, 31)),
                       ["2026-01-05", "2026-01-26", "2026-02-16", "2026-03-09", "2026-03-30"])
    }

    func testCustomEveryTenDaysAndTwoMonths() {
        let days = rule(.custom(every: 10, unit: .day), start: TestSupport.date(2026, 2, 20))
        XCTAssertEqual(dates(days, TestSupport.date(2026, 2, 1), TestSupport.date(2026, 3, 31)),
                       ["2026-02-20", "2026-03-02", "2026-03-12", "2026-03-22"])
        let months = rule(.custom(every: 2, unit: .month), start: TestSupport.date(2025, 12, 31))
        XCTAssertEqual(dates(months, TestSupport.date(2025, 1, 1), TestSupport.date(2026, 6, 30)),
                       ["2025-12-31", "2026-02-28", "2026-04-30", "2026-06-30"])
    }

    func testCustomNonPositiveEveryTreatedAsOne() {
        let r = rule(.custom(every: 0, unit: .day), start: TestSupport.date(2026, 1, 1))
        XCTAssertEqual(dates(r, TestSupport.date(2026, 1, 1), TestSupport.date(2026, 1, 3)),
                       ["2026-01-01", "2026-01-02", "2026-01-03"])
    }

    func testEndDateInclusiveEvenWhenEarlierTimeOnSameDay() {
        // Occurrence at 09:00, endDate at 00:00 on the same day -> still included.
        let r = rule(.monthly, start: TestSupport.date(2026, 1, 15), end: TestSupport.date(2026, 3, 15, 0))
        XCTAssertEqual(dates(r, TestSupport.date(2026, 1, 1), TestSupport.date(2026, 12, 31)),
                       ["2026-01-15", "2026-02-15", "2026-03-15"])
    }

    func testEndDateBeforeNextOccurrenceExcludesIt() {
        let r = rule(.monthly, start: TestSupport.date(2026, 1, 15), end: TestSupport.date(2026, 3, 14, 23))
        XCTAssertEqual(dates(r, TestSupport.date(2026, 1, 1), TestSupport.date(2026, 12, 31)),
                       ["2026-01-15", "2026-02-15"])
    }

    func testIntervalBoundsInclusiveAndBeforeStart() {
        let start = TestSupport.date(2026, 1, 15)
        let r = rule(.monthly, start: start)
        XCTAssertEqual(engine.occurrences(of: r, in: DateInterval(start: start, end: start)).count, 1)
        XCTAssertTrue(dates(r, TestSupport.date(2025, 1, 1), TestSupport.date(2025, 12, 31)).isEmpty)
    }

    func testInactiveRuleHasNoOccurrences() {
        let r = rule(.weekly, start: TestSupport.date(2026, 1, 1), active: false)
        XCTAssertTrue(engine.occurrences(of: r, in: year).isEmpty)
        XCTAssertTrue(engine.dueItems([r], asOf: TestSupport.date(2026, 6, 1)).isEmpty)
    }

    func testDueItemsRespectAsOfAndLastProcessed() {
        let r = rule(.monthly, start: TestSupport.date(2026, 1, 10), lastProcessed: TestSupport.date(2026, 2, 10))
        let due = engine.dueItems([r], asOf: TestSupport.date(2026, 4, 10, 9))
        XCTAssertEqual(due.map { TestSupport.ymd($0.date) }, ["2026-03-10", "2026-04-10"])
        // asOf earlier in the day than the occurrence time -> not yet due.
        let early = engine.dueItems([r], asOf: TestSupport.date(2026, 4, 10, 8))
        XCTAssertEqual(early.map { TestSupport.ymd($0.date) }, ["2026-03-10"])
        XCTAssertTrue(engine.dueItems([r], asOf: TestSupport.date(2025, 1, 1)).isEmpty)
    }

    func testRemindModeIsDueButGeneratesNothing() {
        let r = rule(.monthly, start: TestSupport.date(2026, 1, 1), mode: .remind)
        let asOf = TestSupport.date(2026, 3, 15)
        let due = engine.dueItems([r], asOf: asOf)
        XCTAssertEqual(due.count, 3)
        XCTAssertTrue(due.allSatisfy { $0.mode == .remind })
        XCTAssertTrue(engine.transactionsToGenerate([r], existing: [], asOf: asOf).isEmpty)
    }

    func testGenerationIsIdempotent() {
        let r = rule(.weekly, start: TestSupport.date(2026, 1, 1))
        let asOf = TestSupport.date(2026, 1, 29, 12)
        let first = engine.transactionsToGenerate([r], existing: [], asOf: asOf)
        XCTAssertEqual(first.map { TestSupport.ymd($0.date) }, ["2026-01-01", "2026-01-08", "2026-01-15", "2026-01-22", "2026-01-29"])
        XCTAssertTrue(first.allSatisfy { $0.recurringRuleId == r.id && $0.amount == r.amount && $0.createdAt == asOf })
        let second = engine.transactionsToGenerate([r], existing: first, asOf: asOf)
        XCTAssertTrue(second.isEmpty)
        // Running later only adds the new occurrence.
        let later = engine.transactionsToGenerate([r], existing: first, asOf: TestSupport.date(2026, 2, 5, 12))
        XCTAssertEqual(later.map { TestSupport.ymd($0.date) }, ["2026-02-05"])
    }

    func testIdempotentWhenUserEditedTimeOfGeneratedTransaction() {
        let r = rule(.monthly, start: TestSupport.date(2026, 1, 1))
        var gen = engine.transactionsToGenerate([r], existing: [], asOf: TestSupport.date(2026, 1, 1, 12))
        XCTAssertEqual(gen.count, 1)
        gen[0].date = TestSupport.date(2026, 1, 1, 20) // same day, different time
        XCTAssertTrue(engine.transactionsToGenerate([r], existing: gen, asOf: TestSupport.date(2026, 1, 2)).isEmpty)
    }

    func testDuplicateRulesInInputDoNotDoubleCreate() {
        let r = rule(.monthly, start: TestSupport.date(2026, 1, 1))
        let out = engine.transactionsToGenerate([r, r], existing: [], asOf: TestSupport.date(2026, 2, 1, 12))
        XCTAssertEqual(out.count, 2)
    }

    func testGeneratedTransferHasNoCategoryAndKeepsDestination() {
        let savings = UUID()
        let r = RecurringRule(name: "Save", amount: TestSupport.dec("200"), type: .transfer, categoryId: UUID(),
                              accountId: account, toAccountId: savings, frequency: .monthly,
                              startDate: TestSupport.date(2026, 1, 1))
        let out = engine.transactionsToGenerate([r], existing: [], asOf: TestSupport.date(2026, 1, 1, 12))
        XCTAssertEqual(out.count, 1)
        XCTAssertNil(out[0].categoryId)
        XCTAssertEqual(out[0].toAccountId, savings)
        XCTAssertEqual(out[0].merchant, "Save")
        XCTAssertTrue(Validation.isValid(out[0]))
    }

    func testUpcomingWindow() {
        let r = rule(.weekly, start: TestSupport.date(2026, 1, 1))
        let up = engine.upcoming([r], from: TestSupport.date(2026, 1, 1, 9), days: 14)
        XCTAssertEqual(up.map { TestSupport.ymd($0.date) }, ["2026-01-08", "2026-01-15"])
    }

    func testFrequencyCodableRoundTrip() throws {
        let values: [Frequency] = [.weekly, .biweekly, .monthly, .quarterly, .yearly, .custom(every: 3, unit: .week)]
        let data = try JSONEncoder().encode(values)
        XCTAssertEqual(try JSONDecoder().decode([Frequency].self, from: data), values)
    }
}
