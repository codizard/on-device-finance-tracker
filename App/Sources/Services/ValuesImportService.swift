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
        /// Sample values the file has too, now yours (backlog 7).
        var adopted: Int = 0

        /// "Added 12 values, replaced 1 (1 new account)." / "Added 1 value." / "Replaced 1 value." /
        /// "… 1 sample value is yours now (the file has it too)."
        var resultLine: String {
            let adoptedLine = "\(adopted == 1 ? "1 sample value is" : "\(adopted) sample values are") yours now (the file has "
                + "\(adopted == 1 ? "it" : "them") too)."
            if added == 0 && replaced == 0 && adopted > 0 { return adoptedLine.prefix(1).uppercased() + adoptedLine.dropFirst() }
            var text = added == 0 && replaced > 0 ? "Replaced \(replaced) value\(replaced == 1 ? "" : "s")"
                : "Added \(added) value\(added == 1 ? "" : "s")"
            if added > 0 && replaced > 0 { text += ", replaced \(replaced)" }
            if accountsCreated > 0 { text += " (\(accountsCreated) new account\(accountsCreated == 1 ? "" : "s"))" }
            return text + "." + (adopted > 0 ? " " + adoptedLine : "")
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

    /// `finance-values-yyyy-MM-dd.csv`: every non-sample VALUE, archived accounts included. Balance
    /// updates are left out (ACC-18, ACC-GR-17: they are in the balances export and backups).
    static func valuesCSV(context: ModelContext, calendar: Calendar) throws -> String {
        try valuesExport(context: context, calendar: calendar).csv
    }

    /// The values export and its result line: "Exported 120 values. 14 balance updates are in Export
    /// balances." (ACC-18; the second sentence only when there are some).
    static func valuesExport(context: ModelContext, calendar: Calendar) throws -> (csv: String, resultLine: String) {
        let points = try context.fetch(FetchDescriptor<ValuationRecord>()).filter { !$0.isSample }.toDomain()
        let csv = ValuesCSV.export(valuations: points,
                                   accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(), calendar: calendar)
        let leftOut = ValuesCSV.balanceUpdatesLeftOut(points)
        let values = points.count - leftOut
        var line = values == 1 ? "Exported 1 value." : "Exported \(values) values."
        if leftOut > 0 {
            line += leftOut == 1 ? " 1 balance update is in Export balances." : " \(leftOut) balance updates are in Export balances."
        }
        return (csv, line)
    }

    /// `finance-holdings-yyyy-MM-dd.csv`: every non-sample holding (orphans too), text as stored.
    static func holdingsCSV(context: ModelContext, calendar: Calendar) throws -> String {
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>()).filter { !$0.isSample }
        return ValuesCSV.exportHoldings(holdings: holdings.toDomain(),
                                        valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                                        accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                                        calendar: calendar)
    }

    /// `finance-balances-yyyy-MM-dd.csv`: every non-sample balance update (A2 follow-up), archived
    /// accounts included, and its result line "Exported 14 balance updates.". Reads only.
    static func balancesExport(context: ModelContext, calendar: Calendar) throws -> (csv: String, resultLine: String) {
        let points = try context.fetch(FetchDescriptor<ValuationRecord>()).filter { !$0.isSample }.toDomain()
        let csv = BalancesCSV.export(valuations: points,
                                     accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(), calendar: calendar)
        let count = BalancesCSV.count(points)
        return (csv, count == 1 ? "Exported 1 balance update." : "Exported \(count) balance updates.")
    }

    static func balancesFileName(_ date: Date = Date()) -> String { "finance-balances-\(BackupService.dayStamp(date)).csv" }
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
        // A data operation: a running automatic backup is cancelled, none starts (AB-16).
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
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
        try ValuationService.stageImported(inserts: changes.inserts, updates: changes.updates, adopt: changes.adopt,
                                           context: context, calendar: calendar)
        do {
            for a in changes.newAccounts { context.insert(AccountRecord(a)) }
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        return Summary(added: changes.inserts.count, replaced: changes.updates.count,
                       accountsCreated: changes.newAccounts.count, adopted: changes.adopt.count)
    }
}
