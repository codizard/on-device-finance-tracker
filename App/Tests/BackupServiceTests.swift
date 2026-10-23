import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// BackupService export -> folder -> read -> restore (run on a Mac: Product > Test).
///
/// Receipt files: `restore` defaults to `ReceiptStore.directoryURL` (the test host's own
/// Application Support/Receipts; tests using the default empty it afterwards). The staging / swap
/// tests inject `receiptsDirectory` (a temp dir) and failing `ReceiptFileOperations` instead.
/// The backup FOLDER side is fully testable through `readBackupContents(folder:)` with a temp dir.
@MainActor
final class BackupServiceTests: XCTestCase {
    /// Containers are held so in-memory stores outlive their contexts for the whole test.
    private var containers: [ModelContainer] = []

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        containers.append(container)
        return container.mainContext
    }

    /// Whole seconds only: backup.json stores dates at millisecond precision.
    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(1_790_000_000 + offset * 86_400))
    }

    private func dec(_ text: String) -> Decimal { Decimal(string: text)! }

    private let receiptFileName = "\(UUID().uuidString).jpg"
    private let receiptBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03])

    /// Two accounts, two categories (parent + child), three transactions (one with a receipt and
    /// needsReview), one recurring rule, one budget.
    private func populate(_ context: ModelContext) throws {
        let checking = Account(name: "Checking", type: .checking, openingBalance: dec("1234.56"),
                               sortOrder: 0, createdAt: day(0))
        let visa = Account(name: "Visa", type: .creditCard, openingBalance: dec("-150.25"),
                           isArchived: true, sortOrder: 1, createdAt: day(0))
        let food = FinanceCore.Category(name: "Food", symbolName: "fork.knife", colorHex: "#FF9500", sortOrder: 0)
        let groceries = FinanceCore.Category(name: "Groceries", parentId: food.id, symbolName: "cart",
                                             colorHex: "#34C759", sortOrder: 1)
        context.insert(AccountRecord(checking))
        context.insert(AccountRecord(visa))
        context.insert(CategoryRecord(food))
        context.insert(CategoryRecord(groceries))

        let withReceipt = FinanceCore.Transaction(
            date: day(1), amount: dec("87.43"), type: .expense, categoryId: groceries.id,
            merchant: "Whole Foods", accountId: checking.id, notes: "weekly shop",
            receipt: ReceiptAttachment(fileName: receiptFileName, createdAt: day(1), ocrText: "TOTAL 87.43"),
            tags: ["groceries", "family"], needsReview: true, createdAt: day(1), updatedAt: day(2)
        )
        let income = FinanceCore.Transaction(
            date: day(3), amount: dec("2500.01"), type: .income, merchant: "Employer",
            accountId: checking.id, createdAt: day(3), updatedAt: day(3)
        )
        let transfer = FinanceCore.Transaction(
            date: day(4), amount: dec("0.01"), type: .transfer, merchant: "Pay card",
            accountId: checking.id, toAccountId: visa.id, createdAt: day(4), updatedAt: day(4)
        )
        for transaction in [withReceipt, income, transfer] {
            context.insert(TransactionRecord(transaction))
        }

        let rule = RecurringRule(name: "Rent", amount: dec("1500.99"), type: .expense, categoryId: food.id,
                                 accountId: checking.id, frequency: .monthly, startDate: day(0),
                                 mode: .remind, isActive: true)
        context.insert(try RecurringRuleRecord(rule))
        context.insert(BudgetRecord(Budget(categoryId: food.id, monthlyLimit: dec("300.10"))))
        try context.save()
    }

    /// Writes the backup folder layout (backup.json + receipts/) into a fresh temp directory.
    private func writeFolder(_ document: BackupDocument, receipts: [String: Data]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupServiceTests-\(UUID().uuidString)", isDirectory: true)
        let receiptsDir = folder.appendingPathComponent(BackupService.receiptsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)
        try BackupCodec.encode(document).write(to: folder.appendingPathComponent(BackupCodec.fileName))
        for (name, data) in receipts {
            try data.write(to: receiptsDir.appendingPathComponent(name))
        }
        return folder
    }

    private func cleanUp(_ folder: URL?) {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try? BackupService.replaceReceipts(with: [:])
        Money.setPreferredCurrencyCode(nil)
    }

    private func sorted<T: Identifiable>(_ values: [T]) -> [T] where T.ID == UUID {
        values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    // MARK: - Tests

    func testExportThenRestoreIntoFreshStoreRoundTripsEveryRecord() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        XCTAssertEqual(BackupService.referencedReceiptFileNames(document), [receiptFileName])

        let folder = try writeFolder(document, receipts: [receiptFileName: receiptBytes])
        defer { cleanUp(folder) }
        let package = try BackupService.readBackupContents(folder: folder)
        XCTAssertEqual(package.receipts[receiptFileName], receiptBytes)
        XCTAssertTrue(package.missingReceipts.isEmpty)

        let target = try makeContext()
        try BackupService.restore(package, context: target)

        XCTAssertEqual(BackupService.recordCounts(context: target),
                       BackupService.RecordCounts(accounts: 2, categories: 2, transactions: 3,
                                                  recurringRules: 1, budgets: 1))

        // Field-for-field equality through the domain values (Decimal compared exactly).
        let restoredAccounts = try target.fetch(FetchDescriptor<AccountRecord>()).toDomain()
        XCTAssertEqual(sorted(restoredAccounts), sorted(try source.fetch(FetchDescriptor<AccountRecord>()).toDomain()))
        let restoredCategories = try target.fetch(FetchDescriptor<CategoryRecord>()).toDomain()
        XCTAssertEqual(sorted(restoredCategories),
                       sorted(try source.fetch(FetchDescriptor<CategoryRecord>()).toDomain()))
        let restoredTransactions = try target.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
        XCTAssertEqual(sorted(restoredTransactions),
                       sorted(try source.fetch(FetchDescriptor<TransactionRecord>()).toDomain()))
        let restoredRules = try target.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { $0.toDomain() }
        XCTAssertEqual(restoredRules, try source.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { $0.toDomain() })
        let restoredBudgets = try target.fetch(FetchDescriptor<BudgetRecord>()).map { $0.toDomain() }
        XCTAssertEqual(restoredBudgets, try source.fetch(FetchDescriptor<BudgetRecord>()).map { $0.toDomain() })

        // Spot-check exact money and flags explicitly.
        let receiptTxn = try XCTUnwrap(restoredTransactions.first { $0.receipt != nil })
        XCTAssertEqual(receiptTxn.amount, dec("87.43"))
        XCTAssertTrue(receiptTxn.needsReview)
        XCTAssertEqual(receiptTxn.receipt?.fileName, receiptFileName)
        XCTAssertEqual(receiptTxn.receipt?.ocrText, "TOTAL 87.43")
        XCTAssertEqual(restoredAccounts.first { $0.name == "Visa" }?.openingBalance, dec("-150.25"))
        XCTAssertEqual(restoredBudgets.first?.monthlyLimit, dec("300.10"))
        XCTAssertEqual(restoredRules.first?.amount, dec("1500.99"))

        // Receipt bytes were written into the (hard-coded) ReceiptStore directory.
        XCTAssertEqual(try Data(contentsOf: ReceiptStore.url(for: receiptFileName)), receiptBytes)
    }

    func testRestoreWritesSettingsAndNeverReseeds() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let package = BackupService.BackupPackage(document: document, receipts: [:], missingReceipts: [])

        let target = try makeContext()
        defer { cleanUp(nil) }
        try BackupService.restore(package, context: target)

        let settings = try target.fetch(FetchDescriptor<AppSettingsRecord>())
        XCTAssertEqual(settings.count, 1)
        XCTAssertTrue(settings[0].hasSeededDefaults)
        XCTAssertEqual(settings[0].currencyCode, document.settings[BackupService.SettingsKey.currencyCode])
        XCTAssertFalse(settings[0].appLockEnabled, "backup had the lock off")
        // First non-archived account (Visa is archived).
        let checking = try target.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" }
        XCTAssertEqual(settings[0].lastUsedAccountId, checking?.id)

        DefaultDataSeeder.seedIfNeeded(in: target)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<CategoryRecord>()), 2, "restored store must not re-seed")
    }

    /// Household data (0.3) survives export → restore: account owners and the partner's name.
    func testRestoreKeepsAccountOwnersAndPartnerName() throws {
        let source = try makeContext()
        try populate(source)
        let checking = try XCTUnwrap(try source.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        checking.owner = .partner
        AppSettingsRecord.fetchOrCreate(in: source).partnerName = "Sam"
        try source.save()
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let package = BackupService.BackupPackage(document: document, receipts: [:], missingReceipts: [])

        let target = try makeContext()
        defer { cleanUp(nil) }
        try BackupService.restore(package, context: target)

        let restored = try target.fetch(FetchDescriptor<AccountRecord>())
        XCTAssertEqual(restored.first { $0.name == "Checking" }?.owner, .partner)
        XCTAssertTrue(restored.filter { $0.name != "Checking" }.allSatisfy { $0.owner == .me })
        XCTAssertEqual(try target.fetch(FetchDescriptor<AppSettingsRecord>()).first?.partnerName, "Sam")
    }

    func testRestoreReplacesExistingDataWithoutDuplicates() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let package = BackupService.BackupPackage(document: document, receipts: [:], missingReceipts: [])

        // Target already has unrelated data (defaults + a user transaction).
        let target = try makeContext()
        defer { cleanUp(nil) }
        DefaultDataSeeder.seedIfNeeded(in: target)
        let cash = try XCTUnwrap(try target.fetch(FetchDescriptor<AccountRecord>()).first)
        target.insert(TransactionRecord(amount: 9, typeRaw: "expense", accountId: cash.id))
        try target.save()

        try BackupService.restore(package, context: target)
        try BackupService.restore(package, context: target) // twice: still no duplicates

        let expected = BackupService.RecordCounts(accounts: 2, categories: 2, transactions: 3,
                                                  recurringRules: 1, budgets: 1)
        XCTAssertEqual(BackupService.recordCounts(context: target), expected)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<AppSettingsRecord>()), 1)
        XCTAssertFalse(try target.fetch(FetchDescriptor<AccountRecord>()).contains { $0.name == "Cash" })
        XCTAssertEqual(Set(try target.fetch(FetchDescriptor<TransactionRecord>()).map(\.id)),
                       Set(document.transactions.map(\.id)))
    }

    func testReceiptMissingFromFolderIsReportedAndReferenceDropped() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let folder = try writeFolder(document, receipts: [:]) // receipts/ is empty
        defer { cleanUp(folder) }

        let package = try BackupService.readBackupContents(folder: folder)
        XCTAssertEqual(package.missingReceipts, [receiptFileName])
        XCTAssertTrue(package.receipts.isEmpty)

        let target = try makeContext()
        try BackupService.restore(package, context: target)
        let transactions = try target.fetch(FetchDescriptor<TransactionRecord>())
        XCTAssertEqual(transactions.count, 3, "the transaction itself still restores")
        XCTAssertTrue(transactions.allSatisfy { $0.receiptFileName == nil && $0.receiptId == nil })
        XCTAssertEqual(transactions.filter(\.needsReview).count, 1)
    }

    func testReadingAFolderWithoutBackupJSONThrowsNotABackupFolder() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertThrowsError(try BackupService.readBackupContents(folder: folder)) { error in
            guard case BackupService.ServiceError.notABackupFolder = error else {
                return XCTFail("expected notABackupFolder, got \(error)")
            }
        }
    }

    func testUnsafeReceiptFileNamesAreRejected() {
        XCTAssertTrue(BackupService.isSafeFileName("abc.jpg"))
        XCTAssertFalse(BackupService.isSafeFileName(""))
        XCTAssertFalse(BackupService.isSafeFileName(".."))
        XCTAssertFalse(BackupService.isSafeFileName("../evil.jpg"))
        XCTAssertFalse(BackupService.isSafeFileName("a\\b.jpg"))
    }

    // MARK: - Staged restore (W16)

    /// `<temp>/Root/Receipts` holding one "old" photo; returns (root, receiptsDir).
    private func makeReceiptsRoot(oldFile: String, oldBytes: Data) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupServiceTests-root-\(UUID().uuidString)", isDirectory: true)
        let receipts = root.appendingPathComponent("Receipts", isDirectory: true)
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        try oldBytes.write(to: receipts.appendingPathComponent(oldFile))
        return (root, receipts)
    }

    private func children(of root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    private func populatedTargetWithUserTransaction() throws -> (ModelContext, UUID) {
        let target = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: target)
        let cash = try XCTUnwrap(try target.fetch(FetchDescriptor<AccountRecord>()).first)
        let mine = TransactionRecord(amount: 9, typeRaw: "expense", accountId: cash.id)
        target.insert(mine)
        try target.save()
        return (target, mine.id)
    }

    func testRestoreSwapsStagedReceiptsInAndRemovesOldFolder() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let package = BackupService.BackupPackage(document: document, receipts: [receiptFileName: receiptBytes],
                                                  missingReceipts: [])
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }

        let target = try makeContext()
        try BackupService.restore(package, context: target, receiptsDirectory: receipts)

        XCTAssertEqual(children(of: root), ["Receipts"], "no staging or previous folder left behind")
        XCTAssertEqual(children(of: receipts), [receiptFileName])
        XCTAssertEqual(try Data(contentsOf: receipts.appendingPathComponent(receiptFileName)), receiptBytes)
        XCTAssertEqual(BackupService.recordCounts(context: target).transactions, 3)
    }

    func testFailingStagingWriteLeavesRecordsAndReceiptsUntouched() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let package = BackupService.BackupPackage(document: document, receipts: [receiptFileName: receiptBytes],
                                                  missingReceipts: [])
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        let (target, mineId) = try populatedTargetWithUserTransaction()
        let countsBefore = BackupService.recordCounts(context: target)

        var failing = BackupService.ReceiptFileOperations.live
        failing.write = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        XCTAssertThrowsError(try BackupService.restore(package, context: target, receiptsDirectory: receipts,
                                                        fileOperations: failing)) { error in
            guard case BackupService.RestoreError.nothingChanged = error else {
                return XCTFail("expected nothingChanged, got \(error)")
            }
            XCTAssertFalse((error as? BackupService.RestoreError)?.isPartial ?? true)
        }

        XCTAssertEqual(BackupService.recordCounts(context: target), countsBefore)
        XCTAssertEqual(try target.fetch(FetchDescriptor<TransactionRecord>()).map(\.id), [mineId])
        XCTAssertEqual(children(of: root), ["Receipts"], "staging folder removed")
        XCTAssertEqual(children(of: receipts), ["old.jpg"], "existing photos untouched")
    }

    func testFailingSwapReportsPartialRestoreAndPutsOldPhotosBack() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let package = BackupService.BackupPackage(document: document, receipts: [receiptFileName: receiptBytes],
                                                  missingReceipts: [])
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        let (target, _) = try populatedTargetWithUserTransaction()

        // Moving Receipts aside works; moving staging into place fails; moving the old one back works.
        var failing = BackupService.ReceiptFileOperations.live
        failing.move = { source, destination in
            if source.lastPathComponent.hasPrefix("Receipts-restore-") {
                throw CocoaError(.fileWriteUnknown)
            }
            try FileManager.default.moveItem(at: source, to: destination)
        }
        XCTAssertThrowsError(try BackupService.restore(package, context: target, receiptsDirectory: receipts,
                                                        fileOperations: failing)) { error in
            guard case BackupService.RestoreError.receiptsNotRestored = error else {
                return XCTFail("expected receiptsNotRestored, got \(error)")
            }
            XCTAssertTrue((error as? BackupService.RestoreError)?.isPartial ?? false)
        }

        // Records were replaced (the message says so) and the old folder is back in place.
        XCTAssertEqual(BackupService.recordCounts(context: target),
                       BackupService.RecordCounts(accounts: 2, categories: 2, transactions: 3,
                                                  recurringRules: 1, budgets: 1))
        XCTAssertEqual(children(of: root), ["Receipts"])
        XCTAssertEqual(children(of: receipts), ["old.jpg"])
    }

    // MARK: - Sample data is not backed up (W16)

    func testBackupExcludesSampleDataButKeepsSampleAccountsUserDataUses() throws {
        let context = try makeContext()
        try populate(context)
        let userIds = (
            accounts: Set(try context.fetch(FetchDescriptor<AccountRecord>()).map(\.id)),
            transactions: Set(try context.fetch(FetchDescriptor<TransactionRecord>()).map(\.id)),
            rules: Set(try context.fetch(FetchDescriptor<RecurringRuleRecord>()).map(\.id)),
            budgets: Set(try context.fetch(FetchDescriptor<BudgetRecord>()).map(\.id))
        )
        let now = day(30)
        try SampleDataService.load(context: context, now: now)
        // Sample-rule-derived (un-flagged) transactions, as the processor would create later.
        RecurringProcessor.run(context: context, now: RecurringProcessor.calendar.date(byAdding: .day, value: 35, to: now)!)
        // A user transaction on a sample account: that account must stay in the backup.
        let sampleAccount = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first(where: \.isSample))
        let mine = TransactionRecord(date: now, amount: 5, typeRaw: "expense", accountId: sampleAccount.id)
        context.insert(mine)
        try context.save()

        let document = try BackupService.makeDocument(context: context, now: now)

        XCTAssertEqual(Set(document.transactions.map(\.id)), userIds.transactions.union([mine.id]))
        XCTAssertEqual(Set(document.recurringRules.map(\.id)), userIds.rules)
        XCTAssertEqual(Set(document.budgets.map(\.id)), userIds.budgets)
        XCTAssertEqual(Set(document.accounts.map(\.id)), userIds.accounts.union([sampleAccount.id]))
        XCTAssertEqual(BackupService.referencedReceiptFileNames(document), [receiptFileName])
        let accountIds = Set(document.accounts.map(\.id))
        XCTAssertTrue(document.transactions.allSatisfy { accountIds.contains($0.accountId) },
                      "no transaction references an account missing from the backup")
    }
}
