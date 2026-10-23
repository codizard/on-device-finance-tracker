import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// SampleDataService load / clear (run on a Mac: Product > Test).
@MainActor
final class SampleDataServiceTests: XCTestCase {
    private var container: ModelContainer?
    private var context: ModelContext!

    /// Fixed "now" (2026-09-15 12:00 in the processor's calendar) so the sample set is deterministic.
    private var now: Date {
        RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
    }

    /// Seeded store (default categories + the user's Cash account), like a fresh install.
    private func makeSeededStore() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
    }

    private func fetch<T: PersistentModel>(_ type: T.Type) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
    }

    func testLoadFlagsEverySampleRecordAndTogglesHasSampleData() throws {
        try makeSeededStore()
        let userAccountIds = Set(try fetch(AccountRecord.self).map(\.id))
        let categoriesBefore = try fetch(CategoryRecord.self).count
        XCTAssertFalse(SampleDataService.hasSampleData(context: context))

        try SampleDataService.load(context: context, now: now)

        XCTAssertTrue(SampleDataService.hasSampleData(context: context))
        let accounts = try fetch(AccountRecord.self)
        let sampleAccounts = accounts.filter { !userAccountIds.contains($0.id) }
        XCTAssertFalse(sampleAccounts.isEmpty)
        XCTAssertTrue(sampleAccounts.allSatisfy(\.isSample))
        XCTAssertTrue(accounts.filter { userAccountIds.contains($0.id) }.allSatisfy { !$0.isSample },
                      "the user's own seeded account is not flagged")

        let transactions = try fetch(TransactionRecord.self)
        XCTAssertFalse(transactions.isEmpty)
        XCTAssertTrue(transactions.allSatisfy(\.isSample))
        XCTAssertTrue(transactions.allSatisfy { !$0.needsReview })
        XCTAssertTrue(transactions.allSatisfy { $0.date <= self.now }, "never dated in the future")

        let rules = try fetch(RecurringRuleRecord.self)
        XCTAssertFalse(rules.isEmpty)
        XCTAssertTrue(rules.allSatisfy { $0.isSample && $0.lastProcessedDate != nil })
        XCTAssertTrue(try fetch(BudgetRecord.self).allSatisfy(\.isSample))

        XCTAssertEqual(try fetch(CategoryRecord.self).count, categoriesBefore, "uses existing categories only")
        // Sample accounts are appended after the user's accounts.
        let maxUserSort = accounts.filter { userAccountIds.contains($0.id) }.map(\.sortOrder).max() ?? -1
        XCTAssertTrue(sampleAccounts.allSatisfy { $0.sortOrder > maxUserSort })
    }

    func testLoadTwiceIsRefused() throws {
        try makeSeededStore()
        try SampleDataService.load(context: context, now: now)
        let count = try fetch(TransactionRecord.self).count

        XCTAssertThrowsError(try SampleDataService.load(context: context, now: now)) { error in
            guard case SampleDataService.ServiceError.alreadyLoaded = error else {
                return XCTFail("expected alreadyLoaded, got \(error)")
            }
        }
        XCTAssertEqual(try fetch(TransactionRecord.self).count, count)
    }

    func testLoadWithoutCategoriesIsRefused() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        context = container.mainContext

        XCTAssertThrowsError(try SampleDataService.load(context: context, now: now)) { error in
            guard case SampleDataService.ServiceError.noCategories = error else {
                return XCTFail("expected noCategories, got \(error)")
            }
        }
        XCTAssertFalse(SampleDataService.hasSampleData(context: context))
    }

    func testLoadDoesNotAddASecondBudgetForAUserBudgetedCategory() throws {
        try makeSeededStore()
        try SampleDataService.load(context: context, now: now)
        let sampleBudgetCategories = Set(try fetch(BudgetRecord.self).map(\.categoryId))
        try XCTSkipIf(sampleBudgetCategories.isEmpty, "sample set produced no budgets for this date")
        let category = try XCTUnwrap(sampleBudgetCategories.first)

        // Fresh store where the user already budgets that category.
        try makeSeededStore()
        context.insert(BudgetRecord(categoryId: category, monthlyLimit: 42))
        try context.save()
        try SampleDataService.load(context: context, now: now)

        let budgets = try fetch(BudgetRecord.self).filter { $0.categoryId == category }
        XCTAssertEqual(budgets.count, 1)
        XCTAssertEqual(budgets.first?.monthlyLimit, 42)
        XCTAssertEqual(budgets.first?.isSample, false)
    }

    func testClearRemovesSampleRecordsOnlyAndKeepsUserRecordsCreatedAfterLoad() throws {
        try makeSeededStore()
        let categoriesBefore = try fetch(CategoryRecord.self).count
        try SampleDataService.load(context: context, now: now)

        // User data created after loading samples, on the user's own Cash account.
        let cash = try XCTUnwrap(try fetch(AccountRecord.self).first { !$0.isSample })
        let userAccount = AccountRecord(name: "My Brokerage", typeRaw: AccountType.investment.rawValue)
        let userTxn = TransactionRecord(date: now, amount: Decimal(string: "4.50")!, typeRaw: "expense",
                                        merchant: "My coffee", accountId: cash.id)
        let userRule = try RecurringRuleRecord(RecurringRule(name: "My gym", amount: 30, type: .expense,
                                                             accountId: cash.id, frequency: .monthly,
                                                             startDate: now, mode: .remind))
        let anyCategory = try XCTUnwrap(try fetch(CategoryRecord.self).first)
        let budgetedBySample = Set(try fetch(BudgetRecord.self).map(\.categoryId))
        let userBudgetCategory = try fetch(CategoryRecord.self).first { !budgetedBySample.contains($0.id) }?.id
            ?? anyCategory.id
        let userBudget = BudgetRecord(categoryId: userBudgetCategory, monthlyLimit: 99)
        context.insert(userAccount)
        context.insert(userTxn)
        context.insert(userRule)
        context.insert(userBudget)
        try context.save()

        try SampleDataService.clear(context: context)

        XCTAssertFalse(SampleDataService.hasSampleData(context: context))
        XCTAssertFalse(try fetch(AccountRecord.self).contains(where: \.isSample))
        XCTAssertFalse(try fetch(TransactionRecord.self).contains(where: \.isSample))
        XCTAssertFalse(try fetch(RecurringRuleRecord.self).contains(where: \.isSample))
        XCTAssertFalse(try fetch(BudgetRecord.self).contains(where: \.isSample))

        XCTAssertEqual(Set(try fetch(AccountRecord.self).map(\.id)), [cash.id, userAccount.id])
        XCTAssertEqual(try fetch(TransactionRecord.self).map(\.id), [userTxn.id])
        XCTAssertEqual(try fetch(RecurringRuleRecord.self).map(\.id), [userRule.id])
        XCTAssertEqual(try fetch(BudgetRecord.self).map(\.id), [userBudget.id])
        XCTAssertEqual(try fetch(CategoryRecord.self).count, categoriesBefore, "categories are never touched")
    }

    func testClearKeepsAndUnflagsASampleAccountTheUserStillUses() throws {
        try makeSeededStore()
        try SampleDataService.load(context: context, now: now)
        let sampleAccount = try XCTUnwrap(try fetch(AccountRecord.self).first(where: \.isSample))
        let userTxn = TransactionRecord(date: now, amount: 10, typeRaw: "expense", accountId: sampleAccount.id)
        context.insert(userTxn)
        try context.save()

        try SampleDataService.clear(context: context)

        let kept = try XCTUnwrap(try fetch(AccountRecord.self).first { $0.id == sampleAccount.id })
        XCTAssertFalse(kept.isSample)
        XCTAssertEqual(try fetch(TransactionRecord.self).map(\.id), [userTxn.id])
        XCTAssertFalse(SampleDataService.hasSampleData(context: context))
    }

    func testClearAlsoRemovesTransactionsAutoCreatedFromSampleRules() throws {
        try makeSeededStore()
        try SampleDataService.load(context: context, now: now)
        let sampleRuleIds = Set(try fetch(RecurringRuleRecord.self).map(\.id))

        // A month later the sample salary rule (auto-create) generates new, un-flagged transactions.
        let later = RecurringProcessor.calendar.date(byAdding: .day, value: 35, to: now)!
        RecurringProcessor.run(context: context, now: later)
        let derived = try fetch(TransactionRecord.self).filter {
            guard !$0.isSample, let ruleId = $0.recurringRuleId else { return false }
            return sampleRuleIds.contains(ruleId)
        }
        try XCTSkipIf(derived.isEmpty, "sample set has no auto-create rule due in this window")
        XCTAssertTrue(derived.allSatisfy(\.needsReview))

        try SampleDataService.clear(context: context)
        XCTAssertTrue(try fetch(TransactionRecord.self).isEmpty)
        XCTAssertTrue(try fetch(RecurringRuleRecord.self).isEmpty)
    }

    func testClearResetsLastUsedAccountWhenItPointedAtADeletedSampleAccount() throws {
        try makeSeededStore()
        try SampleDataService.load(context: context, now: now)
        let sampleAccount = try XCTUnwrap(try fetch(AccountRecord.self).first(where: \.isSample))
        AppSettingsRecord.fetchOrCreate(in: context).lastUsedAccountId = sampleAccount.id
        try context.save()

        try SampleDataService.clear(context: context)
        XCTAssertNil(AppSettingsRecord.fetchOrCreate(in: context).lastUsedAccountId)
    }

    // MARK: - Reusing the user's own accounts (W16)

    func testLoadReusesTheUsersCashAccountInsteadOfAddingASecondOne() throws {
        try makeSeededStore()
        let cash = try XCTUnwrap(try fetch(AccountRecord.self).first { $0.name == "Cash" })
        cash.name = "  CASH " // case / whitespace differences still match
        try context.save()

        try SampleDataService.load(context: context, now: now)

        let cashLike = try fetch(AccountRecord.self).filter { SampleDataService.accountMatchKey($0.name) == "cash" }
        XCTAssertEqual(cashLike.map(\.id), [cash.id], "no duplicate Cash account")
        XCTAssertFalse(cash.isSample, "a reused user account is never flagged")
        let onCash = try fetch(TransactionRecord.self).filter { $0.accountId == cash.id || $0.toAccountId == cash.id }
        XCTAssertFalse(onCash.isEmpty, "sample cash transactions were remapped onto the user's account")
        XCTAssertTrue(onCash.allSatisfy(\.isSample))
        let accountIds = Set(try fetch(AccountRecord.self).map(\.id))
        XCTAssertTrue(try fetch(TransactionRecord.self).allSatisfy { record in
            accountIds.contains(record.accountId) && (record.toAccountId.map { accountIds.contains($0) } ?? true)
        }, "every sample transaction points at an existing account")
        XCTAssertTrue(try fetch(RecurringRuleRecord.self).allSatisfy { accountIds.contains($0.accountId) })

        try SampleDataService.clear(context: context)
        XCTAssertEqual(try fetch(AccountRecord.self).map(\.id), [cash.id], "Clear keeps the user's account")
        XCTAssertTrue(try fetch(TransactionRecord.self).isEmpty, "Clear removes everything Load inserted")
        XCTAssertTrue(try fetch(RecurringRuleRecord.self).isEmpty)
        XCTAssertFalse(SampleDataService.hasSampleData(context: context))
    }

    func testLoadDoesNotReuseAnAccountWithTheSameNameButAnotherType() throws {
        try makeSeededStore()
        let mine = AccountRecord(name: "Savings", typeRaw: AccountType.checking.rawValue)
        context.insert(mine)
        try context.save()

        try SampleDataService.load(context: context, now: now)

        let savings = try fetch(AccountRecord.self).filter { $0.name == "Savings" }
        XCTAssertEqual(savings.count, 2)
        XCTAssertEqual(savings.filter(\.isSample).count, 1)
        XCTAssertFalse(try fetch(TransactionRecord.self).contains { $0.accountId == mine.id })
    }
}
