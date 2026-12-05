import XCTest
@testable import FinanceCore

/// DESKTOP1.1 "Reports in the browser": every report's numbers are the FinanceCore function's own
/// result for the same rows (one derivation), on the deterministic sample store; and the report
/// paths are GET-only, behind the session like every other `/api/` path.
final class DesktopReportsTests: XCTestCase {
    private let cal: Calendar = { var c = TestSupport.calendar; c.locale = Locale(identifier: "en_US_POSIX"); return c }()
    private lazy var now = TestSupport.date(2026, 11, 20, 12)
    private let incomeGroup = Category(name: "Income")
    private lazy var categories = [incomeGroup, Category(name: "Salary", parentId: incomeGroup.id)]
        + ["Food", "Groceries", "Restaurants", "Coffee", "Housing", "Mortgage", "Utilities",
           "Subscriptions", "Shopping", "Transportation", "Gas", "Healthcare", "Travel", "Entertainment"]
        .map { Category(name: $0) }
    private lazy var set = SampleData.generate(asOf: now, calendar: cal, categories: categories)
    private let format: (Decimal) -> String = { "$\($0)" }

    private func input(partner: String? = "Sam", floor: Decimal? = 500, hidden: Set<String> = []) -> DesktopReportInput {
        DesktopReportInput(
            base: DesktopViews.Input(transactions: set.transactions, accounts: set.accounts, categories: categories,
                                     budgets: set.budgets, valuations: set.valuations, hasSampleData: true, now: now,
                                     calendar: cal, currencyCode: "USD", format: format),
            rules: set.recurringRules, holdings: set.holdings, hiddenSubscriptions: hidden, cashFloor: floor,
            partnerName: partner, frequencyLabel: { "\($0)" })
    }

    private func v(_ d: Decimal) -> String { "\(d)" }

    func testNetWorthIsReportsNetWorthOverTime() {
        let r = DesktopReports.netWorth(input())
        let points = Reports.netWorthOverTime(accounts: set.accounts, transactions: set.transactions, valuations: set.valuations,
                                              in: Reports.trendInterval(now: now, calendar: cal), now: now, calendar: cal)
        XCTAssertFalse(points.isEmpty)
        XCTAssertEqual(r.points.map(\.balance.value), points.map { v($0.balance) })
        XCTAssertEqual(r.points.map(\.isNow), points.map(\.isNow))
        XCTAssertEqual(r.points.last?.label, "Now")
        XCTAssertEqual(r.current?.value, v(Balances.summary(accounts: set.accounts, transactions: set.transactions,
                                                            valuations: set.valuations, calendar: cal).total))
        XCTAssertEqual(r.changeText, BalanceTrend(points: points)?.text(money: format, calendar: cal))
    }

    func testSpendingIsReportsSpendingByCategoryForBothMonths() {
        for parents in [true, false] {
            let r = DesktopReports.spending(input(), month: TestSupport.date(2026, 10, 15), parents: parents)
            let oct = Reports.spendingByCategory(transactions: set.transactions, categories: categories,
                                                 in: DesktopViews.monthInterval(containing: TestSupport.date(2026, 10, 1), calendar: cal),
                                                 rollUpToParent: parents)
            let sep = Reports.spendingByCategory(transactions: set.transactions, categories: categories,
                                                 in: DesktopViews.monthInterval(containing: TestSupport.date(2026, 9, 1), calendar: cal),
                                                 rollUpToParent: parents)
            XCTAssertEqual(r.month, "2026-10")
            XCTAssertEqual(r.previousMonth, "2026-09")
            XCTAssertEqual(Array(r.rows.prefix(oct.count)).map(\.name), oct.map(\.name), "this month's categories, largest first")
            XCTAssertEqual(Array(r.rows.prefix(oct.count)).map(\.amount.value), oct.map { v($0.amount) })
            let sepById = Dictionary(sep.map { ($0.name, $0.amount) }, uniquingKeysWith: { a, _ in a })
            for row in r.rows {
                XCTAssertEqual(row.previous.value, v(sepById[row.name] ?? 0), row.name)
            }
            XCTAssertEqual(r.total.value, v(oct.reduce(0) { $0 + $1.amount }))
            XCTAssertEqual(r.previousTotal.value, v(sep.reduce(0) { $0 + $1.amount }))
            XCTAssertTrue(r.totalChangeText.contains("September"), r.totalChangeText)
        }
    }

    func testCashAheadIsCashForecast() throws {
        for days in [30, 60, 90] {
            let r = DesktopReports.cash(input(), horizon: days)
            let f = try XCTUnwrap(CashForecast.make(accounts: set.accounts, transactions: set.transactions, valuations: set.valuations,
                                                    rules: set.recurringRules, filter: .everyone, now: now, horizon: days,
                                                    floor: 500, calendar: cal))
            XCTAssertTrue(r.available)
            XCTAssertEqual(r.horizon, days)
            XCTAssertEqual(r.days.map(\.balance.value), f.days.map { v($0.balance) })
            XCTAssertEqual(r.days.map { $0.withTypical?.value }, f.days.map { $0.withTypical.map(v) })
            XCTAssertEqual(r.events.map(\.amount.value), f.events.map { v($0.amount) })
            XCTAssertEqual(r.events.map(\.balanceAfter.value), f.events.map { v($0.balanceAfter) })
            XCTAssertEqual(r.lowest?.value, v(f.lowest.balance))
            XCTAssertEqual(r.lowestText, f.lowestText(money: format, calendar: cal))
            XCTAssertEqual(r.warnings.map(\.text), f.warnings(typical: false, money: format, calendar: cal).map(\.text))
            XCTAssertEqual(r.floor?.value, "500")
        }
        XCTAssertEqual(DesktopReports.horizon(["days": "45"]), 30, "only 30 / 60 / 90")
        XCTAssertEqual(DesktopReports.horizon(["days": "90"]), 90)
        let none = DesktopReportInput(base: DesktopViews.Input(transactions: [], accounts: [], categories: [], budgets: [], valuations: [],
                                                               hasSampleData: false, now: now, calendar: cal, currencyCode: "USD",
                                                               format: format),
                                      rules: [], holdings: [], hiddenSubscriptions: [], cashFloor: nil, partnerName: nil,
                                      frequencyLabel: { "\($0)" })
        XCTAssertFalse(DesktopReports.cash(none, horizon: 30).available)
    }

    func testSubscriptionsAreSubscriptionFinder() {
        let list = SubscriptionFinder.find(transactions: set.transactions, rules: set.recurringRules, asOf: now, calendar: cal)
        XCTAssertFalse(list.items.isEmpty)
        let r = DesktopReports.subscriptions(input())
        XCTAssertEqual(r.items.map(\.name), list.items.map(\.name))
        XCTAssertEqual(r.items.map(\.amount.value), list.items.map { v($0.amount) })
        XCTAssertEqual(r.items.map(\.monthly.value), list.items.map { v($0.monthlyCostRounded) })
        XCTAssertEqual(r.monthlyTotal.value, v(list.monthlyTotal))
        XCTAssertEqual(r.yearlyTotal.value, v(list.yearlyTotal))
        // The phone's hidden list applies (read only).
        let hidden = DesktopReports.subscriptions(input(hidden: [list.items[0].id]))
        XCTAssertEqual(hidden.items.count, list.items.count - 1)
        XCTAssertEqual(hidden.hiddenCount, 1)
    }

    func testWhatChangedIsInsights() {
        let lines = Insights.whatChanged(transactions: set.transactions, categories: categories, asOf: now, calendar: cal)
        let r = DesktopReports.changes(input())
        XCTAssertEqual(r.lines.map(\.text), lines.map { $0.text(money: format) })
        XCTAssertEqual(r.lines.map(\.current.value), lines.map { v($0.current) })
        XCTAssertEqual(r.month, "2026-11")
    }

    func testMonthInReviewIsMonthReview() {
        let r = DesktopReports.monthReview(input(), month: TestSupport.date(2026, 10, 1))
        let m = MonthReview.make(month: TestSupport.date(2026, 10, 1), transactions: set.transactions, categories: categories,
                                 budgets: set.budgets, accounts: set.accounts, valuations: set.valuations, now: now, calendar: cal)
        XCTAssertTrue(r.hasActivity)
        XCTAssertEqual(r.income.value, v(m.income))
        XCTAssertEqual(r.spending.value, v(m.spending))
        XCTAssertEqual(r.saved.value, v(m.saved))
        XCTAssertEqual(r.categories.map(\.spent.value), m.categories.map { v($0.spent) })
        XCTAssertEqual(r.categories.map(\.status), m.categories.map { $0.status?.rawValue })
        XCTAssertEqual(r.biggestExpenses.map(\.amount.value), m.biggestExpenses.map { v($0.amount) })
        XCTAssertEqual(r.netWorthEnd?.value, m.netWorthEnd.map(v))
        XCTAssertEqual(r.netWorthChange?.value, m.netWorthChange.map(v))
        // Without a month: the last finished one, like the phone.
        guard case .month(let last)? = DesktopReports.report(.month, input: input(), query: [:]) else { return XCTFail() }
        XCTAssertEqual(last.month, "2026-10")
    }

    func testYearIsYearSummary() {
        let s = YearSummary.make(year: 2026, transactions: set.transactions, categories: categories, now: now, calendar: cal)
        let r = DesktopReports.year(input(), year: 2026)
        XCTAssertEqual(r.year, 2026)
        XCTAssertEqual(r.years, YearSummary.years(transactions: set.transactions, now: now, calendar: cal))
        XCTAssertEqual(r.months.map(\.income.value), s.months.map { v($0.income) })
        XCTAssertEqual(r.months.map(\.spending.value), s.months.map { v($0.expense) })
        XCTAssertEqual(r.income.value, v(s.income))
        XCTAssertEqual(r.spending.value, v(s.spending))
        XCTAssertEqual(r.categories.map(\.amount.value), s.categories.map { v($0.amount) })
        XCTAssertEqual(DesktopReports.year(input(), year: 1990).year, r.years.first, "a year without data is the newest")
    }

    func testHouseholdIsHouseholdReportAndNeedsAPartnerName() {
        for (raw, period) in [("2026-10", HouseholdPeriod.month(TestSupport.date(2026, 10, 1))), ("3m", .lastThreeMonths),
                              ("year", .thisYear)] {
            let h = HouseholdReport.make(accounts: set.accounts, transactions: set.transactions, categories: categories,
                                         period: period, now: now, calendar: cal)
            guard let r = DesktopReports.household(input(), period: raw) else { return XCTFail(raw) }
            XCTAssertEqual(r.period, raw)
            XCTAssertEqual(r.columns.map(\.title), ["Me", "Sam", "Joint"])
            XCTAssertEqual(r.columns.map(\.income.value), h.columns.map { v($0.income) })
            XCTAssertEqual(r.columns.map(\.spending.value), h.columns.map { v($0.spending) })
            XCTAssertEqual(r.totalSaved.value, v(h.totalSaved))
            XCTAssertEqual(r.jointHalfMe.value, v(h.jointHalf.me))
        }
        XCTAssertNil(DesktopReports.household(input(partner: nil), period: nil))
        XCTAssertNil(DesktopReports.household(input(partner: "   "), period: nil), "a blank name is no name")
        XCTAssertNil(DesktopReports.report(.household, input: input(partner: nil), query: [:]))
        XCTAssertFalse(DesktopReports.index(input(partner: nil)).reports.map(\.id).contains("household"))
        XCTAssertEqual(DesktopReports.index(input()).reports.map(\.title).last(where: { $0.hasPrefix("Me") }), "Me & Sam")
    }

    func testInvestmentsArePerformance() {
        let summary = Performance.summary(accounts: set.accounts, valuations: set.valuations, holdings: set.holdings, calendar: cal)
        let allocation = Performance.allocation(accounts: set.accounts, valuations: set.valuations, holdings: set.holdings, calendar: cal)
        let r = DesktopReports.investments(input())
        XCTAssertTrue(r.hasHoldings)
        XCTAssertEqual(r.value.value, v(summary.value))
        XCTAssertEqual(r.gain.value, v(summary.gain))
        XCTAssertEqual(r.costBasis.value, v(summary.costBasis))
        XCTAssertEqual(r.coverageText, summary.coverageText)
        XCTAssertEqual(r.slices.map(\.value.value), allocation.slices.map { v($0.value) })
        XCTAssertEqual(r.slices.map(\.title), allocation.slices.map(\.assetClass.title))
        XCTAssertEqual(r.allocationTotal.value, v(allocation.total))
    }

    // MARK: Router

    private let host = "192.168.1.20:52814"

    private func get(_ router: DesktopRouter, _ target: String, cookie: String?, method: String = "GET") -> HTTPResponse {
        var headers = [HTTPHeader(name: "Host", value: host)]
        if let cookie { headers.append(HTTPHeader(name: "Cookie", value: "\(DesktopRouter.cookieName)=\(cookie)")) }
        if method == "POST" {
            headers.append(HTTPHeader(name: "Content-Type", value: "application/json"))
        }
        return router.handle(HTTPRequest(method: method, target: target, headers: headers, body: [])).response
    }

    func testReportPathsAreSessionGETsOnly() throws {
        let spy = SpyDataSource()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let random = CountingRandom()
        let auth = DesktopAuth(random: { random.bytes($0) }, now: { clock })
        let router = DesktopRouter(config: .init(host: host, origin: "https" + "://" + host, assets: [:]), auth: auth, data: spy,
                                   now: { clock })
        let paths = [DesktopReports.indexPath] + DesktopReports.Kind.allCases.map(\.path)
        for path in paths {
            XCTAssertTrue(DesktopRouter.sessionPaths.contains { $0.method == "GET" && $0.path == path }, path)
            XCTAssertEqual(get(router, path, cookie: nil).status, 401, path)
        }
        XCTAssertEqual(spy.calls, [])
        let code = try XCTUnwrap(auth.newCode())
        guard case .paired(let s) = auth.pair(code: code.digits, client: "Safari on Mac") else { return XCTFail() }
        clock += 1
        for path in paths {
            let r = get(router, path + "?month=2026-10", cookie: s.tokenHex)
            XCTAssertEqual(r.status, 200, path)
            XCTAssertEqual(r.header("content-type"), "application/json; charset=utf-8")
        }
        XCTAssertEqual(spy.calls, ["reports"] + DesktopReports.Kind.allCases.map { "report:" + $0.rawValue })
        spy.calls = []
        XCTAssertEqual(get(router, "/api/reports/nope", cookie: s.tokenHex).status, 404)
        // No write verbs on reports: a POST (even with a session) is refused before any data call.
        XCTAssertEqual(get(router, DesktopReports.Kind.cash.path, cookie: s.tokenHex, method: "POST").status, 403, "no CSRF")
        XCTAssertEqual(get(router, DesktopReports.Kind.cash.path, cookie: s.tokenHex, method: "DELETE").status, 405)
        XCTAssertEqual(spy.calls, [])
    }
}
