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

    /// S-N12: staging fails on the 2nd of 3 photos → nothing changed, no staging folder left, the
    /// current photos untouched (GR-3 order).
    func testPartialStagingFailureChangesNothing() throws {
        let source = try makeContext()
        try populate(source)
        var document = try BackupService.makeDocument(context: source, now: day(10))
        let account = try XCTUnwrap(document.accounts.first)
        var receipts: [String: Data] = [:]
        for i in 0..<3 {
            let name = "photo-\(i).jpg"
            receipts[name] = Data([UInt8(i), 1, 2, 3])
            document.transactions.append(FinanceCore.Transaction(date: day(20 + i), amount: 1, type: .expense, accountId: account.id,
                                                                 receipt: ReceiptAttachment(fileName: name, createdAt: day(20))))
        }
        let folder = try writeFolder(document, receipts: receipts)
        defer { cleanUp(folder) }
        let package = try BackupService.readBackupContents(folder: folder)
        XCTAssertEqual(package.receiptCount, 3)
        let (root, current) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        let (target, mineId) = try populatedTargetWithUserTransaction()
        var copies = 0
        var failing = BackupService.ReceiptFileOperations.live
        failing.copy = { from, to in
            copies += 1
            if copies == 2 { throw CocoaError(.fileWriteOutOfSpace) }
            return try BackupService.copyStreaming(from: from, to: to).sha256
        }
        XCTAssertThrowsError(try BackupService.restore(package, context: target, receiptsDirectory: current, fileOperations: failing)) { error in
            guard case BackupService.RestoreError.nothingChanged = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(copies, 2)
        XCTAssertEqual(try target.fetch(FetchDescriptor<TransactionRecord>()).map(\.id), [mineId])
        XCTAssertEqual(children(of: root), ["Receipts"], "the staging folder with the 1st photo is gone")
        XCTAssertEqual(children(of: current), ["old.jpg"])
    }

    /// GR-19 N-1: a successful restore forgets the bank-alert log (its rows were replaced) and keeps
    /// the learned accounts; a restore that changed nothing keeps the log.
    func testRestoreForgetsTheBankAlertLogOnlyWhenItReplaced() throws {
        let defaults = UserDefaults.standard
        let savedLog = defaults.object(forKey: BankAlertService.logKey)
        let savedLearned = defaults.object(forKey: BankAlertService.learnedAccountsKey)
        defer {
            defaults.set(savedLog, forKey: BankAlertService.logKey)
            defaults.set(savedLearned, forKey: BankAlertService.learnedAccountsKey)
        }
        let log = Data(#"[{"marker":"N-1"}]"#.utf8)
        let learned = Data(#"{"x":"y"}"#.utf8)
        defaults.set(log, forKey: BankAlertService.logKey)
        defaults.set(learned, forKey: BankAlertService.learnedAccountsKey)

        let source = try makeContext()
        try populate(source)
        let folder = try writeFolder(try BackupService.makeDocument(context: source, now: day(10)), receipts: [receiptFileName: receiptBytes])
        defer { cleanUp(folder) }
        let package = try BackupService.readBackupContents(folder: folder)
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        // Nothing changed (staging fails) → the log stays.
        let (target, _) = try populatedTargetWithUserTransaction()
        var failing = BackupService.ReceiptFileOperations.live
        failing.copy = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        XCTAssertThrowsError(try BackupService.restore(package, context: target, receiptsDirectory: receipts, fileOperations: failing))
        XCTAssertEqual(defaults.data(forKey: BankAlertService.logKey), log, "nothing changed: the log is kept")
        // Replaced → the log goes, the learned accounts stay.
        try BackupService.restore(package, context: target, receiptsDirectory: receipts)
        XCTAssertNil(defaults.object(forKey: BankAlertService.logKey), "the log named rows that were replaced")
        XCTAssertEqual(defaults.data(forKey: BankAlertService.learnedAccountsKey), learned)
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

    // MARK: - Automatic backup AB1: incomplete folders (B11, AB-GR-20) and streaming (B3, AB-34)

    /// An automatic backup's folder (claim + manifest listing every file with its size and hash).
    private func writeAutomaticFolder(_ document: BackupDocument, receipts: [String: Data], name: String? = nil) throws -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupServiceTests-\(UUID().uuidString)", isDirectory: true)
        let folder = parent.appendingPathComponent(name ?? "FinanceTrackerBackup-2026-11-03-0914-a1b2", isDirectory: true)
        let receiptsDir = folder.appendingPathComponent(BackupService.receiptsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: receiptsDir, withIntermediateDirectories: true)
        var files: [AutoBackupInfo.File] = []
        func put(_ path: String, _ data: Data) throws {
            try data.write(to: folder.appendingPathComponent(path))
            files.append(.init(path: path, size: Int64(data.count), sha256: BackupService.sha256(of: data)))
        }
        try put("inprogress.json", try AutoBackupClaim(installId: "A1B2C3D4-0000-4000-8000-000000000001", runId: UUID().uuidString,
                                                       createdAt: day(10)).encoded())
        try put("backup.json", try BackupCodec.encode(document))
        for (fileName, data) in receipts { try put("receipts/\(fileName)", data) }
        try put("finance-transactions-2026-11-03.csv", Data("date\r\n".utf8))
        let info = AutoBackupInfo(installId: "A1B2C3D4-0000-4000-8000-000000000001", runId: UUID().uuidString, sequence: 1,
                                  folderName: folder.lastPathComponent, createdAt: day(10), reason: .daily, appVersion: "t",
                                  backupSchemaVersion: 5, counts: .init(receipts: receipts.count), unreadable: [], files: files)
        try info.encoded().write(to: folder.appendingPathComponent("backup-info.json"))
        return folder
    }

    private func storeBytes(_ context: ModelContext) throws -> Data {
        try BackupCodec.encode(BackupService.makeDocument(context: context, now: day(0)))
    }

    func testIncompleteAutomaticFolderIsRefused() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let (target, _) = try populatedTargetWithUserTransaction()
        let before = try storeBytes(target)

        func refused(_ label: String, _ change: (URL) throws -> URL) throws {
            let folder = try writeAutomaticFolder(document, receipts: [receiptFileName: receiptBytes])
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
            let url = try change(folder)
            XCTAssertThrowsError(try BackupService.readBackup(at: url), label) { error in
                XCTAssertEqual(error as? BackupService.ServiceError, .incomplete, label)
                XCTAssertEqual(error.localizedDescription, "This backup is incomplete (it may still be uploading).")
            }
            XCTAssertEqual(try storeBytes(target), before, "\(label): store byte-identical")
        }
        try refused("a listed file missing") { folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("finance-transactions-2026-11-03.csv"))
            return folder
        }
        try refused("a listed receipt missing") { folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("receipts/\(self.receiptFileName)"))
            return folder
        }
        try refused("a size differs (half uploaded)") { folder in
            let url = folder.appendingPathComponent("backup.json")
            let data = try Data(contentsOf: url)
            try data.prefix(data.count - 10).write(to: url)
            return folder
        }
        try refused("a run's temp folder") { folder in
            let temp = folder.deletingLastPathComponent().appendingPathComponent(".FinanceTrackerBackup-inprogress-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: folder, to: temp)
            return temp
        }
        try refused("a claim without a manifest") { folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("backup-info.json"))
            return folder
        }
        try refused("an unreadable manifest") { folder in
            try Data("{".utf8).write(to: folder.appendingPathComponent("backup-info.json"))
            return folder
        }
        // G-B1 (probe P1): a LISTED photo that can't be read (still downloading, no access) → incomplete,
        // never restored without it.
        try refused("a listed receipt unreadable") { folder in
            try FileManager.default.setAttributes([.posixPermissions: 0],
                                                  ofItemAtPath: folder.appendingPathComponent("receipts/\(self.receiptFileName)").path)
            return folder
        }
        // A newer build's manifest: its file list's sizes are still checked (G-N6).
        try refused("a newer manifest's listed file missing") { folder in
            let url = folder.appendingPathComponent("backup-info.json")
            let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
            XCTAssertTrue(text.contains("\"version\" : 2"))
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.removeItem(at: folder.appendingPathComponent("finance-transactions-2026-11-03.csv"))
            return folder
        }
        // A receipt whose bytes differ from its recorded hash (same size) is refused as damaged.
        let folder = try writeAutomaticFolder(document, receipts: [receiptFileName: receiptBytes])
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        var bytes = receiptBytes
        bytes[0] ^= 1
        try bytes.write(to: folder.appendingPathComponent("receipts/\(receiptFileName)"))
        XCTAssertThrowsError(try BackupService.readBackup(at: folder)) { error in
            XCTAssertEqual(error as? BackupService.ServiceError, .damagedReceipt(receiptFileName))
        }
        XCTAssertEqual(try storeBytes(target), before)
        // Complete → reads, and restores.
        try receiptBytes.write(to: folder.appendingPathComponent("receipts/\(receiptFileName)"))
        let package = try BackupService.readBackup(at: folder)
        XCTAssertEqual(package.receiptCount, 1)
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        try BackupService.restore(package, context: target, receiptsDirectory: receipts)
        XCTAssertEqual(try Data(contentsOf: receipts.appendingPathComponent(receiptFileName)), receiptBytes)
    }

    /// AB2 report (order of checks): an automatic backup's folder whose `backup.json` isn't there (yet)
    /// is refused as INCOMPLETE, not "not a backup folder" — the refusal itself is unchanged: nothing is
    /// read, restored or written, the store and the folder stay byte-identical. A folder with neither a
    /// manifest nor a claim is still "not a backup folder".
    func testManifestFolderWithoutBackupJSONIsRefusedAsIncomplete() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let (target, _) = try populatedTargetWithUserTransaction()
        let before = try storeBytes(target)

        func tree(_ folder: URL) -> [String: Data] {
            var out: [String: Data] = [:]
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return out }
            for case let url as URL in walker { out[url.path] = (try? Data(contentsOf: url)) ?? Data() }
            return out
        }
        func refused(_ label: String, expected: BackupService.ServiceError, _ change: (URL) throws -> Void) throws {
            let folder = try writeAutomaticFolder(document, receipts: [receiptFileName: receiptBytes])
            defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
            try FileManager.default.removeItem(at: folder.appendingPathComponent("backup.json"))
            try change(folder)
            let files = tree(folder)
            XCTAssertThrowsError(try BackupService.readBackup(at: folder), label) { error in
                XCTAssertEqual(error as? BackupService.ServiceError, expected, label)
                if expected == .incomplete {
                    XCTAssertEqual(error.localizedDescription, "This backup is incomplete (it may still be uploading).", label)
                }
            }
            XCTAssertThrowsError(try BackupService.readBackupContents(folder: folder), label)
            XCTAssertEqual(try storeBytes(target), before, "\(label): nothing restored, store byte-identical")
            XCTAssertEqual(tree(folder), files, "\(label): the folder is unchanged")
        }
        try refused("manifest and claim, no backup.json", expected: .incomplete) { _ in }
        try refused("manifest only, no backup.json", expected: .incomplete) { folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("inprogress.json"))
        }
        try refused("claim only, no backup.json", expected: .incomplete) { folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("backup-info.json"))
        }
        try refused("neither: not a backup folder", expected: .notABackupFolder) { folder in
            try FileManager.default.removeItem(at: folder.appendingPathComponent("backup-info.json"))
            try FileManager.default.removeItem(at: folder.appendingPathComponent("inprogress.json"))
        }
    }

    /// GR-19 N-3: a folder with an automatic backup's FINAL name but neither manifest nor claim is
    /// incomplete (never a manual restore with photos "missing"); the same files under a manual
    /// backup's name (or any other) restore as before.
    func testAutomaticNameWithoutManifestIsIncomplete() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let (target, _) = try populatedTargetWithUserTransaction()
        let before = try storeBytes(target)
        let folder = try writeAutomaticFolder(document, receipts: [receiptFileName: receiptBytes])
        let parent = folder.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("backup-info.json"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("inprogress.json"))
        // The receipt not there yet either: as a manual backup it would restore with the photo "missing".
        try FileManager.default.removeItem(at: folder.appendingPathComponent("receipts/\(receiptFileName)"))
        var current = folder
        for name in ["FinanceTrackerBackup-2026-11-03-0914-a1b2", "FinanceTrackerBackup-2026-11-03-0914-a1b2-2"] {
            let url = parent.appendingPathComponent(name)
            if url != current { try FileManager.default.moveItem(at: current, to: url) }
            current = url
            XCTAssertThrowsError(try BackupService.readBackup(at: url), name) { error in
                XCTAssertEqual(error as? BackupService.ServiceError, .incomplete, name)
            }
            XCTAssertEqual(try storeBytes(target), before, "\(name): store byte-identical")
        }
        // Other names (a manual backup's, a renamed copy) → read as a manual backup, as before.
        for name in ["FinanceTrackerBackup-2026-11-03", "FinanceTrackerBackup-2026-11-03 2", "FinanceTrackerBackup-2026-11-03-0914-a1b2 copy"] {
            let url = parent.appendingPathComponent(name)
            try FileManager.default.moveItem(at: current, to: url)
            current = url
            let package = try BackupService.readBackup(at: url)
            XCTAssertEqual(package.missingReceipts, [receiptFileName], name)
        }
    }

    /// GR-19 N-2: an automatic backup's `backup.json` whose bytes differ from the manifest's sha256
    /// (same size, still decodes) is refused as damaged and nothing changes; the original restores.
    func testBackupJSONHashMismatchIsRefusedAsDamaged() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let (target, _) = try populatedTargetWithUserTransaction()
        let before = try storeBytes(target)
        let folder = try writeAutomaticFolder(document, receipts: [receiptFileName: receiptBytes])
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let json = folder.appendingPathComponent("backup.json")
        let original = try Data(contentsOf: json)
        let text = try XCTUnwrap(String(data: original, encoding: .utf8))
        XCTAssertTrue(text.contains("Whole Foods"))
        let changed = Data(text.replacingOccurrences(of: "Whole Foods", with: "Whole Fools").utf8)
        XCTAssertEqual(changed.count, original.count, "same size: the size check alone passes")
        XCTAssertNoThrow(try BackupCodec.decode(changed), "and it still decodes")
        try changed.write(to: json)
        XCTAssertThrowsError(try BackupService.readBackup(at: folder)) { error in
            XCTAssertEqual(error as? BackupService.ServiceError, .damagedBackup)
            XCTAssertEqual(error.localizedDescription, "The backup could not be read: backup.json is damaged.")
        }
        XCTAssertEqual(try storeBytes(target), before, "nothing restored")
        // The original bytes → reads and restores.
        try original.write(to: json)
        let package = try BackupService.readBackup(at: folder)
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        try BackupService.restore(package, context: target, receiptsDirectory: receipts)
        XCTAssertEqual(BackupService.recordCounts(context: target).transactions, 3)
    }

    func testManualBackupWithoutInfoStillRestores() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let folder = try writeFolder(document, receipts: [receiptFileName: receiptBytes])
        defer { cleanUp(folder) }
        // Extra files a user may keep next to a manual backup are ignored, as always.
        try Data("notes".utf8).write(to: folder.appendingPathComponent("my notes.txt"))
        let package = try BackupService.readBackup(at: folder)
        XCTAssertEqual(package.receiptCount, 1)
        XCTAssertTrue(package.missingReceipts.isEmpty)
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        let target = try makeContext()
        try BackupService.restore(package, context: target, receiptsDirectory: receipts)
        XCTAssertEqual(BackupService.recordCounts(context: target).transactions, 3)
        XCTAssertEqual(children(of: receipts), [receiptFileName])
        XCTAssertEqual(try Data(contentsOf: receipts.appendingPathComponent(receiptFileName)), receiptBytes)
    }

    /// B3: the read holds no photo in memory; staging copies file to file and refuses a photo that
    /// changed since the preview (nothing changed then).
    func testStreamingRestoreStagesFileToFileAndRefusesAChangedFolder() throws {
        let source = try makeContext()
        try populate(source)
        let document = try BackupService.makeDocument(context: source, now: day(10))
        let folder = try writeFolder(document, receipts: [receiptFileName: receiptBytes])
        defer { cleanUp(folder) }
        let package = try BackupService.readBackupContents(folder: folder)
        guard case .file(let sha, let size)? = package.receiptSources[receiptFileName] else { return XCTFail("a file source") }
        XCTAssertEqual(sha, BackupService.sha256(of: receiptBytes))
        XCTAssertEqual(size, Int64(receiptBytes.count))
        // The photo changed after the preview: the restore changes nothing.
        try Data([9, 9, 9, 9, 9, 9, 9]).write(to: folder.appendingPathComponent("receipts/\(receiptFileName)"))
        let (root, receipts) = try makeReceiptsRoot(oldFile: "old.jpg", oldBytes: Data([1]))
        defer { cleanUp(root) }
        let (target, mineId) = try populatedTargetWithUserTransaction()
        XCTAssertThrowsError(try BackupService.restore(package, context: target, receiptsDirectory: receipts)) { error in
            guard case BackupService.RestoreError.nothingChanged = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try target.fetch(FetchDescriptor<TransactionRecord>()).map(\.id), [mineId])
        XCTAssertEqual(children(of: receipts), ["old.jpg"])
        XCTAssertEqual(children(of: root), ["Receipts"], "staging removed")
        // A failing copy is a failed staging too (GR-3 order unchanged).
        try receiptBytes.write(to: folder.appendingPathComponent("receipts/\(receiptFileName)"))
        var failing = BackupService.ReceiptFileOperations.live
        failing.copy = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        XCTAssertThrowsError(try BackupService.restore(package, context: target, receiptsDirectory: receipts, fileOperations: failing))
        XCTAssertEqual(try target.fetch(FetchDescriptor<TransactionRecord>()).map(\.id), [mineId])
        XCTAssertEqual(children(of: receipts), ["old.jpg"])
    }
}
