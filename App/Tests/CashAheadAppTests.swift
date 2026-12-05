import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// FORECAST1 "Cash ahead" in the app: the screen, the Recurring row and the optional Dashboard card
/// write nothing (records, store files, UserDefaults — an unreadable floor is not repaired); the
/// numbers are FinanceCore's `CashForecast` from today's `Balances`.
@MainActor
final class CashAheadAppTests: XCTestCase {
    private var container: ModelContainer?
    private var window: UIWindow?
    private let calendar = DashboardSnapshot.calendar
    private var savedDefaults: [String: Any?] = [:]
    private let keys = [DashboardLayoutStore.key, NetWorthNotice.seenKey, CashAheadFloor.key]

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

    /// The start is today's balance of Checking, Savings and Cash (not the card, investments, loan or
    /// home); every event is a sample rule's occurrence; the floor is read from its key.
    func testForecastIsFinanceCores() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        let accounts = try fetch(AccountRecord.self, context)
        let transactions = try fetch(TransactionRecord.self, context)
        let valuations = try fetch(ValuationRecord.self, context)
        let rules = try fetch(RecurringRuleRecord.self, context)

        let now = Date()
        let forecast = try XCTUnwrap(CashAheadData.forecast(filter: .everyone, accounts: accounts, transactions: transactions,
                                                            valuations: valuations, rules: rules, horizon: 90,
                                                            floor: CashAheadFloor.decode("500"), now: now))
        let cash = accounts.toDomain().filter(CashForecast.coversAccount)
        XCTAssertEqual(Set(cash.map(\.name)), ["Checking", "Savings", "Cash"])
        let balances = Balances.balances(accounts: cash, transactions: transactions.toDomain(),
                                         valuations: valuations.toDomain(), calendar: calendar, asOf: now)
        XCTAssertEqual(forecast.startBalance, cash.reduce(0) { $0 + (balances[$1.id] ?? 0) })
        XCTAssertEqual(forecast.days.count, 91)
        XCTAssertEqual(forecast.floor, 500)
        let names = Set(rules.map(\.name))
        XCTAssertTrue(forecast.events.allSatisfy { names.contains($0.name) })
        XCTAssertTrue(forecast.events.contains { $0.name == "Salary" && $0.amount > 0 })
        XCTAssertTrue(forecast.events.contains { $0.name == "Mortgage" && $0.amount < 0 })
        XCTAssertNotNil(forecast.typical, "the sample set has more than 3 full months")
        XCTAssertNil(CashAheadFloor.decode("not a number"))
        XCTAssertNil(CashAheadFloor.decode("-5"))
        XCTAssertEqual(CashAheadFloor.decode(CashAheadFloor.encode(Decimal(string: "412.5")!)), Decimal(string: "412.5"))
    }

    /// Rendering Cash ahead (with an unreadable floor, then a real one), Recurring and the Dashboard with
    /// the Cash ahead card on writes nothing: every record field, every store file and the app's
    /// UserDefaults domain are unchanged.
    func testCashAheadWritesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("forecast-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        RecurringProcessor.run(context: context)
        try context.save()

        var layout = DashboardLayout.default
        layout.setShown(.cashAhead, true)
        UserDefaults.standard.set(layout.encoded(), forKey: DashboardLayoutStore.key)
        NetWorthNotice.markSeen()

        func files() throws -> [String: Data] {
            var out: [String: Data] = [:]
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                out[name] = try Data(contentsOf: folder.appendingPathComponent(name))
            }
            return out
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        self.window = window
        let domain = Bundle.main.bundleIdentifier ?? ""

        for floor in ["not a number", "500"] {
            UserDefaults.standard.set(floor, forKey: CashAheadFloor.key)
            let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
            let recordsBefore = try StoreSnapshot.take(context)
            let filesBefore = try files()
            let screens: [AnyView] = [AnyView(NavigationStack { CashAheadView() }),
                                      AnyView(NavigationStack { RecurringListView() }),
                                      AnyView(NavigationStack { DashboardView() })]
            for screen in screens {
                window.rootViewController = UIHostingController(rootView: screen.modelContainer(container))
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                window.layoutIfNeeded()
                if let scroll = Self.firstScrollView(in: window) {
                    scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)),
                                            animated: false)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                    window.layoutIfNeeded()
                }
            }
            XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed (\(floor))")
            XCTAssertFalse(context.hasChanges, "nothing pending either")
            XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
            XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                           "no UserDefaults key written; an unreadable floor stays as it is")
            XCTAssertEqual(UserDefaults.standard.string(forKey: CashAheadFloor.key), floor)
        }
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
        return nil
    }
}
