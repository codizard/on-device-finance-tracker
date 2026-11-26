import Foundation
import SwiftData
import FinanceCore

/// "Import a file…" (docs/requirements/IMPORT.md, iterations I1a + I1b). Reading, detection, parsing and
/// planning are FinanceCore (`ImportReader`, `ImportDetector`, `ImportParser`, `ImportPlan`,
/// `ImportUndoPlan`) and run off the main actor; this type reads the picked file once, takes a
/// snapshot of the store, and is the ONLY writer of an import and of its undo:
/// - `apply`: checks the store didn't change since the preview (IMP-GR-12), clears the last undo
///   record, inserts exactly the plan's accounts, categories and transactions (one unique
///   `createdAt`) plus the opening balances the user kept on (IMP-15) — ONE save, rolled back on
///   failure (IMP-GR-2, -3) — and only then writes the new undo record (IMP-GR-16);
/// - `undo`: removes exactly what `ImportUndoPlan` allows (IMP-30 a–e, IMP-GR-5) in ONE save.
/// Positions and values files go on to their own previews unchanged (IMP-37). One import may be
/// several files (IMP-45: one plan, one save, one undo) and a Monarch balances file picked with
/// transactions gives the starting balances of the accounts the import creates (IMP-38). A copy iOS
/// put in `Documents/Inbox` ("Open in", AirDrop, Mail) is deleted right after it is read
/// (`ImportInbox`, IMP-3 / IMP-GR-8).
///
/// Not actor-isolated (same as the other services): call `apply` / `undo` with the context you own.
enum ImportService {
    // MARK: - Pinned UserDefaults keys (IMP-GR-7, GR-9)

    /// The last import (JSON `ImportUndoRecord`). A device convenience: not in backups.
    static let undoKey = "importUndo"
    /// Source key → account id (I2, "Which account?"). Not written in I1a; Undo prunes it (IMP-30e).
    static let accountMapKey = "importAccountMap"
    /// Header signature → remembered column mapping (I2). Not written in I1a.
    static let layoutsKey = "importLayouts"

    /// Where the undo record lives. Tests point it at their own suite.
    static var defaults: UserDefaults = .standard

    static var calendar: Calendar { DashboardSnapshot.calendar }

    // MARK: - Errors (§6.3 wording)

    enum Failure: LocalizedError, Equatable {
        case stale
        case nothingToImport
        case unreadableFile
        case saveFailed(String)
        case undoRefused
        case nothingToUndo

        var errorDescription: String? {
            switch self {
            case .stale: return "Your data changed while the preview was open. Open the file again."
            case .nothingToImport: return "Everything in this file is already in the app. Nothing to import."
            case .unreadableFile:
                return "The file can't be opened. If it's in iCloud Drive, open it in Files once so it downloads, then try again."
            case let .saveFailed(reason): return "Nothing was imported. \(reason). Your data is as it was."
            case .undoRefused: return ImportUndoPlan.refusedMessage
            case .nothingToUndo: return "There is no import to undo."
            }
        }
    }

    // MARK: - Read (once, in place, never copied)

    struct PickedFile: Sendable {
        var fileName: String
        var data: Data
    }

    /// Reads the picked file ONCE, in place (security-scoped, coordinated so an iCloud Drive file is
    /// downloaded first), at most 20 MB + 1 byte. Refuses Excel / Numbers / PDF / a backup / too
    /// large by name and size before reading the content (IMP-6). Nothing is copied into the app.
    static func readFile(_ url: URL) -> Result<PickedFile, ImportRefusalOrFailure> {
        // A copy iOS made for us goes as soon as it has been read — also when reading failed (IMP-3).
        // Only a regular file directly in Documents/Inbox is ever deleted (IMP-GR-8).
        defer { ImportInbox.deleteCopy(url) }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        var coordinatorError: NSError?
        var result: Result<PickedFile, ImportRefusalOrFailure> = .failure(.failure(.unreadableFile))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            result = readContents(of: readURL, fileName: url.lastPathComponent)
        }
        if coordinatorError != nil { return .failure(.failure(.unreadableFile)) }
        return result
    }

    /// An already-accessible file (tests, and the coordinated read above).
    static func readContents(of url: URL, fileName: String) -> Result<PickedFile, ImportRefusalOrFailure> {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if let refusal = ImportReader.refusal(fileName: fileName, isDirectory: values?.isDirectory ?? false,
                                              byteCount: values?.fileSize) {
            return .failure(.refusal(refusal))
        }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: ImportLimits.maxBytes + 1) ?? Data()
            if data.count > ImportLimits.maxBytes { return .failure(.refusal(.tooLarge)) }
            return .success(PickedFile(fileName: fileName, data: data))
        } catch {
            return .failure(.failure(.unreadableFile))
        }
    }

    indirect enum ImportRefusalOrFailure: Error, Equatable {
        case refusal(ImportRefusal)
        case failure(Failure)
        /// One of several files: "statement.pdf: Statements in PDF can't be imported. …"
        case named(String, ImportRefusalOrFailure)

        var message: String {
            switch self {
            case let .refusal(r): return r.message
            case let .failure(f): return f.localizedDescription
            case let .named(name, inner): return "\(name): \(inner.message)"
            }
        }
    }

    // MARK: - Snapshot (reads only)

    /// What the store holds, as values, for planning. Reads only.
    static func existing(context: ModelContext) throws -> ImportExisting {
        let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let settings = try context.fetch(FetchDescriptor<AppSettingsRecord>())
        return ImportExisting(accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                              categories: try context.fetch(FetchDescriptor<CategoryRecord>()).toDomain(),
                              transactions: transactions.toDomain(),
                              sampleTransactionIds: Set(transactions.filter(\.isSample).map(\.id)),
                              partnerName: settings.first?.partnerName ?? "")
    }

    // MARK: - Prepare (pure, off the main actor)

    /// One or several transactions files (IMP-45) read and planned, ready for the preview. Every
    /// number the preview shows comes from `plan(_:)`, and `apply` writes the same plan (IMP-27).
    struct Session: Identifiable, Sendable {
        let id: UUID
        /// The transactions files, in the order they were picked.
        let files: [PickedFile]
        let formats: [ImportFormat]
        let parsed: [ImportParseResult]
        /// A Monarch balances file picked with them (IMP-38), and its rows.
        let balancesFile: PickedFile?
        let balances: [ImportBalanceRow]
        let existing: ImportExisting
        let fingerprint: Int
        let fileAccounts: [ImportFileAccount]
        /// The default choices and their plan (made off the main actor by `prepare`).
        let initialPlanned: PlannedImport
        /// "Today" for the plan (future dates, two-digit years).
        let now: Date

        var initialChoices: ImportChoices { initialPlanned.choices }
        var initialPlan: ImportPlan { initialPlanned.plan }

        /// The first file (the preview's title line when there is one file).
        var file: PickedFile { files[0] }
        var format: ImportFormat { formats[0] }
        /// Every file of the import, balances file last (the undo line names them all).
        var fileNames: [String] { files.map(\.fileName) + (balancesFile.map { [$0.fileName] } ?? []) }

        var planFiles: [ImportPlanFile] {
            zip(files, zip(formats, parsed)).map { file, fp in
                ImportPlanFile(name: file.fileName, format: fp.0, rows: fp.1.rows, unreadable: fp.1.errors)
            }
        }

        func plan(_ choices: ImportChoices) -> ImportPlan {
            ImportPlan.make(files: planFiles, balances: balances, choices: choices, existing: existing,
                            calendar: ImportService.calendar, now: now)
        }

        /// The plan for `choices`, bundled with them: what `apply` writes. Pure — the preview makes it
        /// off the main actor; only this function makes one, so the plan always belongs to its choices.
        func planned(_ choices: ImportChoices) -> PlannedImport {
            PlannedImport(sessionId: id, choices: choices, plan: plan(choices))
        }
    }

    /// A plan, the choices it was made with and the session it belongs to (`Session.planned` is the
    /// only maker; `apply` refuses a plan of another session as stale).
    struct PlannedImport: Sendable {
        let sessionId: UUID
        let choices: ImportChoices
        let plan: ImportPlan
        fileprivate init(sessionId: UUID, choices: ImportChoices, plan: ImportPlan) {
            self.sessionId = sessionId
            self.choices = choices
            self.plan = plan
        }
    }

    enum Prepared: Sendable {
        /// The preview.
        case transactions(Session)
        /// "Which app or bank is this file from?" — candidates first (empty = layout unknown).
        case ask(PickedFile, candidates: [ImportCandidate], firstLine: String)
        /// The file is a format, but lacks a column it needs (after "Change").
        case missingColumns(PickedFile, message: String)
        /// The existing positions preview; nil preset = "Which brokerage?".
        case positions(PickedFile, PositionsPreset?)
        case values(PickedFile, ValuesPreset)
        case refused(ImportRefusal)
        /// Several files that can't be one import, in words (names the file).
        case failed(String)
    }

    /// Detects (or uses `kind`), parses and plans one file. Pure: reads nothing but its arguments.
    static func prepare(_ file: PickedFile, kind forced: ImportKind? = nil, existing: ImportExisting,
                        now: Date = Date()) -> Prepared {
        prepare([file], kinds: [forced], existing: existing, now: now)
    }

    /// One or several files (IMP-45). One file: the transactions preview, a positions / values preview
    /// or a question. Several: every file must be a transactions file (each its own detected format)
    /// or one Monarch balances file (IMP-38); anything else is refused naming the file — nothing is
    /// planned from a guess. `kinds[i]` forces file i's format ("Change"). Pure.
    static func prepare(_ files: [PickedFile], kinds: [ImportKind?], existing: ImportExisting, now: Date = Date()) -> Prepared {
        guard !files.isEmpty else { return .refused(.empty) }
        let several = files.count > 1
        var transactionFiles: [(file: PickedFile, format: ImportFormat, parsed: ImportParseResult)] = []
        var balancesFile: PickedFile?
        var balances: [ImportBalanceRow] = []
        for (index, file) in files.enumerated() {
            let table: ImportTable
            switch ImportReader.read(file.data, fileName: file.fileName) {
            case let .success(t): table = t
            case let .failure(refusal): return several ? .failed("\(file.fileName): \(refusal.message)") : .refused(refusal)
            }
            let kind: ImportKind
            if let forced = kinds.indices.contains(index) ? kinds[index] : nil {
                kind = forced
            } else {
                switch ImportDetector.decide(ImportDetector.detect(table, fileName: file.fileName)) {
                case let .use(k): kind = k
                case let .ask(candidates):
                    if several {
                        return .failed("My Private Tally doesn't know the layout of \(file.fileName). Import it on its own to "
                                       + "choose its format.")
                    }
                    return .ask(file, candidates: candidates, firstLine: table.firstLine)
                }
            }
            switch kind {
            case let .positions(preset):
                if several { return .failed(oneAtATime(file.fileName)) }
                return .positions(file, preset)
            case let .values(preset):
                guard several, preset == .monarchBalances else {
                    if several { return .failed(oneAtATime(file.fileName)) }
                    return .values(file, preset)
                }
                guard balancesFile == nil else { return .failed("Pick one Monarch balances file at a time.") }
                balancesFile = file
                balances = ImportParser.balances(table, calendar: calendar, now: now, file: index).rows
            case let .transactions(format):
                let parsed = ImportParser.parse(table, format: format, calendar: calendar, now: now, file: transactionFiles.count)
                if let message = parsed.missingColumnsMessage(format) {
                    return several ? .failed("\(file.fileName): \(message)") : .missingColumns(file, message: message)
                }
                transactionFiles.append((file, format, parsed))
            }
        }
        guard !transactionFiles.isEmpty else {
            return .failed("A balances file sets the starting balances of the accounts a transactions file creates: pick it "
                           + "together with the transactions, or on its own to import investment values.")
        }
        if transactionFiles.allSatisfy({ $0.parsed.rows.isEmpty && $0.parsed.errors.isEmpty }) { return .refused(.empty) }
        let rows = transactionFiles.flatMap(\.parsed.rows)
        let accounts = ImportPlan.fileAccounts(rows: rows, existing: existing)
        let choices = ImportPlan.defaultChoices(fileAccounts: accounts)
        let planFiles = transactionFiles.map { ImportPlanFile(name: $0.file.fileName, format: $0.format, rows: $0.parsed.rows,
                                                               unreadable: $0.parsed.errors) }
        let plan = ImportPlan.make(files: planFiles, balances: balances, choices: choices, existing: existing,
                                   calendar: calendar, now: now)
        let sessionId = UUID()
        return .transactions(Session(id: sessionId, files: transactionFiles.map(\.file), formats: transactionFiles.map(\.format),
                                     parsed: transactionFiles.map(\.parsed), balancesFile: balancesFile, balances: balances,
                                     existing: existing, fingerprint: existing.fingerprint, fileAccounts: accounts,
                                     initialPlanned: PlannedImport(sessionId: sessionId, choices: choices, plan: plan), now: now))
    }

    static func oneAtATime(_ fileName: String) -> String {
        "\(fileName) is a positions or values file. Import those one at a time, on their own."
    }

    // MARK: - Apply (one save)

    struct ApplyResult: Equatable {
        var inserted: Int
        var accountCount: Int
        var firstDay: Date?
        var lastDay: Date?
        /// RecurringDetector suggestions that weren't there before the import (IMP-31).
        var newRecurringSuggestions: Int
        var undoAvailable: Bool
        /// File accounts (not skipped) that got no row: everything in them was already there or left out.
        var fileAccountsWithNothing: Int = 0

        /// "Added 3,402 transactions to 4 accounts (Jan 2023 – Sep 2026)."
        var resultLine: String {
            var text = "Added \(ImportText.plural(inserted, "transaction")) to \(ImportText.plural(accountCount, "account"))"
            if let firstDay, let lastDay {
                let f = firstDay.formatted(.dateTime.month(.abbreviated).year())
                let l = lastDay.formatted(.dateTime.month(.abbreviated).year())
                text += f == l ? " (\(f))" : " (\(f) – \(l))"
            }
            if fileAccountsWithNothing > 0 {
                text += " · \(ImportText.plural(fileAccountsWithNothing, "account")) in the file "
                    + "had nothing to add"
            }
            return text + "."
        }

        /// "6 bills and paychecks repeat — see Recurring." (only when the count grew).
        var recurringLine: String? {
            guard newRecurringSuggestions > 0 else { return nil }
            return newRecurringSuggestions == 1 ? "1 bill or paycheck repeats — see Recurring."
                : "\(newRecurringSuggestions) bills and paychecks repeat — see Recurring."
        }
    }

    /// What the recurring detector needs to say what got easier (IMP-31), computed after the save —
    /// off the main actor by the preview (`newRecurringSuggestions`), inline by `apply(_:choices:…)`.
    struct RecurringCheck: Sendable {
        var before: [FinanceCore.Transaction]
        var after: [FinanceCore.Transaction]
        var rules: [RecurringRule]
        var dismissed: Set<String>
        var now: Date
    }

    /// RecurringDetector suggestions that appeared with the import (pure, any thread).
    static func newRecurringSuggestions(_ check: RecurringCheck) -> Int {
        func ids(_ t: [FinanceCore.Transaction]) -> Set<String> {
            Set(RecurringDetector.detect(transactions: t, existingRules: check.rules, asOf: check.now,
                                         calendar: RecurringProcessor.calendar).map(\.id)).subtracting(check.dismissed)
        }
        return ids(check.after).subtracting(ids(check.before)).count
    }

    /// Plans with `choices` and applies (tests and any caller without a ready plan). Counts the new
    /// recurring suggestions inline.
    @discardableResult
    static func apply(_ session: Session, choices: ImportChoices, context: ModelContext, now: Date = Date(),
                      dismissedSuggestions: Set<String> = [],
                      save: (ModelContext) throws -> Void = { try $0.save() },
                      writeUndo: (ImportUndoRecord) throws -> Void = { try ImportService.writeUndo($0) }) throws -> ApplyResult {
        let (applied, check) = try apply(session, planned: session.planned(choices), context: context, now: now,
                                         dismissedSuggestions: dismissedSuggestions, save: save, writeUndo: writeUndo)
        var result = applied
        result.newRecurringSuggestions = newRecurringSuggestions(check)
        return result
    }

    /// Applies a plan `session.planned` made. Every check runs before the first change; the main-actor
    /// work is only the stale check, the inserts and the ONE save (planning and the recurring count run
    /// elsewhere). `save` and `writeUndo` are injectable so tests can make them fail. Returns the
    /// result (`newRecurringSuggestions` 0) and what `newRecurringSuggestions(_:)` needs.
    static func apply(_ session: Session, planned: PlannedImport, context: ModelContext, now: Date = Date(),
                      dismissedSuggestions: Set<String> = [],
                      save: (ModelContext) throws -> Void = { try $0.save() },
                      writeUndo: (ImportUndoRecord) throws -> Void = { try ImportService.writeUndo($0) })
        throws -> (ApplyResult, RecurringCheck) {
        // 0. Only a plan made for THIS session (its files, its snapshot) is applied.
        guard planned.sessionId == session.id else { throw Failure.stale }
        let plan = planned.plan
        let choices = planned.choices
        // 1. The store must be what the preview planned against (IMP-GR-12).
        let current = try existing(context: context)
        guard current.fingerprint == session.fingerprint else { throw Failure.stale }
        guard plan.canImport else { throw Failure.nothingToImport }
        let accountRecords = try context.fetch(FetchDescriptor<AccountRecord>())
        let accountById = Dictionary(accountRecords.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for change in plan.openingBalanceChanges {
            guard let record = accountById[change.accountId],
                  Valuation.normalize(record.openingBalance) == Valuation.normalize(change.from) else { throw Failure.stale }
        }
        let rules = try context.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { $0.toDomain() }

        // 2. One import time no stored record has (+1 ms until unique, IMP-30).
        var taken = Set(current.transactions.map(\.createdAt.timeIntervalSinceReferenceDate))
        taken.formUnion(current.accounts.map(\.createdAt.timeIntervalSinceReferenceDate))
        var importTime = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate * 1000).rounded() / 1000)
        while taken.contains(importTime.timeIntervalSinceReferenceDate) { importTime = importTime.addingTimeInterval(0.001) }

        // 3. The last undo goes BEFORE the save: a crash between save and record never leaves a stale
        //    undo pointing at other data (IMP-GR-16). A failed save changed nothing, so the previous
        //    record is put back as it was (IMP-GR-3).
        let previousUndo = defaults.data(forKey: undoKey)
        clearUndo()

        // 4. Exactly the plan's records, one save.
        var createdAccounts: [Account] = []
        var inserted: [FinanceCore.Transaction] = []
        inserted.reserveCapacity(plan.transactions.count)
        do {
            for line in plan.newAccounts {
                var account = line.account
                account.createdAt = importTime
                createdAccounts.append(account)
                context.insert(AccountRecord(account))
            }
            for category in plan.newCategories { context.insert(CategoryRecord(category)) }
            for var t in plan.transactions {
                t.createdAt = importTime
                t.updatedAt = importTime
                context.insert(TransactionRecord(t))
                inserted.append(t)
            }
            for change in plan.openingBalanceChanges { accountById[change.accountId]?.openingBalance = change.to }
            try save(context)
        } catch {
            context.rollback()
            if let previousUndo { defaults.set(previousUndo, forKey: undoKey) }
            throw Failure.saveFailed(error.localizedDescription)
        }

        // 5. Only after a good save: the new undo record (a failure here = no undo, never a wrong one).
        let names = Dictionary(accountRecords.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let record = ImportUndoRecord(
            importTime: importTime, fileNames: session.fileNames,
            formatIds: session.formats.map(\.id) + (session.balancesFile == nil ? [] : [ValuesPreset.monarchBalances.rawValue]),
            insertedCount: plan.transactions.count, accountIds: plan.accountIds,
            createdAccounts: createdAccounts.map(ImportAccountSnapshot.init),
            createdCategories: plan.newCategories.map(ImportCategorySnapshot.init),
            openingBalances: plan.openingBalanceChanges.map {
                ImportOpeningBalanceSnapshot(accountId: $0.accountId, accountName: names[$0.accountId] ?? "", previous: $0.from,
                                             set: $0.to, cutoff: $0.cutoff)
            },
            firstDay: plan.summary.firstDay.map { ymd($0) } ?? "", lastDay: plan.summary.lastDay.map { ymd($0) } ?? "")
        var undoAvailable = true
        do { try writeUndo(record) } catch { undoAvailable = false; clearUndo() }

        let createdFor = Set(plan.newAccounts.map(\.fileAccountId))
        let used = plan.accountIds
        let nothing = plan.fileAccounts.filter { fa in
            switch choices.targets[fa.id] ?? .new {
            case .skip: return false
            case .new: return !createdFor.contains(fa.id)
            case let .existing(id): return !used.contains(id)
            }
        }.count
        let result = ApplyResult(inserted: plan.transactions.count, accountCount: plan.accountIds.count,
                                 firstDay: plan.summary.firstDay, lastDay: plan.summary.lastDay,
                                 newRecurringSuggestions: 0, undoAvailable: undoAvailable, fileAccountsWithNothing: nothing)
        let check = RecurringCheck(before: current.transactions, after: current.transactions + inserted, rules: rules,
                                   dismissed: dismissedSuggestions, now: now)
        return (result, check)
    }

    // MARK: - Undo (one save)

    /// The last import's record, nil when there is none or it can't be read (ignored, never rewritten).
    static func lastUndo() -> ImportUndoRecord? { ImportUndoRecord.decode(defaults.data(forKey: undoKey)) }

    static func writeUndo(_ record: ImportUndoRecord) throws {
        guard let data = record.encoded() else { throw Failure.saveFailed("The undo record couldn't be written") }
        defaults.set(data, forKey: undoKey)
    }

    /// Restore, erase and Clear sample data call this BEFORE they change anything (IMP-GR-16).
    static func clearUndo() { defaults.removeObject(forKey: undoKey) }

    /// "Undo last import: 3,402 transactions from transactions.csv, Oct 16".
    static func undoLine(_ record: ImportUndoRecord) -> String {
        let files = record.fileNames.joined(separator: ", ")
        return "Undo last import: \(ImportText.plural(record.insertedCount, "transaction")) from \(files), "
            + record.importDate.formatted(.dateTime.month(.abbreviated).day())
    }

    /// What undo would see in the store (reads only).
    static func undoStore(context: ModelContext) throws -> ImportUndoStore {
        let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let rules = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
        var accountRefs = Set<UUID>()
        var categoryRefs = Set<UUID>()
        for r in rules {
            accountRefs.insert(r.accountId)
            if let to = r.toAccountId { accountRefs.insert(to) }
            if let c = r.categoryId { categoryRefs.insert(c) }
        }
        for b in try context.fetch(FetchDescriptor<BudgetRecord>()) { categoryRefs.insert(b.categoryId) }
        accountRefs.formUnion(try ValuationService.accountIdsWithValuesOrHoldings(context: context))
        return ImportUndoStore(
            transactions: transactions.map {
                ImportUndoStore.Row(id: $0.id, accountId: $0.accountId, toAccountId: $0.toAccountId, categoryId: $0.categoryId,
                                    isSample: $0.isSample, recurringRuleId: $0.recurringRuleId, createdAt: $0.createdAt,
                                    updatedAt: $0.updatedAt, date: $0.date, amount: $0.amount, type: $0.transactionType)
            },
            accounts: try context.fetch(FetchDescriptor<AccountRecord>()).map(\.importSnapshot),
            categories: try context.fetch(FetchDescriptor<CategoryRecord>()).map(\.importSnapshot),
            otherAccountReferences: accountRefs, otherCategoryReferences: categoryRefs)
    }

    /// Undoes the last import (IMP-30): the ONLY place that deletes transactions, accounts and
    /// categories for an import (G5 allow-list, IMP-GR-5). Returns the §6.3 result text. A refusal
    /// writes nothing and the undo is no longer offered; a failed save writes nothing and keeps it.
    @discardableResult
    static func undo(context: ModelContext, save: (ModelContext) throws -> Void = { try $0.save() }) throws -> String {
        guard let record = lastUndo() else { throw Failure.nothingToUndo }
        guard let decision = ImportUndoPlan.make(record: record, store: try undoStore(context: context)) else {
            clearUndo()
            throw Failure.undoRefused
        }
        let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        do {
            for t in transactions where decision.deleteTransactionIds.contains(t.id) { context.delete(t) }
            for a in accounts where decision.deleteAccountIds.contains(a.id) { context.delete(a) }
            for c in categories where decision.deleteCategoryIds.contains(c.id) { context.delete(c) }
            for a in accounts {
                if let previous = decision.restoreOpeningBalances[a.id] { a.openingBalance = previous }
            }
            // "Remember recent choices" must not point at a removed account or category.
            if let settings = try context.fetch(FetchDescriptor<AppSettingsRecord>()).first {
                if let id = settings.lastUsedAccountId, decision.deleteAccountIds.contains(id) { settings.lastUsedAccountId = nil }
                if let id = settings.lastUsedCategoryId, decision.deleteCategoryIds.contains(id) { settings.lastUsedCategoryId = nil }
            }
            try save(context)
        } catch {
            context.rollback()
            throw Failure.saveFailed(error.localizedDescription)
        }
        clearUndo()
        pruneAccountMap(removed: decision.deleteAccountIds)
        NotificationCenter.default.post(name: .financeDataReplaced, object: nil)
        return decision.message
    }

    /// IMP-30 (e): drop remembered "which account" answers that point at an account undo removed.
    /// Only touches a readable map; an unreadable one is left as it is (IMP-GR-7).
    static func pruneAccountMap(removed: Set<UUID>) {
        guard !removed.isEmpty, let map = defaults.dictionary(forKey: accountMapKey) as? [String: String] else { return }
        let kept = map.filter { UUID(uuidString: $0.value).map { !removed.contains($0) } ?? true }
        if kept.count != map.count { defaults.set(kept, forKey: accountMapKey) }
    }

    static func ymd(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

extension AccountRecord {
    /// Every stored field, as undo compares them (IMP-30c).
    var importSnapshot: ImportAccountSnapshot {
        ImportAccountSnapshot(id: id, name: name, typeRaw: typeRaw, openingBalance: openingBalance, isArchived: isArchived,
                              sortOrder: sortOrder, isSample: isSample, createdAt: createdAt, ownerRaw: ownerRaw,
                              investmentKindRaw: investmentKindRaw, positionsImportKey: positionsImportKey)
    }
}

extension CategoryRecord {
    var importSnapshot: ImportCategorySnapshot {
        ImportCategorySnapshot(id: id, name: name, parentId: parentId, symbolName: symbolName, colorHex: colorHex,
                               isArchived: isArchived, sortOrder: sortOrder)
    }
}
