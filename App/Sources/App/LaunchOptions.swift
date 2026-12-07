import Foundation
import SwiftData
import UIKit
import FinanceCore

/// Test-only launch switches, read from the process arguments. Compiled into DEBUG builds only, so a
/// release build ignores them completely (no hidden behaviour ships).
///
/// Used by the UI tests (`App/UITests`) and by agents driving the simulator:
///
/// | Argument                         | Effect                                                         |
/// |----------------------------------|----------------------------------------------------------------|
/// | `-UITestInMemory`                | Fresh in-memory store every launch (nothing on disk is touched) |
/// | `-UITestSampleData`              | Load the deterministic sample set after default seeding        |
/// | `-UITestReceiptImage <p1,p2,…>`  | "Take Photo" returns these images in turn (no camera opens)    |
/// | `-UITestBalanceScreenshot <p1,p2,…>` | "Read from a screenshot" (Update Balances / Values, new account): these images in turn instead of a Photos pick (real OCR runs on them) |
/// | `-UITestReviewItem`              | With sample data: flag one sample transaction "to review" (Dashboard review card) |
/// | `-UITestKeepPreferences`         | Keep the appearance choices and Dashboard layout across this in-memory relaunch |
/// | `-UITestImportFile <p1,p2+p3,…>` | "Import a file…": the picker returns these files in turn (`+` = picked together) |
/// | `-UITestOpenURL <p1+p2>`         | "Open in…": after launch these files arrive as iOS delivers them (copied into Documents/Inbox, then `onOpenURL`) |
/// | `-UITestOpenURLOnReturn <p1+p2>` | the same, each time the app comes back from the background (Home, then reopen) |
/// | `-UITestSlowImport`              | "Import a file…" waits 3 s before planning (progress line test) |
/// | `-UITestAutoBackupFailBeforeChange` | AB2: the before-restore / before-erase backup fails (the "anyway?" choice) |
/// | `-UITestNewerStore`              | Run the GR-13 check against a throwaway "generation 99" (refusal screen; the real store and marker are never touched) |
/// | `-UITestAutoBackupFolder <path>` | Automatic backup: "Choose Folder…" picks this folder (no picker); with an in-memory store the feature's keys live in a throwaway suite |
/// | `-UITestAutoBackupOutcome <name>`| Automatic backup shows a fixed state (success, upToDate, noSpace, …) for that folder; no automatic runs |
/// | `-UITestBankAlertText <text>`    | ALERT1: "Paste a Bank Alert" starts with this text, as if pasted |
/// | `-UITestNoAnimations`            | No UIKit / SwiftUI animations in any window (sheets, pushes, keyboard appear at once); UI tests set it unless asked otherwise |
/// | `-hasCompletedOnboarding YES`    | Skip onboarding (plain UserDefaults argument domain)           |
///
/// `scripts/ui-test.sh` shows them in use.
enum LaunchOptions {
    #if DEBUG
    private static let arguments = ProcessInfo.processInfo.arguments

    static var inMemoryStore: Bool { arguments.contains("-UITestInMemory") }
    static var loadSampleData: Bool { arguments.contains("-UITestSampleData") }
    static var keepPreferences: Bool { arguments.contains("-UITestKeepPreferences") }
    static var reviewItem: Bool { arguments.contains("-UITestReviewItem") }
    /// `-UITestSlowImport`: "Import a file…" waits 3 s before planning, so a UI test reliably sees
    /// the "Reading N rows…" line (IMP-6) whatever the simulator's speed.
    static var slowImport: Bool { arguments.contains("-UITestSlowImport") }
    /// `-UITestAutoBackupFailBeforeChange` (AB2): the before-restore / before-erase backup fails
    /// ("Can't reach the backup folder."), so a UI test sees "Restore anyway?" without touching files.
    static var autoBackupFailBeforeChange: Bool { arguments.contains("-UITestAutoBackupFailBeforeChange") }
    /// `-UITestNoAnimations`: UI tests run without animations (XCUITest waits for every animation to
    /// end after each event; with them off a run is faster and less sensitive to host load).
    static var noAnimations: Bool { arguments.contains("-UITestNoAnimations") }

    /// Applies `-UITestNoAnimations` once, at launch: UIKit block animations off (sheet presentation,
    /// navigation pushes, keyboard, alerts) and every window's layer clock fast (what still animates
    /// through Core Animation ends at once), also for windows created later (lock cover, Open-in
    /// banner, keyboard). SwiftUI's own animations are switched off in `RootView`'s transaction.
    @MainActor
    static func applyAnimationSwitch() {
        guard noAnimations else { return }
        UIView.setAnimationsEnabled(false)
        let fast: (UIWindow) -> Void = { $0.layer.speed = 100 }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach(fast)
        }
        windowObserver = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { note in
            (note.object as? UIWindow).map(fast)
        }
    }
    private static var windowObserver: NSObjectProtocol?

    /// `-UITestNewerStore`: the store-generation check (GR-13) runs for real, but on a throwaway
    /// defaults suite that says a newer build (generation 99) opened the store, and a temp store path.
    /// The app's own `storeGeneration` marker (UserDefaults.standard) and its store file are never
    /// read or written, so this can't lock a developer out of their simulator data.
    static var simulatedNewerStore: (storeURL: URL, defaults: UserDefaults)? {
        guard arguments.contains("-UITestNewerStore"),
              let defaults = UserDefaults(suiteName: "com.codizard.financetracker.UITestNewerStore")
        else { return nil }
        defaults.set(99, forKey: PersistenceController.storeGenerationKey)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UITestNewerStore.store")
        return (url, defaults)
    }

    /// Fixture photos for the receipt flow (comma-separated paths). Loaded once: views read
    /// `hasReceiptFixture` while rendering.
    private static let receiptImages: [UIImage] = {
        guard let index = arguments.firstIndex(of: "-UITestReceiptImage"),
              arguments.indices.contains(index + 1)
        else { return [] }
        return arguments[index + 1].split(separator: ",").compactMap { UIImage(contentsOfFile: String($0)) }
    }()
    private static var nextReceipt = 0

    static var hasReceiptFixture: Bool { !receiptImages.isEmpty }

    /// `-UITestBalanceScreenshot <p1,p2,…>` (A4): "Read from a screenshot" takes these images in turn
    /// (the last repeats) instead of opening Photos. Only the paths are kept: each image is loaded
    /// when it is "picked" and released after its read, as a real pick is (ACC-GR-12).
    private static let balanceScreenshotPaths: [String] = paths(after: "-UITestBalanceScreenshot")
        .split(separator: ",").map(String.init)
    private static var nextBalanceScreenshotIndex = 0

    static var hasBalanceScreenshotFixture: Bool { !balanceScreenshotPaths.isEmpty }

    static func nextBalanceScreenshot() -> UIImage? {
        guard !balanceScreenshotPaths.isEmpty else { return nil }
        defer { nextBalanceScreenshotIndex += 1 }
        let path = balanceScreenshotPaths[min(nextBalanceScreenshotIndex, balanceScreenshotPaths.count - 1)]
        let image = UIImage(contentsOfFile: path)
        if image == nil { NSLog("UITestBalanceScreenshot: missing fixture %@", path) }
        return image
    }

    /// Files for the import flow ("Import a file…", comma-separated picks, `+` joins files picked
    /// together): the picker is skipped and these are "picked" in turn (first import → the first pick,
    /// the next → the second, the last repeats).
    private static let importFiles: [[URL]] = paths(after: "-UITestImportFile").split(separator: ",").map { pick in
        pick.split(separator: "+").map { URL(fileURLWithPath: String($0)) }
    }
    private static var nextImportFile = 0

    private static func paths(after flag: String) -> String {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return "" }
        return arguments[index + 1]
    }

    /// The next test pick, nil when no `-UITestImportFile` was given (the real picker opens).
    static func nextImportFileURLs() -> [URL]? {
        guard !importFiles.isEmpty else { return nil }
        defer { nextImportFile += 1 }
        return importFiles[min(nextImportFile, importFiles.count - 1)]
    }

    /// `-UITestOpenURL` / `-UITestOpenURLOnReturn` (IMP-2): files delivered as iOS delivers a file from
    /// Mail or AirDrop — copied into this app's Documents/Inbox (so the real Inbox deletion runs), then
    /// handed to `IncomingImport` like `onOpenURL`.
    static var openURLAtLaunch: [URL] { paths(after: "-UITestOpenURL").split(separator: "+").map { URL(fileURLWithPath: String($0)) } }
    static var openURLOnReturn: [URL] {
        paths(after: "-UITestOpenURLOnReturn").split(separator: "+").map { URL(fileURLWithPath: String($0)) }
    }

    @MainActor
    static func deliverAsOpenIn(_ urls: [URL]) {
        guard let inbox = ImportInbox.folder() else { return }
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        for url in urls {
            let ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
            var target = inbox.appendingPathComponent(url.lastPathComponent)
            var n = 1
            while FileManager.default.fileExists(atPath: target.path) {
                target = inbox.appendingPathComponent("\(base)-\(n)").appendingPathExtension(ext)
                n += 1
            }
            guard (try? FileManager.default.copyItem(at: url, to: target)) != nil else { continue }
            IncomingImport.shared.receive(target)
        }
    }

    /// `-UITestAutoBackupFolder <path>`: the folder "Choose Folder…" picks (AB-2), created if missing.
    static var autoBackupFolder: URL? {
        let path = paths(after: "-UITestAutoBackupFolder")
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// `-UITestRestoreFolder <path>`: Import / Export's "Restore from backup…" skips the folder picker and
    /// "picks" this folder (read when tapped, so a test may put the backup there after launch).
    static var restoreFolder: URL? {
        let path = paths(after: "-UITestRestoreFolder")
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// `-UITestAutoBackupOutcome <name>`: a fixed automatic-backup state (AutoBackupModel).
    static var autoBackupOutcome: String? {
        let name = paths(after: "-UITestAutoBackupOutcome")
        return name.isEmpty ? nil : name
    }

    /// The receipt file of the `unreadable` state's transaction (Oct 12 · Costco style line).
    static let autoBackupUnreadableReceipt = "UITestUnreadable.jpg"

    /// `-UITestBankAlertText <text>` (ALERT1): the paste sheet starts with this text, as if pasted
    /// (UI tests can't put text on the system pasteboard through PasteButton).
    static var bankAlertText: String? {
        let text = paths(after: "-UITestBankAlertText")
        return text.isEmpty ? nil : text
    }

    /// The next fixture photo, cycling (first scan → first image, a Replace → the second, …).
    static func nextReceiptImage() -> UIImage? {
        guard !receiptImages.isEmpty else { return nil }
        defer { nextReceipt += 1 }
        return receiptImages[nextReceipt % receiptImages.count]
    }
    #else
    static let inMemoryStore = false
    static let loadSampleData = false
    static let keepPreferences = false
    static let reviewItem = false
    static let slowImport = false
    static let autoBackupFailBeforeChange = false
    static let noAnimations = false
    @MainActor static func applyAnimationSwitch() {}
    static let hasReceiptFixture = false
    static let hasBalanceScreenshotFixture = false
    static func nextBalanceScreenshot() -> UIImage? { nil }
    static func nextImportFileURLs() -> [URL]? { nil }
    static let openURLAtLaunch: [URL] = []
    static let openURLOnReturn: [URL] = []
    @MainActor static func deliverAsOpenIn(_ urls: [URL]) {}
    static func nextReceiptImage() -> UIImage? { nil }
    static let autoBackupFolder: URL? = nil
    static let restoreFolder: URL? = nil
    static let autoBackupOutcome: String? = nil
    static let bankAlertText: String? = nil
    #endif

    /// Runs first on launch. A throwaway in-memory store also gets fresh UI state: `@AppStorage`
    /// choices (e.g. the household filter) live in UserDefaults and would leak from the last test.
    /// Never removes `PersistenceController.storeGenerationKey` (GR-13): that marker protects the
    /// on-disk store from older builds; in-memory runs simply don't check or write it.
    static func prepareDefaults() {
        guard inMemoryStore else { return }
        UserDefaults.standard.removeObject(forKey: Household.filterKey)
        // The last import's undo refers to the previous run's (in-memory, gone) records; the remembered
        // accounts too, and a remembered column mapping would skip another test's mapping screen (I2).
        UserDefaults.standard.removeObject(forKey: ImportService.undoKey)
        UserDefaults.standard.removeObject(forKey: ImportService.accountMapKey)
        UserDefaults.standard.removeObject(forKey: ImportService.layoutsKey)
        UserDefaults.standard.removeObject(forKey: ImportService.namesHintKey)
        // A1: Reports → Net worth's one-time caption shows again in every test run (ACC-8a).
        UserDefaults.standard.removeObject(forKey: NetWorthNotice.seenKey)
        // MOVE1: the Dashboard's "Move from another app" line shows again in every test run.
        UserDefaults.standard.removeObject(forKey: MoveChecklistNotice.dismissedKey)
        // ALERT1: the opt-in, the alert log and learned accounts start empty in every test run.
        UserDefaults.standard.removeObject(forKey: BankAlertService.enabledKey)
        BankAlertService.forgetAll()
        // FORECAST1 / SUBS1: no warning floor and no "Not a subscription" marks from an earlier test
        // run (the floor sheet starts from the stored floor: a kept one turned typed digits into more).
        UserDefaults.standard.removeObject(forKey: CashAheadFloor.key)
        UserDefaults.standard.removeObject(forKey: SubscriptionsHidden.key)
        // Appearance choices and the Dashboard layout too, unless a test relaunches to check they
        // survive (THEME-3, DASH tests).
        guard !keepPreferences else { return }
        UserDefaults.standard.removeObject(forKey: Theme.appearanceKey)
        UserDefaults.standard.removeObject(forKey: Theme.accentKey)
        UserDefaults.standard.removeObject(forKey: DashboardLayoutStore.key)
    }

    /// Runs after default seeding on launch. No-op unless a switch asks for something.
    static func applyAfterSeeding(context: ModelContext) {
        #if DEBUG
        // The `unreadable` automatic-backup state names this transaction's receipt by date and payee.
        if inMemoryStore, autoBackupOutcome == "unreadable",
           let account = (try? context.fetch(FetchDescriptor<AccountRecord>()))?.first {
            let date = Calendar.current.date(byAdding: .day, value: -12, to: Date()) ?? Date()
            context.insert(TransactionRecord(FinanceCore.Transaction(
                date: date, amount: 54, type: .expense, merchant: "Costco", accountId: account.id,
                receipt: ReceiptAttachment(fileName: autoBackupUnreadableReceipt, createdAt: date))))
            try? context.save()
        }
        #endif
        guard loadSampleData, !SampleDataService.hasSampleData(context: context) else { return }
        try? SampleDataService.load(context: context)
        // `-UITestReviewItem`: one sample transaction waits for review (the review card shows). The
        // sample set itself has none, and the recurring rules' due items depend on today's date.
        guard inMemoryStore, reviewItem else { return }
        let sample = ((try? context.fetch(FetchDescriptor<TransactionRecord>(sortBy: [SortDescriptor(\.date)]))) ?? [])
            .filter(\.isSample)
        sample.last?.apply { $0.needsReview = true }
        try? context.save()
    }
}
