import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// SUBS1 "Subscriptions" in the app: the sample set's recurring charges are found with FinanceCore's
/// numbers; the screen, the Recurring row and the optional Dashboard card write nothing (records, store
/// files, UserDefaults — an unreadable hidden list is not repaired).
@MainActor
final class SubscriptionsAppTests: XCTestCase {
    private var container: ModelContainer?
    private var window: UIWindow?
    private var savedDefaults: [String: Any?] = [:]
    private let keys = [DashboardLayoutStore.key, NetWorthNotice.seenKey, SubscriptionsHidden.key]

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

    /// Sample data: Netflix, Spotify, Planet Fitness, Comcast, Verizon (card), the HOA (checking) are
    /// found; the Mortgage rule is listed as set up; groceries (variable amounts) are not.
    func testSampleSubscriptionsAreFinanceCores() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        let accounts = try fetch(AccountRecord.self, context)
        let transactions = try fetch(TransactionRecord.self, context)
        let rules = try fetch(RecurringRuleRecord.self, context)

        let list = SubscriptionsData.list(filter: .everyone, accounts: accounts, transactions: transactions, rules: rules,
                                          hiddenJSON: nil)
        let names = Set(list.items.map(\.name))
        for name in ["Netflix", "Spotify", "Planet Fitness", "Comcast Xfinity", "Verizon Wireless", "Oak Ridge HOA", "Mortgage"] {
            XCTAssertTrue(names.contains(name), "\(name) in \(names)")
        }
        XCTAssertFalse(names.contains("Costco"))
        XCTAssertEqual(list.items.first { $0.name == "Mortgage" }?.ruleId, rules.first { $0.name == "Mortgage" }?.id)
        XCTAssertEqual(list, SubscriptionFinder.find(transactions: transactions.toDomain(),
                                                     rules: rules.compactMap { $0.toDomain() }, hidden: [],
                                                     asOf: Date(), calendar: DashboardSnapshot.calendar))

        let hidden = SubscriptionsData.list(filter: .everyone, accounts: accounts, transactions: transactions, rules: rules,
                                            hiddenJSON: SubscriptionsHidden.encode(["netflix|expense"]))
        XCTAssertFalse(hidden.items.contains { $0.name == "Netflix" })
        XCTAssertEqual(hidden.hidden.map(\.name), ["Netflix"])
        XCTAssertEqual(SubscriptionsHidden.decode("not json"), [])
    }

    /// Rendering Subscriptions (with an unreadable hidden list, then a real one), Recurring and the
    /// Dashboard with the Subscriptions card on writes nothing.
    func testSubscriptionsWriteNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("subs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        RecurringProcessor.run(context: context)
        try context.save()

        var layout = DashboardLayout.default
        layout.setShown(.subscriptions, true)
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

        for hidden in ["{not json", #"["spotify|expense"]"#] {
            UserDefaults.standard.set(hidden, forKey: SubscriptionsHidden.key)
            let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
            let recordsBefore = try StoreSnapshot.take(context)
            let filesBefore = try files()
            let screens: [AnyView] = [AnyView(NavigationStack { SubscriptionsView() }),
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
            XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed (\(hidden))")
            XCTAssertFalse(context.hasChanges, "nothing pending either")
            XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
            XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                           "no UserDefaults key written; an unreadable hidden list stays as it is")
            XCTAssertEqual(UserDefaults.standard.string(forKey: SubscriptionsHidden.key), hidden)
        }
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
        return nil
    }
}
