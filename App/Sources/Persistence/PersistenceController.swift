import Foundation
import SwiftData

/// Builds the app's SwiftData `ModelContainer`.
/// - On-disk store: SwiftData's default location inside the app sandbox (Application Support).
///   Nothing is synced: `cloudKitDatabase` is explicitly `.none` (local by default, spec tenets).
/// - In-memory store: for SwiftUI previews and unit tests.
enum PersistenceController {
    /// Every @Model type in the app. Add new models here (and only here).
    static let modelTypes: [any PersistentModel.Type] = [
        AccountRecord.self,
        CategoryRecord.self,
        TransactionRecord.self,
        RecurringRuleRecord.self,
        BudgetRecord.self,
        AppSettingsRecord.self,
        ValuationRecord.self,
        HoldingRecord.self,
    ]

    static var schema: Schema { Schema(modelTypes) }

    /// The app's ONE on-disk container, created lazily on first use and then shared by everything in
    /// the process: the SwiftUI scene (`FinanceTrackerApp`) and App Intents (`LogExpenseIntent`).
    /// Sharing it means a shortcut that writes through `shared.mainContext` while the app is running
    /// is seen immediately by the app's `@Query` views. Throws if the store can't be opened; only a
    /// SUCCESS is cached, so a transient failure (e.g. an intent launched while protected data was
    /// unavailable) is retried on the next access instead of poisoning the process until relaunch.
    /// A store a NEWER build has opened is refused before SwiftData sees it (GR-13,
    /// `StoreOpenError.writtenByNewerVersion`; see `openOnDiskStore`).
    static var shared: ModelContainer {
        get throws {
            sharedLock.lock()
            defer { sharedLock.unlock() }
            if let sharedContainer { return sharedContainer }
            #if DEBUG
            // UI test of the refusal screen (`LaunchOptions`, DEBUG only): the REAL check runs, but
            // against a throwaway defaults suite saying "generation 99" and a temp store path, so
            // neither the real store nor the real `storeGeneration` value is read or written.
            if let simulated = LaunchOptions.simulatedNewerStore {
                return try openSharedStore(inMemory: false, storeURL: simulated.storeURL, defaults: simulated.defaults)
            }
            #endif
            // Test runs (`LaunchOptions`, DEBUG only) get a throwaway in-memory store.
            let container = try openSharedStore(inMemory: LaunchOptions.inMemoryStore, storeURL: nil, defaults: .standard)
            sharedContainer = container
            return container
        }
    }

    /// What `shared` builds (uncached; tests call it with a temp store and their own defaults):
    /// in memory → a throwaway store, no generation check; on disk → `openOnDiskStore`.
    static func openSharedStore(inMemory: Bool, storeURL: URL?, defaults: UserDefaults) throws -> ModelContainer {
        if inMemory { return try makeInMemoryContainer() }
        return try openOnDiskStore(storeURL: storeURL, defaults: defaults)
    }

    // MARK: - Store generation (Guardrail GR-13: an older build never opens a newer store)

    /// The generation of the stored schema this build writes. 0.2 = 2, 0.3 = 3, portfolio P1 (0.4) = 4,
    /// P2a = 5 (builds before 5 wrote no marker), Accounts & net worth A2 = 6 (balance updates: stored
    /// points gain a meaning older builds don't know — they refuse instead of showing old-formula
    /// balances, ACCOUNTS_NET_WORTH.md §6 / ACC-GR-19), A3 = 7 (`AccountRecord.institution` and the
    /// `loan` / `property` types with their kinds, ACC-GR-9), A4 = 8 (the valuation sources `balanceScreenshot` /
    /// `valueScreenshot`: a new stored raw value always bumps, ACC-GR-9). BUMP IT with every stored-schema change,
    /// together with the `# storeGeneration:` header of `App/MigrationFixtures/schema.txt`
    /// (`SchemaTripwireTests` fails until both match). Never lower it.
    static let storeGeneration = 8

    /// UserDefaults key holding the highest generation that has opened the on-disk store.
    /// PINNED (Guardrail GR-9): renaming it makes every older build forget the marker and open (and
    /// strip) a newer store again. Never reset it (`LaunchOptions.prepareDefaults` must not touch it).
    static let storeGenerationKey = "storeGeneration"

    /// Opens the ON-DISK store, but only if no newer build has opened it: if the recorded generation
    /// is above `storeGeneration`, SwiftData never sees the file (it would silently and permanently
    /// drop the tables and columns this build doesn't know — GUARDRAILS.md candidate 8) and
    /// `StoreOpenError.writtenByNewerVersion` is thrown. After a successful open the marker is raised
    /// to this build's generation (never lowered). A missing marker (a store from before 5, or none
    /// yet) opens normally.
    static func openOnDiskStore(storeURL: URL? = nil, defaults: UserDefaults = .standard) throws -> ModelContainer {
        // Missing → 0. A value that isn't a whole number (only a newer build writes this key, and it
        // writes an Int) is not understood: refuse rather than open and overwrite it.
        let raw = defaults.object(forKey: storeGenerationKey)
        let found: Int
        if raw == nil {
            found = 0
        } else if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == number.doubleValue.rounded(), number.intValue >= 0 {
            found = number.intValue
        } else {
            throw StoreOpenError.writtenByNewerVersion(found: Int.max, supported: storeGeneration)
        }
        guard found <= storeGeneration else {
            throw StoreOpenError.writtenByNewerVersion(found: found, supported: storeGeneration)
        }
        let container = try ModelContainer(for: schema, configurations: [configuration(storeURL: storeURL)])
        if found < storeGeneration { defaults.set(storeGeneration, forKey: storeGenerationKey) }
        return container
    }

    /// Guards `sharedContainer` so concurrent first accesses never open the store twice.
    private static let sharedLock = NSLock()
    private static var sharedContainer: ModelContainer?

    /// The store's name, which also sets its file: `Application Support/FinanceTracker.store`.
    /// PINNED (Guardrail GR-9): renaming it makes the app open a new, empty store and hide every
    /// user record. `PinnedLocationsTests` fails if it or the resulting URL changes.
    static let storeName = "FinanceTracker"

    /// The one place a store configuration is built — the app, previews/tests (in memory) and the
    /// migration guardrail tests (a given file) all go through here, so the tests open stores the way
    /// the app does.
    static func configuration(inMemory: Bool = false, storeURL: URL? = nil) -> ModelConfiguration {
        if let storeURL {
            return ModelConfiguration(storeName, schema: schema, url: storeURL, allowsSave: true, cloudKitDatabase: .none)
        }
        return ModelConfiguration(
            storeName,
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            allowsSave: true,
            groupContainer: .none,
            cloudKitDatabase: .none
        )
    }

    /// A NEW throwaway in-memory container (tests, previews). It can't reach the on-disk store.
    static func makeInMemoryContainer() throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: [configuration(inMemory: true)])
    }

    /// A container on a given store file WITHOUT the generation check — for tests and fixtures only
    /// (migration guardrail tests open old stores this way). App code opens the store only through
    /// `shared`; verify.sh fails on this name or `ModelContainer(` anywhere else in `App/Sources`.
    static func openUncheckedForTests(storeURL: URL) throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: [configuration(storeURL: storeURL)])
    }

    /// In-memory container pre-seeded with the default categories and Cash account.
    /// Use from `#Preview` blocks: `.modelContainer(PersistenceController.preview)`.
    @MainActor
    static let preview: ModelContainer = {
        do {
            let container = try makeInMemoryContainer()
            DefaultDataSeeder.seedIfNeeded(in: container.mainContext)
            return container
        } catch {
            fatalError("Failed to create preview ModelContainer: \(error)")
        }
    }()
}

/// Why the on-disk store was not opened. Thrown BEFORE SwiftData touches the file, so the store is
/// left exactly as it was.
enum StoreOpenError: Error, Equatable, LocalizedError {
    /// A newer build (store generation `found`) has opened this store; this build understands only
    /// up to `supported`. Opening it would drop that build's data, so it is refused.
    case writtenByNewerVersion(found: Int, supported: Int)

    var errorDescription: String? {
        switch self {
        case let .writtenByNewerVersion(found, supported):
            return "The data store was written by a newer version of My Private Tally (store generation \(found); this version supports up to \(supported))."
        }
    }
}
