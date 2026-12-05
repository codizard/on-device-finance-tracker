import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// WIDGET1: the widget snapshot writer. Writing changes nothing in the store (StoreSnapshot), writes
/// only its own one file (atomically replaced, nothing else in the folder touched), holds no amounts
/// with App Lock on, labels sample data, and Clear sample data / Erase all data rewrite it.
@MainActor
final class WidgetSnapshotServiceTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var folder: URL!

    private var now: Date {
        RecurringProcessor.calendar.date(from: DateComponents(year: 2026, month: 9, day: 15, hour: 12))!
    }

    override func setUpWithError() throws {
        container = try PersistenceController.makeInMemoryContainer()
        context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try context.save()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("WidgetSnapshotTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func addUserExpense(_ amount: Decimal, merchant: String = "Corner Cafe") throws {
        let account = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first)
        context.insert(TransactionRecord(date: now.addingTimeInterval(-3600), amount: amount, typeRaw: TransactionType.expense.rawValue,
                                         merchant: merchant, accountId: account.id, notes: "private note",
                                         needsReview: true))
        try context.save()
    }

    private func write() throws -> WidgetSnapshot {
        try WidgetSnapshotService.write(container: container, to: folder, now: now, currencyCode: "USD")
    }

    private func readFile() throws -> (snapshot: WidgetSnapshot, text: String) {
        let data = try Data(contentsOf: WidgetSnapshotFile.url(in: folder))
        return (try XCTUnwrap(WidgetSnapshot.decode(data)), String(decoding: data, as: UTF8.self))
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testWritingTheSnapshotChangesNothingInTheStore() throws {
        try SampleDataService.load(context: context, now: now)
        try addUserExpense(12.5)
        let before = try StoreSnapshot.take(context)
        XCTAssertFalse(context.hasChanges)

        let snapshot = try write()
        _ = try write()

        XCTAssertEqual(try StoreSnapshot.take(context), before, "the store is read only")
        XCTAssertFalse(context.hasChanges, "nothing was inserted, changed or deleted in the app's context")
        // A fresh context sees the same saved store.
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(container)), before)
        XCTAssertTrue(snapshot.holdsAmounts)
    }

    func testOnlyItsOwnFileIsWritten() throws {
        let other = folder.appendingPathComponent("someone-elses.txt")
        let otherBytes = Data("keep me".utf8)
        try otherBytes.write(to: other)
        try addUserExpense(40)

        _ = try write()
        XCTAssertEqual(try files(), ["someone-elses.txt", WidgetSnapshotFile.fileName])
        let first = try readFile().snapshot
        XCTAssertEqual(first.spending?.thisMonth.value, 40)

        // A second write replaces the one file in place: no temp file left, the other file untouched.
        try addUserExpense(2)
        _ = try write()
        XCTAssertEqual(try files(), ["someone-elses.txt", WidgetSnapshotFile.fileName])
        XCTAssertEqual(try readFile().snapshot.spending?.thisMonth.value, 42)
        XCTAssertEqual(try Data(contentsOf: other), otherBytes)

        // What it holds: display strings and numbers, no merchants and no notes.
        let text = try readFile().text
        XCTAssertFalse(text.contains("Corner Cafe"))
        XCTAssertFalse(text.contains("private note"))
        XCTAssertEqual(try readFile().snapshot.reviewCount, 2)
    }

    func testAppLockOnWritesNoAmounts() throws {
        try SampleDataService.load(context: context, now: now)
        try addUserExpense(40)
        AppSettingsRecord.fetchOrCreate(in: context).appLockEnabled = true
        try context.save()

        let snapshot = try write()
        let file = try readFile()
        XCTAssertEqual(file.snapshot, snapshot)
        XCTAssertTrue(file.snapshot.isLocked)
        XCTAssertFalse(file.snapshot.holdsAmounts)
        XCTAssertFalse(file.text.contains("$"), file.text)
        XCTAssertFalse(file.text.contains("Corner Cafe"))

        AppSettingsRecord.fetchOrCreate(in: context).appLockEnabled = false
        try context.save()
        XCTAssertTrue(try write().holdsAmounts, "turning the lock off shows the numbers again")
    }

    func testSampleDataIsLabelledAndClearOrEraseRewrites() throws {
        try addUserExpense(40)
        XCTAssertFalse(try write().isSample)

        try SampleDataService.load(context: context, now: now)
        XCTAssertTrue(try write().isSample)
        let withSample = try XCTUnwrap(try readFile().snapshot.spending?.thisMonth.value)

        try SampleDataService.clear(context: context)
        let cleared = try write()
        XCTAssertFalse(cleared.isSample)
        XCTAssertEqual(cleared.spending?.thisMonth.value, 40, "only the user's own spending is left")
        XCTAssertGreaterThan(withSample, 40)

        try BackupService.eraseAllData(context: context, hold: nil)
        let erased = try write()
        XCTAssertEqual(erased.spending?.thisMonth.value, 0)
        XCTAssertEqual(erased.reviewCount, 0)
        XCTAssertNil(erased.nextBill)
        XCTAssertEqual(try readFile().snapshot, erased)
    }
}
