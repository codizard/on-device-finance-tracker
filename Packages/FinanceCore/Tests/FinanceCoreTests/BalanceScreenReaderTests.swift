import XCTest
@testable import FinanceCore

/// Accounts & net worth A4 (ACC-30, ACC-31, ACC-34; §5.6): `BalanceScreenReader` on synthetic OCR
/// line sets, one per screen type (made-up names and numbers, no real user data). The lines are what
/// `OCRService` gives: top to bottom, a row's pieces joined left to right.
final class BalanceScreenReaderTests: XCTestCase {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    /// A fixed "today": 2026-10-23 (tests never depend on the real date).
    private var now: Date { day(2026, 10, 23) }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    private func read(_ lines: [String]) -> BalanceScreenReader.Reading {
        BalanceScreenReader.read(lines: lines, now: now, calendar: calendar)
    }

    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    // MARK: - Screens

    static let chaseOverview = [
        "9:41", "Chase", "Good morning", "Bank accounts",
        "TOTAL CHECKING (...1234)", "$4,512.20", "Available balance",
        "CHASE SAVINGS (...5678)", "$10,250.00", "Available balance",
        "Credit cards",
        "FREEDOM UNLIMITED (...9012)", "$803.10", "Current balance", "$4,196.90", "Available credit",
    ]

    static let chaseCheckingDetail = [
        "TOTAL CHECKING (...1234)", "Available balance", "$4,512.20", "Present balance", "$4,600.00",
        "Pending transactions", "-$45.00", "As of 10/22/2026",
    ]

    static let wellsFargoSummary = [
        "WELLS FARGO", "Account Summary",
        "Everyday Checking ...3344", "Available balance $2,310.55",
        "Way2Save Savings ...7788", "Available balance $15,000.00",
        "Active Cash Card ...4455", "Current balance $1,203.10", "Available credit $8,796.90",
    ]

    static let fidelitySummary = [
        "Fidelity", "Accounts", "All accounts", "Balance", "$153,210.44",
        "Today's change +$1,234.56 (+0.81%)",
        "Individual X12345678", "$98,765.43",
        "ROTH IRA 223344556", "$54,444.99",
        "As of Oct 22, 2026 4:00 PM ET",
    ]

    static let fidelityAccount = [
        "Individual X12345678", "Account value", "$98,765.43", "Today's change +$210.11",
        "Cash available to trade", "$1,500.00", "Updated 10/22/2026",
    ]

    static let robinhoodHome = [
        "Investing", "$12,345.67", "+$123.45 (1.01%) Today", "Buying power", "$500.00",
    ]

    static let mortgageServicer = [
        "Mr. Cooper", "Loan ...6789", "Unpaid principal balance", "$245,310.12",
        "Escrow balance", "$3,120.00", "Monthly payment", "$2,145.67", "Payoff amount", "$246,002.50",
        "Interest rate 6.25%", "Balance as of Oct 1, 2026",
    ]

    static let creditCard = [
        "Citi Double Cash ...2468", "Current balance", "$1,203.10", "Statement balance", "$950.00",
        "Minimum payment due", "$35.00", "Payment due date Nov 15", "Available credit", "$7,796.90",
        "Credit limit", "$9,000.00", "Rewards balance $42.18",
    ]

    static let homeEstimate = ["Zillow", "123 Example St", "Zestimate® $612,300", "Rent Zestimate® $2,950/mo"]

    static let noFinance = ["Dinner tonight?", "See you at 7", "$20 for the tickets", "Sent 10/22"]

    private func account(_ name: String, _ type: AccountType) -> Account { Account(name: name, type: type) }

    // MARK: - One account (ACC-31)

    func testCheckingDetailFillsAvailableNotPresentOrPending() {
        let reading = read(Self.chaseCheckingDetail)
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .checking) else {
            return XCTFail("\(BalanceScreenReader.oneAccount(reading, type: .checking))")
        }
        XCTAssertEqual(c.label, .availableBalance)
        XCTAssertEqual(c.amount, dec("4512.20"))
        XCTAssertFalse(reading.candidates.contains { $0.amount == dec("-45.00") }, "pending is never a balance")
        XCTAssertEqual(reading.asOf, day(2026, 10, 22))
        // Present balance is a candidate (a chip in other cases), Available wins.
        XCTAssertTrue(reading.candidates.contains { $0.label == .presentBalance && $0.amount == dec("4600") })
        // A card has neither label: nothing for it.
        XCTAssertEqual(BalanceScreenReader.oneAccount(reading, type: .creditCard), .nothing)
    }

    func testCardFillsCurrentBalanceAndNeverAnExcludedOne() {
        let reading = read(Self.creditCard)
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .creditCard) else { return XCTFail() }
        XCTAssertEqual(c.label, .currentBalance)
        XCTAssertEqual(c.amount, dec("1203.10"), "What you owe, as shown")
        XCTAssertEqual(c.lastFour, "2468")
        let amounts = Set(reading.candidates.map(\.amount))
        for excluded in ["7796.90", "9000", "35", "42.18"] {
            XCTAssertFalse(amounts.contains(dec(excluded)), excluded)
        }
        XCTAssertEqual(Set(reading.candidates.map(\.label)), [.currentBalance, .statementBalance])
    }

    func testCardCreditFromMinusOrCR() {
        for line in ["Current balance -$25.00", "Current balance $25.00 CR", "Current balance ($25.00)"] {
            let reading = read(["Freedom ...9012", line])
            guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .creditCard) else {
                return XCTFail(line)
            }
            XCTAssertEqual(c.amount, dec("-25"), line)
            // The field is "What you owe": −25 owed is a $25 credit, stored +25 (ACC-37).
            XCTAssertEqual(BalanceUpdate.storedBalance(typed: c.amount, type: .creditCard), dec("25"), line)
        }
    }

    func testOverdraftIsNegative() {
        let reading = read(["Everyday Checking ...3344", "Available balance -$50.25"])
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .checking) else { return XCTFail() }
        XCTAssertEqual(BalanceScreenReader.fieldValue(c, type: .checking), dec("-50.25"))
        // A negative amount is never a value or an estimate.
        XCTAssertEqual(BalanceScreenReader.oneAccount(read(["Account value -$5.00"]), type: .investment), .nothing)
    }

    func testBrokerageAccountPageFillsAccountValue() {
        let reading = read(Self.fidelityAccount)
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .investment) else { return XCTFail() }
        XCTAssertEqual(c.label, .accountValue)
        XCTAssertEqual(c.amount, dec("98765.43"))
        XCTAssertEqual(c.lastFour, "5678")
        XCTAssertEqual(reading.candidates.count, 1, "cash available to trade and today's change are never balances")
        XCTAssertEqual(reading.asOf, day(2026, 10, 22))
    }

    func testRobinhoodHomeIsAChipOnly() {
        let reading = read(Self.robinhoodHome)
        XCTAssertEqual(BalanceScreenReader.oneAccount(reading, type: .investment),
                       .chips([BalanceScreenReader.Candidate(id: 0, label: .investing, amount: dec("12345.67"))]))
        XCTAssertFalse(reading.candidates.contains { $0.amount == dec("500") }, "buying power")
        XCTAssertFalse(reading.candidates.contains { $0.amount == dec("123.45") }, "a change")
    }

    func testMortgageFillsUnpaidPrincipalPayoffIsAChipCandidate() {
        let reading = read(Self.mortgageServicer)
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .loan) else { return XCTFail() }
        XCTAssertEqual(c.label, .unpaidPrincipalBalance)
        XCTAssertEqual(c.amount, dec("245310.12"))
        XCTAssertEqual(Set(reading.candidates.map(\.label)), [.unpaidPrincipalBalance, .payoffAmount])
        XCTAssertFalse(reading.candidates.contains { $0.amount == dec("3120") || $0.amount == dec("2145.67") })
        XCTAssertEqual(reading.asOf, day(2026, 10, 1))
        // Only the payoff amount on screen: a chip, not filled.
        let payoffOnly = read(["Loan ...6789", "Payoff amount $246,002.50"])
        guard case .chips(let chips) = BalanceScreenReader.oneAccount(payoffOnly, type: .loan) else { return XCTFail() }
        XCTAssertEqual(chips.map(\.label), [.payoffAmount])
    }

    func testHomeEstimate() {
        let reading = read(Self.homeEstimate)
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, type: .property) else { return XCTFail() }
        XCTAssertEqual(c.label, .zestimate)
        XCTAssertEqual(c.amount, dec("612300"))
        XCTAssertEqual(reading.candidates.count, 1, "the rent estimate is not the home's value")
    }

    func testTwoBestLabelsWithDifferentAmountsAreChips() {
        let reading = read(["Brokerage ...1111", "Total value $10,000.00", "Account value $10,500.00"])
        guard case .chips(let chips) = BalanceScreenReader.oneAccount(reading, type: .investment) else { return XCTFail() }
        XCTAssertEqual(chips.map(\.amount), [dec("10000"), dec("10500")])
        // The same number twice is one candidate: filled.
        let twice = read(["Total value $10,000.00", "Account value $10,000.00"])
        guard case .fill = BalanceScreenReader.oneAccount(twice, type: .investment) else { return XCTFail() }
    }

    func testNoCandidate() {
        let reading = read(Self.noFinance)
        XCTAssertEqual(reading.candidates, [])
        for type in AccountType.allCases {
            XCTAssertEqual(BalanceScreenReader.oneAccount(reading, type: type), .nothing, type.rawValue)
        }
        XCTAssertEqual(read([]).candidates, [])
        XCTAssertEqual(BalanceScreenReader.nothingFoundText, "Couldn't find a balance on this screenshot.")
    }

    /// A list of several accounts opened from one account that matches none of them: chips, never
    /// the all-accounts total.
    func testOneAccountOnAListIsChipsNeverTheTotal() {
        let reading = read(Self.fidelitySummary)
        guard case .chips(let chips) = BalanceScreenReader.oneAccount(reading, account: account("Fidelity 401k", .investment))
        else { return XCTFail() }
        XCTAssertEqual(chips.map(\.amount), [dec("153210.44"), dec("98765.43"), dec("54444.99")])
        // The account's last-4 on the list: filled with its own row.
        guard case .fill(let c) = BalanceScreenReader.oneAccount(reading, account: account("Fidelity Individual 5678", .investment))
        else { return XCTFail() }
        XCTAssertEqual(c.amount, dec("98765.43"))
        XCTAssertEqual(reading.asOf, day(2026, 10, 22))
    }

    // MARK: - Several accounts (ACC-31)

    /// The ACC-31 acceptance case: the Chase overview fills 2 of 3 rows, the third is listed.
    func testChaseOverviewFillsTwoOfThreeRowsAndListsTheThird() {
        let checking = account("Chase Checking 1234", .checking)
        let savings = account("Chase Savings", .savings)
        let card = account("Freedom 9012", .creditCard)
        let result = BalanceScreenReader.batch(read(Self.chaseOverview), accounts: [checking, savings, card])
        XCTAssertEqual(result.fills[checking.id]?.amount, dec("4512.20"))
        XCTAssertEqual(result.fills[checking.id]?.label, .availableBalance)
        XCTAssertEqual(result.fills[card.id]?.amount, dec("803.10"))
        XCTAssertEqual(result.fills[card.id]?.label, .currentBalance)
        XCTAssertNil(result.fills[savings.id], "no last-4 in its name and the title isn't its name")
        XCTAssertEqual(result.others.map(\.amount), [dec("10250")])
        XCTAssertEqual(result.others.first?.accountTitle, "CHASE SAVINGS (...5678)")
        XCTAssertEqual(result.others.first?.lastFour, "5678")
        XCTAssertFalse(read(Self.chaseOverview).candidates.contains { $0.amount == dec("4196.90") }, "available credit")
    }

    func testWellsFargoSameRowLabels() {
        let checking = account("Everyday Checking 3344", .checking)
        let savings = account("Way2Save 7788", .savings)
        let card = account("Active Cash 4455", .creditCard)
        let result = BalanceScreenReader.batch(read(Self.wellsFargoSummary), accounts: [checking, savings, card])
        XCTAssertEqual(result.fills[checking.id]?.amount, dec("2310.55"))
        XCTAssertEqual(result.fills[savings.id]?.amount, dec("15000"))
        XCTAssertEqual(result.fills[card.id]?.amount, dec("1203.10"))
        XCTAssertEqual(result.others, [])
    }

    func testFidelityListRowsMatchByLastFour() {
        let individual = account("Fidelity Individual 5678", .investment)
        let roth = account("Roth IRA 4556", .investment)
        let result = BalanceScreenReader.batch(read(Self.fidelitySummary), accounts: [individual, roth])
        XCTAssertEqual(result.fills[individual.id]?.amount, dec("98765.43"))
        XCTAssertEqual(result.fills[roth.id]?.amount, dec("54444.99"))
        XCTAssertEqual(result.others.map(\.amount), [dec("153210.44")], "the total is listed, never filled")
    }

    func testSameLastFourOnTwoAccountsIsNotFilled() {
        let checking = account("Checking 1234", .checking)
        let card = account("Card 1234", .creditCard)
        let result = BalanceScreenReader.batch(read(["Checking (...1234)", "Available balance $100.00"]),
                                               accounts: [checking, card])
        XCTAssertEqual(result.fills, [:])
        XCTAssertEqual(result.others.count, 1)
    }

    func testExactNameMatchFillsAndLabelMustFitTheType() {
        let savings = account("Chase Savings", .savings)
        let result = BalanceScreenReader.batch(read(["Chase Savings", "Available balance", "$10,250.00"]), accounts: [savings])
        XCTAssertEqual(result.fills[savings.id]?.amount, dec("10250"))
        // A card's "Available balance" isn't a card label: listed, not filled.
        let card = account("Chase Savings", .creditCard)
        let other = BalanceScreenReader.batch(read(["Chase Savings", "Available balance", "$10,250.00"]), accounts: [card])
        XCTAssertEqual(other.fills, [:])
        XCTAssertEqual(other.others.count, 1)
    }

    // MARK: - Labels, amounts, last-4, dates

    func testEveryExcludedLabelIsNeverACandidate() {
        let labels = ["Available credit", "Credit limit", "Minimum payment", "Minimum payment due", "Payment due",
                      "Amount due", "Buying power", "Cash available to trade", "Cash available to withdraw",
                      "Today's change", "Day's gain", "Today’s gain", "Escrow balance", "Rewards", "Rewards balance",
                      "Pending", "Pending balance", "Interest paid YTD", "Credit available",
                      // A label word after an exclusion is still the exclusion.
                      "Available credit balance", "Escrow account balance", "Rewards points balance"]
        for label in labels {
            XCTAssertEqual(read([label + " $1,234.56"]).candidates, [], "same row: \(label)")
            XCTAssertEqual(read([label, "$1,234.56"]).candidates, [], "row below: \(label)")
            XCTAssertEqual(read(["$1,234.56", label]).candidates, [], "row above: \(label)")
        }
        // Percentages and changes are never amounts.
        XCTAssertEqual(read(["Balance 4.25%"]).candidates, [])
        XCTAssertEqual(read(["Balance +$12.00"]).candidates, [])
    }

    func testAmountFormats() {
        let cases: [(String, String?)] = [
            ("$4,512.20", "4512.20"), ("-$803.10", "-803.10"), ("$-803.10", "-803.10"), ("−$803.10", "-803.10"),
            ("($1,203.10)", "-1203.10"), ("(1,203.10)", "-1203.10"), ("4512.20", "4512.20"), ("$612,300", "612300"),
            ("$999,999,999,999.99", "999999999999.99"), ("US$12.00", "12"),
            ("+$12.00", nil), ("1.2%", nil), ("10/22", nil), ("1234", nil), ("$4,51.20", nil), ("12.5", nil),
            ("4.512,20", nil), ("$12.345", nil),
        ]
        for (token, expected) in cases {
            XCTAssertEqual(BalanceScreenReader.parseAmount(token), expected.map(dec), token)
        }
        XCTAssertEqual(read(["Balance $ 4,512.20"]).candidates.first?.amount, dec("4512.20"))
        XCTAssertEqual(read(["Balance $803.10 CR"]).candidates.first?.amount, dec("-803.10"))
        XCTAssertEqual(read(["Balance 4,512.20 €"]).candidates, [], "another currency")
        XCTAssertEqual(read(["Balance €4,512.20"]).candidates, [])
        XCTAssertEqual(read(["Balance £4,512.20"]).candidates, [])
    }

    func testTwoColumnsPairInOrder() {
        let reading = read(["Available balance Present balance", "$4,512.20 $4,600.00"])
        XCTAssertEqual(reading.candidates.map(\.label), [.availableBalance, .presentBalance])
        XCTAssertEqual(reading.candidates.map(\.amount), [dec("4512.20"), dec("4600")])
        let sameRow = read(["Current balance $803.10 Available credit $4,196.90"])
        XCTAssertEqual(sameRow.candidates.map(\.amount), [dec("803.10")])
        let columns = read(["Available credit Current balance", "$4,196.90 $803.10"])
        XCTAssertEqual(columns.candidates.map(\.label), [.currentBalance])
        XCTAssertEqual(columns.candidates.map(\.amount), [dec("803.10")])
    }

    func testLastFourForms() {
        let forms = ["Checking …1234", "Checking ...1234", "Checking (...1234)", "Checking x1234", "Checking X1234",
                     "Checking ending in 1234", "Checking •••• 1234", "Checking ****1234", "Checking *1234",
                     "Checking #1234", "Checking X00001234", "CHECKING 9876501234",
                     "TOTAL SAVINGS (.1234)", "Checking .1234"]
        for form in forms {
            XCTAssertEqual(BalanceScreenReader.lastFour(in: form), "1234", form)
        }
        for none in ["Checking", "Box 1234", "Way2Save", "Checking 12/34", "Opened 2019", "$0.1234", "Rate 4.1234"] {
            XCTAssertNil(BalanceScreenReader.lastFour(in: none), none)
        }
    }

    /// ACC-GR-12: a reading keeps no account number — a run of 5+ digits never survives in it.
    func testReadingKeepsNoAccountNumber() {
        let reading = read(["Individual X123456789012", "Account value $98,765.43", "Routing 021000021",
                            "Checking 4400123498765432", "Available balance $1,000.00"])
        let text = String(describing: reading)
        for number in ["123456789012", "12345678", "021000021", "4400123498765432", "98765432"] {
            XCTAssertFalse(text.contains(number), number)
        }
        for c in reading.candidates {
            for field in [c.accountTitle, c.lastFour].compactMap({ $0 }) {
                XCTAssertNil(field.range(of: #"\d{5,}"#, options: .regularExpression), field)
            }
        }
        XCTAssertEqual(reading.candidates.first?.accountTitle, "Individual X…9012")
        XCTAssertEqual(reading.candidates.first?.lastFour, "9012")
        XCTAssertEqual(reading.candidates.last?.accountTitle, "Checking …5432")
    }

    func testAsOfDates() {
        let cases: [([String], Date?)] = [
            (["As of 10/22/2026"], day(2026, 10, 22)),
            (["Balance as of 10/22/26"], day(2026, 10, 22)),
            (["Updated Oct 20"], day(2026, 10, 20)),
            (["As of October 2, 2026 4:00 PM ET"], day(2026, 10, 2)),
            (["as of 10/21"], day(2026, 10, 21)),
            (["As of Dec 30"], day(2025, 12, 30)),       // no year, after today → last year
            (["As of", "10/19/2026"], day(2026, 10, 19)),
            (["Updated today"], day(2026, 10, 23)),
            (["As of 10/30/2026"], nil),                 // after today: ignored
            (["Statement 10/22/2026"], nil),             // not "as of"
            (["As of 13/45/2026"], nil),
        ]
        for (lines, expected) in cases {
            let got = read(lines).asOf
            XCTAssertEqual(got.map { calendar.startOfDay(for: $0) }, expected.map { calendar.startOfDay(for: $0) },
                           lines.joined(separator: " / "))
        }
    }

    func testEligibilityAndFieldValues() {
        let negative = BalanceScreenReader.Candidate(id: 0, label: .accountRow, amount: -5)
        XCTAssertFalse(BalanceScreenReader.isEligible(negative, for: .investment))
        XCTAssertTrue(BalanceScreenReader.isEligible(negative, for: .checking))
        XCTAssertFalse(BalanceScreenReader.isEligible(BalanceScreenReader.Candidate(id: 0, label: .accountRow, amount: 5),
                                                      for: .property))
        XCTAssertFalse(BalanceScreenReader.isEligible(BalanceScreenReader.Candidate(id: 0, label: .availableBalance, amount: 5),
                                                      for: .loan))
        XCTAssertEqual(BalanceScreenReader.bannerText(filled: 2, values: false),
                       "Filled 2 balances from the screenshot. Check before saving.")
        XCTAssertEqual(BalanceScreenReader.bannerText(filled: 1, values: true),
                       "Filled 1 value from the screenshot. Check before saving.")
    }
}
