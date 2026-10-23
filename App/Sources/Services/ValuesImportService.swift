import Foundation
import SwiftData
import FinanceCore

/// Values CSV import and the two portfolio CSV exports (docs/requirements/PORTFOLIO.md §14.7.4).
/// Parsing, planning and the CSV text are FinanceCore (`ValuesCSV`, `ValuesImportPlan`); this type
/// reads the picked file, scopes the exports like backups (no sample records) and applies the
/// user's choices in ONE save. It never deletes and never replaces a value the user did not pick
/// (P2-GR-14); a value that has holdings is never replaced.
///
/// Not actor-isolated (same as the other services): call with the context you own.
enum ValuesImportService {
    struct Summary: Equatable {
        var added: Int
        var replaced: Int
        var accountsCreated: Int

        /// "Added 12 values, replaced 1 (1 new account)." / "Added 1 value." / "Replaced 1 value."
        var resultLine: String {
            var text = added == 0 && replaced > 0 ? "Replaced \(replaced) value\(replaced == 1 ? "" : "s")"
                : "Added \(added) value\(added == 1 ? "" : "s")"
            if added > 0 && replaced > 0 { text += ", replaced \(replaced)" }
            if accountsCreated > 0 { text += " (\(accountsCreated) new account\(accountsCreated == 1 ? "" : "s"))" }
            return text + "."
        }
    }

    enum Failure: LocalizedError, Equatable {
        case nothingToImport
        case stale(String)

        var errorDescription: String? {
            switch self {
            case .nothingToImport: return "There is nothing to import."
            case let .stale(detail): return "The data changed while the preview was open (\(detail)). Open the file again."
            }
        }
    }

    struct ReadResult {
        var fileName: String
        var file: ValuesFile
    }

    // MARK: - Read (writes nothing)

    /// Reads the picked file once, in place (security-scoped, coordinated), never copying it; at most
    /// `ValuesCSV.maxBytes` + 1 bytes are read.
    static func read(url: URL, preset: ValuesPreset, calendar: Calendar, now: Date = Date()) throws -> ReadResult {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        var coordinatorError: NSError?
        var result: Result<ReadResult, Error> = .failure(PositionsImportService.ReadError.unreadable("no data"))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            result = Result { try readContents(of: readURL, fileName: url.lastPathComponent, preset: preset,
                                               calendar: calendar, now: now) }
        }
        if let coordinatorError { throw PositionsImportService.ReadError.unreadable(coordinatorError.localizedDescription) }
        return try result.get()
    }

    static func readContents(of url: URL, fileName: String, preset: ValuesPreset, calendar: Calendar,
                             now: Date = Date()) throws -> ReadResult {
        let tooLarge = ReadResult(fileName: fileName, file: ValuesFile(preset: preset, rows: [], skipped: [],
                                                                       failure: PositionsCSV.tooLargeMessage))
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > ValuesCSV.maxBytes { return tooLarge }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: ValuesCSV.maxBytes + 1) ?? Data()
        } catch {
            throw PositionsImportService.ReadError.unreadable(error.localizedDescription)
        }
        return readContents(data: data, fileName: fileName, preset: preset, calendar: calendar, now: now)
    }

    /// Bytes already read (the import flow reads a file once to detect it, IMP-37): the same checks
    /// and result as `readContents(of:)`.
    static func readContents(data: Data, fileName: String, preset: ValuesPreset, calendar: Calendar,
                             now: Date = Date()) -> ReadResult {
        if data.count > ValuesCSV.maxBytes {
            return ReadResult(fileName: fileName, file: ValuesFile(preset: preset, rows: [], skipped: [],
                                                                   failure: PositionsCSV.tooLargeMessage))
        }
        var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return ReadResult(fileName: fileName, file: ValuesCSV.parse(text: text, preset: preset, calendar: calendar, now: now))
    }

    /// The plan for the current store (reads only).
    static func plan(for file: ValuesFile, context: ModelContext, calendar: Calendar) throws -> ValuesImportPlan {
        ValuesImportPlan.make(file: file, accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                              valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                              holdings: try context.fetch(FetchDescriptor<HoldingRecord>()).toDomain(),
                              calendar: calendar)
    }

    // MARK: - Exports (the user's data only, like backups)

    /// `finance-values-yyyy-MM-dd.csv`: every non-sample value, archived accounts included.
    static func valuesCSV(context: ModelContext, calendar: Calendar) throws -> String {
        let values = try context.fetch(FetchDescriptor<ValuationRecord>()).filter { !$0.isSample }
        return ValuesCSV.export(valuations: values.toDomain(),
                                accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(), calendar: calendar)
    }

    /// `finance-holdings-yyyy-MM-dd.csv`: every non-sample holding (orphans too), text as stored.
    static func holdingsCSV(context: ModelContext, calendar: Calendar) throws -> String {
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>()).filter { !$0.isSample }
        return ValuesCSV.exportHoldings(holdings: holdings.toDomain(),
                                        valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                                        accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                                        calendar: calendar)
    }

    static func valuesFileName(_ date: Date = Date()) -> String { "finance-values-\(BackupService.dayStamp(date)).csv" }
    static func holdingsFileName(_ date: Date = Date()) -> String { "finance-holdings-\(BackupService.dayStamp(date)).csv" }

    // MARK: - Apply (one save)

    /// Writes `changes` (the plan for the user's choices) in one save. Checks first, changes nothing
    /// on a failed check: a replaced value must still exist on its day and still have NO holdings; a
    /// target account must still be an investment account; new accounts must not exist.
    @discardableResult
    static func apply(_ changes: ValuesImportPlan.Changes, context: ModelContext, calendar: Calendar,
                      save: (ModelContext) throws -> Void = { try $0.save() }) throws -> Summary {
        guard !changes.isEmpty else { throw Failure.nothingToImport }
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let byId = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A new account must not exist yet: by id, and by name (the plan matched names; an account
        // created since then would get a twin).
        let names = Set(accounts.filter { !$0.isGone }.map { ValuesImportPlan.nameKey($0.name) })
        for a in changes.newAccounts where byId[a.id] != nil || names.contains(ValuesImportPlan.nameKey(a.name)) {
            throw Failure.stale("a new account exists already")
        }
        let newIds = Set(changes.newAccounts.map(\.id))
        for v in changes.inserts + changes.updates where !newIds.contains(v.accountId) {
            guard let a = byId[v.accountId] else { throw Failure.stale("an account is gone") }
            guard a.accountType == .investment else { throw Failure.stale("\(a.name) is no longer an investment account") }
        }
        let withHoldings = Set(try context.fetch(FetchDescriptor<HoldingRecord>()).map(\.valuationId))
        for v in changes.updates where withHoldings.contains(v.id) {
            // Holdings and their value stay consistent: only a positions re-import replaces it.
            throw Failure.stale("a value you'd replace has holdings from a file")
        }
        // Values: `stageImported` checks (update still there on its day; no second value for a day)
        // before it changes anything.
        try ValuationService.stageImported(inserts: changes.inserts, updates: changes.updates,
                                           context: context, calendar: calendar)
        do {
            for a in changes.newAccounts { context.insert(AccountRecord(a)) }
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        return Summary(added: changes.inserts.count, replaced: changes.updates.count,
                       accountsCreated: changes.newAccounts.count)
    }
}
