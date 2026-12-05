import Foundation
import SwiftData
import UserNotifications
import FinanceCore

/// NOTIFY1 "Reminders on this iPhone": the ONE place that talks to `UNUserNotificationCenter`
/// (verify.sh). Local notifications only — no push, no network. Opt-in (Settings → Reminders).
///
/// Every rebuild reads the SAVED store through a fresh `ModelContext` that is never saved, asks
/// FinanceCore's `ReminderPlan` what to schedule, removes the pending requests that carry OUR
/// identifier prefix (nothing else) and adds the plan's — so it is idempotent and needs no stored
/// state. Device-only state: the settings and the budget "sent this month" markers in UserDefaults
/// (pinned keys, `PinnedLocationsTests`), written only when the user changes a setting or a heads-up
/// is actually sent.
///
/// When: on app open (scene active), after saves (debounced), at once after the App Lock toggle and
/// any Reminders setting. Not actor-isolated (services convention); state is touched on the main thread.
final class ReminderService: NSObject {
    static let shared = ReminderService(center: SystemReminderCenter(), defaults: .standard)
    static let debounceSeconds: TimeInterval = 2

    // Pinned keys (device-only; never renamed — PinnedLocationsTests).
    static let enabledKey = "remindersEnabled"
    static let billsKey = "remindersBills"
    static let timeKey = "remindersTimeMinutes"
    static let dayBeforeKey = "remindersDayBefore"
    static let includeAutomaticKey = "remindersIncludeAutomatic"
    static let budgetsKey = "remindersBudgets"
    static let reviewKey = "remindersReview"
    static let budgetMarkersKey = "remindersBudgetHeadsUpSent"

    let center: ReminderCenter
    let defaults: UserDefaults
    private var container: ModelContainer?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?
    /// Rebuilds run one after another (each awaits the previous), so two never interleave.
    private var lastRebuild: Task<Void, Never>?
    /// A tapped reminder's link waiting for the UI (a cold launch delivers it before RootView exists).
    private(set) var pendingLink: WidgetLink?

    init(center: ReminderCenter, defaults: UserDefaults) {
        self.center = center
        self.defaults = defaults
        super.init()
    }

    // MARK: - Settings (read without writing; a damaged value reads as the default)

    static func settings(in defaults: UserDefaults) -> ReminderSettings {
        func bool(_ key: String, _ fallback: Bool) -> Bool { (defaults.object(forKey: key) as? Bool) ?? fallback }
        let base = ReminderSettings()
        return ReminderSettings(
            enabled: bool(enabledKey, base.enabled),
            bills: bool(billsKey, base.bills),
            minutesAfterMidnight: (defaults.object(forKey: timeKey) as? Int) ?? base.minutesAfterMidnight,
            dayBefore: bool(dayBeforeKey, base.dayBefore),
            includeAutomatic: bool(includeAutomaticKey, base.includeAutomatic),
            budgets: bool(budgetsKey, base.budgets),
            review: bool(reviewKey, base.review))
    }

    var settings: ReminderSettings { Self.settings(in: defaults) }

    // MARK: - Lifecycle

    /// Becomes the notification delegate (taps → deep links). Call once, early at launch.
    func installDelegate() {
        center.setDelegate(self)
    }

    /// Starts following the app's store (idempotent). Only saves of THIS container count.
    func start(container: ModelContainer) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard self.container == nil else { return }
        self.container = container
        let containerId = ObjectIdentifier(container)
        observers.append(NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil,
                                                                queue: .main) { [weak self] note in
            guard let context = note.object as? ModelContext, ObjectIdentifier(context.container) == containerId else { return }
            self?.scheduleRebuild()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .financeDataReplaced, object: nil,
                                                                queue: .main) { [weak self] _ in
            self?.rebuildNow()
        })
    }

    func scheduleRebuild() {
        dispatchPrecondition(condition: .onQueue(.main))
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuildNow() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceSeconds, execute: work)
    }

    /// Rebuilds now. Does nothing without an opened store (GR-13 refusal).
    func rebuildNow() {
        dispatchPrecondition(condition: .onQueue(.main))
        pending?.cancel()
        pending = nil
        guard let container else { return }
        _ = rebuild(container: container)
    }

    /// Plans from the saved store and applies the plan to the center. Returns the task (tests await it).
    @discardableResult
    func rebuild(container: ModelContainer, now: Date = Date(), calendar: Calendar = RecurringProcessor.calendar,
                 currencyCode: String = Money.defaultCurrencyCode) -> Task<Void, Never> {
        let settings = self.settings
        let planned: Planned
        do {
            planned = try plan(context: ModelContext(container), settings: settings, now: now, calendar: calendar,
                               currencyCode: currencyCode)
        } catch {
            planned = Planned(scheduled: [], headsUps: [], markers: nil)
        }
        if let markers = planned.markers, let data = markers.encoded() {
            defaults.set(data, forKey: Self.budgetMarkersKey)
        }
        let previous = lastRebuild
        let center = self.center
        let task = Task {
            await previous?.value
            await Self.apply(planned, to: center, enabled: settings.enabled)
        }
        lastRebuild = task
        return task
    }

    struct Planned {
        var scheduled: [PlannedReminder]
        var headsUps: [PlannedReminder]
        var markers: BudgetHeadsUpMarkers?
        /// App Lock on: delivered notifications may still show names and amounts — they are removed.
        var appLockEnabled = false
    }

    /// Reads only (fetches); the context is never saved.
    func plan(context: ModelContext, settings: ReminderSettings, now: Date, calendar: Calendar,
              currencyCode: String) throws -> Planned {
        guard settings.enabled else { return Planned(scheduled: [], headsUps: [], markers: nil) }
        var settingsFetch = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        settingsFetch.fetchLimit = 1
        let appLock = try context.fetch(settingsFetch).first?.appLockEnabled ?? false
        let ruleRecords = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
        let transactionRecords = try context.fetch(FetchDescriptor<TransactionRecord>())
        // Sample data never produces a reminder: no sample rules, budgets or transactions count.
        let own = transactionRecords.filter { !$0.isSample }
        let format = { (value: Decimal) in Money.format(value, currencyCode: currencyCode) }
        let input = ReminderPlan.Input(
            settings: settings,
            rules: ruleRecords.compactMap { $0.toDomain() },
            sampleRuleIds: Set(ruleRecords.filter(\.isSample).map(\.id)),
            reviewCount: own.filter(\.needsReview).count,
            appLockEnabled: appLock, now: now, calendar: calendar, format: format)
        let scheduled = ReminderPlan.scheduled(input)

        let categories = try context.fetch(FetchDescriptor<CategoryRecord>()).toDomain()
        let active = Dictionary(categories.filter { !$0.isArchived }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let calculator = BudgetCalculator(calendar: calendar)
        let transactions = own.toDomain()
        let lines = try context.fetch(FetchDescriptor<BudgetRecord>())
            .filter { !$0.isSample }
            .map { $0.toDomain() }
            .compactMap { budget -> ReminderPlan.BudgetLine? in
                guard let category = active[budget.categoryId] else { return nil }
                let spent = calculator.spent(categoryId: budget.categoryId, categories: categories,
                                             transactions: transactions, month: now)
                return ReminderPlan.BudgetLine(budgetId: budget.id, name: category.name, spent: spent, limit: budget.monthlyLimit)
            }
        let markers = BudgetHeadsUpMarkers.decode(defaults.data(forKey: Self.budgetMarkersKey))
        let heads = ReminderPlan.budgetHeadsUps(settings: settings, lines: lines, markers: markers, appLockEnabled: appLock,
                                                now: now, calendar: calendar, format: format)
        return Planned(scheduled: scheduled, headsUps: heads.reminders, markers: heads.markers, appLockEnabled: appLock)
    }

    /// Removes OUR pending requests (by prefix only) and adds the plan's. Off → only the removal.
    /// Off or App Lock on → OUR delivered notifications are removed too (they may show names and amounts).
    static func apply(_ planned: Planned, to center: ReminderCenter, enabled: Bool) async {
        let ours = await center.pendingIdentifiers().filter { $0.hasPrefix(ReminderPlan.identifierPrefix) }
        if !ours.isEmpty { center.removePending(ours) }
        if !enabled || planned.appLockEnabled {
            let delivered = await center.deliveredIdentifiers().filter { $0.hasPrefix(ReminderPlan.identifierPrefix) }
            if !delivered.isEmpty { center.removeDelivered(delivered) }
        }
        guard enabled else { return }
        for reminder in planned.scheduled + planned.headsUps {
            await center.add(reminder)
        }
    }

    // MARK: - Turning on / off (user actions only)

    /// Turns reminders on after iOS permission. Returns false (and stays off) when the user refuses.
    @MainActor
    func turnOn() async -> Bool {
        let granted = await center.requestAuthorization()
        defaults.set(granted, forKey: Self.enabledKey)
        rebuildNow()
        return granted
    }

    @MainActor
    func turnOff() {
        defaults.set(false, forKey: Self.enabledKey)
        rebuildNow()
    }

    /// iOS's current answer (Settings shows a line when notifications were turned off there).
    func isAuthorized() async -> Bool {
        await center.isAuthorized()
    }

    // MARK: - Taps

    /// The link of a tapped reminder, once.
    func takePendingLink() -> WidgetLink? {
        defer { pendingLink = nil }
        return pendingLink
    }

    fileprivate func received(link: WidgetLink) {
        pendingLink = link
        NotificationCenter.default.post(name: .reminderLinkOpened, object: nil)
    }
}

extension Notification.Name {
    /// NOTIFY1: a reminder was tapped; `ReminderService.shared.takePendingLink()` has its link.
    static let reminderLinkOpened = Notification.Name("FinanceTracker.reminderLinkOpened")
}

extension ReminderService: UNUserNotificationCenterDelegate {
    /// In the app: shown in the list and as a banner (a heads-up after an import is still useful),
    /// never with a badge.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.identifier.hasPrefix(ReminderPlan.identifierPrefix) ? [.banner, .list] : [])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        if request.identifier.hasPrefix(ReminderPlan.identifierPrefix),
           let text = request.content.userInfo[SystemReminderCenter.linkKey] as? String,
           let url = URL(string: text), let link = WidgetLink.parse(url) {
            DispatchQueue.main.async { self.received(link: link) }
        }
        completionHandler()
    }
}

// MARK: - The notification center (a protocol so tests use a fake)

protocol ReminderCenter: AnyObject {
    func pendingIdentifiers() async -> [String]
    func removePending(_ identifiers: [String])
    func deliveredIdentifiers() async -> [String]
    func removeDelivered(_ identifiers: [String])
    func add(_ reminder: PlannedReminder) async
    func requestAuthorization() async -> Bool
    func isAuthorized() async -> Bool
    func setDelegate(_ delegate: UNUserNotificationCenterDelegate)
}

/// The real one. A bill's trigger is the floating local time of `fireComponents` (no time zone), so it
/// stays "9:00 on the due day" across DST and travel; a heads-up is delivered now (no trigger).
final class SystemReminderCenter: ReminderCenter {
    static let linkKey = "link"
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    func pendingIdentifiers() async -> [String] {
        await center.pendingNotificationRequests().map(\.identifier)
    }

    func removePending(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func deliveredIdentifiers() async -> [String] {
        await center.deliveredNotifications().map(\.request.identifier)
    }

    func removeDelivered(_ identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func add(_ reminder: PlannedReminder) async {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.userInfo = [Self.linkKey: reminder.link.url.absoluteString]
        content.threadIdentifier = ReminderPlan.identifierPrefix + reminder.kind.rawValue
        content.sound = reminder.kind == .bill ? .default : nil
        var trigger: UNCalendarNotificationTrigger?
        if var comps = reminder.fireComponents {
            comps.timeZone = nil
            comps.calendar = nil
            trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        }
        try? await center.add(UNNotificationRequest(identifier: reminder.identifier, content: content, trigger: trigger))
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func isAuthorized() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    func setDelegate(_ delegate: UNUserNotificationCenterDelegate) {
        center.delegate = delegate
    }
}
