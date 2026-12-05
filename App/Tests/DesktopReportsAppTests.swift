import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// DESKTOP1.1 "Reports in the browser": each report endpoint, served by the real router and data
/// provider from a sample store, answers the numbers of the phone screen's own FinanceCore call
/// (one derivation), and the household view exists only with a partner name.
@MainActor
final class DesktopReportsAppTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let calendar = DashboardSnapshot.calendar
    private var now = Date()
    private let host = "192.168.1.20:52814"
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        container = try PersistenceController.makeInMemoryContainer()
        now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 15))!
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        try XCTUnwrap(accounts.first { $0.name == "Savings" }).ownerRaw = AccountOwner.partner.rawValue
        let settings = try context.fetch(FetchDescriptor<AppSettingsRecord>()).first ?? {
            let row = AppSettingsRecord(currencyCode: "USD")
            context.insert(row)
            return row
        }()
        settings.partnerName = "Sam"
        try context.save()
        suite = "DesktopReportsAppTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.set("400", forKey: CashAheadFloor.key)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        container = nil
    }

    private func get<T: Decodable>(_ type: T.Type, _ target: String, status: Int = 200) throws -> T? {
        let auth = DesktopAuth(random: DesktopRandom.bytes, now: { [unowned self] in self.now })
        let data = DesktopDataProvider(container: container, isLocked: { false }, now: { [unowned self] in self.now },
                                       calendar: calendar, currencyCode: { "USD" }, defaults: defaults)
        let router = DesktopRouter(config: .init(host: host, origin: "https://" + host, assets: [:]), auth: auth, data: data,
                                   now: { [unowned self] in self.now })
        let code = try XCTUnwrap(auth.newCode())
        guard case .paired(let s) = auth.pair(code: code.digits, client: "Safari on Mac") else { XCTFail(); return nil }
        let r = router.handle(HTTPRequest(method: "GET", target: target, headers: [
            HTTPHeader(name: "Host", value: host), HTTPHeader(name: "Cookie", value: "\(DesktopRouter.cookieName)=\(s.tokenHex)")],
                                          body: [])).response
        XCTAssertEqual(r.status, status, target)
        guard r.status == 200 else { return nil }
        return try JSONDecoder().decode(T.self, from: Data(r.body))
    }

    private func records<T: PersistentModel>(_ type: T.Type) throws -> [T] { try context.fetch(FetchDescriptor<T>()) }
    private func v(_ d: Decimal) -> String { "\(d)" }

    func testEveryReportIsThePhoneScreensFinanceCoreResult() throws {
        let accounts = try records(AccountRecord.self), txRecords = try records(TransactionRecord.self)
        let valuations = try records(ValuationRecord.self), rules = try records(RecurringRuleRecord.self)
        let categories = try records(CategoryRecord.self).toDomain(), budgets = try records(BudgetRecord.self).map { $0.toDomain() }
        let txns = txRecords.toDomain()

        // Net worth (the Accounts / Reports trend series).
        let nw = try XCTUnwrap(try get(DesktopNetWorthReport.self, "/api/reports/net-worth"))
        let points = TrendSeries.netWorth(accounts: accounts.toDomain(), transactions: txns, valuations: valuations.toDomain(),
                                          now: now, calendar: calendar)
        XCTAssertFalse(points.isEmpty)
        XCTAssertEqual(nw.points.map(\.balance.value), points.map { v($0.balance) })

        // Spending by category, this month and last month.
        let sp = try XCTUnwrap(try get(DesktopSpendingReport.self, "/api/reports/spending?month=2026-11"))
        let nov = Reports.spendingByCategory(transactions: txns, categories: categories,
                                             in: calendar.dateInterval(of: .month, for: now)!, rollUpToParent: true)
        let oct = Reports.spendingByCategory(transactions: txns, categories: categories,
                                             in: calendar.dateInterval(of: .month, for: calendar.date(byAdding: .month, value: -1, to: now)!)!,
                                             rollUpToParent: true)
        XCTAssertEqual(Array(sp.rows.prefix(nov.count)).map(\.amount.value), nov.map { v($0.amount) })
        XCTAssertEqual(sp.previousTotal.value, v(oct.reduce(0) { $0 + $1.amount }))

        // Cash ahead (everyone, the phone's floor).
        for days in [30, 60, 90] {
            let cash = try XCTUnwrap(try get(DesktopCashReport.self, "/api/reports/cash?days=\(days)"))
            let f = try XCTUnwrap(CashAheadData.forecast(filter: .everyone, accounts: accounts, transactions: txRecords,
                                                         valuations: valuations, rules: rules, horizon: days, floor: 400, now: now,
                                                         calendar: calendar))
            XCTAssertEqual(cash.days.map(\.balance.value), f.days.map { v($0.balance) })
            XCTAssertEqual(cash.lowest?.value, v(f.lowest.balance))
            XCTAssertEqual(cash.floor?.value, "400")
        }

        // Subscriptions.
        let subs = try XCTUnwrap(try get(DesktopSubscriptionsReport.self, "/api/reports/subscriptions"))
        let list = SubscriptionsData.list(filter: .everyone, accounts: accounts, transactions: txRecords, rules: rules,
                                          hiddenJSON: nil, now: now, calendar: calendar)
        XCTAssertFalse(list.items.isEmpty)
        XCTAssertEqual(subs.items.map(\.amount.value), list.items.map { v($0.amount) })
        XCTAssertEqual(subs.items.map(\.frequency), list.items.map(\.frequency.uiLabel))
        XCTAssertEqual(subs.monthlyTotal.value, v(list.monthlyTotal))

        // What changed.
        let ch = try XCTUnwrap(try get(DesktopChangesReport.self, "/api/reports/changes"))
        let lines = Insights.whatChanged(transactions: txns, categories: categories, asOf: now, calendar: calendar)
        XCTAssertEqual(ch.lines.map(\.current.value), lines.map { v($0.current) })

        // Month in review (default: the last finished month).
        let mr = try XCTUnwrap(try get(DesktopMonthReviewReport.self, "/api/reports/month"))
        let review = MonthReview.make(month: MonthReview.lastFinishedMonth(now: now, calendar: calendar), transactions: txns,
                                      categories: categories, budgets: budgets, accounts: accounts.toDomain(),
                                      valuations: valuations.toDomain(), now: now, calendar: calendar)
        XCTAssertEqual(mr.month, "2026-10")
        XCTAssertEqual([mr.income.value, mr.spending.value, mr.saved.value], [v(review.income), v(review.spending), v(review.saved)])
        XCTAssertEqual(mr.categories.map(\.spent.value), review.categories.map { v($0.spent) })

        // Year at a glance.
        let yr = try XCTUnwrap(try get(DesktopYearReport.self, "/api/reports/year?year=2026"))
        let year = YearSummary.make(year: 2026, transactions: txns, categories: categories, now: now, calendar: calendar)
        XCTAssertEqual(yr.months.map(\.spending.value), year.months.map { v($0.expense) })
        XCTAssertEqual(yr.income.value, v(year.income))

        // Me & partner.
        let hh = try XCTUnwrap(try get(DesktopHouseholdReport.self, "/api/reports/household?period=2026-10"))
        let report = HouseholdData.report(accounts: accounts, transactions: txRecords, categories: try records(CategoryRecord.self),
                                          period: .month(calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12))!),
                                          now: now, calendar: calendar)
        XCTAssertEqual(hh.columns.map(\.title), ["Me", "Sam", "Joint"])
        XCTAssertEqual(hh.columns.map(\.spending.value), report.columns.map { v($0.spending) })
        XCTAssertEqual(hh.columns.map(\.income.value), report.columns.map { v($0.income) })

        // Investments.
        let inv = try XCTUnwrap(try get(DesktopInvestmentsReport.self, "/api/reports/investments"))
        let perf = InvestmentPerformanceSnapshot(accounts: accounts.toDomain(), valuations: valuations.toDomain(),
                                                 holdings: try records(HoldingRecord.self).toDomain(), calendar: calendar)
        XCTAssertEqual(inv.value.value, v(perf.summary.value))
        XCTAssertEqual(inv.slices.map(\.value.value), perf.allocation.slices.map { v($0.value) })
    }

    func testMeAndPartnerOnlyWithAPartnerName() throws {
        let index = try XCTUnwrap(try get(DesktopReportIndex.self, "/api/reports"))
        XCTAssertTrue(index.reports.contains { $0.id == "household" && $0.title == "Me & Sam" })
        try XCTUnwrap(try context.fetch(FetchDescriptor<AppSettingsRecord>()).first).partnerName = "  "
        try context.save()
        let without = try XCTUnwrap(try get(DesktopReportIndex.self, "/api/reports"))
        XCTAssertFalse(without.reports.contains { $0.id == "household" })
        XCTAssertEqual(without.reports.count, DesktopReports.Kind.allCases.count - 1)
        _ = try get(DesktopHouseholdReport.self, "/api/reports/household", status: 404)
    }

    /// Follow-up: the page and its reports use the phone's currency (the Settings row's code), not the
    /// default code; the provider reads the row with a fetch and never creates one.
    func testPageAndReportsUseTheSettingsCurrency() throws {
        try XCTUnwrap(try records(AppSettingsRecord.self).first).currencyCode = "EUR"
        try context.save()
        let data = DesktopDataProvider(container: container, isLocked: { false }, now: { [unowned self] in self.now },
                                       calendar: calendar, defaults: defaults)
        let euro = Money.format(12, currencyCode: "EUR")
        let dashboard = try data.dashboard()
        XCTAssertEqual(dashboard.spentThisMonth.text, Money.format(Decimal(string: dashboard.spentThisMonth.value)!, currencyCode: "EUR"))
        XCTAssertEqual(dashboard.netWorth.text, Money.format(Decimal(string: dashboard.netWorth.value)!, currencyCode: "EUR"))
        XCTAssertEqual(try data.formOptions().currencyCode, "EUR")
        guard case .spending(let spending) = try data.report(.spending, query: ["month": "2026-11"]) else { return XCTFail("spending") }
        let row = try XCTUnwrap(spending.rows.first)
        XCTAssertEqual(row.amount.text, Money.format(Decimal(string: row.amount.value)!, currencyCode: "EUR"))
        XCTAssertNotEqual(Money.format(12, currencyCode: "USD"), euro, "the check tells EUR from USD")
        XCTAssertEqual(DesktopDataProvider.appCurrencyCode(in: context), "EUR")

        // No settings row: the phone's fallback (Money.defaultCurrencyCode), and still no row afterwards.
        let empty = try PersistenceController.makeInMemoryContainer()
        XCTAssertEqual(DesktopDataProvider.appCurrencyCode(in: ModelContext(empty)), Money.defaultCurrencyCode)
        XCTAssertEqual(try empty.mainContext.fetch(FetchDescriptor<AppSettingsRecord>()).count, 0)
    }
}
