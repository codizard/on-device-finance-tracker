import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// INSIGHT1 / REVIEW1 / YEAR1 in the app: the numbers are FinanceCore's, rendering every screen
/// (the Dashboard with the What changed card on, Reports with its section and links, Month in review,
/// Year at a glance) and building both year exports write nothing — every record field, every store
/// file and the app's UserDefaults domain unchanged — and the review's seen flag is written only for
/// the month the Dashboard line offers.
@MainActor
final class InsightsAppTests: XCTestCase {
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

    /// An on-disk store with the sample set (6 months: enough history for insights) and one user
    /// transaction tagged "tax" this year.
    private func makeStore() throws -> ModelContext {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("insights-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        let account = try XCTUnwrap(fetch(AccountRecord.self, context).first)
        context.insert(TransactionRecord(date: calendar.startOfDay(for: Date()).addingTimeInterval(3600), amount: 42,
                                         typeRaw: TransactionType.expense.rawValue, merchant: "Tax Office",
                                         accountId: account.id, tags: ["tax"]))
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

    /// Asserts that `body` changes no record, no store file and no UserDefaults key.
    private func assertWritesNothing(_ context: ModelContext, _ body: () throws -> Void,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let domain = Bundle.main.bundleIdentifier ?? ""
        let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        let recordsBefore = try StoreSnapshot.take(context)
        let filesBefore = try files()
        try body()
        XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed", file: file, line: line)
        XCTAssertFalse(context.hasChanges, "nothing pending either", file: file, line: line)
        XCTAssertEqual(try files(), filesBefore, "every store file byte-identical", file: file, line: line)
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written", file: file, line: line)
    }

    /// The Dashboard card's lines are FinanceCore's for the accounts in view.
    func testWhatChangedLinesAreFinanceCores() throws {
        let context = try makeStore()
        let now = Date()
        let snapshot = DashboardSnapshot.inView(.everyone, transactions: try fetch(TransactionRecord.self, context),
                                                accounts: try fetch(AccountRecord.self, context),
                                                categories: try fetch(CategoryRecord.self, context),
                                                rules: try fetch(RecurringRuleRecord.self, context),
                                                valuations: try fetch(ValuationRecord.self, context), now: now)
        let expected = Insights.whatChanged(transactions: try fetch(TransactionRecord.self, context).toDomain(),
                                            categories: try fetch(CategoryRecord.self, context).toDomain(), asOf: now,
                                            calendar: calendar)
        XCTAssertEqual(snapshot.insights, expected)
        XCTAssertLessThanOrEqual(snapshot.insights.count, Insights.maximumLines)
        XCTAssertTrue(snapshot.lastMonthHasActivity, "the sample set has last month")
    }

    /// INSIGHT1: the Dashboard with What changed on, and Reports (this month, with the section and the
    /// two links) write nothing.
    func testWhatChangedScreensWriteNothing() throws {
        let context = try makeStore()
        var layout = DashboardLayout.default
        layout.setShown(.whatChanged, true)
        UserDefaults.standard.set(layout.encoded(), forKey: DashboardLayoutStore.key)
        NetWorthNotice.markSeen()
        // The review line may show (1st–5th); its flag is only written by opening the review.
        try assertWritesNothing(context) {
            try render([AnyView(NavigationStack { DashboardView() }),
                        AnyView(NavigationStack { ReportsView(kind: .byCategory, period: .thisMonth) })])
        }
    }

    /// REVIEW1: Month in review (the last month, and the month before) writes nothing once its month
    /// is marked seen — and not even then on the 6th or later (nothing is offered).
    func testMonthInReviewWritesNothing() throws {
        let context = try makeStore()
        let last = MonthReview.lastFinishedMonth(now: Date(), calendar: calendar)
        UserDefaults.standard.set(MonthReview.seenValue(for: last, calendar: calendar), forKey: MonthReviewNotice.seenKey)
        let before = try XCTUnwrap(calendar.date(byAdding: .month, value: -1, to: last))
        try assertWritesNothing(context) {
            try render([AnyView(NavigationStack { MonthReviewView() }),
                        AnyView(NavigationStack { MonthReviewView(month: before) })])
        }
        // The review's numbers are FinanceCore's for the same rows.
        let review = MonthReview.make(month: last, transactions: try fetch(TransactionRecord.self, context).toDomain(),
                                      categories: try fetch(CategoryRecord.self, context).toDomain(),
                                      budgets: try fetch(BudgetRecord.self, context).map { $0.toDomain() },
                                      accounts: try fetch(AccountRecord.self, context).toDomain(),
                                      valuations: try fetch(ValuationRecord.self, context).toDomain(), now: Date(),
                                      calendar: calendar)
        XCTAssertTrue(review.hasActivity)
        XCTAssertEqual(review.biggestExpenses.count, MonthReview.expenseCount)
        XCTAssertNotNil(review.netWorthChange, "the sample accounts start months earlier")
    }

    /// REVIEW1's flag: written only when the review of the offered month is opened, and only if it
    /// differs; never on the 6th, never for another month, never without last month's activity.
    func testMonthReviewSeenFlagIsWrittenOnlyForTheOfferedMonth() throws {
        let suite = "com.codizard.financetracker.InsightsAppTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let nov3 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 9)))
        let nov6 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 9)))
        let oct = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 1)))
        let sep = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 1)))

        MonthReviewNotice.opened(month: oct, now: nov6, calendar: calendar, lastMonthHasActivity: true, defaults: defaults)
        MonthReviewNotice.opened(month: sep, now: nov3, calendar: calendar, lastMonthHasActivity: true, defaults: defaults)
        MonthReviewNotice.opened(month: oct, now: nov3, calendar: calendar, lastMonthHasActivity: false, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: MonthReviewNotice.seenKey), "nothing offered: nothing written")

        XCTAssertEqual(MonthReviewNotice.lineMonth(now: nov3, calendar: calendar, lastMonthHasActivity: true,
                                                   defaults: defaults), oct)
        MonthReviewNotice.opened(month: oct, now: nov3, calendar: calendar, lastMonthHasActivity: true, defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: MonthReviewNotice.seenKey), "2026-10")
        XCTAssertNil(MonthReviewNotice.lineMonth(now: nov3, calendar: calendar, lastMonthHasActivity: true,
                                                 defaults: defaults), "seen: the line is gone")

        // A value this build can't read counts as not seen; opening the offered review replaces it.
        defaults.set(Data([1, 2]), forKey: MonthReviewNotice.seenKey)
        XCTAssertEqual(MonthReviewNotice.lineMonth(now: nov3, calendar: calendar, lastMonthHasActivity: true,
                                                   defaults: defaults), oct)
        MonthReviewNotice.opened(month: sep, now: nov3, calendar: calendar, lastMonthHasActivity: true, defaults: defaults)
        XCTAssertEqual(defaults.data(forKey: MonthReviewNotice.seenKey), Data([1, 2]), "another month: kept as it was")
    }

    /// YEAR1: Year at a glance and both exports write nothing; the exports leave out sample data
    /// (AB-8) and follow the person filter.
    func testYearScreenAndExportsWriteNothing() throws {
        let context = try makeStore()
        let year = calendar.component(.year, from: Date())
        var totals = ""
        var tagged = ""
        try assertWritesNothing(context) {
            try render([AnyView(NavigationStack { YearView() })])
            let txns = try fetch(TransactionRecord.self, context)
            let rules = try fetch(RecurringRuleRecord.self, context)
            let accounts = try fetch(AccountRecord.self, context)
            let categories = try fetch(CategoryRecord.self, context)
            totals = YearExport.categoryTotalsCSV(year: year, transactions: txns, rules: rules, accounts: accounts,
                                                  categories: categories, filter: .everyone, calendar: calendar)
            tagged = YearExport.taggedCSV(year: year, tag: "TAX", transactions: txns, rules: rules, accounts: accounts,
                                          categories: categories, filter: .everyone, calendar: calendar)
        }
        let header = YearCSV.categoryTotalsHeader.joined(separator: ",")
        XCTAssertTrue(totals.hasPrefix(header + "\r\n"))
        let totalRows = totals.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(totalRows.count, 2, "sample rows left out: only the user's one expense\n\(totals)")
        XCTAssertTrue(totalRows[1].hasPrefix("expense,Uncategorized,"), totalRows[1])
        let taggedRows = tagged.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(taggedRows.count, 2, tagged)
        XCTAssertTrue(taggedRows[1].contains("Tax Office"))

        // The partner's view: the user's expense is on the first account (the user's), so it's not in it.
        let accounts = try fetch(AccountRecord.self, context)
        if accounts.contains(where: { $0.owner == .partner }) {
            let partner = YearExport.taggedCSV(year: year, tag: "tax", transactions: try fetch(TransactionRecord.self, context),
                                               rules: try fetch(RecurringRuleRecord.self, context), accounts: accounts,
                                               categories: try fetch(CategoryRecord.self, context), filter: .partner,
                                               calendar: calendar)
            let first = try XCTUnwrap(accounts.first)
            XCTAssertEqual(partner.contains("Tax Office"), first.owner == .partner)
        }
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
        return nil
    }
}
