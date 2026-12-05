import Foundation
import SwiftData
import WidgetKit
import FinanceCore

/// WIDGET1: the ONE writer of the widget snapshot (`WidgetSnapshotFile`, App Group container). It reads
/// the saved store through a fresh `ModelContext` that is never saved, builds the snapshot in
/// FinanceCore (`WidgetSnapshotBuilder`) and atomically replaces its own single file — nothing else is
/// written, moved or deleted (verify.sh G5 allow-lists exactly that one write). The widget extension
/// reads only that file and never opens the store.
///
/// When: after launch (scene active), after every save of the app's store (debounced), when the app
/// goes to the background, and right after Erase all data / Clear sample data / a restore. With App
/// Lock on, the snapshot holds no amounts. Not actor-isolated (services convention, so any view helper
/// can call it); its state is touched on the main thread only (every caller and observer is there).
final class WidgetSnapshotService {
    static let shared = WidgetSnapshotService()
    /// Saves within this many seconds are written once.
    static let debounceSeconds: TimeInterval = 2

    private var container: ModelContainer?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?

    /// Starts following the app's store (idempotent). Only saves of THIS container count (tests'
    /// in-memory stores never trigger a write).
    func start(container: ModelContainer) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard self.container == nil else { return }
        self.container = container
        let containerId = ObjectIdentifier(container)
        observers.append(NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil,
                                                                queue: .main) { [weak self] note in
            guard let context = note.object as? ModelContext, ObjectIdentifier(context.container) == containerId else { return }
            self?.scheduleRefresh()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .financeDataReplaced, object: nil,
                                                                queue: .main) { [weak self] _ in
            self?.refreshNow()
        })
    }

    /// Writes once the saves have settled for `debounceSeconds`.
    func scheduleRefresh() {
        dispatchPrecondition(condition: .onQueue(.main))
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshNow()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceSeconds, execute: work)
    }

    /// Writes now (background, erase, clear sample data) and asks WidgetKit to reload. Does nothing
    /// without an opened store (GR-13 refusal) or without the App Group container.
    func refreshNow() {
        dispatchPrecondition(condition: .onQueue(.main))
        pending?.cancel()
        pending = nil
        guard let container, let directory = WidgetSnapshotFile.directoryURL else { return }
        do {
            _ = try Self.write(container: container, to: directory)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            // A widget showing an older snapshot is harmless; the next save or launch writes again.
        }
    }

    /// Builds the snapshot from the SAVED store (a fresh context, never saved) and replaces the one
    /// file `WidgetSnapshotFile.url(in: directory)` atomically. Readable after the first unlock, so the
    /// Lock Screen widget can show it while the iPhone is locked (it holds no amounts with App Lock on).
    @discardableResult
    static func write(container: ModelContainer, to directory: URL, now: Date = Date(),
                      calendar: Calendar = DashboardSnapshot.calendar,
                      currencyCode: String = Money.defaultCurrencyCode) throws -> WidgetSnapshot {
        let snapshot = try build(context: ModelContext(container), now: now, calendar: calendar,
                                 currencyCode: currencyCode)
        let data = try snapshot.encoded()
        try data.write(to: WidgetSnapshotFile.url(in: directory), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return snapshot
    }

    /// Reads only (fetches); the context is never saved.
    static func build(context: ModelContext, now: Date, calendar: Calendar, currencyCode: String) throws -> WidgetSnapshot {
        var settings = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        settings.fetchLimit = 1
        let appLockEnabled = try context.fetch(settings).first?.appLockEnabled ?? false
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let rules = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
        let budgets = try context.fetch(FetchDescriptor<BudgetRecord>())
        let input = WidgetSnapshotBuilder.Input(
            transactions: transactions.toDomain(),
            accounts: accounts.toDomain(),
            categories: try context.fetch(FetchDescriptor<CategoryRecord>()).toDomain(),
            budgets: budgets.map { $0.toDomain() },
            rules: rules.compactMap { $0.toDomain() },
            valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
            appLockEnabled: appLockEnabled,
            hasSampleData: SampleDataService.hasSampleData(context: context),
            now: now,
            calendar: calendar,
            format: { Money.format($0, currencyCode: currencyCode) })
        return WidgetSnapshotBuilder.build(input)
    }
}
