import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Transactions import ("Import a file…", I1a) into the store through the real path the preview
/// uses: `ImportService.prepare` (read, detect, parse, plan) → `ImportService.apply` (one save).
/// Replaces the old `CSVImportService.commit` tests; the guardrail `testImportLeavesExistingAccountsAndValuesAlone`
/// (GR-11, PORT-GR-16) keeps its name and its meaning.
@MainActor
final class CSVImportCommitTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "CSVImportCommitTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        ImportService.defaults = suite
    }

    override func tearDown() {
        ImportService.defaults = .standard
        suite.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        return container.mainContext
    }

    static let now = ImportService.calendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 12))!

    /// The session the preview would show for `text`.
    static func session(_ text: String, context: ModelContext, fileName: String = "transactions.csv",
                        kind: ImportKind? = nil) throws -> ImportService.Session {
        let prepared = ImportService.prepare(ImportService.PickedFile(fileName: fileName, data: Data(text.utf8)), kind: kind,
                                             existing: try ImportService.existing(context: context), now: now)
        guard case let .transactions(session) = prepared else {
            XCTFail("not a transactions preview: \(prepared)")
            throw ImportService.Failure.nothingToImport
        }
        return session
    }

    @discardableResult
    static func importText(_ text: String, context: ModelContext, now: Date? = nil) throws -> ImportService.ApplyResult {
        let s = try session(text, context: context)
        return try ImportService.apply(s, choices: s.initialChoices, context: context, now: now ?? Self.now)
    }

    private let csv = """
    date,type,amount,merchant,category,account,to_account,notes,tags
    2026-09-01,expense,12.34,Blue Bottle,Coffee Beans,Amex Gold,,morning,coffee;work
    2026-09-02,expense,not-a-number,Bad Row,Coffee Beans,Amex Gold,,,
    2026-09-03,income,1000.00,Employer,,Amex Gold,,,
    2026-09-04,expense,0,Zero Row,Coffee Beans,Amex Gold,,,
    """

    /// This app's own format: new account and category created, unreadable rows never inserted,
    /// and — IMP-29 — rows are NOT flagged for review (the format is verified).
    func testCommitCreatesNewAccountCategoryAndReviewQueuedTransactions() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let accountsBefore = try context.fetchCount(FetchDescriptor<AccountRecord>())
        let categoriesBefore = try context.fetchCount(FetchDescriptor<CategoryRecord>())

        let s = try Self.session(csv, context: context)
        XCTAssertEqual(s.format, .native)
        XCTAssertEqual(s.initialPlan.transactions.count, 2)
        XCTAssertEqual(s.initialPlan.unreadable.map(\.line), [3, 5], "header is row 1; bad amount and zero amount refused")
        XCTAssertEqual(s.initialPlan.newAccounts.map(\.account.name), ["Amex Gold"])
        XCTAssertEqual(s.initialPlan.newCategories.map(\.name), ["Coffee Beans"])

        let result = try ImportService.apply(s, choices: s.initialChoices, context: context, now: Self.now)
        XCTAssertEqual(result.inserted, 2)
        XCTAssertEqual(result.accountCount, 1)

        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        XCTAssertEqual(accounts.count, accountsBefore + 1)
        XCTAssertEqual(categories.count, categoriesBefore + 1)
        let amex = try XCTUnwrap(accounts.first { $0.name == "Amex Gold" })
        XCTAssertEqual(amex.typeRaw, "creditCard")
        let beans = try XCTUnwrap(categories.first { $0.name == "Coffee Beans" })

        let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        XCTAssertEqual(transactions.count, 2, "unreadable rows are never inserted")
        XCTAssertTrue(transactions.allSatisfy { !$0.needsReview }, "this app's own format is not flagged (IMP-29)")
        XCTAssertTrue(transactions.allSatisfy { $0.accountId == amex.id })
        XCTAssertEqual(Set(transactions.map(\.createdAt)).count, 1, "one import time for every row")
        XCTAssertEqual(transactions[0].createdAt, transactions[0].updatedAt)

        let coffee = try XCTUnwrap(transactions.first { $0.merchant == "Blue Bottle" })
        XCTAssertEqual(coffee.amount, Decimal(string: "12.34"))
        XCTAssertEqual(coffee.transactionType, .expense)
        XCTAssertEqual(coffee.categoryId, beans.id)
        XCTAssertEqual(coffee.notes, "morning")
        XCTAssertEqual(coffee.tags, ["coffee", "work"])
        XCTAssertNil(coffee.receiptFileName)
        let pay = try XCTUnwrap(transactions.first { $0.merchant == "Employer" })
        XCTAssertEqual(pay.amount, Decimal(1000))
        XCTAssertEqual(pay.transactionType, .income)
    }

    /// IMP-24 / IMP-GR-4 (changed on purpose from the old importer, which doubled every row): the same
    /// file again reuses the accounts and categories and adds nothing.
    func testImportingTheSameFileTwiceReusesAccountsAndAddsNothingTwice() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        try Self.importText(csv, context: context)
        let accountsAfterFirst = try context.fetchCount(FetchDescriptor<AccountRecord>())
        let categoriesAfterFirst = try context.fetchCount(FetchDescriptor<CategoryRecord>())

        let second = try Self.session(csv, context: context)
        XCTAssertTrue(second.initialPlan.newAccounts.isEmpty, "existing account matched by name")
        XCTAssertTrue(second.initialPlan.newCategories.isEmpty)
        XCTAssertEqual(second.initialPlan.transactions.count, 0, "nothing twice")
        XCTAssertThrowsError(try ImportService.apply(second, choices: second.initialChoices, context: context, now: Self.now)) {
            XCTAssertEqual($0 as? ImportService.Failure, .nothingToImport)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AccountRecord>()), accountsAfterFirst)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CategoryRecord>()), categoriesAfterFirst)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TransactionRecord>()), 2)
    }

    func testFileMissingRequiredColumnsInsertsNothing() throws {
        let context = try makeContext()
        let prepared = ImportService.prepare(ImportService.PickedFile(fileName: "x.csv", data: Data("date,amount\n2026-09-01,5\n".utf8)),
                                             kind: .transactions(.native), existing: try ImportService.existing(context: context))
        guard case let .missingColumns(_, message) = prepared else { return XCTFail("\(prepared)") }
        XCTAssertTrue(message.contains("type and account"), message)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TransactionRecord>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AccountRecord>()), 0)
    }

    /// PORT-GR-16: an import never changes an existing account (kind, type, opening balance) and
    /// never writes a value; a NEW account it creates gets its kind guessed from the name.
    func testImportLeavesExistingAccountsAndValuesAlone() throws {
        let context = try makeContext()
        let roth = AccountRecord(name: "Roth IRA", typeRaw: AccountType.investment.rawValue, openingBalance: 5,
                                 investmentKindRaw: "futureKind")
        context.insert(roth)
        let t0 = ImportExportView.calendar.date(from: DateComponents(year: 2026, month: 9, day: 1, hour: 12))!
        context.insert(ValuationRecord(Valuation(accountId: roth.id, date: t0, value: 100)))
        try context.save()
        let text = """
        date,type,amount,merchant,category,account,to_account,notes,tags
        2026-09-05,transfer,300,Contribution,,Checking,Roth IRA,,
        2026-09-06,expense,20,Pharmacy,,HSA Bank,,,
        """
        try Self.importText(text, context: context)
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let kept = try XCTUnwrap(accounts.first { $0.id == roth.id })
        XCTAssertEqual(kept.investmentKindRaw, "futureKind")
        XCTAssertEqual(kept.typeRaw, "investment")
        XCTAssertEqual(kept.openingBalance, 5, "Keep today's balance is never for investment accounts")
        XCTAssertEqual(try context.fetch(FetchDescriptor<ValuationRecord>()).map(\.value), [100], "no value written")
        let hsa = try XCTUnwrap(accounts.first { $0.name == "HSA Bank" })
        XCTAssertEqual(hsa.typeRaw, "investment")
        XCTAssertEqual(hsa.investmentKindRaw, "hsa")
    }
}
