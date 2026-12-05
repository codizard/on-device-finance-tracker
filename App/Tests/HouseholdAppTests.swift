import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// HOUSE1 "Me & partner" in the app: the numbers are FinanceCore's `HouseholdReport` over every account
/// and transaction (the person filter does not apply), and rendering the view (with "Split joint 50/50"
/// off and on), Reports with its link and the Dashboard with the Household card on writes nothing —
/// every record field, every store file and the app's UserDefaults domain unchanged.
@MainActor
final class HouseholdAppTests: XCTestCase {
    private var container: ModelContainer?
    private var window: UIWindow?
    private var folder: URL?
    private let calendar = DashboardSnapshot.calendar
    private var savedDefaults: [String: Any?] = [:]
    private let keys = [DashboardLayoutStore.key, NetWorthNotice.seenKey, MonthReviewNotice.seenKey, Household.filterKey]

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

    /// An on-disk store: the sample set (all mine), the partner named "Sam" with a card, a joint
    /// checking account, and this month: Sam's $240 shared dinner, a $410 shared grocery run of mine,
    /// $1,200 rent from joint and $1,000 moved from my checking to joint.
    private func makeStore() throws -> ModelContext {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("household-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        AppSettingsRecord.fetchOrCreate(in: context).partnerName = "Sam"
        let checking = try XCTUnwrap(fetch(AccountRecord.self, context).first { $0.name == "Checking" })
        let samCard = AccountRecord(name: "Sam's Card", typeRaw: AccountType.creditCard.rawValue, ownerRaw: "partner")
        let joint = AccountRecord(name: "Joint Checking", typeRaw: AccountType.checking.rawValue, ownerRaw: "joint")
        context.insert(samCard)
        context.insert(joint)
        let day = calendar.startOfDay(for: Date()).addingTimeInterval(3600)
        context.insert(TransactionRecord(date: day, amount: 240, typeRaw: TransactionType.expense.rawValue,
                                         merchant: "Thai Basil", accountId: samCard.id, tags: ["shared"]))
        context.insert(TransactionRecord(date: day, amount: 410, typeRaw: TransactionType.expense.rawValue,
                                         merchant: "Costco", accountId: checking.id, tags: ["shared"]))
        context.insert(TransactionRecord(date: day, amount: 1200, typeRaw: TransactionType.expense.rawValue,
                                         merchant: "Landlord", accountId: joint.id))
        context.insert(TransactionRecord(date: day, amount: 1000, typeRaw: TransactionType.transfer.rawValue,
                                         merchant: "To joint", accountId: checking.id, toAccountId: joint.id))
        try context.save()
        return context
    }

    private func files() throws -> [String: Data] {
        guard let folder else { return [:] }
        var out: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            out[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return out
    }

    private func render(_ screens: [AnyView]) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        self.window = window
        for screen in screens {
            window.rootViewController = UIHostingController(rootView: screen.modelContainer(try XCTUnwrap(container)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            window.layoutIfNeeded()
            if let scroll = Self.firstScrollView(in: window) {
                scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)),
                                        animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                window.layoutIfNeeded()
            }
        }
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
        return nil
    }

    /// The screen's and the card's report is FinanceCore's over every record; Sam's and the joint
    /// account's money is in their own columns, the transfer is a move, the shared line is factual.
    func testHouseholdNumbersAreFinanceCores() throws {
        let context = try makeStore()
        let now = Date()
        let accounts = try fetch(AccountRecord.self, context)
        let transactions = try fetch(TransactionRecord.self, context)
        let categories = try fetch(CategoryRecord.self, context)
        let report = HouseholdData.report(accounts: accounts, transactions: transactions, categories: categories,
                                          period: .month(now), now: now, calendar: calendar)
        XCTAssertEqual(report, HouseholdReport.make(accounts: accounts.toDomain(), transactions: transactions.toDomain(),
                                                    categories: categories.toDomain(), period: .month(now), now: now,
                                                    calendar: calendar))
        XCTAssertEqual(report.partner.spending, 240)
        XCTAssertEqual(report.joint.spending, 1200)
        XCTAssertEqual(report.jointHalf.me, 600)
        XCTAssertEqual(report.moves.map(\.id), ["me>joint"])
        XCTAssertEqual(report.moves.first?.amount, 1000)
        let line = try XCTUnwrap(report.shared.first)
        XCTAssertEqual(line.me, 410)
        XCTAssertEqual(line.partner, 240)
        XCTAssertEqual(line.text(partnerName: "Sam", money: { Money.format($0, currencyCode: "USD") }),
                       "Sam paid $240.00 of shared costs, you paid $410.00.")
        XCTAssertEqual(Household.partnerNameIfSet("  Sam "), "Sam")
        XCTAssertNil(Household.partnerNameIfSet("   "))
        XCTAssertNil(Household.partnerNameIfSet(nil))
    }

    /// HOUSE1 is read-only: Me & Sam (50/50 view off and on), Reports with its link and the Dashboard
    /// with the Household card on — under the partner's person filter, which the view ignores — write
    /// nothing.
    func testHouseholdScreensWriteNothing() throws {
        let context = try makeStore()
        var layout = DashboardLayout.default
        layout.setShown(.household, true)
        UserDefaults.standard.set(layout.encoded(), forKey: DashboardLayoutStore.key)
        UserDefaults.standard.set(PersonFilter.partner.rawValue, forKey: Household.filterKey)
        NetWorthNotice.markSeen()
        do {
            let domain = Bundle.main.bundleIdentifier ?? ""
            let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
            let recordsBefore = try StoreSnapshot.take(context)
            let filesBefore = try files()
            try render([AnyView(NavigationStack { HouseholdView() }),
                        AnyView(NavigationStack { HouseholdView(splitJoint: true) }),
                        AnyView(NavigationStack { ReportsView(kind: .byCategory, period: .thisMonth) }),
                        AnyView(NavigationStack { DashboardView() })])
            XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed")
            XCTAssertFalse(context.hasChanges, "nothing pending either")
            XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
            XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                           "no UserDefaults key written (the 50/50 switch is never stored)")
        }
    }
}
