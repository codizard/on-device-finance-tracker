import XCTest
@testable import FinanceCore

/// YEAR1 "Year at a glance" and its tax-time exports.
final class YearSummaryTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let checking = Account(name: "Checking", type: .checking)
    private let savings = Account(name: "Savings", type: .savings)
    private let health = Category(name: "Health")
    private lazy var doctor = Category(name: "Doctor", parentId: health.id)
    private let salary = Category(name: "Salary")
    private var categories: [Category] { [health, doctor, salary] }

    private func t(_ type: TransactionType, _ amount: String, _ date: Date, _ category: Category? = nil,
                   merchant: String = "", tags: [String] = []) -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: type, categoryId: category?.id, merchant: merchant,
                    accountId: checking.id, toAccountId: type == .transfer ? savings.id : nil, tags: tags)
    }

    private var rows: [Transaction] {
        [
            t(.expense, "99", TestSupport.date(2025, 12, 31, 23), doctor, tags: ["medical"]),   // last year
            t(.income, "3000", TestSupport.date(2026, 1, 1, 0), salary),
            t(.expense, "120.5", TestSupport.date(2026, 1, 15), doctor, merchant: "Clinic", tags: ["Medical", "tax"]),
            t(.expense, "30", TestSupport.date(2026, 1, 20), health, merchant: "Pharmacy", tags: [" medical "]),
            t(.expense, "45", TestSupport.date(2026, 3, 2), nil, merchant: "Kiosk"),
            t(.transfer, "500", TestSupport.date(2026, 3, 5), tags: ["tax"]),
            t(.income, "3000", TestSupport.date(2026, 3, 1), salary),
            t(.expense, "80", TestSupport.date(2026, 12, 31, 23), doctor, merchant: "Dentist", tags: ["MEDICAL"]),
            t(.expense, "7", TestSupport.date(2027, 1, 1, 0), doctor, tags: ["medical"]),        // next year
        ]
    }

    func testMonthsAreCashFlowsMonthsAndStopAtTheCurrentMonth() {
        let past = YearSummary.make(year: 2026, transactions: rows, categories: categories,
                                    now: TestSupport.date(2027, 2, 1), calendar: cal)
        XCTAssertEqual(past.months.count, 12)
        XCTAssertEqual(past.months, Reports.incomeVsExpense(transactions: rows, in: past.interval, calendar: cal))
        XCTAssertEqual(past.income, 6000)
        XCTAssertEqual(past.spending, TestSupport.dec("275.5"))
        XCTAssertEqual(past.saved, TestSupport.dec("5724.5"))
        XCTAssertEqual(past.categories.map(\.name), ["Health", "Uncategorized"])
        XCTAssertEqual(past.categories.first?.amount, TestSupport.dec("230.5"), "Doctor rolls up into Health")

        let current = YearSummary.make(year: 2026, transactions: rows, categories: categories,
                                       now: TestSupport.date(2026, 3, 10), calendar: cal)
        XCTAssertEqual(current.months.count, 3, "Jan–Mar: months that haven't started are not zeros")
        XCTAssertEqual(current.spending, TestSupport.dec("195.5"))
    }

    private func point(_ month: Int, income: String, expense: String) -> IncomeExpensePoint {
        IncomeExpensePoint(month: TestSupport.date(2026, month, 1), income: TestSupport.dec(income),
                           expense: TestSupport.dec(expense))
    }

    func testTrimmingLeadingEmptyDropsMonthsBeforeFirstActivity() {
        // Jan–May empty, data starts in June; the all-zero months before June go, June on stays.
        let months = (1...12).map { point($0, income: $0 == 6 ? "100" : "0", expense: $0 >= 6 ? "40" : "0") }
        let kept = YearSummary.trimmingLeadingEmpty(months)
        XCTAssertEqual(kept.map { cal.component(.month, from: $0.month) }, Array(6...12),
                       "months before the first with any income or spending are hidden")
    }

    func testTrimmingLeadingEmptyKeepsAZeroMonthAfterDataStarts() {
        // Spending starts in Feb, March is a real $0 gap, April has income again: March must stay.
        let months = [point(1, income: "0", expense: "0"), point(2, income: "0", expense: "50"),
                      point(3, income: "0", expense: "0"), point(4, income: "200", expense: "0")]
        let kept = YearSummary.trimmingLeadingEmpty(months)
        XCTAssertEqual(kept.map { cal.component(.month, from: $0.month) }, [2, 3, 4],
                       "a $0 month that sits after data starts is never hidden")
    }

    func testTrimmingLeadingEmptyIsEmptyWhenNothingHappened() {
        XCTAssertTrue(YearSummary.trimmingLeadingEmpty((1...12).map { point($0, income: "0", expense: "0") }).isEmpty)
        XCTAssertTrue(YearSummary.trimmingLeadingEmpty([]).isEmpty)
    }

    func testActiveMonthsMatchesTheSummary() {
        // rows have activity in Jan and Mar of 2026; Feb (a $0 gap after Jan) stays, nothing before Jan.
        let summary = YearSummary.make(year: 2026, transactions: rows, categories: categories,
                                       now: TestSupport.date(2027, 1, 5), calendar: cal)
        XCTAssertEqual(summary.activeMonths, YearSummary.trimmingLeadingEmpty(summary.months))
        XCTAssertEqual(summary.activeMonths.map { cal.component(.month, from: $0.month) }, Array(1...12),
                       "data starts in January, so no leading months are dropped")
    }

    func testYearsAndTags() {
        XCTAssertEqual(YearSummary.years(transactions: rows, now: TestSupport.date(2026, 6, 1), calendar: cal), [2026, 2025],
                       "2027 is after this year: no year for it")
        XCTAssertEqual(YearSummary.years(transactions: [], now: TestSupport.date(2026, 6, 1), calendar: cal), [2026])
        // "medical" ×4 spellings in 2026: Medical, " medical ", MEDICAL → one each, ties A–Z → "MEDICAL".
        XCTAssertEqual(YearSummary.tags(transactions: rows, year: 2026, calendar: cal), ["MEDICAL", "tax"])
        let more = rows + [t(.expense, "1", TestSupport.date(2026, 5, 1), tags: ["medical"]),
                           t(.expense, "1", TestSupport.date(2026, 5, 2), tags: ["medical"])]
        XCTAssertEqual(YearSummary.tags(transactions: more, year: 2026, calendar: cal), ["medical", "tax"],
                       "the most used spelling")
    }

    func testCategoryTotalsCSV() {
        let csv = YearCSV.categoryTotals(transactions: rows, categories: categories, year: 2026, calendar: cal)
        XCTAssertEqual(csv, [
            "type,category,jan,feb,mar,apr,may,jun,jul,aug,sep,oct,nov,dec,total",
            "expense,Health > Doctor,120.5,0,0,0,0,0,0,0,0,0,0,80,200.5",
            "expense,Uncategorized,0,0,45,0,0,0,0,0,0,0,0,0,45",
            "expense,Health,30,0,0,0,0,0,0,0,0,0,0,0,30",
            "income,Salary,3000,0,3000,0,0,0,0,0,0,0,0,0,6000",
        ].map { $0 + "\r\n" }.joined())
        // Every expense row adds up to the year's spending (transfers left out).
        let summary = YearSummary.make(year: 2026, transactions: rows, categories: categories,
                                       now: TestSupport.date(2027, 1, 5), calendar: cal)
        let parsed = csv.split(separator: "\r\n").dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        let expenseTotal = parsed.filter { $0[0] == "expense" }.reduce(Decimal(0)) { $0 + Decimal(string: String($1[14]))! }
        XCTAssertEqual(expenseTotal, summary.spending)
        XCTAssertEqual(YearCSV.categoryTotals(transactions: [], categories: [], year: 2026, calendar: cal),
                       "type,category,jan,feb,mar,apr,may,jun,jul,aug,sep,oct,nov,dec,total\r\n")
    }

    func testTaggedCSVIsTheTransactionsFormatForTheYearOnly() {
        let csv = YearCSV.taggedTransactions(transactions: rows, accounts: [checking, savings], categories: categories,
                                             tag: "medical", year: 2026, calendar: cal)
        XCTAssertEqual(csv, [
            TransactionCSV.header.joined(separator: ","),
            "2026-01-15,expense,120.5,Clinic,Health > Doctor,Checking,,,Medical;tax",
            "2026-01-20,expense,30,Pharmacy,Health,Checking,,,\" medical \"",
            "2026-12-31,expense,80,Dentist,Health > Doctor,Checking,,,MEDICAL",
        ].map { $0 + "\r\n" }.joined())
        let tax = YearCSV.taggedTransactions(transactions: rows, accounts: [checking, savings], categories: categories,
                                             tag: "TAX", year: 2026, calendar: cal)
        XCTAssertEqual(tax.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, 3, "header + Clinic + the transfer")
        XCTAssertEqual(YearCSV.taggedTransactions(transactions: rows, accounts: [], categories: [], tag: " ", year: 2026,
                                                  calendar: cal),
                       TransactionCSV.header.joined(separator: ",") + "\r\n", "a blank tag matches nothing")
    }

    func testFileNames() {
        XCTAssertEqual(YearCSV.categoryTotalsFileName(year: 2026), "finance-2026-category-totals.csv")
        XCTAssertEqual(YearCSV.taggedFileName(year: 2026, tag: "Medical"), "finance-2026-tag-medical.csv")
        XCTAssertEqual(YearCSV.taggedFileName(year: 2026, tag: "Tax / 2026!"), "finance-2026-tag-tax-2026.csv")
        XCTAssertEqual(YearCSV.taggedFileName(year: 2026, tag: "../.."), "finance-2026-tag-tag.csv")
    }
}
