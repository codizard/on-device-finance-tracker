import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Guardrail GR-13 (docs/GUARDRAILS.md): an older build never opens a newer store. SwiftData opens a
/// store written by a newer schema WITHOUT an error and permanently drops the tables and columns it
/// doesn't know (measured: 0.3 over 0.4, P1 over P2a — candidate 8). So the highest store generation
/// that opened the store is kept in UserDefaults (`storeGeneration`), and the on-disk open refuses a
/// higher one BEFORE SwiftData sees the file.
///
/// Every test uses a real on-disk store in its own temp folder and its own UserDefaults suite, through
/// `PersistenceController.openSharedStore` — exactly what `PersistenceController.shared` runs for the
/// app scene and the Log Expense intent (minus the cache).
@MainActor
final class StoreGenerationTests: XCTestCase {
    private var folder: URL!
    private var storeURL: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("store-generation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        storeURL = folder.appendingPathComponent("FinanceTracker.store")
        suiteName = "StoreGenerationTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private var key: String { PersistenceController.storeGenerationKey }

    /// A store with one account and one transaction, written and closed (as a newer build would leave it).
    private func writeStore() throws {
        try autoreleasepool {
            let container = try PersistenceController.openUncheckedForTests(storeURL: storeURL)
            let context = ModelContext(container)
            let account = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue, openingBalance: 100)
            context.insert(account)
            context.insert(TransactionRecord(date: Date(timeIntervalSince1970: 1_790_000_000), amount: 12.5,
                                             typeRaw: TransactionType.expense.rawValue, categoryId: nil,
                                             merchant: "Costco", accountId: account.id))
            try context.save()
        }
    }

    /// Every file in the store's folder (store, -wal, -shm, support folders) with its bytes.
    private func snapshot() throws -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            result[url.path.replacingOccurrences(of: folder.path, with: "")] = try Data(contentsOf: url)
        }
        return result
    }

    private func transactionCount() throws -> Int {
        try autoreleasepool {
            let container = try PersistenceController.openUncheckedForTests(storeURL: storeURL)
            return try ModelContext(container).fetchCount(FetchDescriptor<TransactionRecord>())
        }
    }

    /// A marker that isn't a whole number ≥ 0 (a string, a bool, a fraction, a negative) isn't
    /// understood: the store is refused and the marker is left as it is (never overwritten).
    func testUnreadableMarkerIsRefusedAndKept() throws {
        try writeStore()
        let odd: [Any] = ["abc", true, 6.5, -1, "5"]
        for value in odd {
            defaults.set(value, forKey: key)
            let before = try snapshot()
            XCTAssertThrowsError(try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL,
                                                                           defaults: defaults), "\(value)")
            XCTAssertEqual(try snapshot(), before, "\(value): store untouched")
            XCTAssertEqual(String(describing: defaults.object(forKey: key)!), String(describing: value as AnyObject),
                           "\(value): marker not overwritten")
        }
    }

    func testCurrentGenerationIsPinned() {
        XCTAssertEqual(PersistenceController.storeGeneration, 8, "0.2=2, 0.3=3, P1=4, P2a=5, A2=6, A3=7, A4=8; bump only with a schema change")
    }

    /// A store opened by a newer build (generation 9) is refused with the clear error, BEFORE
    /// SwiftData opens it: every file is byte-identical afterwards (not opened, not migrated), and the
    /// marker is left at 9.
    func testNewerStoreIsRefusedAndLeftByteIdentical() throws {
        try writeStore()
        defaults.set(9, forKey: key)
        let before = try snapshot()
        XCTAssertFalse(before.isEmpty)
        XCTAssertNotNil(before["/FinanceTracker.store"])

        XCTAssertThrowsError(try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL, defaults: defaults)) {
            XCTAssertEqual($0 as? StoreOpenError, .writtenByNewerVersion(found: 9, supported: 8))
        }
        // The default (app) entry point refuses the same way.
        XCTAssertThrowsError(try PersistenceController.openOnDiskStore(storeURL: storeURL, defaults: defaults))

        XCTAssertEqual(try snapshot(), before, "a refused store must not be touched at all")
        XCTAssertEqual(defaults.integer(forKey: key), 9, "the newer marker is never lowered")
        XCTAssertEqual(try transactionCount(), 1)
    }

    /// No marker (a store from before generation 5, or none yet) and generation 8 open normally and
    /// record 8.
    func testMissingOrCurrentGenerationOpensAndRecordsCurrent() throws {
        try writeStore()
        XCTAssertNil(defaults.object(forKey: key))
        try autoreleasepool {
            let container = try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL, defaults: defaults)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<TransactionRecord>()), 1)
        }
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 8)

        try autoreleasepool {
            let container = try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL, defaults: defaults)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<TransactionRecord>()), 1)
        }
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 8)

        // A brand-new install (no store file yet) also opens and records 8.
        let fresh = folder.appendingPathComponent("fresh.store")
        defaults.removeObject(forKey: key)
        _ = try PersistenceController.openSharedStore(inMemory: false, storeURL: fresh, defaults: defaults)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 8)
    }

    /// A lower recorded generation (an older build that already had the marker: A3 = 7, A2 = 6, P2a … I2/A1 = 5,
    /// P1 = 4) opens and is raised to 8 (from then on those builds refuse it, GR-13).
    func testOlderGenerationOpensAndIsRaised() throws {
        for older in [7, 6, 5, 4] {
            try writeStore()
            defaults.set(older, forKey: key)
            try autoreleasepool {
                let container = try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL, defaults: defaults)
                XCTAssertGreaterThanOrEqual(try ModelContext(container).fetchCount(FetchDescriptor<TransactionRecord>()), 1)
            }
            XCTAssertEqual(defaults.integer(forKey: key), 8, "\(older) is raised to 8")
        }
    }

    /// The Log Expense intent's path refuses too: clear message, nothing written, store byte-identical.
    func testLogExpenseRefusesNewerStoreAndWritesNothing() throws {
        try writeStore()
        defaults.set(9, forKey: key)
        let before = try snapshot()

        let message = QuickExpenseLogger.log(amount: 9.99, merchant: "Coffee") {
            try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL, defaults: defaults)
        }
        XCTAssertEqual(message, QuickExpenseLogger.newerStoreMessage)
        XCTAssertTrue(message.contains("newer version"), message)
        XCTAssertTrue(message.contains("Nothing has been changed"), message)

        XCTAssertEqual(try snapshot(), before, "the intent must not open or write a newer store")
        XCTAssertEqual(defaults.integer(forKey: key), 9)
        XCTAssertEqual(try transactionCount(), 1)

        // Control: the same path on a current store logs the expense.
        defaults.set(8, forKey: key)
        let logged = QuickExpenseLogger.log(amount: 9.99, merchant: "Coffee") {
            try PersistenceController.openSharedStore(inMemory: false, storeURL: storeURL, defaults: defaults)
        }
        XCTAssertTrue(logged.hasPrefix("Logged"), logged)
        XCTAssertEqual(try transactionCount(), 2)
    }

    /// In-memory (test / preview) stores skip the check and never write the marker.
    func testInMemoryStoreSkipsTheCheck() throws {
        defaults.set(99, forKey: key)
        _ = try PersistenceController.openSharedStore(inMemory: true, storeURL: nil, defaults: defaults)
        XCTAssertEqual(defaults.integer(forKey: key), 99)
        defaults.removeObject(forKey: key)
        _ = try PersistenceController.openSharedStore(inMemory: true, storeURL: nil, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: key))
    }
}
