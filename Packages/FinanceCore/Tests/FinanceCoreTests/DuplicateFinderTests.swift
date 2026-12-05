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

    // MARK: Folding (apostrophes, accents) and Mark paid

    func testApostropheStyleAndAccentsMatch() {
        let joes = txn("Joe\u{2019}s Café", 12, at(9, 9))
        XCTAssertEqual(find("joe's cafe", 12, at(9, 12), in: [joes]).count, 1)
        XCTAssertEqual(find("JOE`S CAFÉ", 12, at(9, 12), in: [joes]).count, 1)
        XCTAssertEqual(find("Joes Cafe", 12, at(9, 12), in: [joes]).count, 0, "a missing apostrophe is another name")
        XCTAssertEqual(MerchantSuggester.normalize("  Crème\u{2018}Brûlée\u{02BC}  Co "), "creme'brulee' co")
        XCTAssertEqual(MerchantSuggester.caseKey("Joe\u{2019}s  Café"), "joe\u{2019}s café", "import keys unchanged")
    }

    func testSuggestionChipsGroupAndFindFoldedNames() {
        let history = [txn("Café Rio", 9, at(1, 9)), txn("Cafe Rio", 9, at(2, 9)), txn("Joe\u{2019}s", 5, at(3, 9))]
        let cafe = MerchantSuggester.suggestions(prefix: "cafe", transactions: history)
        XCTAssertEqual(cafe.map(\.merchant), ["Cafe Rio"], "one chip, the latest spelling")
        XCTAssertEqual(cafe.first?.count, 2)
        XCTAssertEqual(MerchantSuggester.suggestions(prefix: "joe's", transactions: history).map(\.merchant), ["Joe\u{2019}s"])
        XCTAssertEqual(MerchantSuggester.lastChoice(for: "joe's", transactions: history)?.count, 1)
    }

    private func rule(_ name: String, merchant: String = "", _ amount: Decimal, type: TransactionType = .expense) -> RecurringRule {
        RecurringRule(name: name, amount: amount, type: type, accountId: UUID(), toAccountId: type == .transfer ? UUID() : nil,
                      merchant: merchant, frequency: .monthly, startDate: at(1, 12), mode: .remind)
    }

    func testMarkPaidMatchesWhatItWouldAdd() {
        let r = rule("Rent", merchant: "Oak Apartments", 1800)
        let typed = txn("oak apartments", 1800, at(1, 8))
        XCTAssertEqual(DuplicateFinder.markPaidMatch(rule: r, occurrence: at(1, 12), in: [typed], calendar: calendar)?.id, typed.id)
        XCTAssertNil(DuplicateFinder.markPaidMatch(rule: r, occurrence: at(2, 12), in: [typed], calendar: calendar), "another day")
        // No merchant: the rule's name is the merchant Mark paid writes.
        let gym = rule("Gym", 40)
        XCTAssertNotNil(DuplicateFinder.markPaidMatch(rule: gym, occurrence: at(1, 12), in: [txn("GYM", 40, at(1, 7))], calendar: calendar))
        // This rule already has that day's transaction: Mark paid adds nothing, so nothing to warn about.
        var own = txn("Oak Apartments", 1800, at(1, 12))
        own.recurringRuleId = r.id
        XCTAssertNil(DuplicateFinder.markPaidMatch(rule: r, occurrence: at(1, 12), in: [own, typed], calendar: calendar))
        XCTAssertNil(DuplicateFinder.markPaidMatch(rule: rule("Save", 100, type: .transfer), occurrence: at(1, 12),
                                                   in: [txn("Save", 100, at(1, 12), .transfer)], calendar: calendar))
    }
}
