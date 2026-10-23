import XCTest
@testable import FinanceCore

final class ReceiptParserTests: XCTestCase {
    let cal = TestSupport.calendar
    let us = Locale(identifier: "en_US")

    private func parse(_ text: String, locale: Locale? = nil) -> ReceiptGuess {
        ReceiptParser.parse(lines: text.components(separatedBy: "\n"), calendar: cal, locale: locale ?? us)
    }

    func testGroceryReceipt() {
        let g = parse("""
        TRADER JOE'S
        2001 Market St
        San Francisco, CA 94114
        Store #236 - (415) 555-0199
        BANANAS          0.99
        ORGANIC MILK     4.49
        SOURDOUGH        3.99
        2 @ 2.99
        AVOCADOS         5.98
        SUBTOTAL        15.45
        TAX              0.00
        TOTAL           $15.45
        VISA            $15.45
        10/04/2026 14:32
        THANK YOU FOR SHOPPING
        """)
        XCTAssertEqual(g.merchant, "Trader Joe's")
        XCTAssertEqual(g.amount, TestSupport.dec("15.45"))
        XCTAssertEqual(g.date.map(TestSupport.ymd), "2026-10-04")
        XCTAssertEqual(g.confidence, 1, accuracy: 0.0001)
    }

    func testRestaurantWithTipUsesFinalTotal() {
        let g = parse("""
        Nopa
        560 Divisadero St
        Server: Alex   Table 12
        Oct 3, 2026 8:41 PM
        2 Burger           36.00
        Wine               14.00
        Subtotal           50.00
        Tax                 4.31
        Total              54.31
        Tip                10.00
        Total              64.31
        Customer Copy
        """)
        XCTAssertEqual(g.merchant, "Nopa")
        XCTAssertEqual(g.amount, TestSupport.dec("64.31"))
        XCTAssertEqual(g.date.map(TestSupport.ymd), "2026-10-03")
    }

    func testGasStationSplitLabelAndValueLines() {
        // Vision often emits the label and the value as separate lines.
        let g = parse("""
        SHELL 0457
        1200 MAIN ST
        PUMP # 04
        UNLEADED
        GALLONS 12.345
        PRICE/GAL 3.899
        TOTAL
        $48.13
        CREDIT
        09/28/26 07:15
        """)
        XCTAssertEqual(g.merchant, "Shell")
        XCTAssertEqual(g.amount, TestSupport.dec("48.13"))
        XCTAssertEqual(g.date.map(TestSupport.ymd), "2026-09-28")
    }

    func testCostcoReceipt() {
        let g = parse("""
        COSTCO
        WHOLESALE
        San Leandro #481
        1001 Davis St
        E 1234567 KS PAPER TOWEL 21.99 A
        E 98765 ORG EGGS 2DZ 7.49
        E 55555 TV 55IN 1,099.99 A
        SUBTOTAL 1,129.47
        TAX 108.20
        **** TOTAL 1,237.67
        XXXXXXXXXXXX1234 CHIP Read
        AMOUNT: $1,237.67
        TOTAL NUMBER OF ITEMS SOLD = 3
        INSTANT SAVINGS 5.00
        10/02/2026 18:04 481 5 99 210
        """)
        XCTAssertEqual(g.merchant, "Costco")
        XCTAssertEqual(g.amount, TestSupport.dec("1237.67"))
        XCTAssertEqual(g.date.map(TestSupport.ymd), "2026-10-02")
    }

    func testPharmacyReceipt() {
        let g = parse("""
        CVS/pharmacy
        #04821
        2026-09-15 11:02
        ADVIL 200MG 24CT   9.99
        CLARITIN 30CT     24.99
        EXTRACARE SAVINGS -5.00
        SUBTOTAL          29.98
        TAX                2.62
        BALANCE DUE       32.60
        MASTERCARD        32.60
        CHANGE             0.00
        """)
        XCTAssertEqual(g.merchant, "CVS/pharmacy")
        XCTAssertEqual(g.amount, TestSupport.dec("32.60"))
        XCTAssertEqual(g.date.map(TestSupport.ymd), "2026-09-15")
    }

    func testMessyOCR() {
        let g = parse("""
        ~~ WALGREENS ~~
        Welcome
        BREAD 3.4g
        MlLK 2.5O
        SUBT0TAL 22.6O
        T0TAL 24,82
        CASH 30.00
        CHANGE 5.18
        1O/O4/2026
        """)
        XCTAssertEqual(g.merchant, "Walgreens")
        XCTAssertEqual(g.amount, TestSupport.dec("24.82"))
        // "1O/O4/2026" is not repaired (OCR fixes apply to money only), so no date here.
        XCTAssertNil(g.date)
        XCTAssertEqual(g.confidence, 0.75, accuracy: 0.0001)
    }

    func testFallbackToLargestAmountWithLowerConfidence() {
        let g = parse("""
        Joe's Corner Store
        Coffee 2.50
        Muffin 3.25
        Paid 5.75
        """)
        XCTAssertEqual(g.amount, TestSupport.dec("5.75"))
        XCTAssertEqual(g.confidence, 0.5, accuracy: 0.0001) // merchant + fallback amount, no date
    }

    func testEuropeanLocaleDateAndAmount() {
        let g = parse("""
        Boulangerie Paul
        04/10/2026
        Croissant 1,20
        TOTAL 1.234,50
        """, locale: Locale(identifier: "fr_FR"))
        XCTAssertEqual(g.date.map(TestSupport.ymd), "2026-10-04") // day-first
        XCTAssertEqual(g.amount, TestSupport.dec("1234.50"))
        // US locale reads the same date month-first; an impossible month is swapped.
        XCTAssertEqual(parse("04/10/2026").date.map(TestSupport.ymd), "2026-04-10")
        XCTAssertEqual(parse("25/10/2026").date.map(TestSupport.ymd), "2026-10-25")
    }

    func testEmptyAndGarbageInput() {
        XCTAssertEqual(ReceiptParser.parse(lines: [], calendar: cal, locale: us), ReceiptGuess())
        let g = parse("@@@\n12\n---\n555-123-4567")
        XCTAssertNil(g.amount)
        XCTAssertNil(g.merchant)
        XCTAssertNil(g.date)
        XCTAssertEqual(g.confidence, 0)
    }

    func testMoneyParsing() {
        XCTAssertEqual(ReceiptParser.moneyValues(in: "TOTAL $1,234.56 USD"), [TestSupport.dec("1234.56")])
        XCTAssertEqual(ReceiptParser.moneyValues(in: "24,82"), [TestSupport.dec("24.82")])
        XCTAssertEqual(ReceiptParser.moneyValues(in: "S12.00"), [12]) // '$' misread as 'S'
        XCTAssertEqual(ReceiptParser.moneyValues(in: "2O.l5"), [TestSupport.dec("20.15")])
        XCTAssertEqual(ReceiptParser.moneyValues(in: "-5.00"), [-5])
        XCTAssertEqual(ReceiptParser.moneyValues(in: "3.899 12.3 1234 12,34,5"), [])
        XCTAssertTrue(ReceiptParser.containsWord("**** TOTAL", "TOTAL"))
        XCTAssertFalse(ReceiptParser.containsWord("SUBTOTAL", "TOTAL"))
    }
}
