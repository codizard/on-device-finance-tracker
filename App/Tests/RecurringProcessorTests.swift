import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// RecurringProcessor tests (run on a Mac: Product > Test).
@MainActor
final class RecurringProcessorTests: XCTestCase {
    private var container: ModelContainer?
    private var context: ModelContext!
    private var accountId: UUID!

    /// Same calendar the processor uses. (`RecurringProcessor` is not actor-isolated; this class is
    /// @MainActor only because `ModelContainer.mainContext` is main-actor isolated.)
    private var calendar: Calendar { RecurringProcessor.calendar }

    /// Called at the start of each test (instead of overriding setUp, whose isolation differs from
    /// this @MainActor class).
    private func makeStore() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        context = container.mainContext
        let account = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue)
        context.insert(account)
        accountId = account.id
        try context.save()
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @discardableResult
    private func insertRule(mode: RecurrenceMode, start: Date, frequency: Frequency = .monthly,
                            isActive: Bool = true) throws -> RecurringRuleRecord {
        let rule = RecurringRule(name: "Rent", amount: 1500, type: .expense, accountId: accountId,
                                 frequency: frequency, startDate: start, mode: mode, isActive: isActive)
        let record = try RecurringRuleRecord(rule)
        context.insert(record)
        try context.save()
        return record
    }

    private func generated() throws -> [TransactionRecord] {
        try context.fetch(FetchDescriptor<TransactionRecord>()).filter { $0.recurringRuleId != nil }
    }

    func testAutoCreateGeneratesDueOccurrencesAndAdvancesLastProcessed() throws {
        try makeStore()
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        let now = date(2026, 3, 15)

        RecurringProcessor.run(context: context, now: now)

        let txns = try generated()
        XCTAssertEqual(txns.count, 3) // Jan 1, Feb 1, Mar 1
        XCTAssertTrue(txns.allSatisfy { $0.recurringRuleId == rule.id && $0.amount == 1500 })
        XCTAssertEqual(rule.lastProcessedDate, now)
    }

    func testRunIsIdempotent() throws {
        try makeStore()
        try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        let now = date(2026, 3, 15)

        RecurringProcessor.run(context: context, now: now)
        RecurringProcessor.run(context: context, now: now)
        RecurringProcessor.run(context: context, now: date(2026, 3, 20))

        XCTAssertEqual(try generated().count, 3)
    }

    func testRunIsIdempotentEvenIfLastProcessedWasNotAdvanced() throws {
        try makeStore()
        // Simulates a crash after inserting transactions but before the rule update was saved.
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        RecurringProcessor.run(context: context, now: date(2026, 2, 15))
        rule.lastProcessedDate = nil
        try context.save()

        RecurringProcessor.run(context: context, now: date(2026, 2, 15))
        XCTAssertEqual(try generated().count, 2)
    }

    func testLaterRunOnlyAddsNewOccurrences() throws {
        try makeStore()
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        RecurringProcessor.run(context: context, now: date(2026, 1, 15))
        XCTAssertEqual(try generated().count, 1)

        RecurringProcessor.run(context: context, now: date(2026, 2, 2))
        XCTAssertEqual(try generated().count, 2)
        XCTAssertEqual(rule.lastProcessedDate, date(2026, 2, 2))
    }

    func testLastProcessedDateNeverMovesBackwards() throws {
        try makeStore()
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        RecurringProcessor.run(context: context, now: date(2026, 3, 15))
        RecurringProcessor.run(context: context, now: date(2026, 2, 1)) // clock went back
        XCTAssertEqual(rule.lastProcessedDate, date(2026, 3, 15))
    }

    func testRemindRulesAreNotAutoCreatedOrAdvanced() throws {
        try makeStore()
        let rule = try insertRule(mode: .remind, start: date(2026, 1, 1))
        RecurringProcessor.run(context: context, now: date(2026, 3, 15))

        XCTAssertTrue(try generated().isEmpty)
        XCTAssertNil(rule.lastProcessedDate)
        XCTAssertEqual(RecurringProcessor.oldestDueDate(for: rule, now: date(2026, 3, 15)), date(2026, 1, 1))
    }

    func testPausedAutoRuleIsNotProcessed() throws {
        try makeStore()
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1), isActive: false)
        RecurringProcessor.run(context: context, now: date(2026, 3, 15))
        XCTAssertTrue(try generated().isEmpty)
        XCTAssertNil(rule.lastProcessedDate)
    }

    func testMarkPaidResolvesOldestOccurrenceOnly() throws {
        try makeStore()
        let rule = try insertRule(mode: .remind, start: date(2026, 1, 1))
        let now = date(2026, 3, 15)

        // A non-oldest occurrence is refused.
        XCTAssertFalse(RecurringProcessor.markPaid(rule, occurrence: date(2026, 2, 1), context: context, now: now))
        XCTAssertTrue(try generated().isEmpty)

        XCTAssertTrue(RecurringProcessor.markPaid(rule, occurrence: date(2026, 1, 1), context: context, now: now))
        let txns = try generated()
        XCTAssertEqual(txns.count, 1)
        XCTAssertEqual(txns.first?.date, date(2026, 1, 1))
        XCTAssertEqual(rule.lastProcessedDate, date(2026, 1, 1))
        // Next missed occurrence surfaces.
        XCTAssertEqual(RecurringProcessor.oldestDueDate(for: rule, now: now), date(2026, 2, 1))
    }

    func testSkipAdvancesWithoutCreatingTransaction() throws {
        try makeStore()
        let rule = try insertRule(mode: .remind, start: date(2026, 3, 1))
        let now = date(2026, 3, 15)

        XCTAssertTrue(RecurringProcessor.skip(rule, occurrence: date(2026, 3, 1), context: context, now: now))
        XCTAssertTrue(try generated().isEmpty)
        XCTAssertNil(RecurringProcessor.oldestDueDate(for: rule, now: now))
    }

    func testResumeRestartsFromNow() throws {
        try makeStore()
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1), isActive: false)
        let now = date(2026, 3, 15)

        RecurringProcessor.setActive(rule, true, context: context, now: now)

        XCTAssertTrue(rule.isActive)
        XCTAssertTrue(try generated().isEmpty, "occurrences during the pause are not back-filled")
        XCTAssertEqual(rule.lastProcessedDate, now)
    }

    func testAutoCreatedTransactionsAreQueuedForReview() throws {
        try makeStore()
        try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        RecurringProcessor.run(context: context, now: date(2026, 3, 15))

        let txns = try generated()
        XCTAssertEqual(txns.count, 3)
        XCTAssertTrue(txns.allSatisfy(\.needsReview), "auto-created without the user looking: needs review")
        XCTAssertTrue(txns.allSatisfy { !$0.isSample })
    }

    func testSetActiveTriggeredBackfillIsQueuedForReview() throws {
        try makeStore()
        // Active auto rule created with a past start date back-fills via setActive(true) -> run.
        let rule = try insertRule(mode: .autoCreate, start: date(2026, 1, 1))
        RecurringProcessor.setActive(rule, true, context: context, now: date(2026, 2, 15))
        let txns = try generated()
        XCTAssertFalse(txns.isEmpty)
        XCTAssertTrue(txns.allSatisfy(\.needsReview))
    }

    /// Documents current behavior: a remind occurrence the user explicitly marks paid is NOT queued
    /// for review (the user just confirmed it).
    func testMarkPaidTransactionIsNotQueuedForReview() throws {
        try makeStore()
        let rule = try insertRule(mode: .remind, start: date(2026, 3, 1))
        XCTAssertTrue(RecurringProcessor.markPaid(rule, occurrence: date(2026, 3, 1), context: context,
                                                  now: date(2026, 3, 15)))
        let txns = try generated()
        XCTAssertEqual(txns.count, 1)
        XCTAssertFalse(txns[0].needsReview)
    }
}
