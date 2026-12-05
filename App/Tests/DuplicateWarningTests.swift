import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// "Already saved" outside the entry form: Mark paid (Dashboard, Recurring) and the Log Expense
/// shortcut warn like the form — they inform, never block, and count every person's entries.
@MainActor
final class DuplicateWarningTests: XCTestCase {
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

    func testDueReminderSaysAlreadySavedAcrossThePersonFilter() throws {
        try makeStore()
        let mine = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue)
        let partners = AccountRecord(name: "Sam Visa", typeRaw: AccountType.creditCard.rawValue, ownerRaw: AccountOwner.partner.rawValue)
        context.insert(mine)
        context.insert(partners)
        let rule = RecurringRule(name: "Day care", amount: 1200, type: .expense, accountId: mine.id, merchant: "Little Oaks Café",
                                 frequency: .monthly, startDate: date(2026, 10, 1), mode: .remind)
        context.insert(try RecurringRuleRecord(rule))
        // The partner already typed it by hand that day, with another apostrophe/accent style.
        context.insert(TransactionRecord(FinanceCore.Transaction(date: date(2026, 10, 1, hour: 18), amount: 1200, type: .expense,
                                                                 merchant: "little oaks cafe", accountId: partners.id)))
        try context.save()
        let now = date(2026, 10, 10)
        func snapshot(_ filter: PersonFilter) throws -> DashboardSnapshot {
            DashboardSnapshot.inView(filter, transactions: try fetch(TransactionRecord.self), accounts: try fetch(AccountRecord.self),
                                     categories: [], rules: try fetch(RecurringRuleRecord.self), valuations: [],
                                     now: now, calendar: calendar)
        }
        XCTAssertEqual(try snapshot(.me).dueReminders.first?.alreadySaved, "Already saved on Oct 1 in Sam Visa.")
        XCTAssertEqual(try snapshot(.everyone).dueReminders.first?.alreadySaved, "Already saved on Oct 1 in Sam Visa.")

        // Another amount: no note.
        let typed = try XCTUnwrap(fetch(TransactionRecord.self).first)
        context.delete(typed)
        context.insert(TransactionRecord(FinanceCore.Transaction(date: date(2026, 10, 1), amount: 1100, type: .expense,
                                                                 merchant: "Little Oaks Café", accountId: mine.id)))
        try context.save()
        XCTAssertNil(try snapshot(.me).dueReminders.first?.alreadySaved)
        XCTAssertEqual(try snapshot(.me).dueReminders.count, 1, "the reminder itself is unchanged")
    }

    func testLogExpenseSavesAndSaysAlreadySaved() throws {
        try makeStore()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let first = QuickExpenseLogger.log(amount: 4.5, merchant: "Joe's Coffee", in: context)
        XCTAssertFalse(first.contains("Already saved"), first)
        let second = QuickExpenseLogger.log(amount: 4.5, merchant: "Joe\u{2019}s  coffee", in: context)
        let account = try XCTUnwrap(fetch(TransactionRecord.self).first.flatMap { t in try? fetch(AccountRecord.self).first { $0.id == t.accountId } })
        let today = Date().formatted(.dateTime.month(.abbreviated).day())
        XCTAssertTrue(second.hasPrefix("Logged "), second)
        XCTAssertTrue(second.hasSuffix(". Already saved on \(today) in \(account.name). Delete one there if it's the same."), second)
        XCTAssertEqual(try fetch(TransactionRecord.self).filter { $0.needsReview }.count, 2, "never blocks: both are saved")
        XCTAssertFalse(QuickExpenseLogger.log(amount: 4.75, merchant: "Joe's Coffee", in: context).contains("Already saved"))
    }
}
