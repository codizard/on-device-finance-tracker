import Foundation
import SwiftData
import FinanceCore

/// Reads a positions file the user picked and applies a previewed `FinanceCore.PositionsImportPlan`
/// (docs/requirements/PORTFOLIO.md §14.4, §14.7). The only writer of holdings besides restore
/// (`BackupService`) and sample data (`SampleDataService`); the plan decides every change, this
/// type only carries it out:
/// - new accounts the user chose in the preview are inserted;
/// - mapped accounts get only their `positionsImportKey` set (nothing else of an account changes);
/// - that day's values go through `ValuationService.stageImported` (inserted, or updated in place);
/// - exactly the old holdings of an updated value are deleted and the new ones inserted;
/// all in ONE save, rolled back on failure, so an import is never half-applied (P2-GR-5, -6, -7).
///
/// Not actor-isolated (same as the other services): call with the context you own.
enum PositionsImportService {
    struct Summary: Equatable {
        var holdingsAdded: Int
        var accountsWritten: Int
        var accountsCreated: Int
    }

    enum Failure: LocalizedError, Equatable {
        /// `plan.canImport` is false (a blocking issue, or nothing has a target).
        case nothingToImport
        /// The store no longer matches the plan (an account or holding it refers to is gone).
        case stale(String)

        var errorDescription: String? {
            switch self {
            case .nothingToImport: return "There is nothing to import: choose an account for at least one file account."
            case let .stale(detail):
                return "The data changed while the preview was open (\(detail)). Open the file again."
            }
        }
    }

    enum ReadError: LocalizedError, Equatable {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case let .unreadable(detail): return "The file could not be read: \(detail)"
            }
        }
    }

    /// What the preview shows: the parsed file (or why there is nothing) and where its date came from.
    struct ReadResult {
        var fileName: String
        var file: PositionsFile
        /// The as-of day the preview starts with: the content's date, else the file name's, else nil
        /// (the preview uses today and asks).
        var suggestedDay: Date?
        var daySource: PositionsDateSource
    }

    // MARK: - Read (writes nothing)

    /// Reads the picked file ONCE, in place (security-scoped, coordinated so an iCloud Drive file is
    /// downloaded first) and parses it. The file is never copied into the app (P2-GR-16). A file over
    /// `PositionsCSV.maxBytes` is refused before its contents are read (P2-GR-15).
    static func read(url: URL, preset: PositionsPreset, calendar: Calendar) throws -> ReadResult {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var result: Result<ReadResult, Error> = .failure(ReadError.unreadable("no data"))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            result = Result { try readContents(of: readURL, fileName: url.lastPathComponent, preset: preset, calendar: calendar) }
        }
        if let coordinatorError { throw ReadError.unreadable(coordinatorError.localizedDescription) }
        return try result.get()
    }

    /// Reads an already-accessible file (no security scope / coordination). Also used by tests.
    static func readContents(of url: URL, fileName: String, preset: PositionsPreset, calendar: Calendar) throws -> ReadResult {
        func tooLarge() -> ReadResult {
            // Parsed from nothing so the preview shows the same "too large" message as the parser.
            var file = PositionsCSV.parse(text: "", preset: preset, calendar: calendar)
            file.failure = PositionsCSV.tooLargeMessage
            file.skipped = []
            return ReadResult(fileName: fileName, file: file, suggestedDay: nil, daySource: .none)
        }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > PositionsCSV.maxBytes {
            return tooLarge()
        }
        // Never more than the limit + 1 byte in memory, even when the size is unknown (P2-GR-15).
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: PositionsCSV.maxBytes + 1) ?? Data()
        } catch {
            throw ReadError.unreadable(error.localizedDescription)
        }
        return readContents(data: data, fileName: fileName, preset: preset, calendar: calendar)
    }

    /// Bytes already read (the import flow reads a file once to detect it, IMP-37): the same checks
    /// and result as `readContents(of:)`.
    static func readContents(data: Data, fileName: String, preset: PositionsPreset, calendar: Calendar) -> ReadResult {
        // I4 part 2a: an investment OFX download (the import flow's 20 MB limit applies; the reader is bounded).
        if preset == .ofx {
            let file = PositionsOFX.parse(data: data, fileName: fileName, calendar: calendar)
            return ReadResult(fileName: fileName, file: file, suggestedDay: file.asOfDate,
                              daySource: file.asOfDate == nil ? .none : .content)
        }
        if data.count > PositionsCSV.maxBytes {
            var file = PositionsCSV.parse(text: "", preset: preset, calendar: calendar)
            file.failure = PositionsCSV.tooLargeMessage
            file.skipped = []
            return ReadResult(fileName: fileName, file: file, suggestedDay: nil, daySource: .none)
        }
        let file = PositionsCSV.parse(data: data, preset: preset, calendar: calendar)
        if let day = file.asOfDate {
            return ReadResult(fileName: fileName, file: file, suggestedDay: day, daySource: .content)
        }
        if let day = PositionsCSV.dateFromFileName(fileName, calendar: calendar) {
            return ReadResult(fileName: fileName, file: file, suggestedDay: day, daySource: .fileName)
        }
        return ReadResult(fileName: fileName, file: file, suggestedDay: nil, daySource: .none)
    }

    // MARK: - Apply (one save)

    /// Applies `plan` in one save. Every check runs before the first change; `save` is injectable
    /// so tests can make the save fail (then everything is rolled back and the error rethrown).
    @discardableResult
    static func apply(_ plan: PositionsImportPlan, context: ModelContext, calendar: Calendar,
                      save: (ModelContext) throws -> Void = { try $0.save() }) throws -> Summary {
        guard plan.canImport else { throw Failure.nothingToImport }
        // A data operation: a running automatic backup is cancelled, none starts (AB-16).
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }

        // 1. Check the store still matches the plan (nothing changed yet).
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for account in plan.newAccounts where accountById[account.id] != nil {
            throw Failure.stale("a new account exists already")
        }
        for update in plan.keyUpdates where accountById[update.accountId] == nil {
            throw Failure.stale("an account is gone")
        }
        let newIds = Set(plan.newAccounts.map(\.id))
        for v in plan.valuationInserts + plan.valuationUpdates where !newIds.contains(v.accountId) {
            guard let target = accountById[v.accountId] else { throw Failure.stale("an account is gone") }
            // Still a target the preview offers: archived or changed to another type since, it isn't.
            guard !target.isArchived, target.accountType == .investment else {
                throw Failure.stale("\(target.name) is no longer an active investment account")
            }
        }
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>())
        let holdingById = Dictionary(holdings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let updatedIds = Set(plan.valuationUpdates.map(\.id))
        for id in plan.holdingDeleteIds {
            // Only holdings of a value this import updates may go (P2-GR-7, -12).
            guard let h = holdingById[id], updatedIds.contains(h.valuationId) else {
                throw Failure.stale("a holding it replaces is gone")
            }
        }
        for h in plan.holdingInserts where holdingById[h.id] != nil {
            throw Failure.stale("a holding exists already")
        }
        // New holdings belong to a value this import writes, of the same account (never another day).
        let written = Dictionary((plan.valuationInserts + plan.valuationUpdates).map { ($0.id, $0.accountId) },
                                 uniquingKeysWith: { a, _ in a })
        for h in plan.holdingInserts where written[h.valuationId] != h.accountId {
            throw Failure.stale("a holding doesn't belong to a value this import writes")
        }
        // An updated value's old holdings are replaced exactly: none kept (a duplicate), none extra.
        let replaced = Set(holdings.filter { updatedIds.contains($0.valuationId) }.map(\.id))
        guard replaced == Set(plan.holdingDeleteIds) else {
            throw Failure.stale("the holdings it replaces changed")
        }

        // 2. Values first: `stageImported` checks before it changes anything, so a throw here leaves
        //    the context untouched.
        try ValuationService.stageImported(inserts: plan.valuationInserts, updates: plan.valuationUpdates,
                                           context: context, calendar: calendar)
        do {
            for account in plan.newAccounts { context.insert(AccountRecord(account)) }
            for update in plan.keyUpdates { accountById[update.accountId]?.positionsImportKey = update.positionsImportKey }
            for id in plan.holdingDeleteIds {
                if let h = holdingById[id] { context.delete(h) }
            }
            for h in plan.holdingInserts { context.insert(HoldingRecord(h)) }
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        return Summary(holdingsAdded: plan.holdingInserts.count,
                       accountsWritten: plan.entries.filter { $0.accountId != nil }.count,
                       accountsCreated: plan.newAccounts.count)
    }
}
