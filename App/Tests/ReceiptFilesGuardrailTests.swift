import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Guardrail GR-7 (docs/GUARDRAILS.md): a receipt image is deleted only when no saved transaction
/// references it. Real files in the test host's `ReceiptStore.directoryURL`, unique names per test,
/// an in-memory store; the entry form's decisions come from `FinanceCore.ReceiptFileOwnership`.
@MainActor
final class ReceiptFilesGuardrailTests: XCTestCase {
    private var containers: [ModelContainer] = []
    private var names: [String] = []

    override func tearDown() {
        // Only this test's own files.
        for name in names { try? FileManager.default.removeItem(at: ReceiptStore.url(for: name)) }
        containers.removeAll()
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        containers.append(container)
        return container.mainContext
    }

    /// Writes a fake image and returns its file name.
    private func file(_ label: String) throws -> String {
        let name = "gr7-\(label)-\(UUID().uuidString).jpg"
        names.append(name)
        try Data([0xFF, 0xD8, 0xFF]).write(to: ReceiptStore.url(for: name))
        return name
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: ReceiptStore.url(for: name).path)
    }

    @discardableResult
    private func transaction(receipt: String?, in ctx: ModelContext) -> TransactionRecord {
        let t = TransactionRecord(amount: 5, typeRaw: "expense", merchant: "Cafe", accountId: UUID(),
                                  receiptId: receipt.map { _ in UUID() }, receiptFileName: receipt,
                                  receiptCreatedAt: receipt.map { _ in Date() })
        ctx.insert(t)
        return t
    }

    func testOnlyUnreferencedFilesAreDeleted() throws {
        let ctx = try makeContext()
        let used = try file("used"), loose = try file("loose")
        transaction(receipt: used, in: ctx)
        try ctx.save()
        XCTAssertEqual(ReceiptStore.deleteUnreferenced([used, loose], in: ctx), [loose])
        XCTAssertTrue(exists(used), "a referenced receipt is never deleted")
        XCTAssertFalse(exists(loose))
    }

    /// Deleting one of two transactions that share an image (e.g. after a restore) keeps the image.
    func testDeletingATransactionKeepsAnImageAnotherOneUses() throws {
        let ctx = try makeContext()
        let shared = try file("shared")
        let a = transaction(receipt: shared, in: ctx)
        transaction(receipt: shared, in: ctx)
        try ctx.save()
        ctx.delete(a)
        try ctx.save()
        ReceiptStore.deleteUnreferenced([shared], in: ctx)
        XCTAssertTrue(exists(shared))
    }

    func testDeletingTheLastUserDeletesTheImage() throws {
        let ctx = try makeContext()
        let only = try file("only")
        let a = transaction(receipt: only, in: ctx)
        try ctx.save()
        ctx.delete(a)
        try ctx.save()
        ReceiptStore.deleteUnreferenced([only], in: ctx)
        XCTAssertFalse(exists(only))
    }

    /// The entry form's flows end to end with file counts: new (scan, Replace, Save), edit Cancel,
    /// edit Replace + Save, edit Remove + Save.
    func testEntryFormFlowsLeaveExactlyTheSavedImages() throws {
        let ctx = try makeContext()

        // New entry: scan a, Replace with b, Save with b.
        let a = try file("a"), b = try file("b")
        var new = ReceiptFileOwnership(original: nil)
        new.captured(a); new.captured(b)
        let saved = transaction(receipt: b, in: ctx)
        try ctx.save()
        ReceiptStore.deleteUnreferenced(new.toDeleteAfterSave(kept: b, referenced: try XCTUnwrap(ReceiptStore.referencedFileNames(in: ctx))), in: ctx)
        XCTAssertEqual([a, b].filter(exists), [b])

        // Edit, scan c, Cancel: c goes, b stays.
        let c = try file("c")
        var edit = ReceiptFileOwnership(original: b)
        edit.captured(c)
        ReceiptStore.deleteUnreferenced(edit.toDeleteOnCancel(referenced: try XCTUnwrap(ReceiptStore.referencedFileNames(in: ctx))), in: ctx)
        XCTAssertEqual([b, c].filter(exists), [b])

        // Edit, scan d, Save: b goes, d stays.
        let d = try file("d")
        var replace = ReceiptFileOwnership(original: b)
        replace.captured(d)
        saved.apply { $0.receiptFileName = d }
        try ctx.save()
        ReceiptStore.deleteUnreferenced(replace.toDeleteAfterSave(kept: d, referenced: try XCTUnwrap(ReceiptStore.referencedFileNames(in: ctx))), in: ctx)
        XCTAssertEqual([b, d].filter(exists), [d])

        // Edit, Remove Receipt, Save: d goes.
        let remove = ReceiptFileOwnership(original: d)
        saved.apply { $0.receiptFileName = nil; $0.receiptId = nil; $0.receiptCreatedAt = nil }
        try ctx.save()
        ReceiptStore.deleteUnreferenced(remove.toDeleteAfterSave(kept: nil, referenced: try XCTUnwrap(ReceiptStore.referencedFileNames(in: ctx))), in: ctx)
        XCTAssertFalse(exists(d))
    }

    /// A delete that isn't saved yet (or is rolled back): the record comes back, so must its image.
    func testDeleteBeforeSaveKeepsTheFile() throws {
        let ctx = try makeContext()
        let name = try file("pending-delete")
        let t = transaction(receipt: name, in: ctx)
        try ctx.save()
        ctx.delete(t)
        ReceiptStore.deleteUnreferenced([name], in: ctx)   // called too early
        ctx.rollback()
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<TransactionRecord>()).count, 1)
        XCTAssertTrue(exists(name), "the saved record still references it")
    }

    /// An unsaved edit that drops the receipt, then rolled back (e.g. a failed save).
    func testUnsavedReferenceRemovalThenRollbackKeepsTheFile() throws {
        let ctx = try makeContext()
        let name = try file("pending-edit")
        let t = transaction(receipt: name, in: ctx)
        try ctx.save()
        t.apply { $0.receiptFileName = nil }
        ReceiptStore.deleteUnreferenced([name], in: ctx)   // before the save
        ctx.rollback()
        XCTAssertTrue(exists(name))
        // Once the removal IS saved, the image goes.
        t.apply { $0.receiptFileName = nil }
        try ctx.save()
        ReceiptStore.deleteUnreferenced([name], in: ctx)
        XCTAssertFalse(exists(name))
    }

    /// An unsaved new record already protects its image.
    func testPendingInsertProtectsItsFile() throws {
        let ctx = try makeContext()
        let name = try file("pending-insert")
        transaction(receipt: name, in: ctx)
        ReceiptStore.deleteUnreferenced([name], in: ctx)
        XCTAssertTrue(exists(name))
    }

    /// A crafted name can't reach outside the Receipts folder, and still counts as referenced.
    func testNamesAreConfinedToTheReceiptsFolder() throws {
        let ctx = try makeContext()
        let used = try file("used")
        transaction(receipt: "../\(used)", in: ctx)
        try ctx.save()
        XCTAssertEqual(ReceiptStore.deleteUnreferenced([used], in: ctx), [], "same file as the referenced ../name")
        XCTAssertTrue(exists(used))
    }

    /// Clearing sample data never deletes an image a user transaction uses.
    func testClearSampleDataKeepsUserImages() throws {
        let ctx = try makeContext()
        let mine = try file("mine")
        let sample = transaction(receipt: mine, in: ctx)
        sample.apply { $0.isSample = true }
        transaction(receipt: mine, in: ctx)
        try ctx.save()
        try SampleDataService.clear(context: ctx)
        XCTAssertTrue(exists(mine))
    }
}
