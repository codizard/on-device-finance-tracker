import XCTest
@testable import FinanceCore

/// HOUSE1 "Me & partner": table tests of the rules in `HouseholdReport` (PRODUCT.md "HOUSE1 — as built").
final class HouseholdReportTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let incomeGroup = Category(name: "Income")
    private lazy var salary = Category(name: "Salary", parentId: incomeGroup.id)
    private let food = Category(name: "Food")
    private lazy var groceries = Category(name: "Groceries", parentId: food.id)
    private lazy var dining = Category(name: "Dining", parentId: food.id)
    private let housing = Category(name: "Housing")
    private let shopping = Category(name: "Shopping")
    private var categories: [Category] { [incomeGroup, salary, food, groceries, dining, housing, shopping] }

    private let myChecking = Account(name: "My Checking", type: .checking, owner: .me)
    private let mySavings = Account(name: "My Savings", type: .savings, owner: .me)
    private let partnerCard = Account(name: "Sam's Card", type: .creditCard, owner: .partner)
    private let partnerChecking = Account(name: "Sam's Checking", type: .checking, owner: .partner)
    private let jointChecking = Account(name: "Joint", type: .checking, owner: .joint)
    private var accounts: [Account] { [myChecking, mySavings, partnerCard, partnerChecking, jointChecking] }

    private func d(_ y: Int, _ m: Int, _ day: Int) -> Date { TestSupport.date(y, m, day, 12) }
    private let now = TestSupport.date(2026, 11, 20, 12)

    private func expense(_ amount: String, _ account: Account, _ category: Category?, _ date: Date? = nil,
                         tags: [String] = []) -> Transaction {
        Transaction(date: date ?? d(2026, 11, 5), amount: TestSupport.dec(amount), type: .expense,
                    categoryId: category?.id, accountId: account.id, tags: tags)
    }

    private func income(_ amount: String, _ account: Account, _ category: Category?, _ date: Date? = nil,
                        tags: [String] = []) -> Transaction {
        Transaction(date: date ?? d(2026, 11, 5), amount: TestSupport.dec(amount), type: .income,
                    categoryId: category?.id, accountId: account.id, tags: tags)
    }

    private func transfer(_ amount: String, _ from: Account, _ to: Account, _ date: Date? = nil) -> Transaction {
        Transaction(date: date ?? d(2026, 11, 6), amount: TestSupport.dec(amount), type: .transfer,
                    accountId: from.id, toAccountId: to.id)
    }

    private func report(_ txns: [Transaction], period: HouseholdPeriod = .month(TestSupport.date(2026, 11, 1)),
                        accounts: [Account]? = nil) -> HouseholdReport {
        HouseholdReport.make(accounts: accounts ?? self.accounts, transactions: txns, categories: categories,
                             period: period, now: now, calendar: cal)
    }

    // MARK: Owner from the account

    /// Each transaction counts for the owner of its account; income, spending and saved per column.
    func testOwnerComesFromTheAccount() {
        let r = report([
            income("5000", myChecking, salary),
            income("1500", partnerChecking, salary), income("1500", partnerChecking, salary, d(2026, 11, 20)),
            expense("120", myChecking, groceries), expense("80", partnerCard, dining),
            expense("30.50", partnerCard, groceries), expense("2000", jointChecking, housing),
        ])
        let table: [(HouseholdReport.Column, String, String, String)] = [
            (r.me, "5000", "120", "4880"),
            (r.partner, "3000", "110.50", "2889.50"),
            (r.joint, "0", "2000", "-2000"),
        ]
        for (column, income, spending, saved) in table {
            XCTAssertEqual(column.income, TestSupport.dec(income), "\(column.owner) income")
            XCTAssertEqual(column.spending, TestSupport.dec(spending), "\(column.owner) spending")
            XCTAssertEqual(column.saved, TestSupport.dec(saved), "\(column.owner) saved")
        }
        XCTAssertEqual(r.totalIncome, 8000)
        XCTAssertEqual(r.totalSpending, TestSupport.dec("2230.50"))
        // Top categories per person, children rolled up to their parent.
        XCTAssertEqual(r.partner.categories.map(\.name), ["Food"])
        XCTAssertEqual(r.partner.categories.first?.amount, TestSupport.dec("110.50"))
        XCTAssertEqual(r.me.categories.map(\.name), ["Food"])
        XCTAssertEqual(r.columns.map(\.owner), [.me, .partner, .joint])
    }

    /// Joint accounts are their own column, never split; the 50/50 view is display-only and its two
    /// halves always add up to the joint spending exactly (the odd cent to the partner's half).
    func testJointIsItsOwnColumnAndHalfAddsUp() {
        let table: [(joint: String, me: String, partner: String)] = [
            ("2000", "1000", "1000"),
            ("100.01", "50", "50.01"),
            ("0.01", "0", "0.01"),
            ("0", "0", "0"),
            ("333.33", "166.66", "166.67"),
        ]
        for row in table {
            let r = report(row.joint == "0" ? [] : [expense(row.joint, jointChecking, housing)])
            XCTAssertEqual(r.joint.spending, TestSupport.dec(row.joint))
            XCTAssertEqual(r.me.spending, 0, "joint is never added to a person")
            XCTAssertEqual(r.partner.spending, 0)
            XCTAssertEqual(r.jointHalf.me, TestSupport.dec(row.me), row.joint)
            XCTAssertEqual(r.jointHalf.partner, TestSupport.dec(row.partner), row.joint)
            XCTAssertEqual(r.jointHalf.me + r.jointHalf.partner, r.joint.spending)
        }
        let r = report([expense("40", jointChecking, groceries), expense("60", jointChecking, housing)])
        XCTAssertEqual(r.joint.categories.map(\.name), ["Housing", "Food"], "spending paid from joint, by category")
    }

    // MARK: Transfers

    /// A transfer between two owners is "moved between you" and never spending or income; within one
    /// owner it is ignored. A card payment from joint to the partner's card is a move too.
    func testTransfersBetweenPersonsAreMovesNotSpending() {
        let r = report([
            transfer("1000", myChecking, jointChecking), transfer("500", myChecking, jointChecking, d(2026, 11, 20)),
            transfer("800", partnerChecking, jointChecking),
            transfer("200", jointChecking, partnerCard),
            transfer("300", myChecking, mySavings),           // within Me: ignored
            transfer("50", partnerChecking, partnerCard),     // within Partner: ignored
            transfer("75", partnerChecking, myChecking),
        ])
        for column in r.columns {
            XCTAssertEqual(column.income, 0, "\(column.owner)")
            XCTAssertEqual(column.spending, 0, "\(column.owner)")
        }
        XCTAssertEqual(r.moves.map(\.id), ["me>joint", "partner>joint", "joint>partner", "partner>me"])
        XCTAssertEqual(r.moves.map(\.amount), [1500, 800, 200, 75])
        XCTAssertEqual(r.moves.first?.count, 2)
        XCTAssertTrue(r.hasActivity)
    }

    // MARK: Refunds

    /// A refund (income outside the Income group) lowers that person's spending in its category, never
    /// below 0, and is not income; income in the Income group, or without a category, is income.
    func testRefundsLowerSpendingNotIncome() {
        let table: [(txns: [Transaction], income: String, spending: String, food: String?)] = [
            ([expense("100", partnerCard, groceries), income("40", partnerCard, dining)], "0", "60", "60"),
            ([expense("30", partnerCard, groceries), income("50", partnerCard, groceries)], "0", "0", nil),
            ([expense("30", partnerCard, groceries), income("50", partnerCard, groceries),
              expense("20", partnerCard, shopping)], "0", "20", nil),
            ([income("50", partnerCard, nil)], "50", "0", nil),
            ([income("50", partnerCard, salary)], "50", "0", nil),
            ([income("50", partnerCard, incomeGroup)], "50", "0", nil),
        ]
        for (i, row) in table.enumerated() {
            let r = report(row.txns)
            XCTAssertEqual(r.partner.income, TestSupport.dec(row.income), "row \(i)")
            XCTAssertEqual(r.partner.spending, TestSupport.dec(row.spending), "row \(i)")
            XCTAssertEqual(r.partner.categories.first { $0.name == "Food" }?.amount, row.food.map(TestSupport.dec), "row \(i)")
            XCTAssertEqual(r.me.spending, 0, "a partner's refund never touches Me (row \(i))")
        }
    }

    // MARK: Shared costs

    /// Expenses tagged "shared" from personal accounts, per month, newest first; joint-paid shared costs
    /// are only the joint total; refunds tagged shared lower them; untagged spending is not shared.
    func testSharedCostsPerMonthFromPersonalAccounts() {
        let r = report([
            expense("410", myChecking, groceries, d(2026, 10, 3), tags: ["shared"]),
            expense("200", partnerCard, dining, d(2026, 10, 9), tags: [" Shared "]),
            expense("60", partnerCard, dining, d(2026, 10, 30), tags: ["SHARED", "tax"]),
            income("20", partnerCard, dining, d(2026, 10, 31), tags: ["shared"]),
            expense("999", partnerCard, dining, d(2026, 10, 10)),                       // not tagged
            expense("100", jointChecking, housing, d(2026, 10, 1), tags: ["shared"]),  // joint: not a person's
            expense("35", partnerCard, groceries, d(2026, 11, 2), tags: ["shared"]),
            expense("5", myChecking, groceries, d(2026, 8, 2), tags: ["shared"]),      // outside the period
        ], period: .lastThreeMonths)
        XCTAssertEqual(r.shared.map(\.month), [TestSupport.date(2026, 11, 1, 0), TestSupport.date(2026, 10, 1, 0)])
        XCTAssertEqual(r.shared.map(\.me), [0, 410])
        XCTAssertEqual(r.shared.map(\.partner), [35, 240])
        XCTAssertEqual(r.sharedFromJoint, 100)
        let money: (Decimal) -> String = { "$\($0)" }
        XCTAssertEqual(r.shared[1].text(partnerName: "Sam", money: money), "Sam paid $240 of shared costs, you paid $410.")
        for line in r.shared {
            let text = line.text(partnerName: "Sam", money: money).lowercased()
            for word in ["owe", "debt", "fair", "should"] { XCTAssertFalse(text.contains(word), text) }
        }
        XCTAssertTrue(report([expense("10", myChecking, groceries)]).shared.isEmpty, "nothing tagged: no lines")
    }

    // MARK: Scope

    /// Archived accounts still count for their owner (the money moved then); a transaction on an
    /// unknown account is nobody's; the period bounds are [start, end).
    func testArchivedAccountsUnknownAccountsAndPeriodBounds() {
        var oldCard = Account(name: "Old Card", type: .creditCard, owner: .partner)
        oldCard.isArchived = true
        let ghost = Account(name: "Ghost", type: .checking, owner: .me)
        let r = report([
            expense("70", oldCard, shopping),
            expense("999", ghost, shopping),
            expense("11", myChecking, shopping, TestSupport.date(2026, 11, 1, 0)),
            expense("22", myChecking, shopping, TestSupport.date(2026, 12, 1, 0)),
            expense("33", myChecking, shopping, TestSupport.date(2026, 10, 31, 23)),
            transfer("5", oldCard, ghost),
        ], accounts: accounts + [oldCard])
        XCTAssertEqual(r.partner.spending, 70, "an archived account still counts for its owner")
        XCTAssertEqual(r.me.spending, 11, "only Nov 1 00:00 ..< Dec 1 00:00")
        XCTAssertTrue(r.moves.isEmpty, "a transfer to an unknown account is not a move")
    }

    /// The three periods: a chosen month, the last three months (this one and two before), this year
    /// (January through the end of this month); the month list is every month with a transaction up
    /// to now, newest first.
    func testPeriodsAndMonths() {
        let table: [(HouseholdPeriod, Date, Date)] = [
            (.month(TestSupport.date(2026, 2, 14)), TestSupport.date(2026, 2, 1, 0), TestSupport.date(2026, 3, 1, 0)),
            (.lastThreeMonths, TestSupport.date(2026, 9, 1, 0), TestSupport.date(2026, 12, 1, 0)),
            (.thisYear, TestSupport.date(2026, 1, 1, 0), TestSupport.date(2026, 12, 1, 0)),
        ]
        for (period, start, end) in table {
            let interval = period.interval(now: now, calendar: cal)
            XCTAssertEqual(interval.start, start, "\(period)")
            XCTAssertEqual(interval.end, end, "\(period)")
        }
        let months = HouseholdPeriod.months(transactions: [
            expense("1", myChecking, nil, d(2026, 6, 3)), expense("1", myChecking, nil, d(2026, 6, 9)),
            expense("1", myChecking, nil, d(2025, 12, 31)), expense("1", myChecking, nil, d(2062, 1, 1)),
        ], now: now, calendar: cal)
        XCTAssertEqual(months, [TestSupport.date(2026, 11, 1, 0), TestSupport.date(2026, 6, 1, 0), TestSupport.date(2025, 12, 1, 0)])
    }

    /// The sample set is one person's money: everything is in Me's column, nothing in the partner's or
    /// joint, no moves; its spending and income equal Reports' for the same month.
    func testSampleDataIsAllMine() {
        let incomeGroup = Category(name: "Income")
        let seed = [incomeGroup, Category(name: "Salary", parentId: incomeGroup.id)]
            + ["Food", "Groceries", "Restaurants", "Coffee", "Housing", "Mortgage", "Utilities",
               "Subscriptions", "Shopping", "Transportation", "Gas", "Healthcare", "Travel", "Entertainment"]
            .map { Category(name: $0) }
        let set = SampleData.generate(asOf: now, calendar: cal, categories: seed)
        let period = HouseholdPeriod.month(TestSupport.date(2026, 10, 1))
        let r = HouseholdReport.make(accounts: set.accounts, transactions: set.transactions, categories: seed,
                                     period: period, now: now, calendar: cal)
        XCTAssertGreaterThan(r.me.spending, 0)
        XCTAssertGreaterThan(r.me.income, 0)
        XCTAssertFalse(r.partner.hasActivity)
        XCTAssertFalse(r.joint.hasActivity)
        XCTAssertTrue(r.moves.isEmpty, "transfers are all between my own accounts")
        XCTAssertTrue(r.shared.isEmpty)
        let cashFlow = Reports.incomeVsExpense(transactions: set.transactions, in: period.interval(now: now, calendar: cal),
                                               calendar: cal)
        XCTAssertEqual(cashFlow.map(\.expense), [r.me.spending], "no refunds in the sample: Reports' spending")
        XCTAssertEqual(cashFlow.map(\.income), [r.me.income])
    }
}
