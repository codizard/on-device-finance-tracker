import XCTest
@testable import FinanceCore

/// IMP-12 (amount and type per format), IMP-13 (dates), IMP-16 (splits), IMP-17 (notes, tags),
/// IMP-20 (markers), IMP-GR-11 (exact amounts).
final class ImportParserTests: XCTestCase {
    typealias F = ImportFixtures

    /// One table per format: a purchase, a refund, a payment, a fee.
    func testSignAndTypePerFormat() {
        let monarch = F.parse("""
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-01,Store,Shopping,Card,,,-20.54,
        2025-09-02,Store,Shopping,Card,,,20.54,
        2025-09-03,Payment Thank You,Credit Card Payment,Card,,,500.00,
        2025-09-04,Annual Fee,Fees,Card,,,(95.00),
        """, .monarch)
        XCTAssertEqual(monarch.rows.map(\.type), [.expense, .income, .income, .expense])
        XCTAssertEqual(monarch.rows.map(\.amount), [F.dec("20.54"), F.dec("20.54"), 500, 95])
        XCTAssertEqual(monarch.rows.map(\.marker), [nil, nil, .cardPayment, nil])

        let mint = F.parse("""
        Date,Description,Original Description,Amount,Transaction Type,Category,Account Name,Labels,Notes
        9/01/2025,Store,,20.54,debit,Shopping,Card,,
        9/02/2025,Store,,20.54,credit,Shopping,Card,,
        9/03/2025,Payment,,500.00,credit,Credit Card Payment,Card,,
        9/04/2025,Annual Fee,,95.00,debit,Fees,Card,,
        9/05/2025,Odd,,1.00,pending,Fees,Card,,
        """, .mint)
        XCTAssertEqual(mint.rows.map(\.type), [.expense, .income, .income, .expense])
        XCTAssertEqual(mint.rows.map(\.amount), [F.dec("20.54"), F.dec("20.54"), 500, 95])
        XCTAssertEqual(mint.errors.map(\.text), ["Row 6: the transaction type 'pending' isn't debit or credit."])

        let native = F.parse("""
        date,type,amount,merchant,category,account,to_account,notes,tags
        2025-09-01,expense,20.54,Store,Shopping,Card,,,
        2025-09-02,income,20.54,Store,Shopping,Card,,,
        2025-09-03,transfer,500,,,Checking,Card,,
        2025-09-04,expense,95,Annual Fee,Fees,Card,,,
        2025-09-05,transfer,5,,,Card,,,
        2025-09-06,transfer,5,,,Card,card,,
        2025-09-07,bogus,5,,,Card,,,
        """, .native)
        XCTAssertEqual(native.rows.map(\.type), [.expense, .income, .transfer, .expense])
        XCTAssertEqual(native.rows[2].toAccountName, "Card")
        XCTAssertEqual(native.errors.map(\.text), ["Row 6: a transfer needs a to_account.", "Row 7: a transfer to the same account.",
                                                   "Row 8: the type 'bogus' isn't expense, income or transfer."])
    }

    /// IMP-13: generic forms, the century rule (now = 2026), future refused, invalid days refused.
    func testDates() {
        let now = F.now
        func ymd(_ s: String) -> String? { ImportParser.day(s, calendar: F.calendar, now: now).map(TestSupport.ymd) }
        XCTAssertEqual(ymd("2025-09-01"), "2025-09-01")
        XCTAssertEqual(ymd("2025/9/1"), "2025-09-01")
        XCTAssertEqual(ymd("9/1/2025"), "2025-09-01")
        XCTAssertEqual(ymd("09/01/25"), "2025-09-01")
        XCTAssertEqual(ymd("12/31/99"), "1999-12-31", "two-digit years above this year's are the 1900s")
        XCTAssertEqual(ymd("1/1/26"), "2026-01-01")
        XCTAssertEqual(ymd("1/1/27"), "1927-01-01")
        XCTAssertEqual(ymd("4-Oct-2025"), "2025-10-04")
        XCTAssertEqual(ymd("2025-09-01 00:00:00"), "2025-09-01")
        XCTAssertEqual(ymd("1969-07-20"), "1969-07-20", "dates before 1970 are accepted")
        XCTAssertNil(ymd("31/13/2024"))
        XCTAssertNil(ymd("2/30/2025"))
        XCTAssertNil(ymd("yesterday"))
        let noon = ImportParser.day("2025-09-01", calendar: F.calendar, now: now)!
        XCTAssertEqual(F.calendar.component(.hour, from: noon), 12, "stored at local noon")

        let r = F.parse("""
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2026-10-16,Today,,Card,,,-1,
        2026-10-17,Tomorrow,,Card,,,-1,
        31/13/2024,Bad,,Card,,,-1,
        ,NoDate,,Card,,,-1,
        """, .monarch)
        XCTAssertEqual(r.rows.map(\.description), ["Today"])
        XCTAssertEqual(r.errors.map(\.text), ["Row 3: the date 2026-10-17 is in the future.",
                                              "Row 4: the date '31/13/2024' isn't a date.", "Row 5: no date."])
    }

    /// IMP-12 / IMP-GR-11: exact Decimal from text; symbols, grouping, `(x)`, trailing `-`; zero and junk refused.
    func testAmountsAreExact() {
        let table: [(String, String?)] = [
            ("-20.54", "-20.54"), ("$1,234.56", "1234.56"), ("(58.12)", "-58.12"), ("58.12-", "-58.12"),
            ("+3", "3"), ("€ 5,00", nil), ("€5.10", "5.1"), ("USD 7.25", "7.25"), ("12.00 USD", "12"),
            ("0.1", "0.1"), ("0.2", "0.2"), ("n/a", nil), ("", nil), ("1.2.3", nil), ("$-12", "-12"),
            ("0.30000000000000004", "0.30000000000000004"),
            // A decimal comma read with the point mark is no number (never 1.23456 or 123456).
            ("1.234,56", nil), ("12.345,6", nil),
        ]
        for (text, expected) in table {
            XCTAssertEqual(ImportParser.amount(text).map { "\($0)" }, expected, text)
        }
        XCTAssertEqual(ImportNumbers.valueCell("1.234,56", mark: .point), .invalid("Not a number: '1.234,56'"))
        XCTAssertEqual(ImportNumbers.amount("1.234,56", mark: .comma), F.dec("1234.56"))
        // 0.1 + 0.2 is exactly 0.3 (no Double anywhere).
        XCTAssertEqual(ImportParser.amount("0.1")! + ImportParser.amount("0.2")!, F.dec("0.3"))
        let r = F.parse("""
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-01,Zero,,Card,,,0.00,
        2025-09-02,Junk,,Card,,,n/a,
        2025-09-03,Empty,,Card,,,,
        2025-09-04,,,Card,,,-1,
        2025-09-05,NoAccount,,,,,-1,
        """, .monarch)
        XCTAssertEqual(r.errors.map(\.text), ["Row 2: the amount is 0.", "Row 3: the amount 'n/a' isn't a number.",
                                              "Row 4: no amount.", "Row 6: no account."])
        XCTAssertEqual(r.rows.map(\.line), [5], "an empty merchant is allowed")
    }

    /// IMP-16 splits stay separate rows; IMP-17 notes and tags carried, the statement text is not a note;
    /// IMP-20 markers; the Mint fixture as a whole.
    func testMintFixtureNotesTagsSplitsMarkers() throws {
        let t = try F.table("mint.csv")
        let r = ImportParser.parse(t, format: .mint, calendar: F.calendar, now: F.now)
        XCTAssertEqual(r.rows.count, 11)
        XCTAssertEqual(r.errors.map(\.text), ["Row 13: the date '9/31/2025' isn't a date.", "Row 14: the amount 'n/a' isn't a number."])
        let shell = try XCTUnwrap(r.rows.first { $0.description == "Shell" })
        XCTAssertEqual(shell.tags, ["road", "trip"])
        XCTAssertEqual(shell.notes, "fill up")
        XCTAssertEqual(shell.categoryPath, "Gas & Fuel")
        let costco = r.rows.filter { $0.description == "Costco" }
        XCTAssertEqual(costco.map(\.amount), [80, 40], "a split is two rows")
        XCTAssertEqual(r.rows.compactMap(\.marker), [.cardPayment, .cardPayment, .transfer, .transfer, .transfer])
        XCTAssertTrue(r.rows.filter { $0.marker != nil }.allSatisfy { $0.categoryPath.isEmpty }, "transfers carry no category")
        XCTAssertFalse(r.rows.contains { $0.notes.contains("BLUE BOTTLE") }, "Original Description is not added to notes")

        let monarch = ImportParser.parse(try F.table("monarch.csv"), format: .monarch, calendar: F.calendar, now: F.now)
        let wf = try XCTUnwrap(monarch.rows.first { $0.description == "Whole Foods" })
        XCTAssertEqual(wf.tags, ["family", "weekly"])
        XCTAssertEqual(wf.notes, "")
        XCTAssertEqual(monarch.rows.first { $0.categoryPath.isEmpty && $0.marker == .balanceAdjustment }?.accountName, "Ally Savings")
    }

    func testMissingColumnsMessage() {
        let r = F.parse("Date,Merchant\n2025-09-01,A\n", .monarch)
        XCTAssertEqual(r.missingColumns, ["Amount", "Account"])
        XCTAssertEqual(r.rows, [])
        XCTAssertEqual(r.missingColumnsMessage(.monarch),
                       "This file doesn't have the columns Amount and Account that the Monarch format needs. Choose another format, or check that it's the right file.")
    }
}

extension ImportFixtures {
    static func dec(_ s: String) -> Decimal { TestSupport.dec(s) }
}
