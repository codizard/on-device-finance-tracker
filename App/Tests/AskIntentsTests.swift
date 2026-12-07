import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// ASK1 "Ask My Private Tally": each intent's answer is the FinanceCore `AskAnswers` sentence on the
/// store, its numbers are the screens' own (Dashboard, Budgets, Accounts), the intents and their entity
/// queries write nothing (StoreSnapshot), App Lock answers carry no numbers or names, and a held data
/// gate / newer store answer without reading.
@MainActor
final class AskIntentsTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private let calendar = DashboardSnapshot.calendar
    private lazy var now: Date = Date()

    override func setUpWithError() throws {
        container = try PersistenceController.makeInMemoryContainer()
        context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        // One of the user's own, flagged for review.
        let account = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { !$0.isArchived })
        context.insert(TransactionRecord(date: now.addingTimeInterval(-60), amount: 12.5,
                                         typeRaw: TransactionType.expense.rawValue, merchant: "Corner Cafe",
                                         accountId: account.id, needsReview: true))
        try context.save()
    }

    private var open: () throws -> ModelContainer { { [container] in container! } }

    private func input() throws -> AskAnswers.Input {
        try AskService.input(context: ModelContext(container), now: now, calendar: calendar)
    }

    private func fetch<T: PersistentModel>(_ type: T.Type) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
    }

    private func budgetedCategory() throws -> AskCategoryEntity {
        let budget = try XCTUnwrap(try fetch(BudgetRecord.self).first, "the sample set has budgets")
        let category = try XCTUnwrap(try fetch(CategoryRecord.self).first { $0.id == budget.categoryId })
        return AskCategoryEntity(id: category.id, name: category.name)
    }

    /// Every intent's answer, as Siri would say it.
    private func allAnswers(gate: DataOperationGate = DataOperationGate(),
                            opening: (() throws -> ModelContainer)? = nil) throws -> [String] {
        let open = opening ?? self.open
        let category = try budgetedCategory()
        let account = try XCTUnwrap(AskService.accounts(includeWhenLocked: true, opening: self.open).first)
        return [
            AskSpentThisMonthIntent.answer(category: nil, person: nil, gate: gate, now: now, opening: open),
            AskSpentThisMonthIntent.answer(category: category, person: AskPersonEntity(id: "me", name: "Me"),
                                           gate: gate, now: now, opening: open),
            AskBudgetLeftIntent.answer(category: category, gate: gate, now: now, opening: open),
            AskNetWorthIntent.answer(gate: gate, now: now, opening: open),
            AskAccountBalanceIntent.answer(account: account, gate: gate, now: now, opening: open),
            AskBillsThisWeekIntent.answer(gate: gate, now: now, opening: open),
            AskToReviewIntent.answer(gate: gate, now: now, opening: open),
        ]
    }

    func testEachAnswerIsTheFinanceCoreSentence() throws {
        let input = try input()
        let category = try budgetedCategory()
        let account = try XCTUnwrap(AskService.accounts(includeWhenLocked: false, opening: open).first)
        XCTAssertEqual(try allAnswers(), [
            AskAnswers.spentSentence(input, categoryId: nil, person: .everyone),
            AskAnswers.spentSentence(input, categoryId: category.id, person: .me),
            AskAnswers.budgetSentence(input, categoryId: category.id),
            AskAnswers.netWorthSentence(input),
            AskAnswers.balanceSentence(input, accountId: account.id),
            AskAnswers.billsSentence(input),
            AskAnswers.reviewSentence(input),
        ])
        // Sample data counts and is said, as on the Dashboard; the app's currency formats the money.
        XCTAssertTrue(input.hasSampleData)
        XCTAssertTrue(try allAnswers().allSatisfy { $0.hasSuffix(AskAnswers.sampleNote) })
        XCTAssertTrue(AskNetWorthIntent.answer(gate: DataOperationGate(), now: now, opening: open)
            .contains(Money.format(AskAnswers.netWorth(input), currencyCode: "USD")))
    }

    func testNumbersAreTheScreensNumbers() throws {
        let input = try input()
        let transactions = try fetch(TransactionRecord.self)
        let accounts = try fetch(AccountRecord.self)
        let categories = try fetch(CategoryRecord.self)
        let rules = try fetch(RecurringRuleRecord.self)
        let dashboard = DashboardSnapshot.inView(.everyone, transactions: transactions, accounts: accounts,
                                                 categories: categories, rules: rules,
                                                 valuations: try fetch(ValuationRecord.self), now: now, calendar: calendar)
        // Dashboard: spending vs last month, net worth, To review, balances.
        let spending = AskAnswers.spending(input, categoryId: nil, person: .everyone)
        XCTAssertEqual(spending.currentExpense, dashboard.comparison.currentExpense)
        XCTAssertEqual(spending.previousExpense, dashboard.comparison.previousExpense)
        XCTAssertEqual(AskAnswers.netWorth(input), dashboard.netWorth)
        XCTAssertEqual(AskAnswers.reviewCount(input), dashboard.reviewCount)
        XCTAssertGreaterThan(AskAnswers.reviewCount(input), 0)
        for account in AskService.accounts(includeWhenLocked: false, opening: open) {
            XCTAssertEqual(AskAnswers.balance(input, accountId: account.id), dashboard.balances[account.id])
        }
        // A parent category: the Dashboard's rolled-up "vs last month" figure.
        for mover in dashboard.comparison.movers {
            guard let id = mover.categoryId else { continue }
            let answer = AskAnswers.spending(input, categoryId: id, person: .everyone)
            XCTAssertEqual(answer.currentExpense, mover.current)
            XCTAssertEqual(answer.previousExpense, mover.previous)
        }
        // Budgets screen.
        let budgets = BudgetMonthSnapshot(month: now, categories: categories, budgets: try fetch(BudgetRecord.self),
                                          transactions: transactions, calendar: calendar)
        let lines = budgets.groups.flatMap { [$0.parent] + $0.children }.filter { $0.progress != nil }
        XCTAssertFalse(lines.isEmpty)
        for line in lines {
            XCTAssertEqual(AskAnswers.budgetProgress(input, categoryId: line.category.id), line.progress)
        }
        // Dashboard Upcoming: its due reminders and the upcoming expense bills of the next 7 days.
        let weekEnd = try XCTUnwrap(calendar.date(byAdding: .day, value: AskAnswers.billDays,
                                                  to: calendar.startOfDay(for: now)))
        let dueRows = dashboard.dueReminders.filter { $0.rule.type == .expense }.map { "\($0.rule.id)@\($0.date)" }
        let upcomingRows = dashboard.upcoming.filter { $0.rule.type == .expense && $0.date <= weekEnd }
            .map { "\($0.rule.id)@\($0.date)" }
        let bills = AskAnswers.billsDue(input)
        XCTAssertEqual(bills.filter(\.isDue).map { "\($0.ruleId)@\($0.date)" }, dueRows)
        XCTAssertEqual(bills.filter { !$0.isDue }.map { "\($0.ruleId)@\($0.date)" }, upcomingRows)
    }

    func testIntentsAndQueriesWriteNothing() throws {
        let before = try StoreSnapshot.take(context)
        XCTAssertFalse(context.hasChanges)

        _ = try allAnswers()
        _ = AskService.categories(includeWhenLocked: false, opening: open)
        _ = AskService.accounts(includeWhenLocked: false, opening: open)
        _ = AskService.people(householdOnly: true, opening: open)
        // With App Lock on, too (the locked path reads settings only).
        let settings = try XCTUnwrap(try fetch(AppSettingsRecord.self).first)
        settings.appLockEnabled = true
        try context.save()
        let locked = try StoreSnapshot.take(context)
        _ = try allAnswers()
        XCTAssertEqual(try StoreSnapshot.take(context), locked, "the locked answers read only")
        settings.appLockEnabled = false
        try context.save()

        XCTAssertEqual(try StoreSnapshot.take(context), before, "the store is read only")
        XCTAssertFalse(context.hasChanges, "nothing was inserted, changed or deleted in the app's context")
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(container)), before)
    }

    func testAppLockAnswersHoldNoNumbersOrNames() throws {
        let settings = try XCTUnwrap(try fetch(AppSettingsRecord.self).first)
        settings.appLockEnabled = true
        try context.save()
        for answer in try allAnswers() {
            XCTAssertEqual(answer, AskAnswers.lockedAnswer)
        }
        // No names are offered to Siri / Shortcuts while locked.
        XCTAssertTrue(AskService.categories(includeWhenLocked: false, opening: open).isEmpty)
        XCTAssertTrue(AskService.accounts(includeWhenLocked: false, opening: open).isEmpty)
        settings.appLockEnabled = false
        try context.save()
        XCTAssertFalse(AskService.categories(includeWhenLocked: false, opening: open).isEmpty)
        XCTAssertNotEqual(AskNetWorthIntent.answer(gate: DataOperationGate(), now: now, opening: open), AskAnswers.lockedAnswer)
    }

    func testHeldGateAndNewerStoreAnswerWithoutReading() throws {
        let gate = DataOperationGate()
        let hold = gate.begin()
        var opened = false
        let answers = try allAnswers(gate: gate, opening: { opened = true; return self.container })
        XCTAssertTrue(answers.allSatisfy { $0 == AskAnswers.busyAnswer })
        XCTAssertFalse(opened, "a held gate answers before opening the store")
        hold.end()
        let newer = try allAnswers(opening: { throw StoreOpenError.writtenByNewerVersion(found: 99, supported: 1) })
        XCTAssertTrue(newer.allSatisfy { $0 == AskService.newerStoreAnswer })
    }

    func testEntitiesListActiveCategoriesAccountsAndPeople() throws {
        let archived = try XCTUnwrap(try fetch(AccountRecord.self).first)
        archived.isArchived = true
        let archivedCategory = try XCTUnwrap(try fetch(CategoryRecord.self).first)
        archivedCategory.isArchived = true
        try context.save()
        let accounts = AskService.accounts(includeWhenLocked: false, opening: open)
        XCTAssertFalse(accounts.contains { $0.id == archived.id }, "archived accounts are not offered")
        XCTAssertEqual(accounts.count, try fetch(AccountRecord.self).filter { !$0.isArchived }.count)
        XCTAssertFalse(AskService.categories(includeWhenLocked: false, opening: open).contains { $0.id == archivedCategory.id })
        XCTAssertEqual(AskService.matching("CHECK", in: accounts, name: \.name).map(\.id),
                       accounts.filter { $0.name.lowercased().contains("check") }.map(\.id))
        // Not a household (the sample set is all mine): Everyone and Me only; the partner by name once there is one.
        XCTAssertEqual(AskService.people(householdOnly: true, opening: open).map(\.name), ["Everyone", "Me"])
        let settings = try XCTUnwrap(try fetch(AppSettingsRecord.self).first)
        settings.partnerName = "Sam"
        context.insert(AccountRecord(name: "Sam's Card", typeRaw: AccountType.creditCard.rawValue, ownerRaw: AccountOwner.partner.rawValue))
        try context.save()
        XCTAssertEqual(AskService.people(householdOnly: true, opening: open).map(\.name), ["Everyone", "Me", "Sam"])
    }
}
