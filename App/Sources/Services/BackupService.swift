import Foundation
import SwiftData
import CryptoKit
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
/// Streaming (automatic backup AB1, B3 / AB-34): the read checks receipt files by metadata and a
/// streaming SHA-256 without holding their contents, and staging copies them file to file, so a
/// store with thousands of photos restores in bounded memory. A folder an automatic backup wrote is
/// refused while it is incomplete (B11, `checkComplete`). Automatic backups (`AutoBackupService`)
/// write their files through `createNewFile` / `copyStreaming` below (never over an existing file).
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

    enum ServiceError: LocalizedError, Equatable {
        case notABackupFolder
        case unreadable(String)
        /// An automatic backup folder that isn't complete yet (B11): a listed file is missing or has
        /// another size, it is a run's temp folder, or it has a claim but no manifest.
        case incomplete
        /// A receipt photo's bytes differ from the hash its automatic backup recorded.
        case damagedReceipt(String)
        /// `backup.json`'s bytes differ from the hash its automatic backup recorded (GR-19 N-2).
        case damagedBackup

        var errorDescription: String? {
            switch self {
            case .notABackupFolder:
                return "That folder is not a My Private Tally backup. Choose a folder named "
                    + "\"FinanceTrackerBackup-…\" that contains backup.json."
            case let .unreadable(detail):
                return "The backup could not be read: \(detail)"
            case .incomplete:
                return "This backup is incomplete (it may still be uploading)."
            case let .damagedReceipt(name):
                return "The backup could not be read: the receipt photo \(name) is damaged."
            case .damagedBackup:
                return "The backup could not be read: backup.json is damaged."
            }
        }
    }

    /// Where a receipt photo to restore comes from: bytes in memory (tests, small callers) or a file
    /// in the backup folder's `receipts/`, checked by its streaming hash and copied file to file (B3).
    enum ReceiptSource: Equatable {
        case data(Data)
        case file(sha256: String, size: Int64)
    }

    /// A fully decoded backup, ready to restore.
    struct BackupPackage {
        var document: BackupDocument
        /// fileName -> source, for receipts present in the folder's `receipts/` directory.
        var receiptSources: [String: ReceiptSource]
        /// Receipt file names referenced by transactions but missing from the folder.
        var missingReceipts: [String]
        /// The backup folder (as picked) the `.file` sources are in: read again when staging.
        var folder: URL?
        /// The folder came from the picker: staging starts its security scope again.
        var folderIsSecurityScoped = false

        init(document: BackupDocument, receipts: [String: Data], missingReceipts: [String]) {
            self.document = document
            receiptSources = receipts.mapValues { .data($0) }
            self.missingReceipts = missingReceipts
        }

        init(document: BackupDocument, receiptSources: [String: ReceiptSource], missingReceipts: [String],
             folder: URL?, folderIsSecurityScoped: Bool) {
            self.document = document
            self.receiptSources = receiptSources
            self.missingReceipts = missingReceipts
            self.folder = folder
            self.folderIsSecurityScoped = folderIsSecurityScoped
        }

        var receiptCount: Int { receiptSources.count }

        /// fileName -> contents. Reads every file into memory: for tests only — app code uses
        /// `receiptSources` / `receiptCount` (verify.sh fails on `package.receipts` in App/Sources).
        var receipts: [String: Data] {
            var out: [String: Data] = [:]
            for (name, source) in receiptSources {
                switch source {
                case let .data(data): out[name] = data
                case .file:
                    if let folder, let data = try? Data(contentsOf: folder.appendingPathComponent(receiptsFolderName)
                        .appendingPathComponent(name)) { out[name] = data }
                }
            }
            return out
        }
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
    /// Insert-free (AB-GR-1, N1): a store without a settings row is read as the defaults a new row
    /// would have, and no row is created — the build only reads, from any context (the automatic
    /// backup's background context too).
    static func makeDocument(context: ModelContext, now: Date = Date()) throws -> BackupDocument {
        let allAccounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        let allTransactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let allRules = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
        let budgets = try context.fetch(FetchDescriptor<BudgetRecord>()).filter { !$0.isSample }
        let valuations = try context.fetch(FetchDescriptor<ValuationRecord>()).filter { !$0.isSample }
        // Orphan holdings (their value is gone) are the user's data too: kept and backed up (P2-GR-12).
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>()).filter { !$0.isSample }
        var settingsDescriptor = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        settingsDescriptor.fetchLimit = 1
        let settingsRow = try context.fetch(settingsDescriptor).first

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
                // No row: the values `AppSettingsRecord()` starts with.
                SettingsKey.currencyCode: settingsRow?.currencyCode ?? Money.defaultCurrencyCode,
                SettingsKey.appLockEnabled: (settingsRow?.appLockEnabled ?? false) ? "true" : "false",
                SettingsKey.partnerName: settingsRow?.partnerName ?? "",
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

    /// `finance-transactions-yyyy-MM-dd.csv` with the backup's scope (AB-8, D-15): the manual export
    /// and every automatic backup write exactly this — sample transactions left out, by date.
    static func transactionsCSV(_ document: BackupDocument, calendar: Calendar) -> String {
        let transactions = document.transactions.enumerated().sorted { a, b in
            a.element.date != b.element.date ? a.element.date < b.element.date : a.offset < b.offset
        }.map(\.element)
        return TransactionCSV.export(transactions: transactions, accounts: document.accounts,
                                     categories: document.categories, calendar: calendar)
    }

    static func transactionsFileName(_ date: Date = Date()) -> String { "finance-transactions-\(dayStamp(date)).csv" }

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
        // A run's temp folder is never a backup (B11).
        if folderURL.lastPathComponent.hasPrefix(AutoBackupNames.tempPrefix) { throw ServiceError.incomplete }
        let didAccess = folderURL.startAccessingSecurityScopedResource()
        defer { if didAccess { folderURL.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var result: Result<BackupPackage, Error> = .failure(ServiceError.unreadable("no data"))
        NSFileCoordinator().coordinate(readingItemAt: folderURL, options: [], error: &coordinatorError) { url in
            result = Result { try readBackupContents(folder: url) }
        }
        if let coordinatorError { throw ServiceError.unreadable(coordinatorError.localizedDescription) }
        var package = try result.get()
        // Staging reads the photos again from the folder as picked, inside its security scope.
        package.folder = folderURL
        package.folderIsSecurityScoped = true
        return package
    }

    /// B11: a folder an automatic backup wrote restores only when complete — with `backup-info.json`
    /// every listed file exists with the listed size; a claim (`inprogress.json`) without a manifest
    /// is a run that never finished, and so is an automatic FINAL name
    /// (`FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>`) without one (GR-19 N-3). A manifest that can't be read is treated as incomplete (it may
    /// still be downloading). A newer version's manifest is read for its file list only (sizes are
    /// checked the same; `backup.json`'s own version check decides the rest). Folders without either
    /// file (manual backups) restore as before.
    static func checkComplete(_ folder: URL) throws {
        let fileManager = FileManager.default
        let infoURL = folder.appendingPathComponent(AutoBackupNames.infoFileName)
        if fileManager.fileExists(atPath: infoURL.path) {
            guard let data = try? Data(contentsOf: infoURL) else { throw ServiceError.incomplete }
            guard let files = AutoBackupInfo.listing(data) else { throw ServiceError.incomplete }
            do {
                for file in files {
                    let parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                    guard !parts.isEmpty, parts.allSatisfy(isSafeFileName) else { throw ServiceError.incomplete }
                    let url = parts.reduce(folder) { $0.appendingPathComponent($1) }
                    guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                          attributes[.type] as? FileAttributeType == .typeRegular,
                          (attributes[.size] as? NSNumber)?.int64Value == file.size
                    else { throw ServiceError.incomplete }
                }
            }
        } else if fileManager.fileExists(atPath: folder.appendingPathComponent(AutoBackupNames.claimFileName).path)
                    || AutoBackupNames.isFinalName(folder.lastPathComponent) {
            // GR-19 N-3: an automatic backup's FINAL name without its manifest is not a manual backup
            // (its photos would only be "missing"): the manifest hasn't arrived, or was removed.
            throw ServiceError.incomplete
        }
    }

    /// Reads an already-accessible folder (no security scope / coordination). Also used by tests.
    static func readBackupContents(folder: URL, checkContinue: (() throws -> Void)? = nil) throws -> BackupPackage {
        let jsonURL = folder.appendingPathComponent(BackupCodec.fileName)
        guard FileManager.default.fileExists(atPath: jsonURL.path) else {
            // B11: an automatic backup's folder (manifest or claim) without its backup.json isn't
            // complete here yet (still downloading / uploading) — the same refusal, the right words.
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: folder.appendingPathComponent(AutoBackupNames.infoFileName).path)
                || fileManager.fileExists(atPath: folder.appendingPathComponent(AutoBackupNames.claimFileName).path) {
                throw ServiceError.incomplete
            }
            throw ServiceError.notABackupFolder
        }
        try checkComplete(folder)
        let data: Data
        do {
            data = try Data(contentsOf: jsonURL)
        } catch {
            throw ServiceError.unreadable(error.localizedDescription)
        }
        // The hashes an automatic backup recorded (none in a manual backup).
        var recorded: [String: String] = [:]
        if let infoData = try? Data(contentsOf: folder.appendingPathComponent(AutoBackupNames.infoFileName)),
           let files = AutoBackupInfo.listing(infoData) {
            for file in files { recorded[file.path] = file.sha256 }
        }
        // GR-19 N-2: the bytes of backup.json are the ones the automatic backup verified — a
        // same-size change (bit rot, an edit) is refused as damaged, nothing changed.
        if let expected = recorded[BackupCodec.fileName], !expected.isEmpty, sha256(of: data) != expected {
            throw ServiceError.damagedBackup
        }
        // BackupCodec throws BackupError with user-facing text, including the future-version case.
        let document = try BackupCodec.decode(data)

        let receiptsDir = folder.appendingPathComponent(receiptsFolderName, isDirectory: true)
        var sources: [String: ReceiptSource] = [:]
        var missing: [String] = []
        for fileName in referencedReceiptFileNames(document) {
            try checkContinue?()
            let listed = recorded["\(receiptsFolderName)/\(fileName)"]
            // Streamed: read once to prove it is readable and to hash it, never held in memory (B3).
            guard isSafeFileName(fileName),
                  let (sha, size) = try? sha256(of: receiptsDir.appendingPathComponent(fileName))
            else {
                // A photo the automatic backup listed but that can't be read now: the folder isn't
                // complete here yet (still downloading) — never restored without it (B11). A manual
                // backup's (or an unlisted) photo is "missing" as before.
                if listed != nil { throw ServiceError.incomplete }
                missing.append(fileName)
                continue
            }
            if let expected = listed, !expected.isEmpty, expected != sha {
                throw ServiceError.damagedReceipt(fileName)
            }
            sources[fileName] = .file(sha256: sha, size: size)
        }
        return BackupPackage(document: document, receiptSources: sources, missingReceipts: missing,
                             folder: folder, folderIsSecurityScoped: false)
    }

    // MARK: - Streaming files (B3)

    /// Read size for streaming: never more than this of a file is in memory at once.
    static let streamChunkBytes = 1 << 20

    /// SHA-256 (lower-case hex) and size of a file, read in chunks.
    static func sha256(of url: URL) throws -> (String, Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while true {
            let chunk: Data = try autoreleasepool { try handle.read(upToCount: streamChunkBytes) ?? Data() }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (hex(hasher.finalize()), size)
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(of data: Data) -> String { hex(SHA256.hash(data: data)) }

    /// Creates a NEW file (fails if anything exists at `url`: never overwrites) and returns a handle
    /// to write it. `protection` is set before any byte is written.
    static func createNewFile(at url: URL, protection: FileProtectionType? = nil) throws -> FileHandle {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        if let protection {
            try? FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
        }
        return handle
    }

    /// Writes `data` into a NEW file (never over an existing one) and flushes it to disk.
    static func writeNew(_ data: Data, to url: URL, protection: FileProtectionType? = nil) throws {
        let handle = try createNewFile(at: url, protection: protection)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    /// A failure on the WRITE side of `copyStreaming` (the destination full, a provider error): the
    /// source is fine — never a reason to call a photo unreadable (S-N3).
    struct WriteFailure: Error { let underlying: Error }

    /// Copies `source` into a NEW file at `destination` one chunk at a time, hashing the SOURCE bytes
    /// as they are read (B3: the manifest's hash is of what was read, so a fault on the write path is
    /// caught when the copy is read back). `transform` exists for tests only (a fault on the write
    /// path); production passes nil. Returns the source bytes' SHA-256 and size.
    @discardableResult
    static func copyStreaming(from source: URL, to destination: URL, protection: FileProtectionType? = nil,
                              transform: ((Data) -> Data)? = nil) throws -> (sha256: String, size: Int64) {
        // The source is opened and its first chunk read before anything is created.
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var chunk: Data = try autoreleasepool { try input.read(upToCount: streamChunkBytes) ?? Data() }
        let output: FileHandle
        do { output = try createNewFile(at: destination, protection: protection) } catch { throw WriteFailure(underlying: error) }
        defer { try? output.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
            let bytes = transform?(chunk) ?? chunk
            do { try output.write(contentsOf: bytes) } catch { throw WriteFailure(underlying: error) }
            chunk = try autoreleasepool { try input.read(upToCount: streamChunkBytes) ?? Data() }
        }
        do { try output.synchronize() } catch { throw WriteFailure(underlying: error) }
        return (hex(hasher.finalize()), size)
    }

    /// A read refused for lack of permission — on a device, a complete-protection file while it is
    /// locked (D-8: interrupted, never "unreadable").
    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError { return true }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EPERM) || ns.code == Int(EACCES) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionError(underlying) }
        return false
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
        /// File to file (streaming, B3); returns the SHA-256 of the bytes read.
        var copy: (URL, URL) throws -> String = { source, destination in
            try BackupService.copyStreaming(from: source, to: destination, protection: .complete).sha256
        }

        static let live = ReceiptFileOperations(
            write: { data, url in try data.write(to: url, options: [.atomic, .completeFileProtection]) },
            move: { source, destination in try FileManager.default.moveItem(at: source, to: destination) }
        )
    }

    /// Replace-all restore, ordered so a failure never leaves a half-replaced store:
    /// 1. validate: build every record (a rule with an unreadable frequency throws here);
    /// 2. stage: write the backup's receipt files into a staging directory next to `Receipts` (file to
    ///    file from the backup folder, each checked against the hash the read took — a folder that
    ///    changed since the preview changes nothing);
    /// 3. replace records + settings and save once (rolled back on failure);
    /// 4. swap directories: `Receipts` -> aside, staging -> `Receipts`, delete the old one
    ///    (on failure the old directory is moved back).
    /// A failure in 1-3 throws `RestoreError.nothingChanged`; only a failure in 4 can throw
    /// `.receiptsNotRestored`. `financeDataReplaced` is posted whenever step 3 succeeded.
    static func restore(
        _ package: BackupPackage,
        context: ModelContext,
        receiptsDirectory: URL = ReceiptStore.directoryURL,
        fileOperations: ReceiptFileOperations = .live,
        hold: DataOperationGate.Hold? = nil
    ) throws {
        let document = package.document
        let fileManager = FileManager.default
        // A data operation: a running automatic backup is cancelled, none starts (AB-16). `hold` = the
        // gate the caller already holds (it wrote the before-restore backup under it, AB2 N7): kept held.
        let ownHold = hold == nil ? DataOperationGate.shared.begin() : nil
        defer { ownHold?.end() }
        // The last import's undo refers to records this replaces: it goes first (IMP-GR-16).
        ImportService.clearUndo()
        BudgetImportService.clearUndo()
        BudgetSuggestionService.clearUndo()   // BUDSUG1: the same rule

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
            try withFolderAccess(package) { folder in
                for (fileName, source) in package.receiptSources where isSafeFileName(fileName) {
                    let target = staging.appendingPathComponent(fileName, isDirectory: false)
                    switch source {
                    case let .data(data):
                        try fileOperations.write(data, target)
                    case let .file(expected, _):
                        guard let folder else { throw ServiceError.unreadable("the backup folder is gone") }
                        let file = folder.appendingPathComponent(receiptsFolderName, isDirectory: true)
                            .appendingPathComponent(fileName, isDirectory: false)
                        guard try fileOperations.copy(file, target) == expected else {
                            throw ServiceError.unreadable("the backup changed since it was read (\(fileName))")
                        }
                    }
                    stagedNames.insert(fileName)
                }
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
        // GR-19 N-1: the bank-alert log names rows of the replaced store; kept, a re-sent alert would
        // say "Already added" for a row the restored data doesn't have (Erase forgets it too). Only the
        // log: the learned accounts stay (a choice, not a claim about the data).
        UserDefaults.standard.removeObject(forKey: BankAlertService.logKey)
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

    /// Runs `body` with the package's folder readable: its security scope started again (a picked
    /// folder) and the read coordinated (an iCloud Drive folder stays materialised). No folder (only
    /// in-memory sources) → `body(nil)`.
    private static func withFolderAccess(_ package: BackupPackage, _ body: (URL?) throws -> Void) throws {
        guard let folder = package.folder,
              package.receiptSources.values.contains(where: { if case .file = $0 { return true }; return false })
        else { return try body(nil) }
        let didAccess = package.folderIsSecurityScoped && folder.startAccessingSecurityScopedResource()
        defer { if didAccess { folder.stopAccessingSecurityScopedResource() } }
        var coordinatorError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &coordinatorError) { url in
            result = Result { try body(url) }
        }
        if let coordinatorError { throw ServiceError.unreadable(coordinatorError.localizedDescription) }
        try result.get()
    }

    // MARK: - Erase

    /// Deletes all records and receipt files, then re-runs default seeding (fresh-install state).
    static func eraseAllData(context: ModelContext, hold: DataOperationGate.Hold? = nil) throws {
        // A data operation: a running automatic backup is cancelled, none starts (AB-16). `hold` as in
        // `restore` (the before-erase backup's gate, AB2 N7).
        let ownHold = hold == nil ? DataOperationGate.shared.begin() : nil
        defer { ownHold?.end() }
        ImportService.clearUndo()   // before anything changes (IMP-GR-16)
        BudgetImportService.clearUndo()
        BudgetSuggestionService.clearUndo()   // BUDSUG1: the same rule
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
