import XCTest
@testable import FinanceTracker

/// IMP-3 / IMP-GR-8 (docs/requirements/IMPORT.md): only a regular file that is a direct child of the
/// standardised `Documents/Inbox` is ever deleted — right after it was read (also on a failure), and
/// at launch for leftovers, never one that waits to be imported. Everything here runs on a temp
/// folder tree (Documents, Documents/Inbox, Application Support/Receipts); the app's own folders are
/// never touched. Required by name in `scripts/verify.sh`.
@MainActor
final class ImportInboxTests: XCTestCase {
    private var root: URL!
    private var documents: URL { root.appendingPathComponent("Documents", isDirectory: true) }
    private var inbox: URL { documents.appendingPathComponent("Inbox", isDirectory: true) }
    private var receipts: URL { root.appendingPathComponent("Library/Application Support/Receipts", isDirectory: true) }
    private let old = Date(timeIntervalSinceNow: -3600)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ImportInboxTests-\(UUID().uuidString)", isDirectory: true)
        for folder in [documents, inbox, receipts] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        ImportInbox.documentsOverride = documents
    }

    override func tearDown() {
        ImportInbox.documentsOverride = nil
        super.tearDown()
    }

    @discardableResult
    private func write(_ name: String, in folder: URL, _ text: String = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2025-09-02,A,,Cash,,,-1,\n",
                       modified: Date? = nil, created: Date? = nil) throws -> URL {
        let url = folder.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8)))
        // Modification date first: setting it earlier than the creation date also moves the creation date.
        try FileManager.default.setAttributes([.modificationDate: modified ?? old], ofItemAtPath: url.path)
        try FileManager.default.setAttributes([.creationDate: created ?? old], ofItemAtPath: url.path)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.creationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0,
                       (created ?? old).timeIntervalSinceReferenceDate, accuracy: 1, "test setup: creation date")
        return url
    }

    private func bytes(_ url: URL) -> Data? { FileManager.default.contents(atPath: url.path) }
    private func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil   // a dangling link still "exists"
    }

    /// A copy iOS put in the Inbox is gone right after it was read — after a good read and after a
    /// refused or failed one; a file opened in place (Files) is read and left exactly as it was.
    func testInboxCopyIsDeletedAfterReadingAndInPlaceFileIsNeverDeleted() throws {
        let good = try write("monarch.csv", in: inbox)
        guard case let .success(file) = ImportService.readFile(good) else { return XCTFail("not read") }
        XCTAssertEqual(file.fileName, "monarch.csv")
        XCTAssertFalse(exists(good), "read → gone")

        let pdf = try write("statement.pdf", in: inbox, "%PDF-1.4")
        guard case .failure(.refusal(.pdf)) = ImportService.readFile(pdf) else { return XCTFail("not refused") }
        XCTAssertFalse(exists(pdf), "refused → gone")

        let big = inbox.appendingPathComponent("huge.csv")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: Data(count: 20 * 1024 * 1024 + 1)))
        guard case .failure(.refusal(.tooLarge)) = ImportService.readFile(big) else { return XCTFail("not refused by size") }
        XCTAssertFalse(exists(big), "failure → gone")

        let inPlace = try write("in-place.csv", in: documents)
        let before = bytes(inPlace)
        guard case .success = ImportService.readFile(inPlace) else { return XCTFail("not read") }
        XCTAssertEqual(bytes(inPlace), before, "a file opened in place is never deleted or changed")
        let elsewhere = try write("elsewhere.csv", in: root)
        _ = ImportService.readFile(elsewhere)
        XCTAssertNotNil(bytes(elsewhere))
    }

    /// Only regular, direct children of the Inbox: a receipt file, a file directly in Documents, a
    /// subfolder of the Inbox (and the file in it), a symlink in the Inbox (and its target) and a
    /// `..` path all stay byte-identical — through `deleteCopy` and through the launch cleanup.
    func testOnlyRegularDirectChildrenOfTheInboxAreEverDeleted() throws {
        let receipt = try write("receipt-1.jpg", in: receipts, "JPEG bytes")
        let doc = try write("notes.csv", in: documents, "keep me")
        let sub = inbox.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let nested = try write("nested.csv", in: sub, "nested")
        let link = inbox.appendingPathComponent("link.csv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: doc)
        let leftover = try write("leftover.csv", in: inbox)
        let protected = [receipt, doc, nested]
        let before = protected.map(bytes)

        XCTAssertFalse(ImportInbox.deleteCopy(doc))
        XCTAssertFalse(ImportInbox.deleteCopy(receipt))
        XCTAssertFalse(ImportInbox.deleteCopy(inbox.appendingPathComponent("../notes.csv")), "`..` never leaves the Inbox")
        XCTAssertFalse(ImportInbox.deleteCopy(sub), "a folder is never deleted")
        XCTAssertFalse(ImportInbox.deleteCopy(nested), "no recursion")
        XCTAssertFalse(ImportInbox.deleteCopy(link), "a symlink is neither followed nor deleted")
        XCTAssertFalse(ImportInbox.deleteCopy(URL(string: "https://example.com/x.csv")!))

        let deleted = ImportInbox.cleanLeftovers(olderThan: Date())
        XCTAssertEqual(deleted, ["leftover.csv"])
        XCTAssertFalse(exists(leftover))
        XCTAssertEqual(protected.map(bytes), before)
        XCTAssertTrue(exists(link) && exists(sub))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), doc.path)
    }

    /// The Inbox itself replaced by a symlink to another folder: nothing in it is deleted.
    func testAnInboxThatIsALinkIsNeverEmptied() throws {
        try FileManager.default.removeItem(at: inbox)
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let precious = try write("precious.csv", in: elsewhere, "precious")
        try FileManager.default.createSymbolicLink(at: inbox, withDestinationURL: elsewhere)
        XCTAssertFalse(ImportInbox.deleteCopy(inbox.appendingPathComponent("precious.csv")))
        XCTAssertEqual(ImportInbox.cleanLeftovers(olderThan: Date()), [])
        XCTAssertEqual(bytes(precious), Data("precious".utf8))
    }

    /// Launch cleanup runs before any flow and never deletes a file that waits to be imported (it was
    /// handed over in this run) nor one iOS put there moments ago; a leftover of a killed run goes.
    func testLaunchCleanupKeepsTheWaitingFileAndRemovesLeftovers() throws {
        let waiting = try write("waiting.csv", in: inbox)
        let leftover = try write("leftover.csv", in: inbox)
        let fresh = try write("just-arrived.csv", in: inbox, modified: Date(), created: Date())
        let incoming = IncomingImport()
        incoming.receive(waiting)
        XCTAssertFalse(incoming.launchCleanupDone)
        incoming.runLaunchCleanup(documents: documents)
        XCTAssertTrue(incoming.launchCleanupDone)
        XCTAssertTrue(exists(waiting), "the file being imported survives the cleanup")
        XCTAssertTrue(exists(fresh))
        XCTAssertFalse(exists(leftover))
        // Runs once: a second call deletes nothing more.
        let later = try write("later.csv", in: inbox)
        incoming.runLaunchCleanup(documents: documents)
        XCTAssertTrue(exists(later))
    }

    /// A copy iOS made moments ago may carry the ORIGINAL's old modification date (AirDrop, Mail): the
    /// launch cleanup keeps a file if either its creation or its modification date is within two
    /// minutes; only a file old by both goes.
    func testLaunchCleanupKeepsCopiesCreatedOrModifiedRecently() throws {
        let oldContentNewCopy = try write("airdropped.csv", in: inbox, modified: old, created: Date())
        let touched = try write("touched.csv", in: inbox, modified: Date(), created: old)
        let leftover = try write("leftover.csv", in: inbox, modified: old, created: old)
        XCTAssertEqual(ImportInbox.cleanLeftovers(olderThan: Date().addingTimeInterval(-120)), ["leftover.csv"])
        XCTAssertTrue(exists(oldContentNewCopy), "created just now: kept although its modification date is old")
        XCTAssertTrue(exists(touched))
        XCTAssertFalse(exists(leftover))
    }
}
