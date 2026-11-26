import Foundation
import SwiftData
import FinanceCore

/// Builds, reads and restores full backups, and erases all data. Views only present results.
///
/// Backup layout (docs/ARCHITECTURE.md "Import / export / backup"):
///
///     FinanceTrackerBackup-yyyy-MM-dd/
///         backup.json          FinanceCore `BackupCodec` format (schemaVersion, records, settings)
///         receipts/<fileName>  one file per receipt referenced by a transaction
///
/// Restore is replace-all and is validated BEFORE anything is deleted: `readBackup(at:)` decodes and
/// checks the whole folder first, so a damaged or future-version backup never touches current data.
/// `restore` then stages the receipt files before replacing records, and swaps directories last
/// (see its docs). Backups exclude sample data (see `makeDocument`).
///
/// Not actor-isolated: `BackupFolderDocument` (a nonisolated `FileDocument`) reads `receiptsFolderName`,
/// and view helper methods call in synchronously. Call with the main context from the main thread.
enum BackupService {
    static let receiptsFolderName = "receipts"

    /// Keys used in `BackupDocument.settings`.
    enum SettingsKey {
        static let currencyCode = "currencyCode"
        static let appLockEnabled = "appLockEnabled"
        static let partnerName = "partnerName"
    }

    enum ServiceError: LocalizedError {
        case notABackupFolder
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .notABackupFolder:
                return "That folder is not a My Private Tally backup. Choose a folder named "
                    + "\"FinanceTrackerBackup-…\" that contains backup.json."
            case let .unreadable(detail):
                return "The backup could not be read: \(detail)"
            }
        }
    }

    /// A fully decoded backup, ready to restore.
    struct BackupPackage {
        var document: BackupDocument
        /// fileName -> contents, for receipts present in the folder's `receipts/` directory.
        var receipts: [String: Data]
        /// Receipt file names referenced by transactions but missing from the folder.
        var missingReceipts: [String]
    }

    // MARK: - Folder naming

    static func dayStamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func backupFolderName(_ date: Date = Date()) -> String {
        "FinanceTrackerBackup-\(dayStamp(date))"
    }

    // MARK: - Build

    /// The user's data as a `BackupDocument`. Sample data ("Explore with sample data") is NOT user
    /// data and is left out, using the same scope as `SampleDataService.clear`:
    /// - records flagged `isSample`, and transactions created later from a sample recurring rule;
    /// - a sample account is still included (as a normal account) when a kept transaction or rule
    ///   uses it, so the backup never references an account it does not contain.
    /// Receipts referenced only by excluded transactions are therefore excluded too.
    static func makeDocument(context: ModelContext, now: Date = Date()) throws -> BackupDocument {
        let allAccounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        let allTransactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let allRules = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
        let budgets = try context.fetch(FetchDescriptor<BudgetRecord>()).filter { !$0.isSample }
        let valuations = try context.fetch(FetchDescriptor<ValuationRecord>()).filter { !$0.isSample }
        // Orphan holdings (their value is gone) are the user's data too: kept and backed up (P2-GR-12).
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>()).filter { !$0.isSample }
        let settings = AppSettingsRecord.fetchOrCreate(in: context)

        let sampleRuleIds = Set(allRules.filter(\.isSample).map(\.id))
        let rules = allRules.filter { !$0.isSample }
        let transactions = allTransactions.filter { record in
            if record.isSample { return false }
            if let ruleId = record.recurringRuleId, sampleRuleIds.contains(ruleId) { return false }
            return true
        }
        var accountsInUse = Set<UUID>()
        for record in transactions {
            accountsInUse.insert(record.accountId)
            if let to = record.toAccountId { accountsInUse.insert(to) }
        }
        for record in rules {
            accountsInUse.insert(record.accountId)
            if let to = record.toAccountId { accountsInUse.insert(to) }
        }
        // A user's value on a sample account keeps that account (PORT-GR-8).
        for record in valuations { accountsInUse.insert(record.accountId) }
        // …and so does a user's import onto it (P2-GR-13).
        for record in holdings { accountsInUse.insert(record.accountId) }
        let accounts = allAccounts.filter { !$0.isSample || accountsInUse.contains($0.id) }

        return BackupDocument(
            exportedAt: now,
            accounts: accounts.map { $0.toDomain() },
            categories: categories.map { $0.toDomain() },
            transactions: transactions.map { $0.toDomain() },
            // A rule whose stored frequency is unreadable is a corrupt row; it cannot be represented.
            recurringRules: rules.compactMap { $0.toDomain() },
            budgets: budgets.map { $0.toDomain() },
            valuations: valuations.map { $0.toDomain() },
            holdings: holdings.map { $0.toDomain() },
            settings: [
                SettingsKey.currencyCode: settings.currencyCode,
                SettingsKey.appLockEnabled: settings.appLockEnabled ? "true" : "false",
                SettingsKey.partnerName: settings.partnerName,
            ]
        )
    }

    /// The bytes that make up a backup folder. Receipts that are referenced but missing on disk are
    /// silently left out (the transaction still restores, just without its image).
    static func makeBackupContents(context: ModelContext, now: Date = Date()) throws -> BackupFolderDocument {
        let document = try makeDocument(context: context, now: now)
        let json = try BackupCodec.encode(document)
        var receipts: [String: Data] = [:]
        for fileName in referencedReceiptFileNames(document) where isSafeFileName(fileName) {
            if let data = try? Data(contentsOf: ReceiptStore.url(for: fileName)) {
                receipts[fileName] = data
            }
        }
        return BackupFolderDocument(backupJSON: json, receipts: receipts)
    }

    static func referencedReceiptFileNames(_ document: BackupDocument) -> [String] {
        var seen = Set<String>()
        return document.transactions.compactMap { $0.receipt?.fileName }.filter { seen.insert($0).inserted }
    }

    /// Receipt names are generated by the app; refuse anything that could escape the receipts folder.
    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }

    // MARK: - Read

    /// Reads and validates a backup folder picked with `fileImporter`. Handles security-scoped access
    /// and coordinates the read so a not-yet-downloaded iCloud Drive folder is materialised first.
    static func readBackup(at folderURL: URL) throws -> BackupPackage {
        let didAccess = folderURL.startAccessingSecurityScopedResource()
        defer { if didAccess { folderURL.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var result: Result<BackupPackage, Error> = .failure(ServiceError.unreadable("no data"))
        NSFileCoordinator().coordinate(readingItemAt: folderURL, options: [], error: &coordinatorError) { url in
            result = Result { try readBackupContents(folder: url) }
        }
        if let coordinatorError { throw ServiceError.unreadable(coordinatorError.localizedDescription) }
        return try result.get()
    }

    /// Reads an already-accessible folder (no security scope / coordination). Also used by tests.
    static func readBackupContents(folder: URL) throws -> BackupPackage {
        let jsonURL = folder.appendingPathComponent(BackupCodec.fileName)
        guard FileManager.default.fileExists(atPath: jsonURL.path) else { throw ServiceError.notABackupFolder }
        let data: Data
        do {
            data = try Data(contentsOf: jsonURL)
        } catch {
            throw ServiceError.unreadable(error.localizedDescription)
        }
        // BackupCodec throws BackupError with user-facing text, including the future-version case.
        let document = try BackupCodec.decode(data)

        let receiptsDir = folder.appendingPathComponent(receiptsFolderName, isDirectory: true)
        var receipts: [String: Data] = [:]
        var missing: [String] = []
        for fileName in referencedReceiptFileNames(document) {
            guard isSafeFileName(fileName),
                  let contents = try? Data(contentsOf: receiptsDir.appendingPathComponent(fileName))
            else {
                missing.append(fileName)
                continue
            }
            receipts[fileName] = contents
        }
        return BackupPackage(document: document, receipts: receipts, missingReceipts: missing)
    }

    // MARK: - Restore (replace all)

    /// Restore failures. Every message states exactly what state the data is in afterwards.
    enum RestoreError: LocalizedError {
        /// Nothing was changed: records, settings and receipt photos are exactly as before.
        case nothingChanged(String)
        /// The records and settings WERE replaced by the backup, but its receipt photos could not
        /// be put in place, so restored transactions show no photo.
        case receiptsNotRestored(String)

        /// True when some data was already replaced.
        var isPartial: Bool {
            if case .receiptsNotRestored = self { return true }
            return false
        }

        var errorDescription: String? {
            switch self {
            case let .nothingChanged(detail):
                return "Nothing was changed; your current data is as it was. \(detail)"
            case let .receiptsNotRestored(detail):
                return "Your transactions, accounts and other data were replaced with the backup, but its "
                    + "receipt photos couldn't be put in place, so those transactions show no photo. "
                    + "Restore the same backup again to retry. \(detail)"
            }
        }
    }

    /// File operations used for the receipts swap. Injectable so tests can make a step fail.
    struct ReceiptFileOperations {
        var write: (Data, URL) throws -> Void
        var move: (URL, URL) throws -> Void

        static let live = ReceiptFileOperations(
            write: { data, url in try data.write(to: url, options: [.atomic, .completeFileProtection]) },
            move: { source, destination in try FileManager.default.moveItem(at: source, to: destination) }
        )
    }

    /// Replace-all restore, ordered so a failure never leaves a half-replaced store:
    /// 1. validate: build every record (a rule with an unreadable frequency throws here);
    /// 2. stage: write the backup's receipt files into a staging directory next to `Receipts`;
    /// 3. replace records + settings and save once (rolled back on failure);
    /// 4. swap directories: `Receipts` -> aside, staging -> `Receipts`, delete the old one
    ///    (on failure the old directory is moved back).
    /// A failure in 1-3 throws `RestoreError.nothingChanged`; only a failure in 4 can throw
    /// `.receiptsNotRestored`. `financeDataReplaced` is posted whenever step 3 succeeded.
    static func restore(
        _ package: BackupPackage,
        context: ModelContext,
        receiptsDirectory: URL = ReceiptStore.directoryURL,
        fileOperations: ReceiptFileOperations = .live
    ) throws {
        let document = package.document
        let fileManager = FileManager.default
        // The last import's undo refers to records this replaces: it goes first (IMP-GR-16).
        ImportService.clearUndo()

        // 1. Validate / build everything before touching the store.
        let ruleRecords: [RecurringRuleRecord]
        do {
            ruleRecords = try document.recurringRules.map { try RecurringRuleRecord($0) }
        } catch {
            throw RestoreError.nothingChanged("The backup contains a recurring rule this app can't read. "
                                              + error.localizedDescription)
        }

        // 2. Stage receipts.
        let parent = receiptsDirectory.deletingLastPathComponent()
        let staging = parent.appendingPathComponent("Receipts-restore-\(UUID().uuidString)", isDirectory: true)
        let removeStaging: () -> Void = { _ = try? fileManager.removeItem(at: staging) }
        var stagedNames = Set<String>()
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true,
                                            attributes: [.protectionKey: FileProtectionType.complete])
            for (fileName, data) in package.receipts where isSafeFileName(fileName) {
                try fileOperations.write(data, staging.appendingPathComponent(fileName, isDirectory: false))
                stagedNames.insert(fileName)
            }
        } catch {
            removeStaging()
            throw RestoreError.nothingChanged("The receipt photos couldn't be prepared. "
                                              + error.localizedDescription)
        }

        // 3. Replace records and settings, one save.
        let settings = AppSettingsRecord(currencyCode: document.settings[SettingsKey.currencyCode]
                                         ?? Money.defaultCurrencyCode)
        do {
            try deleteAllRecords(context: context)
            for account in document.accounts { context.insert(AccountRecord(account)) }
            for category in document.categories { context.insert(CategoryRecord(category)) }
            for transaction in document.transactions {
                var restored = transaction
                // Drop a receipt reference whose file is not in the backup, so the UI shows no broken image.
                // (On the value, before the record exists: the record keeps the backup's `updatedAt`.)
                if let name = transaction.receipt?.fileName, !stagedNames.contains(name) {
                    restored.receipt = nil
                }
                context.insert(TransactionRecord(restored))
            }
            for record in ruleRecords { context.insert(record) }
            for budget in document.budgets { context.insert(BudgetRecord(budget)) }
            for valuation in document.valuations { context.insert(ValuationRecord(valuation)) }
            for holding in document.holdings { context.insert(HoldingRecord(holding)) }

            // A restored store is never re-seeded (DefaultDataSeeder contract).
            settings.hasSeededDefaults = true
            // Only re-enable the lock if this device can actually authenticate; otherwise the user
            // would be locked out of their own data.
            settings.appLockEnabled = document.settings[SettingsKey.appLockEnabled] == "true" && AppLock.isAvailable
            settings.lastUsedAccountId = document.accounts.first(where: { !$0.isArchived })?.id
            settings.partnerName = document.settings[SettingsKey.partnerName] ?? ""
            context.insert(settings)

            try context.save()
        } catch {
            context.rollback()
            removeStaging()
            throw RestoreError.nothingChanged(error.localizedDescription)
        }

        // Records are replaced from here on: always tell screens holding references.
        defer { NotificationCenter.default.post(name: .financeDataReplaced, object: nil) }
        Money.setPreferredCurrencyCode(settings.currencyCode)

        // 4. Swap the staged receipts in.
        let previous = parent.appendingPathComponent("Receipts-previous-\(UUID().uuidString)", isDirectory: true)
        var movedAside = false
        do {
            if fileManager.fileExists(atPath: receiptsDirectory.path) {
                try fileOperations.move(receiptsDirectory, previous)
                movedAside = true
            }
            try fileOperations.move(staging, receiptsDirectory)
        } catch {
            if movedAside, !fileManager.fileExists(atPath: receiptsDirectory.path) {
                try? fileOperations.move(previous, receiptsDirectory)
            }
            removeStaging()
            throw RestoreError.receiptsNotRestored(error.localizedDescription)
        }
        if movedAside { try? fileManager.removeItem(at: previous) }
    }

    // MARK: - Erase

    /// Deletes all records and receipt files, then re-runs default seeding (fresh-install state).
    static func eraseAllData(context: ModelContext) throws {
        ImportService.clearUndo()   // before anything changes (IMP-GR-16)
        try deleteAllRecords(context: context)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        // Records are gone from here on: always tell screens holding references, even if a later step throws.
        defer { NotificationCenter.default.post(name: .financeDataReplaced, object: nil) }
        Money.setPreferredCurrencyCode(nil)
        DefaultDataSeeder.seedIfNeeded(in: context)
        try replaceReceipts(with: [:])
    }

    // MARK: - Helpers

    /// Deletes every row of every type in `PersistenceController.modelTypes` (so a model added later is
    /// covered automatically). Does not save. Fetch-and-delete rather than `delete(model:)` so the
    /// main context and any `@Query` see the deletions immediately.
    static func deleteAllRecords(context: ModelContext) throws {
        for modelType in PersistenceController.modelTypes {
            try deleteAll(modelType, context: context)
        }
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, context: ModelContext) throws {
        for record in try context.fetch(FetchDescriptor<T>()) {
            context.delete(record)
        }
    }

    /// Empties `ReceiptStore.directoryURL` and writes `receipts` into it.
    static func replaceReceipts(with receipts: [String: Data]) throws {
        let fileManager = FileManager.default
        let directory = ReceiptStore.directoryURL
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in existing {
            try? fileManager.removeItem(at: url)
        }
        for (fileName, data) in receipts where isSafeFileName(fileName) {
            try data.write(to: ReceiptStore.url(for: fileName), options: [.atomic, .completeFileProtection])
        }
    }

    static func recordCounts(context: ModelContext) -> RecordCounts {
        RecordCounts(
            accounts: (try? context.fetchCount(FetchDescriptor<AccountRecord>())) ?? 0,
            categories: (try? context.fetchCount(FetchDescriptor<CategoryRecord>())) ?? 0,
            transactions: (try? context.fetchCount(FetchDescriptor<TransactionRecord>())) ?? 0,
            recurringRules: (try? context.fetchCount(FetchDescriptor<RecurringRuleRecord>())) ?? 0,
            budgets: (try? context.fetchCount(FetchDescriptor<BudgetRecord>())) ?? 0,
            valuations: (try? context.fetchCount(FetchDescriptor<ValuationRecord>())) ?? 0,
            holdings: (try? context.fetchCount(FetchDescriptor<HoldingRecord>())) ?? 0
        )
    }

    struct RecordCounts: Equatable {
        var accounts = 0
        var categories = 0
        var transactions = 0
        var recurringRules = 0
        var budgets = 0
        var valuations = 0
        var holdings = 0
    }
}

extension Notification.Name {
    /// Posted after restore / erase replaced every record. Screens that hold a record reference
    /// (detail views pushed in other tabs) must be torn down, or they would read a deleted model.
    static let financeDataReplaced = Notification.Name("FinanceTrackerDataReplaced")
}
