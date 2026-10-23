import XCTest
@testable import FinanceCore

final class ReceiptAutofillTests: XCTestCase {
    private let lastUsedAccount = UUID()
    private let receiptAccount = UUID()
    private let groceries = UUID()
    private let today = TestSupport.date(2026, 10, 8)
    private let receiptDay = TestSupport.date(2026, 10, 4)
    private let cal = TestSupport.calendar

    private var receipt: ReceiptAutofill.Values {
        .init(amount: TestSupport.dec("23.47"), merchant: "Trader Joe's", date: receiptDay,
              categoryId: groceries, accountId: receiptAccount)
    }

    func testFreshFormTakesEverythingIncludingDefaults() {
        let current = ReceiptAutofill.Values(date: today, accountId: lastUsedAccount)
        let result = ReceiptAutofill.apply(receipt, to: current, edited: [], calendar: cal)
        XCTAssertEqual(result.values, receipt)
        XCTAssertEqual(result.filled, Set(ReceiptAutofill.Field.allCases))
    }

    func testUserEditedFieldsAreKept() {
        let current = ReceiptAutofill.Values(amount: TestSupport.dec("20"), merchant: "TJ", date: today,
                                             accountId: lastUsedAccount)
        let result = ReceiptAutofill.apply(receipt, to: current, edited: [.amount, .merchant], calendar: cal)
        XCTAssertEqual(result.values.amount, TestSupport.dec("20"))
        XCTAssertEqual(result.values.merchant, "TJ")
        XCTAssertEqual(result.values.date, receiptDay)
        XCTAssertEqual(result.filled, [.date, .category, .account])
    }

    func testEmptyReceiptFieldsNeverClearValues() {
        let current = ReceiptAutofill.Values(amount: TestSupport.dec("5"), merchant: "Shop", date: today,
                                             categoryId: groceries, accountId: lastUsedAccount)
        let result = ReceiptAutofill.apply(.init(merchant: "  "), to: current, edited: [], calendar: cal)
        XCTAssertEqual(result.values, current)
        XCTAssertTrue(result.filled.isEmpty)
    }

    func testZeroAmountIsIgnored() {
        let result = ReceiptAutofill.apply(.init(amount: 0), to: .init(), edited: [], calendar: cal)
        XCTAssertNil(result.values.amount)
        XCTAssertTrue(result.filled.isEmpty)
    }

    func testTransfersNeverGetACategory() {
        let result = ReceiptAutofill.apply(receipt, to: .init(), edited: [], allowsCategory: false, calendar: cal)
        XCTAssertNil(result.values.categoryId)
        XCTAssertFalse(result.filled.contains(.category))
    }

    func testSameValuesAreNotReportedAsFilled() {
        let result = ReceiptAutofill.apply(receipt, to: receipt, edited: [], calendar: cal)
        XCTAssertTrue(result.filled.isEmpty)
    }

    func testDifferencesIgnoresEditedState() {
        let current = ReceiptAutofill.Values(amount: TestSupport.dec("23.47"), merchant: "Trader Joe's",
                                             date: today, categoryId: groceries, accountId: receiptAccount)
        XCTAssertEqual(ReceiptAutofill.differences(receipt, from: current, calendar: cal), [.date])
    }

    func testDescribe() {
        XCTAssertEqual(ReceiptAutofill.describe([]), "")
        XCTAssertEqual(ReceiptAutofill.describe([.date]), "date")
        XCTAssertEqual(ReceiptAutofill.describe([.date, .amount]), "amount and date")
        XCTAssertEqual(ReceiptAutofill.describe([.merchant, .amount, .date]), "amount, merchant and date")
    }

    // MARK: Sign-off fixes (iteration 1)

    func testSameDayDifferentTimeIsNotADateChange() {
        let noonOnReceiptDay = TestSupport.date(2026, 10, 4, 12)
        let eveningSameDay = TestSupport.date(2026, 10, 4, 19)
        let current = ReceiptAutofill.Values(date: eveningSameDay)
        let result = ReceiptAutofill.apply(.init(date: noonOnReceiptDay), to: current, edited: [], calendar: cal)
        XCTAssertEqual(result.values.date, eveningSameDay)
        XCTAssertTrue(result.filled.isEmpty)
        XCTAssertTrue(ReceiptAutofill.differences(.init(date: noonOnReceiptDay), from: current, calendar: cal).isEmpty)
    }

    func testMerchantComparesCaseInsensitively() {
        let current = ReceiptAutofill.Values(merchant: "Trader Joe's")
        XCTAssertTrue(ReceiptAutofill.differences(.init(merchant: " TRADER JOE'S "), from: current, calendar: cal).isEmpty)
    }

    /// Replace: Trader Joe's (category + account from history) → Blue Bottle (no history).
    func testReplacingAReceiptDropsTheOldReceiptsFills() {
        let baseline = ReceiptAutofill.Values(date: today, accountId: lastUsedAccount)
        let first = ReceiptAutofill.apply(receipt, to: baseline, edited: [], calendar: cal)
        let blueBottle = ReceiptAutofill.Values(amount: TestSupport.dec("13.03"), merchant: "Blue Bottle Coffee",
                                                date: TestSupport.date(2026, 10, 3))
        let second = ReceiptAutofill.apply(blueBottle, to: first.values, edited: [],
                                           previous: .init(baseline: baseline, filled: first.filled), calendar: cal)
        XCTAssertEqual(second.values.merchant, "Blue Bottle Coffee")
        XCTAssertNil(second.values.categoryId, "old receipt's category must not stick")
        XCTAssertEqual(second.values.accountId, lastUsedAccount, "back to the form's own default")
        XCTAssertEqual(second.filled, [.amount, .merchant, .date])
    }

    func testReplaceKeepsWhatTheUserEditedAfterTheFirstScan() {
        let baseline = ReceiptAutofill.Values(date: today, accountId: lastUsedAccount)
        let first = ReceiptAutofill.apply(receipt, to: baseline, edited: [], calendar: cal)
        var values = first.values
        values.categoryId = UUID()                     // user picked another category
        let edited: Set<ReceiptAutofill.Field> = [.category]
        let second = ReceiptAutofill.apply(.init(merchant: "Blue Bottle"), to: values, edited: edited,
                                           previous: .init(baseline: baseline, filled: first.filled), calendar: cal)
        XCTAssertEqual(second.values.categoryId, values.categoryId)
        XCTAssertNil(second.values.amount, "old receipt's amount is undone; new one has none")
    }

    func testRevertUndoesOnlyUneditedFills() {
        let baseline = ReceiptAutofill.Values(date: today, accountId: lastUsedAccount)
        let first = ReceiptAutofill.apply(receipt, to: baseline, edited: [], calendar: cal)
        let reverted = ReceiptAutofill.revert(first.values, previous: .init(baseline: baseline, filled: first.filled),
                                              edited: [.amount])
        XCTAssertEqual(reverted.amount, receipt.amount)
        XCTAssertNil(reverted.merchant)
        XCTAssertEqual(reverted.date, today)
        XCTAssertNil(reverted.categoryId)
        XCTAssertEqual(reverted.accountId, lastUsedAccount)
    }
}
