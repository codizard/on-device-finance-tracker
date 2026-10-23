import XCTest
@testable import FinanceCore

final class DuplicateFinderTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }

    private func at(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
    }

    private func txn(_ merchant: String, _ amount: Decimal, _ date: Date, _ type: TransactionType = .expense) -> Transaction {
        Transaction(id: UUID(), date: date, amount: amount, type: type, categoryId: nil, merchant: merchant,
                    accountId: UUID(), toAccountId: type == .transfer ? UUID() : nil, notes: "", receipt: nil,
                    tags: [], recurringRuleId: nil, createdAt: date, updatedAt: date)
    }

    private func find(_ merchant: String, _ amount: Decimal, _ date: Date, _ type: TransactionType = .expense,
                      in history: [Transaction]) -> [Transaction] {
        DuplicateFinder.matches(amount: amount, merchant: merchant, date: date, type: type, in: history, calendar: calendar)
    }

    func testSameAmountMerchantAndDayMatches() {
        let saved = txn("Trader Joe's", Decimal(string: "23.47")!, at(9, 9))
        XCTAssertEqual(find("  trader  JOE'S ", Decimal(string: "23.47")!, at(9, 18), in: [saved]).map(\.id), [saved.id])
    }

    func testAnyDifferenceIsNotAMatch() {
        let saved = txn("Trader Joe's", Decimal(string: "23.47")!, at(9, 9))
        XCTAssertTrue(find("Trader Joe's", Decimal(string: "23.48")!, at(9, 9), in: [saved]).isEmpty)
        XCTAssertTrue(find("Whole Foods", Decimal(string: "23.47")!, at(9, 9), in: [saved]).isEmpty)
        XCTAssertTrue(find("Trader Joe's", Decimal(string: "23.47")!, at(10, 9), in: [saved]).isEmpty)
        XCTAssertTrue(find("Trader Joe's", Decimal(string: "23.47")!, at(9, 9), .income, in: [saved]).isEmpty)
    }

    func testDayBoundariesUseTheCalendar() {
        let lateNight = txn("Cafe", 5, at(9, 23))
        XCTAssertEqual(find("Cafe", 5, at(9, 0), in: [lateNight]).count, 1)
        XCTAssertTrue(find("Cafe", 5, at(10, 0), in: [lateNight]).isEmpty)
    }

    func testNoMerchantTransfersAndZeroNeverMatch() {
        let blank = txn("", 5, at(9, 9))
        XCTAssertTrue(find("", 5, at(9, 9), in: [blank]).isEmpty)
        XCTAssertTrue(find("   ", 5, at(9, 9), in: [blank]).isEmpty)
        let move = txn("Savings", 100, at(9, 9), .transfer)
        XCTAssertTrue(find("Savings", 100, at(9, 9), .transfer, in: [move]).isEmpty)
        XCTAssertTrue(find("Cafe", 0, at(9, 9), in: [txn("Cafe", 0, at(9, 9))]).isEmpty)
    }

    /// Amounts come back from SQLite REAL with binary noise; the cents still match.
    func testStoredFloatNoiseStillMatches() {
        // (Decimal(12.76 as Double) is exact on Darwin; these values carry real noise.)
        let noisy = txn("Shell", Decimal(string: "12.7599999999999998")!, at(9, 9))
        XCTAssertEqual(find("Shell", Decimal(string: "12.76")!, at(9, 12), in: [noisy]).count, 1)
        XCTAssertTrue(find("Shell", Decimal(string: "12.77")!, at(9, 12), in: [noisy]).isEmpty)
        let sum = txn("Shell", Decimal(0.1 + 0.2 as Double), at(9, 9))
        XCTAssertNotEqual(sum.amount, Decimal(string: "0.3")!, "the fixture must be noisy")
        XCTAssertEqual(find("Shell", Decimal(string: "0.3")!, at(9, 12), in: [sum]).count, 1)
        // Real cents still differ.
        XCTAssertTrue(find("Shell", Decimal(string: "12.7601")!, at(9, 12), in: [noisy]).isEmpty)
    }

    func testIncomeMatchesIncome() {
        let pay = txn("Acme Corp Payroll", 3150, at(15, 6), .income)
        XCTAssertEqual(find("Acme Corp Payroll", 3150, at(15, 12), .income, in: [pay]).count, 1)
    }
}
