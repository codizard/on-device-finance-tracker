import Foundation
import SwiftData
import UIKit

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
/// | `-UITestReviewItem`              | With sample data: flag one sample transaction "to review" (Dashboard review card) |
/// | `-UITestKeepPreferences`         | Keep the appearance choices and Dashboard layout across this in-memory relaunch |
/// | `-UITestImportFile <p1,p2+p3,…>` | "Import a file…": the picker returns these files in turn (`+` = picked together) |
/// | `-UITestOpenURL <p1+p2>`         | "Open in…": after launch these files arrive as iOS delivers them (copied into Documents/Inbox, then `onOpenURL`) |
/// | `-UITestOpenURLOnReturn <p1+p2>` | the same, each time the app comes back from the background (Home, then reopen) |
/// | `-UITestSlowImport`              | "Import a file…" waits 3 s before planning (progress line test) |
/// | `-UITestNewerStore`              | Run the GR-13 check against a throwaway "generation 99" (refusal screen; the real store and marker are never touched) |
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
    static let hasReceiptFixture = false
    static func nextImportFileURLs() -> [URL]? { nil }
    static let openURLAtLaunch: [URL] = []
    static let openURLOnReturn: [URL] = []
    @MainActor static func deliverAsOpenIn(_ urls: [URL]) {}
    static func nextReceiptImage() -> UIImage? { nil }
    #endif

    /// Runs first on launch. A throwaway in-memory store also gets fresh UI state: `@AppStorage`
    /// choices (e.g. the household filter) live in UserDefaults and would leak from the last test.
    /// Never removes `PersistenceController.storeGenerationKey` (GR-13): that marker protects the
    /// on-disk store from older builds; in-memory runs simply don't check or write it.
    static func prepareDefaults() {
        guard inMemoryStore else { return }
        UserDefaults.standard.removeObject(forKey: Household.filterKey)
        // The last import's undo refers to the previous run's (in-memory, gone) records.
        UserDefaults.standard.removeObject(forKey: ImportService.undoKey)
        // Appearance choices and the Dashboard layout too, unless a test relaunches to check they
        // survive (THEME-3, DASH tests).
        guard !keepPreferences else { return }
        UserDefaults.standard.removeObject(forKey: Theme.appearanceKey)
        UserDefaults.standard.removeObject(forKey: Theme.accentKey)
        UserDefaults.standard.removeObject(forKey: DashboardLayoutStore.key)
    }

    /// Runs after default seeding on launch. No-op unless a switch asks for something.
    static func applyAfterSeeding(context: ModelContext) {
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
