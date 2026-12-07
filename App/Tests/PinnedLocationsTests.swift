import XCTest
import SwiftData
import Security
import FinanceCore
@testable import FinanceTracker

/// Guardrail GR-9 (docs/GUARDRAILS.md): where user data lives never moves. Renaming the store, the
/// receipts folder, a UserDefaults key or a backup settings key doesn't delete anything — it makes
/// the app look in a new, empty place, which to the user is the same as losing their data.
/// These are literals on purpose: change one only with a migration that moves the old data.
final class PinnedLocationsTests: XCTestCase {
    func testStoreFileIsPinned() {
        XCTAssertEqual(PersistenceController.storeName, "FinanceTracker")
        let url = PersistenceController.configuration().url
        XCTAssertEqual(url.lastPathComponent, "FinanceTracker.store")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Application Support")
        XCTAssertFalse(PersistenceController.configuration().isStoredInMemoryOnly, "the app's store is on disk")
    }

    func testReceiptsFolderIsPinned() {
        let url = ReceiptStore.directoryURL
        XCTAssertEqual(url.lastPathComponent, "Receipts")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Application Support")
    }

    func testUserDefaultsKeysArePinned() {
        XCTAssertEqual(OnboardingGate.completedKey, "hasCompletedOnboarding")
        XCTAssertEqual(RecurringSuggestions.dismissedKey, "dismissedRecurringSuggestionIds")
        XCTAssertEqual(Household.filterKey, "personFilter")
        // GR-13 marker: a renamed key = older builds would no longer see it and strip a newer store.
        XCTAssertEqual(PersistenceController.storeGenerationKey, "storeGeneration")
        // Themes (iteration A): keys and their stored values.
        XCTAssertEqual(Theme.appearanceKey, "appearance")
        XCTAssertEqual(Theme.accentKey, "accentColor")
        XCTAssertEqual(AppearanceChoice.allCases.map(\.rawValue), ["system", "light", "dark"])
        XCTAssertEqual(AccentChoice.allCases.map(\.rawValue), ["green", "blue", "indigo", "purple", "teal", "graphite"])
        // Dashboard (iteration B): the layout key and every card id stored in it.
        XCTAssertEqual(DashboardLayoutStore.key, "dashboardLayout")
        XCTAssertEqual(DashboardCard.allCases.map(\.rawValue),
                       ["review", "scanReceipt", "month", "comparison", "upcoming", "topCategories", "accounts",
                        "investments", "performance", "cashAhead", "subscriptions", "whatChanged", "household"])
        // Import (IMP-GR-7): the last import's undo and the I2 remembered choices.
        XCTAssertEqual(ImportService.undoKey, "importUndo")
        XCTAssertEqual(ImportService.accountMapKey, "importAccountMap")
        XCTAssertEqual(ImportService.layoutsKey, "importLayouts")
        XCTAssertEqual(ImportService.namesHintKey, "merchantCleanHintShown")
        // Accounts & net worth A1 (ACC-8a): Reports → Net worth's one-time caption was seen.
        XCTAssertEqual(NetWorthNotice.seenKey, "netWorthPastTotalsNoticeSeen")
        // FORECAST1 (device-only): Cash ahead's "warn me below" floor.
        XCTAssertEqual(CashAheadFloor.key, "cashAheadFloor")
        // SUBS1 (device-only): the "Not a subscription" list.
        XCTAssertEqual(SubscriptionsHidden.key, "hiddenSubscriptionIds")
        // REVIEW1: which month's review was opened (the Dashboard's one-time line), "2026-10".
        XCTAssertEqual(MonthReviewNotice.seenKey, "monthInReviewSeen")
        // MOVE1 (device-only): the Dashboard's "Move from another app" line was hidden.
        XCTAssertEqual(MoveChecklistNotice.dismissedKey, "moveChecklistDismissed")
    }

    /// Automatic backup (AB-GR-9): the three keys, the Keychain item's service, account names and
    /// attributes (this device only, never synchronised; written only with SecItemAdd — verify.sh).
    func testAutoBackupLocationsArePinned() {
        XCTAssertEqual(AutoBackupService.enabledKey, "autoBackupEnabled")
        XCTAssertEqual(AutoBackupService.bookmarkKey, "autoBackupFolderBookmark")
        XCTAssertEqual(AutoBackupService.statusKey, "autoBackupStatus")
        XCTAssertEqual(AutoBackupService.keychainService, "com.codizard.financetracker.autobackup")
        XCTAssertEqual(AutoBackupService.keychainAccountPrefix, "installId.")
        XCTAssertEqual(AutoBackupService.KeychainInstallIds().service, "com.codizard.financetracker.autobackup")
        let query = AutoBackupService.KeychainInstallIds.addQuery(service: AutoBackupService.keychainService, index: 3, id: "X")
        XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(query[kSecAttrService as String] as? String, "com.codizard.financetracker.autobackup")
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "installId.3")
        XCTAssertEqual(query[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual((query[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue, false)
        XCTAssertEqual(query[kSecValueData as String] as? Data, Data("X".utf8))
    }

    /// NOTIFY1: the reminder settings, the budget "sent this month" markers (device-only) and the
    /// identifier prefix of our pending requests (a renamed prefix would strand old requests: the
    /// rebuild removes only requests with this prefix), and the deep links of a tap.
    func testReminderLocationsArePinned() {
        XCTAssertEqual(ReminderService.enabledKey, "remindersEnabled")
        XCTAssertEqual(ReminderService.billsKey, "remindersBills")
        XCTAssertEqual(ReminderService.timeKey, "remindersTimeMinutes")
        XCTAssertEqual(ReminderService.dayBeforeKey, "remindersDayBefore")
        XCTAssertEqual(ReminderService.includeAutomaticKey, "remindersIncludeAutomatic")
        XCTAssertEqual(ReminderService.budgetsKey, "remindersBudgets")
        XCTAssertEqual(ReminderService.reviewKey, "remindersReview")
        XCTAssertEqual(ReminderService.budgetMarkersKey, "remindersBudgetHeadsUpSent")
        XCTAssertEqual(ReminderPlan.identifierPrefix, "com.codizard.financetracker.reminder.")
        XCTAssertEqual(WidgetLink.due.url.absoluteString, "financetracker://due")
        XCTAssertEqual(WidgetLink.budgets.url.absoluteString, "financetracker://budgets")
    }

    /// WIDGET1: the widget snapshot's App Group and file name (the widget reads exactly there). The
    /// store never moves into the group container: it stays in the app's own Application Support.
    func testWidgetSnapshotLocationIsPinned() {
        XCTAssertEqual(WidgetSnapshotFile.appGroupId, "group.com.codizard.financetracker")
        XCTAssertEqual(WidgetSnapshotFile.fileName, "widget-snapshot.json")
        let folder = URL(fileURLWithPath: "/tmp/group", isDirectory: true)
        XCTAssertEqual(WidgetSnapshotFile.url(in: folder).path, "/tmp/group/widget-snapshot.json")
        XCTAssertEqual(WidgetLink.scheme, "financetracker")
        XCTAssertEqual(WidgetLink.review.url.absoluteString, "financetracker://review")
        if let group = WidgetSnapshotFile.directoryURL {
            let store = PersistenceController.configuration().url.standardizedFileURL.path
            XCTAssertFalse(store.hasPrefix(group.standardizedFileURL.path), "the store is not in the App Group")
            XCTAssertFalse(ReceiptStore.directoryURL.standardizedFileURL.path.hasPrefix(group.standardizedFileURL.path))
        }
    }

    func testBackupSettingsKeysArePinned() {
        XCTAssertEqual(BackupService.SettingsKey.currencyCode, "currencyCode")
        XCTAssertEqual(BackupService.SettingsKey.appLockEnabled, "appLockEnabled")
        XCTAssertEqual(BackupService.SettingsKey.partnerName, "partnerName")
    }
}
