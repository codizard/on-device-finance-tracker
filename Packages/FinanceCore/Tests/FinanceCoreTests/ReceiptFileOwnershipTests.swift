import XCTest
@testable import FinanceCore

/// GR-7: receipt images are deleted only when no saved record references them.
final class ReceiptFileOwnershipTests: XCTestCase {
    func testNewEntryCancelDeletesOnlyItsOwnCaptures() {
        var o = ReceiptFileOwnership(original: nil)
        XCTAssertFalse(o.hasUnsavedImages)
        o.captured("a.jpg"); o.captured("b.jpg")          // scan, then Replace
        XCTAssertTrue(o.hasUnsavedImages)
        XCTAssertEqual(o.toDeleteOnCancel(referenced: ["other.jpg"]), ["a.jpg", "b.jpg"])
    }

    func testNewEntrySaveKeepsTheSavedImageAndDeletesReplacedOnes() {
        var o = ReceiptFileOwnership(original: nil)
        o.captured("a.jpg"); o.captured("b.jpg")
        XCTAssertEqual(o.toDeleteAfterSave(kept: "b.jpg", referenced: ["b.jpg"]), ["a.jpg"])
        // Remove Receipt, then Save: nothing kept, every capture goes.
        XCTAssertEqual(o.toDeleteAfterSave(kept: nil, referenced: []), ["a.jpg", "b.jpg"])
    }

    func testEditCancelNeverDeletesTheOriginal() {
        var o = ReceiptFileOwnership(original: "orig.jpg")
        XCTAssertEqual(o.toDeleteOnCancel(referenced: ["orig.jpg"]), [])
        o.captured("new.jpg")
        XCTAssertEqual(o.toDeleteOnCancel(referenced: ["orig.jpg"]), ["new.jpg"])
        // Even if the store read is incomplete, Cancel never touches the original.
        XCTAssertEqual(o.toDeleteOnCancel(referenced: []), ["new.jpg"])
    }

    func testEditReplaceAndRemove() {
        var o = ReceiptFileOwnership(original: "orig.jpg")
        o.captured("new.jpg")
        // Replaced and saved: the original goes, the new one stays.
        XCTAssertEqual(o.toDeleteAfterSave(kept: "new.jpg", referenced: ["new.jpg"]), ["orig.jpg"])
        // Removed and saved: both go.
        XCTAssertEqual(o.toDeleteAfterSave(kept: nil, referenced: []), ["orig.jpg", "new.jpg"])
        // Saved unchanged: nothing goes.
        let unchanged = ReceiptFileOwnership(original: "orig.jpg")
        XCTAssertEqual(unchanged.toDeleteAfterSave(kept: "orig.jpg", referenced: ["orig.jpg"]), [])
    }

    func testAnImageAnotherRecordUsesIsNeverDeleted() {
        var o = ReceiptFileOwnership(original: "shared.jpg")
        o.captured("new.jpg")
        // Another saved transaction still points at the original (e.g. after a restore).
        XCTAssertEqual(o.toDeleteAfterSave(kept: "new.jpg", referenced: ["new.jpg", "shared.jpg"]), [])
        XCTAssertEqual(o.toDeleteOnCancel(referenced: ["new.jpg"]), [])
        // The kept image is safe even if `referenced` missed it.
        XCTAssertEqual(o.toDeleteAfterSave(kept: "new.jpg", referenced: []), ["shared.jpg"])
    }

    func testSettledForgetsCaptures() {
        var o = ReceiptFileOwnership(original: nil, created: ["prefill.jpg"])
        XCTAssertTrue(o.hasUnsavedImages)
        o.settled()
        XCTAssertFalse(o.hasUnsavedImages)
        XCTAssertEqual(o.toDeleteOnCancel(referenced: []), [])
    }

    func testUnreferenced() {
        XCTAssertEqual(ReceiptFileOwnership.unreferenced(["a", "b", "c"], referenced: ["b", "z"]), ["a", "c"])
        XCTAssertEqual(ReceiptFileOwnership.unreferenced([], referenced: ["b"]), [])
    }
}
