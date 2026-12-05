import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Iteration F1 "Quick fixes from real use": the Dashboard's numbers and the new default category.
@MainActor
final class DashboardF1Tests: XCTestCase {
    private var container: ModelContainer?
    private var context: ModelContext!

    private var calendar: Calendar { DashboardSnapshot.calendar }

    private func makeStore() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        context = container.mainContext
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func fetch<T: PersistentModel>(_ type: T.Type) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
    }

    private func snapshot(now: Date) throws -> DashboardSnapshot {
        DashboardSnapshot(transactions: try fetch(TransactionRecord.self), accounts: try fetch(AccountRecord.self),
                          categories: try fetch(CategoryRecord.self), rules: try fetch(RecurringRuleRecord.self),
                          valuations: try fetch(ValuationRecord.self), now: now, calendar: calendar)
    }

    /// The user's bug: "I added day care as a no-category recurring expense, but it isn't showing up on
    /// the Dashboard as spending." Before F1 Top spending listed category parents only, so a recorded
    /// uncategorized expense was missing there (and a reminder recorded nothing at all).
    func testNoCategoryRecurringExpenseShowsInTopSpendingAsUncategorized() throws {
        try makeStore()
        let checking = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue)
        context.insert(checking)
        let food = CategoryRecord(name: "Food", parentId: nil, symbolName: "fork.knife", colorHex: "#34C759", sortOrder: 0)
        context.insert(food)
        context.insert(TransactionRecord(FinanceCore.Transaction(date: date(2026, 10, 3), amount: 80, type: .expense,
                                                                 categoryId: food.id, merchant: "Grocer",
                                                                 accountId: checking.id)))
        let rule = RecurringRule(name: "Day care", amount: 1200, type: .expense, categoryId: nil,
                                 accountId: checking.id, frequency: .monthly, startDate: date(2026, 10, 1),
                                 mode: .remind)
        let record = try RecurringRuleRecord(rule)
        context.insert(record)
        try context.save()
        let now = date(2026, 10, 10)

        // "Remind me": nothing recorded yet, and the Dashboard says it is due (not counted).
        var dashboard = try snapshot(now: now)
        XCTAssertEqual(dashboard.month.expense, 80)
        XCTAssertEqual(dashboard.dueReminders.map(\.rule.name), ["Day care"])
        XCTAssertEqual(dashboard.dueReminders.first?.date, date(2026, 10, 1))

        // Mark paid (the Dashboard's button calls this) → it is spending everywhere, as Uncategorized.
        XCTAssertTrue(RecurringProcessor.markPaid(record, occurrence: date(2026, 10, 1), context: context, now: now))
        dashboard = try snapshot(now: now)
        XCTAssertEqual(dashboard.month.expense, 1280)
        XCTAssertTrue(dashboard.dueReminders.isEmpty)
        XCTAssertEqual(dashboard.topCategories.map { $0.category?.name ?? "Uncategorized" }, ["Uncategorized", "Food"])
        XCTAssertEqual(dashboard.topCategories.map(\.spent), [1200, 80])
        XCTAssertEqual(dashboard.topCategories.reduce(Decimal(0)) { $0 + $1.spent }, dashboard.month.expense)
        XCTAssertEqual(dashboard.comparison.currentExpense, 1280)
        XCTAssertTrue(dashboard.comparison.movers.contains { $0.categoryId == nil && $0.current == 1200 })
    }

    /// Spending in an archived category still counts in Top spending (it used to vanish).
    func testArchivedCategorySpendingStillCounts() throws {
        try makeStore()
        let checking = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue)
        context.insert(checking)
        let old = CategoryRecord(name: "Old", parentId: nil, symbolName: "tag", colorHex: "#8E8E93", sortOrder: 0)
        old.isArchived = true
        context.insert(old)
        context.insert(TransactionRecord(FinanceCore.Transaction(date: date(2026, 10, 3), amount: 25, type: .expense,
                                                                 categoryId: old.id, accountId: checking.id)))
        try context.save()
        let dashboard = try snapshot(now: date(2026, 10, 10))
        XCTAssertEqual(dashboard.topCategories.map(\.category?.name), ["Old"])
    }

    /// "Last transaction <date>" (F1's "Updated <date>", renamed in A2): the latest transaction up to today, per account.
    func testLatestTransactionDatesForAccountRows() throws {
        try makeStore()
        let checking = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue)
        let savings = AccountRecord(name: "Savings", typeRaw: AccountType.savings.rawValue)
        context.insert(checking)
        context.insert(savings)
        context.insert(TransactionRecord(FinanceCore.Transaction(date: date(2026, 10, 3), amount: 25, type: .expense,
                                                                 accountId: checking.id)))
        context.insert(TransactionRecord(FinanceCore.Transaction(date: date(2026, 10, 30), amount: 25, type: .expense,
                                                                 accountId: checking.id)))
        try context.save()
        let dashboard = try snapshot(now: date(2026, 10, 10))
        XCTAssertEqual(dashboard.latestTransactionDates[checking.id], date(2026, 10, 3), "a future row is not an update")
        XCTAssertNil(dashboard.latestTransactionDates[savings.id])
        XCTAssertEqual(AccountRow.updatedText(nil), nil)
        XCTAssertTrue(AccountRow.updatedText(date(2026, 10, 3))?.hasPrefix("Last transaction ") ?? false)
    }

    /// Guardrails NIT: onboarding saved the first account, then the app was killed before onboarding
    /// was marked complete — the next launch must not offer the first-account step again.
    func testOwnAccountBesidesSeededCashCountsAsUserData() throws {
        try makeStore()
        DefaultDataSeeder.seedIfNeeded(in: context)
        XCTAssertFalse(OnboardingGate.hasUserData(context: context), "a fresh install (seeded Cash only)")
        let sample = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue)
        sample.isSample = true
        context.insert(sample)
        try context.save()
        XCTAssertFalse(OnboardingGate.hasUserData(context: context), "sample accounts are not the user's")
        context.insert(AccountRecord(name: "Joint Checking", typeRaw: AccountType.checking.rawValue, ownerRaw: "joint"))
        try context.save()
        XCTAssertTrue(OnboardingGate.hasUserData(context: context), "the first account onboarding saved")
    }

    /// New installs get "Other" > "Childcare"; an existing store (already seeded) is never changed.
    func testNewInstallSeedsOtherWithChildcareAndExistingStoresAreUntouched() throws {
        try makeStore()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let categories = try fetch(CategoryRecord.self)
        let other = try XCTUnwrap(categories.first { $0.name == "Other" && $0.parentId == nil })
        XCTAssertEqual(categories.filter { $0.parentId == other.id }.map(\.name), ["Childcare"])

        // An older install: seeded before F1 (no "Other"). Launch seeding adds nothing.
        try makeStore()
        let settings = AppSettingsRecord.fetchOrCreate(in: context)
        settings.hasSeededDefaults = true
        context.insert(CategoryRecord(name: "Food", parentId: nil, symbolName: "fork.knife", colorHex: "#34C759", sortOrder: 0))
        try context.save()
        DefaultDataSeeder.seedIfNeeded(in: context)
        XCTAssertEqual(try fetch(CategoryRecord.self).map(\.name), ["Food"])
    }
}
