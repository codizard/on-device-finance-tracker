import XCTest
@testable import FinanceCore

final class ValidationTests: XCTestCase {
    let a = UUID()
    let b = UUID()

    private func errs(_ amount: String, _ type: TransactionType, cat: UUID? = nil, to: UUID? = nil) -> [ValidationError] {
        Validation.errors(amount: TestSupport.dec(amount), type: type, categoryId: cat, accountId: a, toAccountId: to)
    }

    func testValidCases() {
        XCTAssertEqual(errs("10", .expense, cat: UUID()), [])
        XCTAssertEqual(errs("0.01", .income), [])
        XCTAssertEqual(errs("10", .transfer, to: b), [])
    }

    func testAmountMustBePositive() {
        XCTAssertEqual(errs("0", .expense), [.nonPositiveAmount])
        XCTAssertEqual(errs("-5", .income), [.nonPositiveAmount])
    }

    func testTransferRules() {
        XCTAssertEqual(errs("10", .transfer), [.transferMissingDestination])
        XCTAssertEqual(errs("10", .transfer, to: a), [.transferToSameAccount])
        XCTAssertEqual(errs("10", .transfer, cat: UUID(), to: b), [.transferHasCategory])
        XCTAssertEqual(errs("0", .transfer, cat: UUID(), to: a), [.nonPositiveAmount, .transferToSameAccount, .transferHasCategory])
    }

    func testDestinationOnlyForTransfers() {
        XCTAssertEqual(errs("10", .expense, to: b), [.destinationOnNonTransfer])
    }

    func testRuleAndTransactionOverloads() {
        let t = Transaction(date: Date(), amount: 5, type: .transfer, accountId: a, toAccountId: a)
        XCTAssertFalse(Validation.isValid(t))
        let r = RecurringRule(name: "x", amount: 5, type: .transfer, accountId: a, toAccountId: b,
                              frequency: .monthly, startDate: Date())
        XCTAssertTrue(Validation.isValid(r))
    }
}
