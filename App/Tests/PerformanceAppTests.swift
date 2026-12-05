import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Portfolio P3 — Performance in the app: the screens that show gains, allocation and the change
/// over time (Accounts page, every account detail, the Dashboard with the optional Performance card
/// on, Reports → Net worth with Investments over time) write nothing; and their numbers are
/// FinanceCore's (one derivation for Investments over time).
@MainActor
final class PerformanceAppTests: XCTestCase {
    private var container: ModelContainer?
    private var window: UIWindow?
    private let calendar = DashboardSnapshot.calendar
    private lazy var now: Date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 24, hour: 15))!
    private var savedDefaults: [String: Any?] = [:]
    private let keys = [DashboardLayoutStore.key, NetWorthNotice.seenKey]

    override func setUp() {
        super.setUp()
        for key in keys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        for key in keys {
            if let value = savedDefaults[key] ?? nil { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        super.tearDown()
    }

    private func fetch<T: PersistentModel>(_ type: T.Type, _ context: ModelContext) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
    }

    /// Sample data (Brokerage with 5 holdings) where two holdings got a cost basis from "the file":
    /// VTI a plain one, AAPL the v0.5 fixture's 38-digit one; the rest have none.
    private func load(into context: ModelContext) throws {
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        let holdings = try fetch(HoldingRecord.self, context)
        XCTAssertFalse(holdings.isEmpty, "sample data has holdings")
        try XCTUnwrap(holdings.first { $0.symbol == "VTI" }).costBasisText = "21000"
        try XCTUnwrap(holdings.first { $0.symbol == "AAPL" }).costBasisText = "98765432109876543210.123456789012345678"
        try context.save()
    }

    /// The Accounts page line, the Dashboard card and Reports read FinanceCore's numbers: N of M,
    /// the exact gain, every class adding up to the total; Investments over time is Net worth's
    /// derivation over the investment accounts and ends at the Investments subtotal.
    func testNumbersAreFinanceCores() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        try load(into: context)
        let accounts = try fetch(AccountRecord.self, context).toDomain()
        let valuations = try fetch(ValuationRecord.self, context).toDomain()
        let holdings = try fetch(HoldingRecord.self, context).toDomain()
        let transactions = try fetch(TransactionRecord.self, context).toDomain()

        let p = InvestmentPerformanceSnapshot(accounts: accounts, valuations: valuations, holdings: holdings,
                                              calendar: calendar)
        XCTAssertEqual(p.summary.holdingsWithBasis, 2)
        XCTAssertEqual(p.summary.holdingsCounted, 4, "VTI, VXUS, AAPL, BND; the money market line is cash")
        XCTAssertEqual(p.summary.coverageText, "Gain for 2 of 4 holdings")
        let vti = try XCTUnwrap(holdings.first { $0.symbol == "VTI" })
        let aapl = try XCTUnwrap(holdings.first { $0.symbol == "AAPL" })
        XCTAssertEqual(p.summary.gain, vti.value + aapl.value - 21000 - Decimal(string: "98765432109876543210.123456789012345678")!)
        XCTAssertEqual(p.allocation.slices.map(\.value).reduce(0, +), p.allocation.total)
        XCTAssertEqual(p.allocation.slices.map(\.assetClass), [.stocks, .etfs, .bonds, .cash])
        XCTAssertEqual(p.allocation.accountsCovered, 1)
        XCTAssertEqual(p.allocation.accountsWithoutHoldings, 1, "the 401(k) has values only")

        let interval = ReportPeriod.last12Months.interval(now: now, calendar: calendar)
        let points = Reports.investmentsOverTime(accounts: accounts, transactions: transactions, valuations: valuations,
                                                 in: interval, now: now, calendar: calendar)
        XCTAssertEqual(points, Reports.netWorthOverTime(accounts: accounts.filter { $0.type == .investment },
                                                        transactions: transactions, valuations: valuations,
                                                        in: interval, now: now, calendar: calendar))
        XCTAssertEqual(points.last?.balance, Balances.summary(accounts: accounts, transactions: transactions,
                                                              valuations: valuations, calendar: calendar).investments)

        // The Brokerage's change from its first value: money in = the logged monthly transfers.
        let brokerage = try XCTUnwrap(accounts.first { $0.name == "Brokerage" })
        let change = try XCTUnwrap(Performance.valueChange(accountId: brokerage.id, valuations: valuations,
                                                           transactions: transactions, calendar: calendar).change)
        XCTAssertGreaterThan(change.moneyIn, 0)
        XCTAssertEqual(change.netFlows + change.marketChange, change.change)
    }

    /// Rendering every P3 screen writes nothing: every record field, every store file and the app's
    /// UserDefaults domain are unchanged (the Performance card shown, the net worth caption already
    /// seen, so nothing has a reason to write).
    func testPerformanceScreensWriteNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("p3-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        try load(into: context)
        let accountIds = try fetch(AccountRecord.self, context).filter { $0.accountType == .investment }.map(\.id)
        XCTAssertEqual(accountIds.count, 2)

        var layout = DashboardLayout.default
        layout.setShown(.performance, true)
        UserDefaults.standard.set(layout.encoded(), forKey: DashboardLayoutStore.key)
        NetWorthNotice.markSeen()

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

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        self.window = window
        var screens: [AnyView] = [AnyView(NavigationStack { AccountListView() }),
                                  AnyView(NavigationStack { DashboardView() }),
                                  AnyView(NavigationStack { ReportsView(kind: .netWorth, period: .last12Months) })]
        screens += accountIds.map { id in AnyView(NavigationStack { AccountDetailView(accountId: id) }) }
        screens += accountIds.map { id in AnyView(NavigationStack { HoldingsListView(accountId: id) }) }
        for screen in screens {
            window.rootViewController = UIHostingController(rootView: screen.modelContainer(container))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            window.layoutIfNeeded()
            // Scroll down so the lazy list builds the Performance / Investments over time rows too.
            if let scroll = Self.firstScrollView(in: window) {
                scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)),
                                        animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                window.layoutIfNeeded()
            }
        }

        XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed")
        XCTAssertFalse(context.hasChanges, "nothing pending either")
        XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written")
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
        return nil
    }
}
