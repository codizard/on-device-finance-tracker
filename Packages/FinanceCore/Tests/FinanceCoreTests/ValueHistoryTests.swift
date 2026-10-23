import XCTest
@testable import FinanceCore

final class ValueHistoryTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let checking = Account(name: "Checking", type: .checking)
    private let brokerage = Account(name: "Brokerage", type: .investment)

    private func value(_ y: Int, _ m: Int, _ d: Int, _ amount: String, updated h: Int = 12) -> Valuation {
        Valuation(accountId: brokerage.id, date: TestSupport.date(y, m, d, 12), value: TestSupport.dec(amount),
                  createdAt: TestSupport.date(y, m, d, 12), updatedAt: TestSupport.date(y, m, d, h))
    }

    /// Example 5: change split into logged transfers and other.
    func testChangeSplit() {
        let values = [value(2026, 9, 1, "48000"), value(2026, 10, 1, "50000")]
        let txs = [
            Transaction(date: TestSupport.date(2026, 9, 1, 20), amount: 999, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),   // on the earlier value's day: in it
            Transaction(date: TestSupport.date(2026, 9, 6), amount: 300, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),
            Transaction(date: TestSupport.date(2026, 10, 1, 22), amount: 200, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),   // on the later value's day: logged
            Transaction(date: TestSupport.date(2026, 10, 2), amount: 50, type: .transfer,
                        accountId: checking.id, toAccountId: brokerage.id),   // after: not in this entry
        ]
        let e = ValueHistory.entries(accountId: brokerage.id, valuations: values, transactions: txs, calendar: cal)
        XCTAssertEqual(e.map(\.valuation.value), [50000, 48000])
        XCTAssertEqual(e[0].change, 2000)
        XCTAssertEqual(e[0].loggedFlows, 500)
        XCTAssertEqual(e[0].otherChange, 1500)
        XCTAssertNil(e[1].change)
        XCTAssertEqual(e[0].previous?.id, values[0].id)
    }

    func testShadowedSameDayValueIsListedNotUsed() {
        let a = value(2026, 10, 1, "50000", updated: 13)
        let b = value(2026, 10, 1, "51000", updated: 14)
        let first = value(2026, 9, 1, "48000")
        let e = ValueHistory.entries(accountId: brokerage.id, valuations: [a, first, b], transactions: [], calendar: cal)
        XCTAssertEqual(e.map(\.valuation.id), [b.id, a.id, first.id])
        XCTAssertEqual(e.map(\.isShadowed), [false, true, false])
        XCTAssertEqual(e[0].change, 3000)
    }

    func testUpsertUpdatesTheDayInPlace() {
        let existing = value(2026, 10, 1, "50000")
        let now = TestSupport.date(2026, 10, 12, 15)
        let updated = ValueHistory.upsert(value: TestSupport.dec("50100.456"), day: TestSupport.date(2026, 10, 1, 8),
                                          accountId: brokerage.id, existing: [existing], calendar: cal, now: now)
        XCTAssertEqual(updated.id, existing.id)
        XCTAssertEqual(updated.createdAt, existing.createdAt)
        XCTAssertEqual(updated.value, TestSupport.dec("50100.46"))
        XCTAssertEqual(updated.updatedAt, now)
        XCTAssertEqual(updated.date, existing.date)
    }

    func testUpsertNewDayIsNoonAndNew() {
        let existing = value(2026, 10, 1, "50000")
        let now = TestSupport.date(2026, 10, 12, 15)
        let other = Account(name: "Other", type: .investment)
        let fresh = ValueHistory.upsert(value: 7, day: TestSupport.date(2026, 10, 2, 3), accountId: brokerage.id,
                                        note: "Q3", existing: [existing], calendar: cal, now: now)
        XCTAssertNotEqual(fresh.id, existing.id)
        XCTAssertEqual(fresh.date, TestSupport.date(2026, 10, 2, 12))
        XCTAssertEqual(fresh.note, "Q3")
        XCTAssertEqual(fresh.sourceRaw, "manual")
        // Another account's value on the same day is never touched.
        let theirs = ValueHistory.upsert(value: 1, day: TestSupport.date(2026, 10, 1), accountId: other.id,
                                         existing: [existing], calendar: cal, now: now)
        XCTAssertNotEqual(theirs.id, existing.id)
        XCTAssertEqual(ValueHistory.existing(accountId: brokerage.id, day: TestSupport.date(2026, 10, 1, 23),
                                             valuations: [existing], calendar: cal)?.id, existing.id)
        XCTAssertNil(ValueHistory.existing(accountId: other.id, day: TestSupport.date(2026, 10, 1),
                                           valuations: [existing], calendar: cal))
    }
}
