import XCTest
import SwiftData
import UserNotifications
import FinanceCore
@testable import FinanceTracker

/// NOTIFY1: the reminder scheduler. A rebuild writes nothing to the store (StoreSnapshot), removes and
/// adds only requests with its own identifier prefix, sends nothing for sample data, uses the generic
/// text with App Lock on, and writes only its own UserDefaults keys.
@MainActor
final class ReminderServiceTests: XCTestCase {
    final class FakeCenter: ReminderCenter {
        var pending: [String: PlannedReminder] = [:]
        var foreign: Set<String> = []
        var removed: [String] = []
        var added: [PlannedReminder] = []
        var grant = true

        func pendingIdentifiers() async -> [String] { Array(pending.keys) + Array(foreign) }
        func removePending(_ identifiers: [String]) {
            removed += identifiers
            for id in identifiers { pending[id] = nil; foreign.remove(id) }
        }
        var delivered: Set<String> = []
        var removedDelivered: [String] = []
        func deliveredIdentifiers() async -> [String] { Array(delivered) }
        func removeDelivered(_ identifiers: [String]) {
            removedDelivered += identifiers
            for id in identifiers { delivered.remove(id) }
        }
        func add(_ reminder: PlannedReminder) async {
            added.append(reminder)
            if reminder.fireComponents != nil { pending[reminder.identifier] = reminder }
        }
        func requestAuthorization() async -> Bool { grant }
        func isAuthorized() async -> Bool { grant }
        func setDelegate(_ delegate: UNUserNotificationCenterDelegate) {}
    }

    private var container: ModelContainer!
    private var context: ModelContext!
    private var defaults: UserDefaults!
    private var suite: String!
    private var center: FakeCenter!
    private var service: ReminderService!

    private var now: Date {
        RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 8, hour: 12))!
    }

    override func setUpWithError() throws {
        container = try PersistenceController.makeInMemoryContainer()
        context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try context.save()
        suite = "ReminderServiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        center = FakeCenter()
        service = ReminderService(center: center, defaults: defaults)
        defaults.set(true, forKey: ReminderService.enabledKey)
        defaults.set(true, forKey: ReminderService.reviewKey)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    /// The user's own data: a "Remind me" bill on the 10th, a budget past 80 %, an item to review.
    private func addUserData() throws {
        let account = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first)
        let category = try XCTUnwrap(try context.fetch(FetchDescriptor<CategoryRecord>()).first { !$0.isArchived })
        let rule = RecurringRule(name: "Rent", amount: 1800, type: .expense, accountId: account.id, frequency: .monthly,
                                 startDate: RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 8))!,
                                 mode: .remind)
        context.insert(try RecurringRuleRecord(rule))
        context.insert(BudgetRecord(Budget(categoryId: category.id, monthlyLimit: 100)))
        context.insert(TransactionRecord(FinanceCore.Transaction(
            date: now.addingTimeInterval(-3600), amount: 90, type: .expense, categoryId: category.id,
            merchant: "Corner Shop", accountId: account.id, needsReview: true)))
        try context.save()
    }

    private func rebuild() async {
        await service.rebuild(container: container, now: now, currencyCode: "USD").value
    }

    func testSchedulingWritesNothingToTheStore() async throws {
        try SampleDataService.load(context: context, now: now)
        try addUserData()
        let before = try StoreSnapshot.take(context)
        XCTAssertFalse(context.hasChanges)

        await rebuild()
        await rebuild()

        XCTAssertEqual(try StoreSnapshot.take(context), before, "the store is read only")
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(container)), before)
        XCTAssertFalse(center.added.isEmpty)
    }

    func testOnlyItsOwnIdentifierPrefixIsTouched() async throws {
        try addUserData()
        center.foreign = ["com.other.thing", "someone-elses-reminder"]
        center.pending[ReminderPlan.identifierPrefix + "bill.stale"] = PlannedReminder(
            identifier: ReminderPlan.identifierPrefix + "bill.stale", kind: .bill, fireDate: now,
            fireComponents: DateComponents(), title: "", body: "old", link: .due)

        await rebuild()
        XCTAssertEqual(center.foreign, ["com.other.thing", "someone-elses-reminder"], "other requests are never removed")
        XCTAssertEqual(center.removed, [ReminderPlan.identifierPrefix + "bill.stale"])
        XCTAssertTrue(center.added.allSatisfy { $0.identifier.hasPrefix(ReminderPlan.identifierPrefix) })
        XCTAssertNil(center.pending[ReminderPlan.identifierPrefix + "bill.stale"])
        XCTAssertTrue(center.added.contains { $0.body.hasPrefix("Rent is due today · ") && $0.body.contains("1,800") }, "\(center.added.map(\.body))")
        XCTAssertTrue(center.added.contains { $0.kind == .budget && $0.fireComponents == nil })
        XCTAssertTrue(center.added.contains { $0.kind == .review })
        XCTAssertLessThanOrEqual(center.pending.count, ReminderPlan.maxPending)

        // Idempotent: a second rebuild leaves the same pending set; the budget heads-up isn't re-sent.
        let first = Set(center.pending.keys)
        center.added = []
        await rebuild()
        XCTAssertEqual(Set(center.pending.keys), first)
        XCTAssertFalse(center.added.contains { $0.kind == .budget }, "once per budget per month")

        // Off: ours are removed, nothing is added, the others stay.
        defaults.set(false, forKey: ReminderService.enabledKey)
        center.added = []
        await rebuild()
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(center.foreign.count, 2)
    }

    func testSampleDataSendsNothingAndAppLockHidesNamesAndAmounts() async throws {
        try SampleDataService.load(context: context, now: now)
        await rebuild()
        XCTAssertTrue(center.added.isEmpty, "\(center.added.map(\.body))")
        XCTAssertNil(defaults.data(forKey: ReminderService.budgetMarkersKey), "no marker without a heads-up")

        try addUserData()
        AppSettingsRecord.fetchOrCreate(in: context).appLockEnabled = true
        try context.save()
        await rebuild()
        XCTAssertFalse(center.added.isEmpty)
        for reminder in center.added {
            XCTAssertFalse(reminder.body.contains("Rent") || reminder.body.contains("$") || reminder.body.contains("Corner"),
                           reminder.body)
            XCTAssertTrue(reminder.body.contains("open My Private Tally"), reminder.body)
        }
    }

    func testOnlyItsOwnDefaultsKeysAreWritten() async throws {
        try addUserData()
        let keysBefore = Set(defaults.dictionaryRepresentation().keys)
        await rebuild()
        let written = Set(defaults.dictionaryRepresentation().keys).subtracting(keysBefore)
        XCTAssertEqual(written, [ReminderService.budgetMarkersKey])
        let markers = try XCTUnwrap(BudgetHeadsUpMarkers.decode(defaults.data(forKey: ReminderService.budgetMarkersKey)))
        XCTAssertEqual(markers.month, "2026-09")
        XCTAssertEqual(markers.levels.values.first, 80)
    }

    /// App Lock on or Reminders off: OUR delivered notifications (which may show names and amounts) are
    /// removed; another app's or another prefix's are never touched.
    func testDeliveredRemindersAreRemovedWhenOffOrLocked() async {
        let center = FakeCenter()
        let ours = ReminderPlan.identifierPrefix + "bill.x"
        center.delivered = [ours, "other.app.note"]
        await ReminderService.apply(.init(scheduled: [], headsUps: [], markers: nil, appLockEnabled: false), to: center, enabled: true)
        XCTAssertEqual(center.delivered, [ours, "other.app.note"], "on and unlocked: delivered ones stay")
        await ReminderService.apply(.init(scheduled: [], headsUps: [], markers: nil, appLockEnabled: true), to: center, enabled: true)
        XCTAssertEqual(center.delivered, ["other.app.note"])
        center.delivered.insert(ours)
        await ReminderService.apply(.init(scheduled: [], headsUps: [], markers: nil, appLockEnabled: false), to: center, enabled: false)
        XCTAssertEqual(center.delivered, ["other.app.note"])
        XCTAssertFalse(center.removedDelivered.contains("other.app.note"))
    }
}
