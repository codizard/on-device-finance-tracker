import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Accounts & net worth A1 "See the trend" in the app (docs/requirements/ACCOUNTS_NET_WORTH.md):
/// ACC-GR-18 one derivation (every chart's series is the Reports function's output and its last
/// point is the headline), ACC-GR-1 charts write nothing, ACC-8a the one-time caption's flag.
/// Fixed clock: sample data and every series are built for `now` below.
@MainActor
final class NetWorthTrendAppTests: XCTestCase {
    private var container: ModelContainer?
    private var window: UIWindow?
    private let calendar = DashboardSnapshot.calendar
    private lazy var now: Date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 24, hour: 15))!

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private func fetch<T: PersistentModel>(_ type: T.Type, _ context: ModelContext) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
    }

    /// Sample data for `now`, with Savings made the partner's (a household, so the filter matters).
    private func sampleStore() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        let accounts = try fetch(AccountRecord.self, context)
        try XCTUnwrap(accounts.first { $0.name == "Savings" }).ownerRaw = AccountOwner.partner.rawValue
        // A2: balance updates on Checking (two), Savings (the partner's) and a card, so every chart
        // below also follows balance updates (ACC-GR-18 with the family rule).
        let checking = try XCTUnwrap(accounts.first { $0.accountType == .checking })
        let savings = try XCTUnwrap(accounts.first { $0.name == "Savings" })
        var points: [(AccountRecord, Int, Decimal)] = [(checking, -70, 4321), (checking, -20, dec("3999.5")), (savings, -40, 12000)]
        if let card = accounts.first(where: { $0.accountType == .creditCard }) { points.append((card, -10, dec("-812.40"))) }
        for (account, daysAgo, value) in points {
            let d = calendar.date(byAdding: .day, value: daysAgo, to: calendar.startOfDay(for: now))!
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: d)!
            context.insert(ValuationRecord(accountId: account.id, date: noon, value: value, sourceRaw: Valuation.balanceSource,
                                           createdAt: noon, updatedAt: noon))
        }
        try context.save()
        return context
    }

    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    /// ACC-GR-18: the Dashboard sparkline (every person filter) and the Accounts page chart are
    /// exactly `Reports.netWorthOverTime` over the trend window for the accounts in view, and their
    /// last point is `Balances.summary(…).total` — the headline each screen shows.
    func testEveryChartIsTheReportsSeriesAndEndsAtTheHeadline() throws {
        let context = try sampleStore()
        let transactions = try fetch(TransactionRecord.self, context)
        let accounts = try fetch(AccountRecord.self, context)
        let categories = try fetch(CategoryRecord.self, context)
        let rules = try fetch(RecurringRuleRecord.self, context)
        let valuations = try fetch(ValuationRecord.self, context)
        XCTAssertTrue(accounts.isHousehold)
        let window = Reports.trendInterval(now: now, calendar: calendar)

        for filter in PersonFilter.allCases {
            let dashboard = DashboardSnapshot.inView(filter, transactions: transactions, accounts: accounts,
                                                     categories: categories, rules: rules, valuations: valuations,
                                                     now: now, calendar: calendar)
            let ids = accounts.ids(for: filter)
            let inView = (ids.map { ids in accounts.filter { ids.contains($0.id) } } ?? accounts).toDomain()
            let txns = transactions.inView(ids).toDomain()
            let expected = Reports.netWorthOverTime(accounts: inView, transactions: txns, valuations: valuations.toDomain(),
                                                    in: window, now: now, calendar: calendar)
            XCTAssertEqual(dashboard.netWorthPoints, expected, "\(filter): Dashboard series = Reports' series")
            XCTAssertGreaterThanOrEqual(expected.count, 2, "\(filter): sample data draws a chart")
            XCTAssertEqual(dashboard.netWorthPoints.last?.isNow, true)
            XCTAssertEqual(dashboard.netWorthPoints.last?.balance, dashboard.netWorth, "\(filter): last point = headline")
            XCTAssertEqual(dashboard.netWorth,
                           Balances.summary(accounts: inView, transactions: txns, valuations: valuations.toDomain(),
                                            calendar: calendar).total)
        }
        // The partner's series is not everyone's (the filter really applies).
        let sam = DashboardSnapshot.inView(.partner, transactions: transactions, accounts: accounts, categories: categories,
                                           rules: rules, valuations: valuations, now: now, calendar: calendar)
        let all = DashboardSnapshot.inView(.everyone, transactions: transactions, accounts: accounts, categories: categories,
                                           rules: rules, valuations: valuations, now: now, calendar: calendar)
        XCTAssertNotEqual(sam.netWorthPoints.map(\.balance), all.netWorthPoints.map(\.balance))

        // Accounts page (household-wide): the same function, the same headline.
        let page = AccountBalanceSnapshot(accounts: accounts, transactions: transactions, valuations: valuations,
                                          now: now, calendar: calendar)
        XCTAssertEqual(page.netWorthPoints, all.netWorthPoints)
        XCTAssertEqual(page.netWorthPoints.last?.balance, page.netWorth)

        // Account detail: each account's series is Reports' account series; its last point is the row balance.
        for account in accounts.toDomain() where !account.isArchived {
            let points = TrendSeries.account(account, transactions: transactions.toDomain(),
                                             valuations: valuations.toDomain(), now: now, calendar: calendar)
            let expected = Reports.accountBalancesOverTime(accounts: [account], transactions: transactions.toDomain(),
                                                           valuations: valuations.toDomain(), in: window, now: now,
                                                           calendar: calendar)[0].points
            XCTAssertEqual(points, expected, account.name)
            XCTAssertEqual(points.last?.balance, page.balances[account.id], "\(account.name): last point = its balance")
        }
    }

    /// ACC-GR-1: the Accounts page, the Dashboard and every account detail (all their charts) write
    /// nothing: on an on-disk store every record field and every store file is unchanged, and the
    /// app's UserDefaults domain is identical.
    func testChartsWriteNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("a1-charts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        try context.save()
        let accountIds = try fetch(AccountRecord.self, context).map(\.id)

        func files() throws -> [String: Data] {
            var out: [String: Data] = [:]
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                out[name] = try Data(contentsOf: folder.appendingPathComponent(name))
            }
            return out
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        let recordsBefore = try StoreSnapshot.take(context)
        let filesBefore = try files()

        // Each screen full-window in turn, so its lazy list builds the chart rows.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        self.window = window
        var screens: [AnyView] = [AnyView(NavigationStack { AccountListView() }), AnyView(NavigationStack { DashboardView() })]
        screens += accountIds.map { id in AnyView(NavigationStack { AccountDetailView(accountId: id) }) }
        for screen in screens {
            window.rootViewController = UIHostingController(rootView: screen.modelContainer(container))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            window.layoutIfNeeded()
        }

        XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed")
        XCTAssertFalse(context.hasChanges, "nothing pending either")
        XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written")
    }

    /// ACC-8a: the caption's flag is written once, only when absent; a value this build can't read
    /// (a newer build's) counts as seen and is never rewritten.
    func testNetWorthNoticeFlagIsWrittenOnlyWhenAbsent() throws {
        let suite = "a1-notice-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(NetWorthNotice.wasSeen(defaults))
        XCTAssertTrue(NetWorthNotice.markSeen(defaults))
        XCTAssertEqual(defaults.object(forKey: NetWorthNotice.seenKey) as? Bool, true)
        defaults.set("seen-by-a-newer-build", forKey: NetWorthNotice.seenKey)
        XCTAssertTrue(NetWorthNotice.wasSeen(defaults))
        NetWorthNotice.markSeen(defaults)
        XCTAssertEqual(defaults.string(forKey: NetWorthNotice.seenKey), "seen-by-a-newer-build", "never rewritten")
    }
}
