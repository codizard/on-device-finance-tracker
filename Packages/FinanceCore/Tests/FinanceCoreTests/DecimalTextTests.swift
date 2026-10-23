import XCTest
@testable import FinanceCore

/// PORT-P2-3 / PORT-P2-7: number cells and canonical decimal text (never through Double).
final class DecimalTextTests: XCTestCase {
    func testCanonicalFormTable() {
        let table: [(String, String)] = [
            ("1,234.5600", "1234.56"),
            ("0.12345678", "0.12345678"),
            ("0.123456789012", "0.123456789012"),
            ("$1,234.56", "1234.56"),
            ("+$12.00", "12"),
            ("-$12.50", "-12.5"),
            ("$-12.50", "-12.5"),
            ("(12.50)", "-12.5"),
            ("($1,000.00)", "-1000"),
            ("12.50-", "-12.5"),
            ("4.28%", "4.28"),
            ("+0.45%", "0.45"),
            ("€ 1 234.00", "1234"),
            ("£99.990", "99.99"),
            ("  007.0  ", "7"),
            (".5", "0.5"),
            ("5.", "5"),
            ("0", "0"),
            ("0.000", "0"),
            ("-0.00", "0"),
            ("(0)", "0"),
            ("1000", "1000"),
            ("1\u{00A0}000.25", "1000.25"),   // no-break space as grouping
        ]
        for (raw, expected) in table {
            XCTAssertEqual(DecimalText.cell(raw), .number(expected), raw)
            XCTAssertEqual(DecimalText.canonical(raw), expected, raw)
        }
    }

    func testNoneCells() {
        for raw in ["", "   ", "-", "--", "n/a", "N/A", " -- "] {
            XCTAssertEqual(DecimalText.cell(raw), DecimalText.Cell.none, raw)
            XCTAssertNil(DecimalText.canonical(raw))
        }
    }

    func testOtherTextIsInvalid() {
        for raw in ["abc", "12abc", "1.2.3", "1e5", "1E-3", "$", "--5x", "0x10", "12/10/2026", "1,2.3.4", "∞", "NaN"] {
            guard case .invalid = DecimalText.cell(raw) else { return XCTFail("\(raw) → \(DecimalText.cell(raw))") }
        }
    }

    func testThirtyEightSignificantDigitsKeptMoreRefused() {
        let thirtyEight = "12345678901234567890.123456789012345678"   // 38 digits
        XCTAssertEqual(DecimalText.canonical(thirtyEight), thirtyEight)
        XCTAssertEqual(DecimalText.canonical("0.00000000" + "12345678901234567890123456789012345678"),
                       "0.0000000012345678901234567890123456789012345678")
        guard case .invalid = DecimalText.cell(thirtyEight + "9") else { return XCTFail("39 digits accepted") }
        guard case .invalid = DecimalText.cell(String(repeating: "9", count: 60)) else { return XCTFail("60 digits accepted") }
        // Leading zeros and trailing fractional zeros are not significant.
        XCTAssertEqual(DecimalText.canonical("000" + thirtyEight + "000"), thirtyEight)
    }

    func testDecimalIsExact() {
        XCTAssertEqual(DecimalText.decimal("0.1"), Decimal(string: "0.1"))
        XCTAssertEqual(DecimalText.decimal("-1234.56"), Decimal(string: "-1234.56"))
        XCTAssertNil(DecimalText.decimal(""))
        XCTAssertNil(DecimalText.decimal("abc"))
    }

    func testDisplayRoundsButStoredTextNeverChanges() {
        let stored = "0.123456789012"
        XCTAssertEqual(DecimalText.displayShares(stored), "0.12345679")
        XCTAssertEqual(stored, "0.123456789012")
        XCTAssertEqual(DecimalText.displayShares("212.5"), "212.5")
        XCTAssertEqual(DecimalText.displayShares("1.999999999"), "2")
        XCTAssertEqual(DecimalText.displayShares("331.12345678"), "331.12345678")
        XCTAssertEqual(DecimalText.displayPrice("245.2"), "245.2")
        XCTAssertEqual(DecimalText.displayPrice("1.23456"), "1.2346")
        XCTAssertEqual(DecimalText.displayPrice("0.00004"), "0")
        XCTAssertEqual(DecimalText.displayShares("12345678.5", groupingSeparator: ","), "12,345,678.5")
        XCTAssertEqual(DecimalText.displayShares("-1234", groupingSeparator: ","), "-1,234")
        XCTAssertEqual(DecimalText.displayShares("123", groupingSeparator: ","), "123")
        // An unknown stored text is shown as is, never hidden.
        XCTAssertEqual(DecimalText.displayShares("weird"), "weird")
    }

    func testMoneyText() {
        XCTAssertEqual(PositionsCSV.money(TestSupport.dec("98412.37")), "$98,412.37")
        XCTAssertEqual(PositionsCSV.money(TestSupport.dec("-120")), "-$120.00")
        XCTAssertEqual(PositionsCSV.money(TestSupport.dec("0.4")), "$0.40")
        XCTAssertEqual(PositionsCSV.money(0), "$0.00")
    }
}
