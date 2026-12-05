import Foundation

/// Which layout a values file has (docs/requirements/PORTFOLIO.md §14.7.4). Raw values are pinned
/// (`WireFormatGoldenTests`).
public enum ValuesPreset: String, Hashable, Sendable, CaseIterable {
    /// This app's own export: `date,account,value,note`.
    case native
    /// Monarch's account balances download: `Date, Balance, Account` — best known layout, not yet
    /// checked against a real export (OQ-P2-1).
    case monarchBalances

    public var displayName: String {
        switch self {
        case .native: return "This app"
        case .monarchBalances: return "Monarch balances"
        }
    }
}

/// One usable line of a values file.
public struct ValuesRow: Hashable, Sendable {
    /// 1-based physical line the record starts on (as a text editor shows it).
    public var line: Int
    /// The day, at local noon.
    public var day: Date
    /// As in the file, spaces collapsed.
    public var accountName: String
    /// Rounded to cents, ≥ 0.
    public var value: Decimal
    public var note: String
}

/// The result of reading a values file. Writes nothing.
public struct ValuesFile: Hashable, Sendable {
    public var preset: ValuesPreset
    public var rows: [ValuesRow]
    public var skipped: [SkippedRow]
    /// Why nothing could be used (no header, too large); nil otherwise.
    public var failure: String?

    public init(preset: ValuesPreset, rows: [ValuesRow], skipped: [SkippedRow], failure: String?) {
        self.preset = preset
        self.rows = rows
        self.skipped = skipped
        self.failure = failure
    }
}

/// Values CSV export / import (PORT-P2-21, -22, -23). Pure; never throws.
public enum ValuesCSV {
    public static let header = ["date", "account", "value", "note"]
    public static let holdingsHeader = ["date", "account", "symbol", "name", "kind", "quantity", "price", "value", "cost_basis"]
    public static let maxBytes = PositionsCSV.maxBytes
    public static let maxRows = PositionsCSV.maxRows

    // MARK: - Export

    /// `date,account,value,note` — one row per VALUE-family point given (the caller leaves sample
    /// values out), oldest first (then account name, then id: a stable order). Balance updates are
    /// never exported here (ACC-18, ACC-GR-17: they would come back as investment values, or be
    /// refused for their sign); `balanceUpdatesLeftOut` counts them for the result line. `date` is
    /// the local day (`yyyy-MM-dd`), `value` a plain decimal. RFC 4180 like the transactions export.
    public static func export(valuations: [Valuation], accounts: [Account], calendar: Calendar) -> String {
        CSVCodec.encode(rows(valuations: valuations, accounts: accounts, calendar: calendar))
    }

    /// The values export's rows as text, header first (the CSV and the workbook's Values sheet, XLSX1).
    public static func rows(valuations: [Valuation], accounts: [Account], calendar: Calendar) -> [[String]] {
        let names = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let sorted = valuations.filter { $0.family == .value }.sorted { a, b in
            let (da, db) = (calendar.startOfDay(for: a.date), calendar.startOfDay(for: b.date))
            if da != db { return da < db }
            let (na, nb) = (names[a.accountId] ?? "", names[b.accountId] ?? "")
            if na != nb { return na < nb }
            return a.id.uuidString < b.id.uuidString
        }
        var rows = [header]
        for v in sorted {
            rows.append([TextParsing.ymdString(v.date, calendar: calendar), names[v.accountId] ?? "",
                         TextParsing.string(Valuation.normalize(v.value)), v.note])
        }
        return rows
    }

    /// `date,account,symbol,name,kind,quantity,price,value,cost_basis` — the holdings given (the caller
    /// leaves sample ones out), quantity / price / cost basis and kind EXACTLY as stored (P2-GR-8).
    /// Ordered like the values export, then by file row order. A holding whose value is gone (an
    /// orphan) has an empty date and comes last.
    public static func exportHoldings(holdings: [Holding], valuations: [Valuation], accounts: [Account],
                                      calendar: Calendar) -> String {
        CSVCodec.encode(holdingsRows(holdings: holdings, valuations: valuations, accounts: accounts, calendar: calendar))
    }

    /// The holdings export's rows as text, header first (the CSV and the workbook's Holdings sheet, XLSX1).
    public static func holdingsRows(holdings: [Holding], valuations: [Valuation], accounts: [Account],
                                    calendar: Calendar) -> [[String]] {
        let names = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // Only value-family points date a holding (ACC-GR-17); a holding can't belong to a balance
        // update (holdings come only from positions files), so none is lost by this.
        let byId = Dictionary(valuations.filter { $0.family == .value }.map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        let sorted = holdings.sorted { a, b in
            let (va, vb) = (byId[a.valuationId], byId[b.valuationId])
            switch (va, vb) {
            case (nil, .some): return false
            case (.some, nil): return true
            case let (.some(x), .some(y)):
                let (dx, dy) = (calendar.startOfDay(for: x.date), calendar.startOfDay(for: y.date))
                if dx != dy { return dx < dy }
            default: break
            }
            let (na, nb) = (names[a.accountId] ?? "", names[b.accountId] ?? "")
            if na != nb { return na < nb }
            if a.valuationId != b.valuationId { return a.valuationId.uuidString < b.valuationId.uuidString }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.id.uuidString < b.id.uuidString
        }
        var rows = [holdingsHeader]
        for h in sorted {
            rows.append([byId[h.valuationId].map { TextParsing.ymdString($0.date, calendar: calendar) } ?? "",
                         names[h.accountId] ?? "", h.symbol, h.name, h.kindRaw, h.quantityText, h.priceText,
                         TextParsing.string(h.value), h.costBasisText])
        }
        return rows
    }

    /// The balance updates `export` leaves out (ACC-18's result line: "14 balance updates are in
    /// backups only.").
    public static func balanceUpdatesLeftOut(_ valuations: [Valuation]) -> Int {
        valuations.filter { $0.family == .balance }.count
    }

    // MARK: - Import

    /// Reads a values file. Columns are matched case-insensitively (`_` = space), in any order;
    /// extra columns are ignored. Per line: a date (`yyyy-MM-dd` or `M/d/yyyy`, not after `now`'s
    /// day), an account name, a value ≥ 0 (`$ , +` and spaces allowed); else the line is skipped
    /// with its reason. Writes nothing; `ValuesImportPlan` decides what changes.
    public static func parse(text: String, preset: ValuesPreset, calendar: Calendar, now: Date) -> ValuesFile {
        if text.utf8.count > maxBytes {
            return ValuesFile(preset: preset, rows: [], skipped: [], failure: PositionsCSV.tooLargeMessage)
        }
        // Physical lines (like PositionsCSV): a skipped line's number is the one a text editor shows,
        // also after blank lines and multi-line quoted notes.
        let records = CSVCodec.records(text).filter { r in r.hasContent && !r.fields.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        if records.count > maxRows {
            return ValuesFile(preset: preset, rows: [], skipped: [],
                              failure: "This file has more than 20,000 rows, too many to import as values.")
        }
        guard let headerRow = records.first else {
            return ValuesFile(preset: preset, rows: [], skipped: [], failure: "The file is empty.")
        }
        let keys = headerRow.fields.map(PositionsCSV.headerKey)
        let names: (date: String, account: String, value: String, note: String?)
        switch preset {
        case .native: names = ("date", "account", "value", "note")
        case .monarchBalances: names = ("date", "account", "balance", nil)
        }
        guard let dateIndex = keys.firstIndex(of: names.date), let accountIndex = keys.firstIndex(of: names.account),
              let valueIndex = keys.firstIndex(of: names.value) else {
            let wanted = preset == .native ? "date, account and value" : "Date, Balance and Account"
            return ValuesFile(preset: preset, rows: [],
                              skipped: [SkippedRow(row: headerRow.line, reason: "The first row needs the columns \(wanted)")],
                              failure: "No values found in this file for the \(preset.displayName) format.")
        }
        let noteIndex = names.note.flatMap { keys.firstIndex(of: $0) }
        let today = calendar.startOfDay(for: now)

        var rows: [ValuesRow] = []
        var skipped: [SkippedRow] = []
        for record in records.dropFirst() {
            let line = record.line
            let fields = record.fields
            func cell(_ i: Int?) -> String {
                guard let i, i < fields.count else { return "" }
                return fields[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let dateText = cell(dateIndex)
            guard let day = TextParsing.isoDay(dateText, calendar: calendar) ?? TextParsing.usSlashDay(dateText, calendar: calendar) else {
                skipped.append(SkippedRow(row: line, reason: "Invalid date '\(dateText)'"))
                continue
            }
            guard calendar.startOfDay(for: day) <= today else {
                skipped.append(SkippedRow(row: line, reason: "The date \(dateText) is in the future"))
                continue
            }
            let account = MerchantSuggester.collapse(cell(accountIndex))
            guard !account.isEmpty else {
                skipped.append(SkippedRow(row: line, reason: "No account"))
                continue
            }
            let valueText = cell(valueIndex)
            let value: Decimal
            switch DecimalText.cell(valueText) {
            case .none:
                skipped.append(SkippedRow(row: line, reason: "No value"))
                continue
            case let .invalid(reason):
                skipped.append(SkippedRow(row: line, reason: "Value: \(reason)"))
                continue
            case let .number(text):
                guard let d = DecimalText.decimal(text) else {
                    skipped.append(SkippedRow(row: line, reason: "Value: Not a number: '\(valueText)'"))
                    continue
                }
                value = Valuation.normalize(d)
            }
            guard value >= 0 else {
                skipped.append(SkippedRow(row: line, reason: "A value can't be negative (\(valueText))"))
                continue
            }
            let start = calendar.startOfDay(for: day)
            let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start) ?? start
            // The note as written (not trimmed), so export → import keeps it exactly; blank → no note.
            let rawNote = noteIndex.flatMap { $0 < fields.count ? fields[$0] : nil } ?? ""
            let note = rawNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : rawNote
            rows.append(ValuesRow(line: line, day: noon, accountName: account, value: value, note: note))
        }
        let failure = rows.isEmpty ? "No values found in this file for the \(preset.displayName) format." : nil
        return ValuesFile(preset: preset, rows: rows, skipped: skipped, failure: failure)
    }
}

/// What a values import would change (PORT-P2-23, P2-GR-14). Pure. Existing values are never
/// overwritten unless the user chose the file's value for that row (default: keep yours); equal
/// values are no-ops; a value that has holdings is never offered; non-investment accounts are
/// skipped; for one account and day the file's later line wins.
public struct ValuesImportPlan: Hashable, Sendable {
    /// How a file's account name matches an account: case-insensitive, spaces collapsed.
    public static func nameKey(_ name: String) -> String { MerchantSuggester.collapse(name).lowercased() }

    /// A file line that adds a value (to an existing or a new account).
    public struct Addition: Hashable, Sendable {
        public var line: Int
        public var accountName: String
        /// nil = a new account (`newAccounts`, by name).
        public var accountId: UUID?
        public var day: Date
        public var value: Decimal
        public var note: String
    }

    /// A file line whose day already has a different value of yours.
    public struct Difference: Hashable, Sendable, Identifiable {
        public var line: Int
        public var accountName: String
        public var existing: Valuation
        public var fileValue: Decimal
        public var note: String
        /// The key the user's per-row choice is stored under.
        public var id: Int { line }
    }

    /// An account the file names that isn't in the app: created (unless the user skips it) as an
    /// investment account, kind guessed from the name (else Brokerage), owner Me.
    public struct NewAccount: Hashable, Sendable, Identifiable {
        public var name: String
        public var kind: InvestmentKind
        public var valueCount: Int
        public var id: String { name.lowercased() }
        /// "Chase Checking", "Visa", "Mortgage": values are for investments, so it starts switched off.
        public var looksLikeBankOrLoan: Bool { ValuesImportPlan.looksLikeBankOrLoan(name) }
        /// The preview names the guessed investment kind ("(Brokerage)") only for an account that will be
        /// created as one: a switched-off bank-looking account shows none (I2 NIT: "Chase Checking
        /// (Brokerage)" read as a claim about the user's checking account).
        public func showsGuessedKind(included: Bool) -> Bool { included || !looksLikeBankOrLoan }
    }

    /// A name that reads as a bank, card, cash, loan or property account (I2 review): a new account of
    /// that name starts switched off in the values preview ("Looks like a bank or loan account: values
    /// here are for investments") — the user may switch it on. Investment words win ("Health Savings
    /// HSA", "Brokerage Cash").
    public static func looksLikeBankOrLoan(_ name: String) -> Bool {
        let n = name.lowercased()
        let words = Set(n.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let investmentWords = ["401k", "401(k)", "403b", "ira", "roth", "hsa", "529", "brokerage", "invest", "crypto",
                               "coinbase", "bitcoin", "fidelity", "vanguard", "schwab", "robinhood", "etrade", "pension", "stock"]
        if investmentWords.contains(where: { words.contains($0) || ($0.count > 4 && n.contains($0)) }) { return false }
        if !words.isDisjoint(with: ["house", "home", "car", "auto", "property", "mortgage", "loan", "heloc", "vehicle"]) {
            return true
        }
        switch TransactionCSV.guessAccount(name).type {
        case .checking, .savings, .creditCard, .cash, .loan, .property: return true
        case .investment, .other: return false
        }
    }

    /// The new accounts switched off before the user chooses: those that look like bank or loan accounts.
    public var defaultSkippedNewAccounts: Set<String> { Set(newAccounts.filter(\.looksLikeBankOrLoan).map(\.id)) }

    public var additions: [Addition]
    /// Same day, same value (after cents): nothing to do — unless it is a sample value (`changes`
    /// adopts it as yours, backlog 7 decision 2026-11-08).
    public var alreadyThere: Int
    /// The ids of the values that are already there, in file order (`alreadyThere` of them).
    public var alreadyThereIds: [UUID] = []
    public var differences: [Difference]
    public var newAccounts: [NewAccount]
    /// The file's skipped lines plus the plan's own (non-investment account, has holdings, earlier
    /// duplicate, ambiguous name), by line.
    public var skipped: [SkippedRow]

    /// "3 to add · 2 already there · 1 differs".
    public var summary: String { summary(skippedNewAccounts: []) }

    /// The summary for the user's choices: additions to a switched-off new account are not counted.
    /// `sampleIds`: the store's sample values — a sample value isn't "yours", so the line says
    /// "sample data" for those (backlog 7): "0 to add · 2 already there (1 sample value becomes yours) ·
    /// 1 differs from the sample data".
    public func summary(skippedNewAccounts: Set<String>, sampleIds: Set<UUID> = []) -> String {
        let adding = additions(skippedNewAccounts: skippedNewAccounts).count
        var parts = ["\(adding) to add"]
        let adopted = alreadyThereIds.filter(sampleIds.contains).count
        parts.append(adopted == 0 ? "\(alreadyThere) already there"
                     : "\(alreadyThere) already there (\(adopted == 1 ? "1 sample value becomes" : "\(adopted) sample values become") yours)")
        let sample = differences.filter { sampleIds.contains($0.existing.id) }.count
        let yours = differences.count - sample
        func differ(_ n: Int) -> String { n == 1 ? "1 differs" : "\(n) differ" }
        switch (yours, sample) {
        case (_, 0): parts.append("\(differ(yours)) from yours")
        case (0, _): parts.append("\(differ(sample)) from the sample data")
        default: parts.append("\(differ(differences.count)) (\(yours) from yours, \(sample) from the sample data)")
        }
        return parts.joined(separator: " · ")
    }

    /// The differences section's header: "Different from yours (2)" / "… from the sample data (1)" /
    /// "… from yours or the sample data (3)".
    public func differencesHeader(sampleIds: Set<UUID> = []) -> String {
        let sample = differences.filter { sampleIds.contains($0.existing.id) }.count
        let whose = sample == 0 ? "yours" : sample == differences.count ? "the sample data" : "yours or the sample data"
        return "Different from \(whose) (\(differences.count))"
    }

    /// The differences section's footer.
    public func differencesFooter(sampleIds: Set<UUID> = []) -> String {
        guard differences.contains(where: { sampleIds.contains($0.existing.id) }) else {
            return "Each value stays as you have it unless you switch it on to use the file's value."
        }
        return "Each value stays as it is unless you switch it on to use the file's value. A sample value you switch "
            + "on becomes yours; one you keep stays sample data."
    }

    /// The "keep all" side of the differences toggle: "Keep yours for all 2" / "Keep the sample values
    /// for all 1" / "Keep the current values for all 3".
    public func keepAllTitle(sampleIds: Set<UUID> = []) -> String {
        let sample = differences.filter { sampleIds.contains($0.existing.id) }.count
        let what = sample == 0 ? "yours" : sample == differences.count ? "the sample values" : "the current values"
        return "Keep \(what) for all \(differences.count)"
    }

    /// The additions that would be written: those to an existing account, and those to a new account
    /// the user did not switch off (`NewAccount.id`).
    public func additions(skippedNewAccounts: Set<String>) -> [Addition] {
        guard !skippedNewAccounts.isEmpty else { return additions }
        return additions.filter { $0.accountId != nil || !skippedNewAccounts.contains($0.accountName.lowercased()) }
    }

    /// One line of the preview's "To add" list: an account (by id, a new one by name) and its values.
    public struct AdditionGroup: Hashable, Sendable, Identifiable {
        /// The first spelling in the file (an existing account: its name).
        public var name: String
        /// nil = a new account.
        public var accountId: UUID?
        public var count: Int
        public var firstDay: Date
        public var lastDay: Date
        public var isNew: Bool { accountId == nil }
        public var id: String { accountId?.uuidString ?? "new|" + ValuesImportPlan.nameKey(name) }
    }

    /// The additions to be written, grouped by account (`accountId`, else the name key), in the
    /// order the file first names each account.
    public func additionGroups(skippedNewAccounts: Set<String> = []) -> [AdditionGroup] {
        var order: [String] = []
        var groups: [String: AdditionGroup] = [:]
        for a in additions(skippedNewAccounts: skippedNewAccounts) {
            let key = a.accountId?.uuidString ?? "new|" + Self.nameKey(a.accountName)
            if var g = groups[key] {
                g.count += 1
                g.firstDay = min(g.firstDay, a.day)
                g.lastDay = max(g.lastDay, a.day)
                groups[key] = g
            } else {
                order.append(key)
                groups[key] = AdditionGroup(name: a.accountName, accountId: a.accountId, count: 1,
                                            firstDay: a.day, lastDay: a.day)
            }
        }
        return order.compactMap { groups[$0] }
    }

    /// Why applying would change nothing, for the preview's hint under a disabled Import; nil when
    /// the choices do change something.
    public func nothingToChangeHint(useFileFor: Set<Int> = [], skippedNewAccounts: Set<String> = [],
                                    sampleIds: Set<UUID> = []) -> String? {
        let adding = additions(skippedNewAccounts: skippedNewAccounts)
        guard adding.isEmpty, differences.allSatisfy({ !useFileFor.contains($0.line) }),
              !alreadyThereIds.contains(where: sampleIds.contains) else { return nil }
        if additions.isEmpty && differences.isEmpty && alreadyThere == 0 {
            return "Nothing to import: every line was skipped (see Skipped lines)."
        }
        if !additions.isEmpty && differences.isEmpty {
            return "Nothing to import: the new accounts are switched off."
        }
        if differences.contains(where: { sampleIds.contains($0.existing.id) }) {
            return "Nothing to change: every value is already there or kept as it is."
        }
        return "Nothing to change: every value is already there or kept as yours."
    }

    /// Exactly what applying the plan writes, for the user's choices: the differences whose line is
    /// in `useFileFor` (default none = keep yours), and the new accounts not in `skippedNewAccounts`.
    public struct Changes: Hashable, Sendable {
        public var newAccounts: [Account]
        public var inserts: [Valuation]
        public var updates: [Valuation]
        /// Sample values equal to the file's: only their sample flag is cleared (they become yours;
        /// value, day, note and source unchanged) — the file says they are yours, and a sample value
        /// is removed by Clear sample data and left out of backups (backlog 7 decision 2026-11-08).
        public var adopt: [UUID]
        public var isEmpty: Bool { inserts.isEmpty && updates.isEmpty && adopt.isEmpty }

        public init(newAccounts: [Account], inserts: [Valuation], updates: [Valuation], adopt: [UUID] = []) {
            self.newAccounts = newAccounts
            self.inserts = inserts
            self.updates = updates
            self.adopt = adopt
        }
    }

    /// `sampleIds`: the store's sample values; those already there become `adopt`.
    public func changes(useFileFor: Set<Int> = [], skippedNewAccounts: Set<String> = [], sampleIds: Set<UUID> = [],
                        accounts: [Account], calendar: Calendar, now: Date) -> Changes {
        var nextSort = (accounts.map(\.sortOrder).max() ?? -1) + 1
        var created: [String: Account] = [:]
        var newAccountsOut: [Account] = []
        for n in newAccounts where !skippedNewAccounts.contains(n.id) {
            let a = Account(name: n.name, type: .investment, sortOrder: nextSort, createdAt: now, owner: .me,
                            investmentKindRaw: n.kind.rawValue)
            nextSort += 1
            created[n.id] = a
            newAccountsOut.append(a)
        }
        var inserts: [Valuation] = []
        for a in additions {
            guard let accountId = a.accountId ?? created[a.accountName.lowercased()]?.id else { continue }
            inserts.append(ValueHistory.upsert(value: a.value, day: a.day, accountId: accountId, note: a.note,
                                               source: Valuation.valuesFileSource, existing: [], calendar: calendar, now: now))
        }
        // Accounts with no value left to add are not created.
        let used = Set(inserts.map(\.accountId))
        newAccountsOut = newAccountsOut.filter { used.contains($0.id) }
        var updates: [Valuation] = []
        for d in differences where useFileFor.contains(d.line) {
            var v = d.existing
            v.value = Valuation.normalize(d.fileValue)
            // The user's note is never changed: the file's note is used only when theirs is empty
            // (Guardrails review, P2b): a note is the user's text, and the preview shows only values.
            if v.note.isEmpty { v.note = d.note }
            v.sourceRaw = Valuation.valuesFileSource
            v.updatedAt = now
            updates.append(v)
        }
        return Changes(newAccounts: newAccountsOut, inserts: inserts, updates: updates,
                       adopt: alreadyThereIds.filter(sampleIds.contains))
    }

    public static func make(file: ValuesFile, accounts: [Account], valuations: [Valuation], holdings: [Holding],
                            calendar: Calendar) -> ValuesImportPlan {
        var skipped = file.skipped
        // In-file duplicates: the later line wins.
        var lastLine: [String: Int] = [:]
        func key(_ r: ValuesRow) -> String { "\(r.accountName.lowercased())|\(calendar.startOfDay(for: r.day).timeIntervalSince1970)" }
        for r in file.rows { lastLine[key(r)] = r.line }
        var byName: [String: [Account]] = [:]
        for a in accounts { byName[Self.nameKey(a.name), default: []].append(a) }
        let withHoldings = Set(holdings.map(\.valuationId))
        // Existing values by account and day, built once (O(values)), instead of filtering every
        // value for each file row. `ValueHistory.existing` still picks the winner of that day.
        var byAccountDay: [UUID: [Date: [Valuation]]] = [:]
        // Value-family points only (ACC-GR-13 / -16): a values file never compares with, replaces or
        // counts a balance update.
        for v in valuations where v.family == .value {
            byAccountDay[v.accountId, default: [:]][calendar.startOfDay(for: v.date), default: []].append(v)
        }

        var additions: [Addition] = []
        var differences: [Difference] = []
        var same = 0
        var sameIds: [UUID] = []
        var newCounts: [String: (name: String, count: Int)] = [:]
        var newOrder: [String] = []
        for r in file.rows {
            if let later = lastLine[key(r)], later != r.line {
                skipped.append(SkippedRow(row: r.line, reason: "Line \(later) has a later value for \(r.accountName) on this day"))
                continue
            }
            let matches = byName[r.accountName.lowercased()] ?? []
            let investments = matches.filter { $0.type == .investment }
            if matches.isEmpty {
                let id = r.accountName.lowercased()
                if newCounts[id] == nil { newOrder.append(id); newCounts[id] = (r.accountName, 0) }
                newCounts[id]!.count += 1
                additions.append(Addition(line: r.line, accountName: r.accountName, accountId: nil, day: r.day,
                                          value: r.value, note: r.note))
                continue
            }
            guard !investments.isEmpty else {
                skipped.append(SkippedRow(row: r.line, reason: "\(matches[0].name) is not an investment account"))
                continue
            }
            // More than one investment account of that name (archived or not) is ambiguous: an
            // active one "winning" would pour an archived account's history (this app's own export)
            // into it unseen. A single archived match may be backfilled — unlike a positions import,
            // which refuses archived targets, a values file is history (export → import is lossless).
            let pool = investments
            guard pool.count == 1 else {
                skipped.append(SkippedRow(row: r.line, reason: "More than one account is named \(r.accountName)"))
                continue
            }
            let account = pool[0]
            let sameDay = byAccountDay[account.id]?[calendar.startOfDay(for: r.day)] ?? []
            if let existing = ValueHistory.existing(accountId: account.id, family: .value, day: r.day,
                                                    valuations: sameDay, calendar: calendar) {
                if Valuation.normalize(existing.value) == r.value {
                    same += 1
                    sameIds.append(existing.id)
                } else if withHoldings.contains(existing.id) {
                    skipped.append(SkippedRow(row: r.line, reason: "Has holdings from a file; re-import positions instead"))
                } else {
                    differences.append(Difference(line: r.line, accountName: account.name, existing: existing,
                                                  fileValue: r.value, note: r.note))
                }
                continue
            }
            additions.append(Addition(line: r.line, accountName: account.name, accountId: account.id, day: r.day,
                                      value: r.value, note: r.note))
        }
        let newAccounts = newOrder.map { id in
            NewAccount(name: newCounts[id]!.name, kind: PositionsImportPlan.guessedKind(forNewAccountNamed: newCounts[id]!.name),
                       valueCount: newCounts[id]!.count)
        }
        skipped.sort { $0.row < $1.row }
        return ValuesImportPlan(additions: additions, alreadyThere: same, alreadyThereIds: sameIds, differences: differences,
                                newAccounts: newAccounts, skipped: skipped)
    }
}
