import XCTest
import SwiftData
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
                        "investments"])
        // Import (IMP-GR-7): the last import's undo and the I2 remembered choices.
        XCTAssertEqual(ImportService.undoKey, "importUndo")
        XCTAssertEqual(ImportService.accountMapKey, "importAccountMap")
        XCTAssertEqual(ImportService.layoutsKey, "importLayouts")
    }

    func testBackupSettingsKeysArePinned() {
        XCTAssertEqual(BackupService.SettingsKey.currencyCode, "currencyCode")
        XCTAssertEqual(BackupService.SettingsKey.appLockEnabled, "appLockEnabled")
        XCTAssertEqual(BackupService.SettingsKey.partnerName, "partnerName")
    }
}
