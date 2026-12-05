import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// MOVE1 "Move from another app" in the app: the checklist's progress and the "Check my move" summary are
/// FinanceCore's `MoveProgress` / `MoveCheck` over the store without sample data, and rendering the checklist
/// (for every source), Check my move, Import / Export and the empty Dashboard with its line writes nothing —
/// every record field, every store file and the app's UserDefaults domain unchanged.
@MainActor
final class MoveAppTests: XCTestCase {
    private var container: ModelContainer?
    private var window: UIWindow?
    private var folder: URL?
    private let calendar = DashboardSnapshot.calendar
    private var savedDefaults: [String: Any?] = [:]
    private let keys = [ImportService.undoKey, ImportService.accountMapKey, MoveChecklistNotice.dismissedKey,
                        DashboardLayoutStore.key, MonthReviewNotice.seenKey]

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

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    /// An on-disk store after a Monarch move: one import (shared `createdAt`) into a card with no starting
    /// balance and a checking account (with an empty month), a typed look-alike of an imported purchase, a
    /// Fidelity account from a positions file with a contribution after it, a Monarch values history, and the
    /// last import's undo record naming Monarch.
    private func makeStore(withImport: Bool = true) throws -> ModelContext {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        guard withImport else { try context.save(); return context }
        let card = AccountRecord(name: "Chase Sapphire", typeRaw: AccountType.creditCard.rawValue)
        let checking = AccountRecord(name: "Joint Checking", typeRaw: AccountType.checking.rawValue, openingBalance: 1_000)
        let fidelity = AccountRecord(name: "Brokerage", typeRaw: AccountType.investment.rawValue,
                                     positionsImportKey: "fidelity:5678")
        let ira = AccountRecord(name: "IRA", typeRaw: AccountType.investment.rawValue)
        [card, checking, fidelity, ira].forEach(context.insert)
        let importTime = day(2026, 11, 1)
        func imported(_ account: AccountRecord, _ date: Date, _ amount: Decimal, _ merchant: String,
                      type: TransactionType = .expense, to: AccountRecord? = nil) {
            context.insert(TransactionRecord(date: date, amount: amount, typeRaw: type.rawValue, merchant: merchant,
                                             accountId: account.id, toAccountId: to?.id, needsReview: true,
                                             createdAt: importTime, updatedAt: importTime))
        }
        imported(card, day(2026, 1, 5), 42, "Trader Joe's")
        imported(card, day(2026, 3, 9), 18, "Shell")
        imported(checking, day(2026, 1, 2), 2_000, "Paycheck", type: .income)
        imported(checking, day(2026, 4, 2), 2_000, "Paycheck", type: .income)
        // Typed by hand before the move: the same Trader Joe's purchase.
        context.insert(TransactionRecord(date: day(2026, 1, 5), amount: 42, typeRaw: TransactionType.expense.rawValue,
                                         merchant: "trader joe's", accountId: card.id, createdAt: day(2026, 1, 5),
                                         updatedAt: day(2026, 1, 5)))
        context.insert(ValuationRecord(accountId: fidelity.id, date: day(2026, 11, 1), value: 50_000,
                                       sourceRaw: Valuation.positionsFileSource))
        context.insert(TransactionRecord(date: day(2026, 11, 3), amount: 500, typeRaw: TransactionType.transfer.rawValue,
                                         merchant: "Contribution", accountId: checking.id, toAccountId: fidelity.id,
                                         createdAt: day(2026, 11, 3), updatedAt: day(2026, 11, 3)))
        context.insert(ValuationRecord(accountId: ira.id, date: day(2026, 6, 30), value: 9_000,
                                       sourceRaw: Valuation.valuesFileSource))
        try context.save()
        let record = ImportUndoRecord(importTime: importTime, fileNames: ["transactions.csv", "balances.csv"],
                                      formatIds: ["monarch", "monarchBalances"], insertedCount: 4,
                                      accountIds: [card.id, checking.id], createdAccounts: [], createdCategories: [],
                                      openingBalances: [], firstDay: "2026-01-02", lastDay: "2026-04-02")
        UserDefaults.standard.set(record.encoded(), forKey: ImportService.undoKey)
        UserDefaults.standard.removeObject(forKey: ImportService.accountMapKey)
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
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            window.layoutIfNeeded()
            if let scroll = Self.firstScrollView(in: window) {
                scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)),
                                        animated: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                window.layoutIfNeeded()
            }
        }
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
        for sub in view.subviews { if let found = firstScrollView(in: sub) { return found } }
        return nil
    }

    /// The screens' numbers are FinanceCore's over the store (sample data left out), with the last import's
    /// undo record naming the source.
    func testProgressAndCheckAreFinanceCores() throws {
        let context = try makeStore()
        try SampleDataService.load(context: context, now: Date())
        let data = MoveData(accounts: try fetch(AccountRecord.self, context),
                            transactions: try fetch(TransactionRecord.self, context),
                            valuations: try fetch(ValuationRecord.self, context))
        XCTAssertFalse(data.accounts.contains { $0.name == "Checking" }, "the sample set is left out")
        let progress = data.progress()
        XCTAssertEqual(progress.transactions?.count, 4)
        XCTAssertEqual(progress.transactions?.sources, ["Monarch"])
        let now = day(2026, 11, 8)
        XCTAssertEqual(progress.line(.transactions, calendar: calendar, now: now),
                       "Transactions: 4 from Monarch, Jan 2026 – Apr 2026")
        XCTAssertEqual(progress.line(.balances, calendar: calendar, now: now), "Balances history: 1 account")
        XCTAssertEqual(progress.line(.positions, calendar: calendar, now: now), "Positions: Fidelity …5678 as of Nov 1")
        XCTAssertEqual(progress.line(.startingBalances, calendar: calendar, now: now),
                       "Accounts with no starting balance: 1 — set them")
        XCTAssertEqual(MoveData.initialSource(ImportService.lastUndo()), .monarch)

        let check = data.check(now: now)
        XCTAssertEqual(check.balances.map(\.accountName), ["Brokerage"])
        XCTAssertEqual(check.balances.first?.difference, 500)
        let gaps = Dictionary(check.gaps.map { ($0.accountName, $0.months.count) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(gaps, ["Chase Sapphire": 1, "Joint Checking": 2], "card: February (March has Shell); checking: Feb, Mar")
        XCTAssertEqual(check.lookAlikes.map(\.merchant), ["trader joe's"])
        XCTAssertEqual(check, MoveCheck.make(accounts: data.accounts, transactions: data.transactions,
                                             valuations: data.valuations, calendar: calendar, now: now))
    }

    /// MOVE1 is read-only: the checklist for every source, Check my move, Import / Export with its link and the
    /// empty Dashboard with the move line write nothing (the "hide" flag only on its button).
    func testMoveScreensWriteNothing() throws {
        let context = try makeStore()
        UserDefaults.standard.removeObject(forKey: MoveChecklistNotice.dismissedKey)
        let domain = Bundle.main.bundleIdentifier ?? ""
        let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        let recordsBefore = try StoreSnapshot.take(context)
        let filesBefore = try files()
        var screens: [AnyView] = MoveSource.allCases.map { source in AnyView(NavigationStack { MoveChecklistView(source: source) }) }
        screens += [AnyView(NavigationStack { MoveChecklistView() }),
                    AnyView(NavigationStack { MoveCheckView() }),
                    AnyView(NavigationStack { ImportExportView() })]
        try render(screens)
        XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed")
        XCTAssertFalse(context.hasChanges, "nothing pending either")
        XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written (the source choice is never stored)")
    }

    /// The empty Dashboard shows the move line and writes nothing; the hidden flag is only read there.
    func testEmptyDashboardWithTheMoveLineWritesNothing() throws {
        let context = try makeStore(withImport: false)
        for hidden in [false, true] {
            UserDefaults.standard.set(hidden, forKey: MoveChecklistNotice.dismissedKey)
            let domain = Bundle.main.bundleIdentifier ?? ""
            let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
            let recordsBefore = try StoreSnapshot.take(context)
            try render([AnyView(NavigationStack { DashboardView() }), AnyView(NavigationStack { MoveCheckView() })])
            XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore)
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore)
        }
    }
}
