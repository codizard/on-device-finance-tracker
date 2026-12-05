import XCTest
@testable import FinanceCore

/// ALERT1: bank alert text → one transaction for To review, or nothing. Wordings modelled on the
/// alerts these banks send (SMS / push / email text); exact wording varies by bank and year.
final class BankAlertParserTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }

    private var received: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 10, minute: 5))! }

    private func day(_ month: Int, _ day: Int, _ year: Int = 2026) -> DateComponents {
        DateComponents(year: year, month: month, day: day)
    }

    private func parse(_ text: String) -> BankAlertParseResult {
        BankAlertParser.parse(text, receivedAt: received, calendar: calendar)
    }

    private struct Row {
        var text: String
        var amount: String
        var type: TransactionType
        var merchant: String
        var lastFour: String?
        var date: DateComponents?
        var transfer = false
        var line: UInt = #line
    }

    func testRealisticTransactionAlerts() {
        let rows: [Row] = [
            // Chase
            Row(text: "Chase: You made a $45.67 transaction with STARBUCKS on Nov 7, 2026 at 8:12 AM ET.",
                amount: "45.67", type: .expense, merchant: "Starbucks", lastFour: nil, date: day(11, 7)),
            Row(text: "Chase Freedom: A charge of ($USD) 12.00 at Blue Bottle Coffee has been authorized on 11/07/2026 8:12:45 AM EST.",
                amount: "12.00", type: .expense, merchant: "Blue Bottle Coffee", lastFour: nil, date: day(11, 7)),
            Row(text: "Chase: Your $1,500.00 direct deposit from ACME CORP PAYROLL posted to your account ending in 1234.",
                amount: "1500", type: .income, merchant: "Acme Corp Payroll", lastFour: "1234", date: nil),
            Row(text: "Chase: You sent $25.00 to John Smith with Zelle®.",
                amount: "25", type: .expense, merchant: "John Smith", lastFour: nil, date: nil),
            Row(text: "Chase: You received $40.00 from Jane Doe with Zelle.",
                amount: "40", type: .income, merchant: "Jane Doe", lastFour: nil, date: nil),
            // Wells Fargo
            Row(text: "Wells Fargo: Purchase of $12.50 at TRADER JOE'S #123 with card ...4321 on 11/07. Available balance: $2,345.67",
                amount: "12.50", type: .expense, merchant: "Trader Joe's", lastFour: "4321", date: day(11, 7)),
            Row(text: "Wells Fargo Alert: Withdrawal of $200.00 from account XXXX9876 on 11/06/26.",
                amount: "200", type: .expense, merchant: "", lastFour: "9876", date: day(11, 6)),
            Row(text: "Wells Fargo card ending in 5555 was used for $8.25 at SAFEWAY 0042.",
                amount: "8.25", type: .expense, merchant: "Safeway", lastFour: "5555", date: nil),
            // Amex (5-digit card endings → last 4)
            Row(text: "American Express: A charge of $45.00 at WHOLE FOODS was made on your Card ending in 41005 on Nov 6, 2026.",
                amount: "45", type: .expense, merchant: "Whole Foods", lastFour: "1005", date: day(11, 6)),
            Row(text: "Amex Large Purchase Approved: $1,234.56 at APPLE.COM/BILL on card ending 61005.",
                amount: "1234.56", type: .expense, merchant: "Apple.com/bill", lastFour: "1005", date: nil),
            Row(text: "Amex: We received your payment of $500.00 on your Card ending in 41005. Thank you!",
                amount: "500", type: .income, merchant: "", lastFour: "1005", date: nil, transfer: true),
            // Citi
            Row(text: "Citi Alert: A $23.45 transaction was made at TARGET on card ending in 7788.",
                amount: "23.45", type: .expense, merchant: "Target", lastFour: "7788", date: nil),
            Row(text: "Citi: Your payment of $300.00 posted to your account ending in 7788.",
                amount: "300", type: .expense, merchant: "", lastFour: "7788", date: nil, transfer: true),
            // Bank of America
            Row(text: "BofA: Purchase of $8.99 at NETFLIX.COM was made with your debit card ending in 2468 on 11/05.",
                amount: "8.99", type: .expense, merchant: "Netflix.com", lastFour: "2468", date: day(11, 5)),
            Row(text: "Bank of America: A deposit of $1,250.00 was made to your account ending in 1357.",
                amount: "1250", type: .income, merchant: "", lastFour: "1357", date: nil),
            Row(text: "BofA: Refund of $19.99 from AMAZON MKTPLACE was credited to your card ending in 2468.",
                amount: "19.99", type: .income, merchant: "Amazon Mktplace", lastFour: "2468", date: nil),
            // Capital One
            Row(text: "Capital One: A purchase of $54.21 at SHELL OIL 57444 was made on your Quicksilver Card ending in 1122.",
                amount: "54.21", type: .expense, merchant: "Shell Oil", lastFour: "1122", date: nil),
            Row(text: "Capital One alert: A transaction of $54.21 was charged to your card ending in 1122 at SHELL.",
                amount: "54.21", type: .expense, merchant: "Shell", lastFour: "1122", date: nil),
            // Discover ("exceeds your alert amount" sits after the amount: still the transaction's)
            Row(text: "Discover Card Alert: A transaction of $67.89 at COSTCO WHSE on November 7, 2026 exceeds your alert amount.",
                amount: "67.89", type: .expense, merchant: "Costco Whse", lastFour: nil, date: day(11, 7)),
            Row(text: "Discover: Your Discover Card payment of $200.00 was received. Thank you!",
                amount: "200", type: .income, merchant: "", lastFour: nil, date: nil, transfer: true),
            // Apple Card / Wallet notification text
            Row(text: "Apple Card: $12.50 at Blue Bottle Coffee",
                amount: "12.50", type: .expense, merchant: "Blue Bottle Coffee", lastFour: nil, date: nil),
            Row(text: "Apple Cash: You received $15.00 from Sam.",
                amount: "15", type: .income, merchant: "Sam", lastFour: nil, date: nil),
            // Venmo / Zelle
            Row(text: "Venmo: You paid Jane Doe $25.00 for Pizza night",
                amount: "25", type: .expense, merchant: "Jane Doe", lastFour: nil, date: nil),
            Row(text: "Venmo: Jane Doe paid you $25.00 for Concert tickets",
                amount: "25", type: .income, merchant: "Jane Doe", lastFour: nil, date: nil),
            Row(text: "Zelle: Alex Kim sent you $50.00.",
                amount: "50", type: .income, merchant: "Alex Kim", lastFour: nil, date: nil),
            Row(text: "Venmo: Your transfer of $100.00 to your bank account x6789 has been initiated.",
                amount: "100", type: .expense, merchant: "", lastFour: "6789", date: nil, transfer: true),
            // USD written as a code
            Row(text: "Card x1234: USD 12.00 spent at CORNER DELI on 2026-11-07.",
                amount: "12", type: .expense, merchant: "Corner Deli", lastFour: "1234", date: day(11, 7)),
            Row(text: "Charge of 9.99 USD at Spotify on card …4455",
                amount: "9.99", type: .expense, merchant: "Spotify", lastFour: "4455", date: nil),
        ]
        for row in rows {
            guard case .transaction(let a) = parse(row.text) else {
                XCTFail("not read: \(row.text) → \(parse(row.text))", line: row.line); continue
            }
            XCTAssertEqual(a.amount, Decimal(string: row.amount)!, row.text, line: row.line)
            XCTAssertEqual(a.type, row.type, row.text, line: row.line)
            XCTAssertEqual(a.merchant, row.merchant, row.text, line: row.line)
            XCTAssertEqual(a.lastFour, row.lastFour, row.text, line: row.line)
            XCTAssertEqual(a.possibleTransfer, row.transfer, "transfer flag: \(row.text)", line: row.line)
            if let d = row.date {
                XCTAssertTrue(a.dateFromText, row.text, line: row.line)
                XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: a.date), d, row.text, line: row.line)
            } else {
                XCTAssertFalse(a.dateFromText, row.text, line: row.line)
                XCTAssertEqual(a.date, received, row.text, line: row.line)
            }
        }
    }

    func testNonTransactionAlertsAddNothing() {
        let rows: [(String, BankAlertRejection)] = [
            ("Chase: Your one-time code is 482913. Don't share it with anyone. We'll never call to ask for it.", .verificationCode),
            ("BofA: Your Online Banking verification code is 123456. Never share it.", .verificationCode),
            ("Wells Fargo: 774411 is your security code. It expires in 10 minutes.", .verificationCode),
            ("Amex: Your OTP for a $45.00 purchase at BEST BUY is 551204.", .verificationCode),
            ("Wells Fargo: Your available balance in account XXXX1234 is $1,234.56 as of 11/07.", .balance),
            ("Chase: Your balance is below $100.00 in account ending in 1234.", .balance),
            ("Capital One: Low balance alert: your 360 Checking ending in 1234 has $45.12.", .balance),
            ("Citi: Your balance is $2,045.10.", .balance),
            ("Chase: A $250.00 transaction at BEST BUY was declined. Call us if you need help.", .declined),
            ("Discover: Your purchase of $89.00 at WALMART was not approved.", .declined),
            ("Amex Fraud Protection: Did you attempt a $612.00 charge at ELECTRONICS4U? Reply Y or N.", .declined),
            ("Capital One: Your statement is ready. Your statement balance is $512.33.", .statement),
            ("Chase: Your credit card payment of $35.00 is due on 11/15.", .reminder),
            ("Citi: Reminder: minimum payment of $25.00 due 11/20.", .reminder),
            ("BofA: New sign-in to your account from a new device.", .login),
            ("Wells Fargo: Your password was changed. If this wasn't you call us.", .login),
            ("Your package is on the way!", .noAmount),
            ("Thanks for banking with us. Total 12.50", .noAmount),
            ("", .empty),
            ("Chase: $12.50", .unclear),
            (String(repeating: "Purchase of $1.00 at A. ", count: 100), .tooLong),
        ]
        for (text, reason) in rows {
            XCTAssertEqual(parse(text), .notATransaction(reason), text)
        }
    }

    func testAmountIsExactAndNeverGuessed() {
        // Exact decimals from the digits (no Double drift), grouping honoured, a bare number refused.
        XCTAssertEqual(parse("Purchase of $24.82 at Cafe").alert?.amount, Decimal(string: "24.82"))
        XCTAssertEqual(parse("Purchase of $1,234,567.89 at Car Dealer").alert?.amount, Decimal(string: "1234567.89"))
        XCTAssertEqual(parse("Purchase of $7 at Bakery").alert?.amount, 7)
        XCTAssertEqual(parse("Purchase of 24.82 at Cafe"), .notATransaction(.noAmount))
        XCTAssertEqual(parse("Purchase of $0.00 at Cafe"), .notATransaction(.noAmount))
        // A balance next to the transaction: the transaction's amount, never the balance.
        XCTAssertEqual(parse("Balance $900.00. Purchase of $12.00 at Cafe").alert?.amount, 12)
    }

    func testFlagsLastFourVariantsAndConfidence() {
        XCTAssertEqual(BankAlertParser.lastFour(in: "card ending in 1234"), "1234")
        XCTAssertEqual(BankAlertParser.lastFour(in: "card …1234"), "1234")
        XCTAssertEqual(BankAlertParser.lastFour(in: "acct x1234"), "1234")
        XCTAssertEqual(BankAlertParser.lastFour(in: "card 1234"), "1234")
        XCTAssertEqual(BankAlertParser.lastFour(in: "Visa ••••1234"), "1234")
        XCTAssertNil(BankAlertParser.lastFour(in: "Purchase of $1234.00"))
        XCTAssertEqual(parse("Purchase of $5.00 at Cafe").alert?.confidence, .high)
        XCTAssertEqual(parse("Apple Card: $5.00 at Cafe").alert?.confidence, .medium)
        XCTAssertEqual(parse("Chase: Online transfer of $500.00 to Savings ...9999 completed.").alert?.possibleTransfer, true)
        XCTAssertEqual(parse("Chase: You made a payment of $80.00 to COMCAST.").alert?.possibleTransfer, false)
    }

    func testDatesNeverInTheFutureOrAYearOld() {
        // "12/30" with no year, received Nov 8 2026: last year's Dec 30.
        let a = parse("Purchase of $5.00 at Cafe on 12/30").alert
        XCTAssertEqual(a.map { calendar.dateComponents([.year, .month, .day], from: $0.date) }, day(12, 30, 2025))
        // An explicit future date: the time received instead.
        XCTAssertEqual(parse("Purchase of $5.00 at Cafe on 12/30/2026").alert?.date, received)
        XCTAssertEqual(parse("Purchase of $5.00 at Cafe on 01/02/2020").alert?.date, received)
    }

    func testWalletInputs() {
        let a = BankAlertParser.wallet(merchant: "  BLUE BOTTLE COFFEE ", amount: "$12.50", card: "Apple Card", receivedAt: received).alert
        XCTAssertEqual(a?.amount, Decimal(string: "12.50"))
        XCTAssertEqual(a?.merchant, "Blue Bottle Coffee")
        XCTAssertEqual(a?.type, .expense)
        XCTAssertEqual(BankAlertParser.wallet(merchant: "Cafe", amount: "4.75", card: nil, receivedAt: received).alert?.amount,
                       Decimal(string: "4.75"))
        XCTAssertEqual(BankAlertParser.wallet(merchant: "Cafe", amount: "-$4.75", card: nil, receivedAt: received).alert?.type, .income)
        XCTAssertEqual(BankAlertParser.wallet(merchant: "Cafe", amount: "Chase Visa ••••7788", card: "Chase Visa ••••7788",
                                              receivedAt: received), .notATransaction(.noAmount))
        XCTAssertEqual(BankAlertParser.wallet(merchant: "Cafe", amount: "$5", card: "Chase Visa ••••7788", receivedAt: received)
            .alert?.lastFour, "7788")
        XCTAssertEqual(BankAlertParser.wallet(merchant: "Cafe", amount: "", card: nil, receivedAt: received), .notATransaction(.noAmount))
    }

    func testFingerprintIgnoresSpacingAndCaseButNotAmountOrDay() throws {
        let t1 = "Chase: You made a $4.50 transaction with Blue Bottle"
        let a = try XCTUnwrap(parse(t1).alert)
        let same = BankAlertParser.fingerprint(text: t1, alert: a, calendar: calendar)
        XCTAssertEqual(same, BankAlertParser.fingerprint(text: "  chase:  you made a $4.50 TRANSACTION with blue bottle ", alert: a, calendar: calendar))
        var other = a
        other.amount = 4.51
        XCTAssertNotEqual(same, BankAlertParser.fingerprint(text: t1, alert: other, calendar: calendar))
        other = a
        other.date = a.date.addingTimeInterval(86_400)
        XCTAssertNotEqual(same, BankAlertParser.fingerprint(text: t1, alert: other, calendar: calendar))
    }

    func testAlertDuplicateMatchWindowAndMerchant() {
        func txn(_ merchant: String, _ amount: Decimal, dayOffset: Int, _ type: TransactionType = .expense) -> Transaction {
            Transaction(date: received.addingTimeInterval(Double(dayOffset) * 86_400), amount: amount, type: type,
                        merchant: merchant, accountId: UUID())
        }
        let saved = [txn("Blue Bottle Coffee", 12.5, dayOffset: -2), txn("Target", 12.5, dayOffset: 0),
                     txn("Blue Bottle", 12.5, dayOffset: -3), txn("Blue Bottle", 12.5, dayOffset: 0, .income)]
        let found = DuplicateFinder.alertMatches(amount: 12.5, merchant: "BLUE BOTTLE", date: received, type: .expense,
                                                 in: saved, calendar: calendar)
        XCTAssertEqual(found.map(\.id), [saved[0].id])
        XCTAssertEqual(DuplicateFinder.alertMatches(amount: 12.5, merchant: "", date: received, type: .expense,
                                                    in: saved, calendar: calendar).count, 2)
        XCTAssertTrue(DuplicateFinder.alertMatches(amount: 12.51, merchant: "Target", date: received, type: .expense,
                                                   in: saved, calendar: calendar).isEmpty)
    }
}
