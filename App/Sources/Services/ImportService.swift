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
    /// Source key → account id (I2, "Which account?", IMP-9; JSON `ImportAccountMap`). Written only
    /// after an import's save; Undo prunes it (IMP-30e).
    static let accountMapKey = "importAccountMap"
    /// Header signature → remembered column mapping (I2, IMP-34; JSON `ImportLayoutStore`). Written
    /// only after an import (transactions or values) saved with that mapping.
    static let layoutsKey = "importLayouts"
    /// MERCH1: ids of the accounts the one-time "names look like bank text" line was shown for (JSON
    /// array of UUID strings). Written only after an import's save, when the line is shown; an
    /// unreadable value reads as none and is replaced then.
    static let namesHintKey = "merchantCleanHintShown"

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
        /// I3: the sheet of an `.xlsx` the user chose ("Which sheet?"); nil = the only one with data.
        var sheet: String? = nil

        /// An `.xlsx` read as `table`, handed to the positions / values readers as its CSV text (IMP-36).
        func asText(_ table: ImportTable) -> PickedFile {
            table.encoding == .xlsx ? PickedFile(fileName: fileName, data: Data(table.text.utf8)) : self
        }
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
                              partnerName: settings.first?.partnerName ?? "",
                              // A2: balances follow balance updates; anchored accounts get no Keep
                              // today's balance (ACC-17). Read only.
                              valuations: try ValuationService.allPoints(context: context),
                              // I4: a bank download in another currency is refused.
                              currencyCode: settings.first?.currencyCode ?? Money.defaultCurrencyCode)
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
        /// The default choices and their plan (made off the main actor by `prepare`; "Which account?"
        /// answers replace it, `answering(_:)`).
        private(set) var initialPlanned: PlannedImport
        /// "Today" for the plan (future dates, two-digit years).
        let now: Date
        /// Per transactions file: the column mapping it was read with (I2, IMP-33/34), nil for a known format.
        var layouts: [ImportLayout?] = []
        /// IMP-9: one "Which account?" question per single-account source (empty = none to ask).
        var accountQuestions: [AccountQuestion] = []
        /// I4 part 2a: indexes of the files (mixed OFX) whose investment positions this import leaves out.
        var positionsLeftOut: [Int] = []

        var initialChoices: ImportChoices { initialPlanned.choices }
        var initialPlan: ImportPlan { initialPlanned.plan }

        /// The first file (the preview's title line when there is one file).
        var file: PickedFile { files[0] }
        var format: ImportFormat { formats[0] }
        /// Every file of the import, balances file last (the undo line names them all).
        var fileNames: [String] { files.map(\.fileName) + (balancesFile.map { [$0.fileName] } ?? []) }

        var planFiles: [ImportPlanFile] {
            files.indices.map { i in
                // A mapping with a column still guessed flags every row of its file (IMP-29).
                ImportPlanFile(name: files[i].fileName, format: formats[i], rows: parsed[i].rows, unreadable: parsed[i].errors,
                               flagsEveryRow: layouts.indices.contains(i) ? layouts[i].map(\.hasGuesses) : nil)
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

        /// The same session starting from `choices` (the "Which account?" answers). Pure; call off the main actor.
        func answering(_ choices: ImportChoices) -> Session {
            var copy = self
            copy.initialPlanned = planned(choices)
            return copy
        }

        /// The kind each file was read as ("Change" re-reads the others the same way).
        var kinds: [ImportKind] {
            formats.indices.map { i in
                if layouts.indices.contains(i), let l = layouts[i] { return .layout(l) }
                return .transactions(formats[i])
            }
        }
    }

    /// IMP-9: where the rows of a single-account file go. Asked once per source key; the answer is
    /// remembered after the import's save (`importAccountMap`).
    struct AccountQuestion: Identifiable, Sendable, Hashable {
        /// `<layout id>[:<last 4>]`.
        let sourceKey: String
        /// The file account all its rows carry (`ImportFileAccount.id`).
        let fileAccountId: String
        /// "New account…" name: "Account …1234", else the file's name.
        let defaultName: String
        let defaultType: AccountType
        let lastFour: String?
        let fileNames: [String]
        let rowCount: Int
        /// The remembered account (still there, not archived) or the one account whose name has the last 4.
        let preselected: UUID?
        let preselection: ImportAccountMap.Preselection?
        var id: String { sourceKey }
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
        /// I2: tell the app which column is which (IMP-33) — a wide values sheet goes straight here, prefilled.
        case mapping(PickedFile, ImportTable, ImportLayout)
        /// I2: a wide values sheet read with a confirmed layout (IMP-46) → the values preview.
        case wideValues(PickedFile, ImportLayout, ValuesFile)
        case refused(ImportRefusal)
        /// Several files that can't be one import, in words (names the file).
        case failed(String)
        /// I3: an `.xlsx` with several sheets that have data: "Which sheet?" (workbook order).
        case chooseSheet(PickedFile, names: [String])
        /// BUDIMP1: a budget file (YNAB plan, Monarch budget, a category + amount sheet) → the budget preview.
        case budgets(PickedFile, ImportTable, BudgetLayout)
    }

    /// Detects (or uses `kind`), parses and plans one file. Pure: reads nothing but its arguments.
    static func prepare(_ file: PickedFile, kind forced: ImportKind? = nil, existing: ImportExisting,
                        now: Date = Date(), remembered: Remembered = Remembered(), positionsFirst: Bool = false) -> Prepared {
        prepare([file], kinds: [forced], existing: existing, now: now, remembered: remembered, positionsFirst: positionsFirst)
    }

    /// I4 part 2a: the transactions preview's line for a mixed OFX whose investment positions it leaves out.
    static let investmentPositionsLeftOut = "This file also has investment positions — import it again from Update Values to add them."

    /// The remembered choices `prepare` uses (read once on the main actor: `rememberedChoices()`).
    struct Remembered: Sendable {
        var layouts: ImportLayoutStore?
        var accountMap: ImportAccountMap?
    }

    /// One or several files (IMP-45). One file: the transactions preview, a positions / values preview
    /// or a question. Several: every file must be a transactions file (each its own detected format)
    /// or one Monarch balances file (IMP-38); anything else is refused naming the file — nothing is
    /// planned from a guess. `kinds[i]` forces file i's format ("Change"). Pure.
    /// I4 part 2a: an OFX with investment positions goes to the positions preview when it has no bank or
    /// card transactions, or when `positionsFirst` (the flow started from Update Values); a mixed file
    /// otherwise imports its bank part and the preview says the positions were left out.
    static func prepare(_ files: [PickedFile], kinds: [ImportKind?], existing: ImportExisting, now: Date = Date(),
                        remembered: Remembered = Remembered(), positionsFirst: Bool = false) -> Prepared {
        guard !files.isEmpty else { return .refused(.empty) }
        let several = files.count > 1
        var transactionFiles: [(file: PickedFile, format: ImportFormat, parsed: ImportParseResult, layout: ImportLayout?)] = []
        var singleAccountNames: [String: String] = [:]           // source key → the file account name its rows carry
        var questions: [String: (key: String, name: String, type: AccountType, lastFour: String?, files: [String])] = [:]
        var questionOrder: [String] = []
        var balancesFile: PickedFile?
        var balances: [ImportBalanceRow] = []
        var positionsLeftOut: [Int] = []
        for (index, file) in files.enumerated() {
            let table: ImportTable
            switch ImportReader.read(file.data, fileName: file.fileName, sheet: file.sheet) {
            case let .success(t): table = t
            case let .failure(.severalSheets(names)):
                return several ? .failed("\(file.fileName) has several sheets with data. Import it on its own to choose one.")
                    : .chooseSheet(file, names: names)
            case let .failure(refusal): return several ? .failed("\(file.fileName): \(refusal.message)") : .refused(refusal)
            }
            var kind: ImportKind
            var fromMemory = false
            if let forced = kinds.indices.contains(index) ? kinds[index] : nil {
                kind = forced
            } else {
                switch ImportDetector.decide(ImportDetector.detect(table, fileName: file.fileName)) {
                case let .use(k):
                    kind = k
                    // I3: a header the user mapped themselves is read their way, before a best known preset.
                    if case let .transactions(f) = k, f.preset != nil,
                       let layout = remembered.layouts?.layout(for: table, calendar: calendar, now: now) {
                        kind = .layout(layout)
                        fromMemory = true
                    }
                case let .ask(candidates):
                    // BUDIMP1: a budget file (no transactions layout fits strongly) goes to the budget preview.
                    if !candidates.contains(where: \.strong), let budget = BudgetImport.detect(table) {
                        if several {
                            return .failed("\(file.fileName) is a budget file. Import it on its own (or from Budgets → Import budgets…).")
                        }
                        return .budgets(file, table, budget)
                    }
                    // IMP-34: a header the user mapped before is read the same way, without asking.
                    if let layout = remembered.layouts?.layout(for: table, calendar: calendar, now: now) {
                        kind = .layout(layout)
                        fromMemory = true
                    } else if several {
                        return .failed("My Private Tally doesn't know the layout of \(file.fileName). Import it on its own to "
                                       + "choose its format.")
                    } else if candidates.isEmpty, let shape = WideSheet.detect(table, calendar: calendar, now: now) {
                        // IMP-46: a wide values sheet — the mapping screen, prefilled from its shape.
                        return .mapping(file.asText(table), table, wideSuggestion(table, shape: shape))
                    } else {
                        return .ask(file, candidates: candidates, firstLine: table.firstLine)
                    }
                }
            }
            // A remembered (or chosen) layout re-checks the file's own evidence: dates and decimal marks
            // the file proves win; an order the file needs but the layout doesn't know → the mapping screen.
            if case let .layout(stored) = kind {
                var layout = stored
                switch ImportLayout.dateDecision(table, layout: layout) {
                case let .decided(order): layout.dateOrder = order
                case .ask: if layout.dateOrder == nil { return several ? .failed(oneAtATimeLayout(file.fileName)) : .mapping(file, table, layout) }
                case .notNeeded: break
                }
                // Month-only dates need the user's first / last day (never a guess).
                if ImportLayout.needsMonthDay(table, layout: layout), layout.monthDay == nil {
                    return several ? .failed(oneAtATimeLayout(file.fileName)) : .mapping(file, table, layout)
                }
                // A decimal comma the numbers prove wins; an ambiguous `;` file keeps the layout's answer.
                if case .decided(.comma) = ImportLayout.markDecision(table, layout: layout) { layout.decimalMark = .comma }
                // A remembered layout of only generic columns (Date, Description, Amount) could be another
                // bank's: the sign is asked again with this file's own rows, unless its source (last 4) matches.
                if fromMemory, layout.kind == .transactions, layout.column(.amount) != nil, ImportLayout.isGeneric(table) {
                    let lastFour = ImportAccountMap.lastFour(fileName: file.fileName)
                    let key = ImportAccountMap.sourceKey(formatId: "layout-" + ImportLayout.shortId(layout.signature), lastFour: lastFour)
                    let matched = !layout.isMultiAccount && lastFour != nil && remembered.accountMap?.entries[key] != nil
                    if !matched {
                        layout.purchases = nil
                        return several ? .failed("\(file.fileName): import it on its own to confirm how its amounts are signed.")
                            : .mapping(file, table, layout)
                    }
                }
                kind = .layout(layout)
            }
            switch kind {
            case let .layout(layout):
                guard layout.kind == .transactions else {
                    if several { return .failed(oneAtATime(file.fileName)) }
                    return .wideValues(file.asText(table), layout, WideSheet.values(table, layout: layout, calendar: calendar, now: now))
                }
                var single = ""
                if !layout.isMultiAccount {
                    let lastFour = ImportAccountMap.lastFour(fileName: file.fileName)
                    let key = ImportAccountMap.sourceKey(formatId: "layout-" + ImportLayout.shortId(layout.signature), lastFour: lastFour)
                    if let name = singleAccountNames[key] {
                        single = name
                        questions[key]?.files.append(file.fileName)
                    } else {
                        var name = ImportAccountMap.defaultAccountName(fileName: file.fileName, lastFour: lastFour)
                        let taken = Set(singleAccountNames.values.map(ImportPlan.fileAccountKey))
                        var n = 2
                        let base = name
                        while taken.contains(ImportPlan.fileAccountKey(name)) { name = "\(base) \(n)"; n += 1 }
                        singleAccountNames[key] = name
                        single = name
                        questions[key] = (key, name, ImportAccountMap.guessedType(forFileNamed: file.fileName, accountName: name),
                                          lastFour, [file.fileName])
                        questionOrder.append(key)
                    }
                }
                let parsed = ImportParser.parse(table, layout: layout, singleAccountName: single, calendar: calendar, now: now,
                                                file: transactionFiles.count)
                if let message = parsed.missingColumnsMessage(.custom) {
                    return several ? .failed("\(file.fileName): \(message)") : .missingColumns(file, message: message)
                }
                transactionFiles.append((file, .custom, parsed, layout))
            case let .positions(preset):
                if several { return .failed(oneAtATime(file.fileName)) }
                return .positions(file.asText(table), preset)
            case let .values(preset):
                guard several, preset == .monarchBalances else {
                    if several { return .failed(oneAtATime(file.fileName)) }
                    return .values(file.asText(table), preset)
                }
                guard balancesFile == nil else { return .failed("Pick one Monarch balances file at a time.") }
                balancesFile = file
                balances += ImportParser.balances(table, calendar: calendar, now: now, file: index).rows
            case let .transactions(format) where format.isBankFile && table.bankFile != nil:
                // I4: an OFX / QFX / QIF download: one "Which account?" per account in it (IMP-9), keyed
                // `ofx:<last 4>` / `qif:<account name>`; another currency than the app's is refused.
                let bank = table.bankFile!
                // I4 part 2a: an investment OFX → the existing positions preview (same plan, one save).
                if bank.hasInvestmentPositions, !bank.hasTransactions || positionsFirst {
                    if several { return .failed(oneAtATime(file.fileName)) }
                    if let code = bank.investmentForeignCurrency(appCurrency: existing.currencyCode) {
                        return .refused(.otherCurrency(file: code, app: existing.currencyCode.uppercased()))
                    }
                    return .positions(file, .ofx)
                }
                if bank.hasInvestmentPositions { positionsLeftOut.append(transactionFiles.count) }
                if let code = bank.foreignCurrency(appCurrency: existing.currencyCode) {
                    let refusal = ImportRefusal.otherCurrency(file: code, app: existing.currencyCode.uppercased())
                    return several ? .failed("\(file.fileName): \(refusal.message)") : .refused(refusal)
                }
                var names: [String] = []
                for statement in bank.statements {
                    let key = bank.sourceKey(statement, fileName: file.fileName)
                    if let name = singleAccountNames[key] {
                        names.append(name)
                        if questions[key]?.files.contains(file.fileName) == false { questions[key]?.files.append(file.fileName) }
                        continue
                    }
                    var name = statement.defaultName(institution: bank.institution, fileName: file.fileName)
                    let taken = Set(singleAccountNames.values.map(ImportPlan.fileAccountKey))
                    var n = 2
                    let base = name
                    while taken.contains(ImportPlan.fileAccountKey(name)) { name = "\(base) \(n)"; n += 1 }
                    singleAccountNames[key] = name
                    names.append(name)
                    questions[key] = (key, name, statement.accountType,
                                      statement.lastFour ?? (bank.kind == .qif && !statement.accountName.isEmpty ? nil
                                                                : ImportAccountMap.lastFour(fileName: file.fileName)),
                                      [file.fileName])
                    questionOrder.append(key)
                }
                let parsed = BankFileParser.parse(bank, format: format, accountNames: names, fileName: file.fileName,
                                                  calendar: calendar, now: now, file: transactionFiles.count)
                balances += parsed.balances
                transactionFiles.append((file, format, parsed, nil))
            case let .transactions(format):
                // I3: a bank or card download is one account's: "Which account?" (IMP-9), keyed by
                // `<format id>[:<last 4>]` (last 4 from its card-number column, else the file name).
                var single = ""
                if !format.isMultiAccount, let preset = format.preset {
                    let lastFour = ImportPresets.lastFour(table, format: format) ?? ImportAccountMap.lastFour(fileName: file.fileName)
                    let key = ImportAccountMap.sourceKey(formatId: format.id, lastFour: lastFour)
                    if let name = singleAccountNames[key] {
                        single = name
                        questions[key]?.files.append(file.fileName)
                    } else {
                        var name = lastFour.map { "\(preset.accountName) …\($0)" } ?? preset.accountName
                        let taken = Set(singleAccountNames.values.map(ImportPlan.fileAccountKey))
                        var n = 2
                        let base = name
                        while taken.contains(ImportPlan.fileAccountKey(name)) { name = "\(base) \(n)"; n += 1 }
                        singleAccountNames[key] = name
                        single = name
                        questions[key] = (key, name, preset.isCard ? .creditCard : .checking, lastFour, [file.fileName])
                        questionOrder.append(key)
                    }
                }
                let parsed = ImportParser.parse(table, format: format, calendar: calendar, now: now, file: transactionFiles.count,
                                                singleAccountName: single)
                if let message = parsed.missingColumnsMessage(format) {
                    return several ? .failed("\(file.fileName): \(message)") : .missingColumns(file, message: message)
                }
                // YNAB's Starting Balance rows: starting balances of the accounts the import creates (IMP-38 rules).
                balances += parsed.balances
                transactionFiles.append((file, format, parsed, nil))
            }
        }
        guard !transactionFiles.isEmpty else {
            return .failed("A balances file sets the starting balances of the accounts a transactions file creates: pick it "
                           + "together with the transactions, or on its own to import investment values.")
        }
        if transactionFiles.allSatisfy({ $0.parsed.rows.isEmpty && $0.parsed.errors.isEmpty }) { return .refused(.empty) }
        let rows = transactionFiles.flatMap(\.parsed.rows)
        let accounts = ImportPlan.fileAccounts(rows: rows, existing: existing)
        var choices = ImportPlan.defaultChoices(fileAccounts: accounts)
        // IMP-9: a single-account file's rows go nowhere until "Which account?" is answered — never
        // into an account picked by its name (only the remembered answer or a unique last-4 match is
        // preselected, and the question shows it).
        let accountQuestions: [AccountQuestion] = questionOrder.compactMap { key in
            guard let q = questions[key] else { return nil }
            let fileAccountId = ImportPlan.fileAccountKey(q.name)
            let pre = ImportAccountMap.preselect(sourceKey: key, lastFour: q.lastFour, map: remembered.accountMap,
                                                 accounts: existing.accounts)
            choices.targets[fileAccountId] = pre.map { .existing($0.accountId) } ?? .skip
            // IMP-8: Partner only from the file's own card-member column (every value the partner's name).
            let owner = accounts.first { $0.id == fileAccountId }?.guessedOwner ?? .me
            choices.newAccounts[fileAccountId] = ImportNewAccount(name: q.name, type: q.type, owner: owner)
            return AccountQuestion(sourceKey: key, fileAccountId: fileAccountId, defaultName: q.name, defaultType: q.type,
                                   lastFour: q.lastFour, fileNames: q.files,
                                   rowCount: rows.filter { ImportPlan.fileAccountKey($0.accountName) == fileAccountId }.count,
                                   preselected: pre?.accountId, preselection: pre?.reason)
        }
        let planFiles = transactionFiles.map {
            ImportPlanFile(name: $0.file.fileName, format: $0.format, rows: $0.parsed.rows, unreadable: $0.parsed.errors,
                           flagsEveryRow: $0.layout.map(\.hasGuesses))
        }
        let plan = ImportPlan.make(files: planFiles, balances: balances, choices: choices, existing: existing,
                                   calendar: calendar, now: now)
        let sessionId = UUID()
        var session = Session(id: sessionId, files: transactionFiles.map(\.file), formats: transactionFiles.map(\.format),
                              parsed: transactionFiles.map(\.parsed), balancesFile: balancesFile, balances: balances,
                              existing: existing, fingerprint: existing.fingerprint, fileAccounts: accounts,
                              initialPlanned: PlannedImport(sessionId: sessionId, choices: choices, plan: plan), now: now)
        session.layouts = transactionFiles.map(\.layout)
        session.accountQuestions = accountQuestions
        session.positionsLeftOut = positionsLeftOut
        return .transactions(session)
    }

    /// The mapping screen's start for a wide values sheet (IMP-46): its shape (a guess the screen marks),
    /// totals off, the date order and decimal mark only from the sheet's own evidence.
    static func wideSuggestion(_ table: ImportTable, shape: (kind: ImportLayoutKind, labelColumn: Int)) -> ImportLayout {
        var layout = ImportLayout(signature: ImportLayout.signature(of: table, kind: shape.kind, calendar: calendar, now: Date()),
                                  kind: shape.kind, guessed: ["kind"], labelColumn: shape.labelColumn)
        layout.skipped = WideSheet.defaultSkipped(table, layout: layout)
        layout.dateOrder = ImportLayout.decidedOrder(table, layout: layout)
        layout.decimalMark = ImportLayout.decidedMark(table, layout: layout)
        return layout
    }

    static func oneAtATimeLayout(_ fileName: String) -> String {
        "\(fileName)'s dates can be read two ways. Import it on its own to choose."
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
        /// SORT1: the added rows that have no category (never transfers), for "Sort 43 without a category…".
        var uncategorizedIds: [UUID] = []

        /// "Sort 43 without a category…" (nil when every added row has one).
        var sortLine: String? {
            guard !uncategorizedIds.isEmpty else { return nil }
            return "Sort \(uncategorizedIds.count.formatted()) without a category…"
        }
        /// MERCH1: the account (once per account) whose names look like bank text after this import.
        var rawNamesAccount: String? = nil

        /// "Names in Chase card …1234 look like bank text — tidy them in Transactions: Select, then Names."
        var namesLine: String? {
            rawNamesAccount.map { "Names in \($0) look like bank text — tidy them in Transactions: Select, then Names." }
        }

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
        // A data operation: a running automatic backup is cancelled, none starts (AB-16).
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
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

        // 6. I2: the mapping(s) and the "Which account?" answers are remembered only now, after the
        //    save (the preview writes nothing, IMP-GR-1; a failed save remembers nothing).
        rememberLayouts(session.layouts.compactMap { $0 }, at: importTime)
        var answers: [String: UUID] = [:]
        for q in session.accountQuestions {
            switch choices.targets[q.fileAccountId] {
            case let .existing(id)?: answers[q.sourceKey] = id
            case .new?: if let line = plan.newAccounts.first(where: { $0.fileAccountId == q.fileAccountId }) { answers[q.sourceKey] = line.account.id }
            default: break
            }
        }
        rememberAccounts(answers)

        let createdFor = Set(plan.newAccounts.map(\.fileAccountId))
        let used = plan.accountIds
        let nothing = plan.fileAccounts.filter { fa in
            switch choices.targets[fa.id] ?? .new {
            case .skip: return false
            case .new: return !createdFor.contains(fa.id)
            case let .existing(id): return !used.contains(id)
            }
        }.count
        var result = ApplyResult(inserted: plan.transactions.count, accountCount: plan.accountIds.count,
                                 firstDay: plan.summary.firstDay, lastDay: plan.summary.lastDay,
                                 newRecurringSuggestions: 0, undoAvailable: undoAvailable, fileAccountsWithNothing: nothing,
                                 uncategorizedIds: inserted.filter { $0.type != .transfer && $0.categoryId == nil }.map(\.id))
        result.rawNamesAccount = rawNamesHint(inserted: inserted, before: current.transactions,
                                              names: names.merging(createdAccounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
        let check = RecurringCheck(before: current.transactions, after: current.transactions + inserted, rules: rules,
                                   dismissed: dismissedSuggestions, now: now)
        return (result, check)
    }

    /// MERCH1: after a save, the first account this import added expenses or income to whose names
    /// (its newest 300 rows) mostly look like bank text and that wasn't named before — once per
    /// account, remembered in `namesHintKey`.
    static func rawNamesHint(inserted: [FinanceCore.Transaction], before: [FinanceCore.Transaction],
                             names: [UUID: String]) -> String? {
        var order: [UUID] = []
        for t in inserted where t.type != .transfer && !order.contains(t.accountId) { order.append(t.accountId) }
        guard !order.isEmpty else { return nil }
        let shown = Set((try? JSONDecoder().decode([String].self, from: defaults.data(forKey: namesHintKey) ?? Data())) ?? [])
        for id in order where !shown.contains(id.uuidString) {
            let rows = (before + inserted).filter { $0.accountId == id && $0.type != .transfer }
                .sorted { $0.date > $1.date }.prefix(300)
            guard MerchantCleaner.mostlyRaw(rows.map(\.merchant)) else { continue }
            if let data = try? JSONEncoder().encode((shown.union([id.uuidString])).sorted()) {
                defaults.set(data, forKey: namesHintKey)
            }
            return names[id] ?? "this account"
        }
        return nil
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
        // A data operation: a running automatic backup is cancelled, none starts (AB-16).
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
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
        guard !removed.isEmpty, var map = ImportAccountMap.read(defaults.data(forKey: accountMapKey)).value else { return }
        let before = map.entries.count
        map.entries = map.entries.filter { !removed.contains($0.value) }
        if map.entries.count != before, let data = map.encoded() { defaults.set(data, forKey: accountMapKey) }
    }

    // MARK: - Remembered choices (I2: `importLayouts`, `importAccountMap`)

    /// What `prepare` may use. Reads only; a value this build can't read counts as none (and is kept).
    static func rememberedChoices() -> Remembered {
        Remembered(layouts: ImportLayoutStore.read(defaults.data(forKey: layoutsKey)).value,
                   accountMap: ImportAccountMap.read(defaults.data(forKey: accountMapKey)).value)
    }

    /// IMP-34: remembers confirmed layouts after an import saved with them (transactions here, values
    /// in the values flow). A newer build's value is never rewritten; a damaged one is replaced.
    static func rememberLayouts(_ layouts: [ImportLayout], at time: Date) {
        guard !layouts.isEmpty else { return }
        let stored = ImportLayoutStore.read(defaults.data(forKey: layoutsKey))
        guard stored.mayReplace else { return }
        var store = stored.value ?? ImportLayoutStore()
        for var layout in layouts {
            layout.savedAt = time.timeIntervalSinceReferenceDate
            store = store.remembering(layout)
        }
        if let data = store.encoded() { defaults.set(data, forKey: layoutsKey) }
    }

    /// IMP-9: remembers where each single-account source's rows went (after the save).
    static func rememberAccounts(_ answers: [String: UUID]) {
        guard !answers.isEmpty else { return }
        let stored = ImportAccountMap.read(defaults.data(forKey: accountMapKey))
        guard stored.mayReplace else { return }
        var map = stored.value ?? ImportAccountMap()
        for (key, id) in answers { map.entries[key] = id }
        if let data = map.encoded() { defaults.set(data, forKey: accountMapKey) }
    }

    static func ymd(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

extension AccountRecord {
    /// Every stored field, as undo compares them (IMP-30c) — `institution` too (A3, Guardrails review:
    /// a created account whose bank name was set after the import is changed, and Undo keeps it).
    var importSnapshot: ImportAccountSnapshot {
        ImportAccountSnapshot(id: id, name: name, typeRaw: typeRaw, openingBalance: openingBalance, isArchived: isArchived,
                              sortOrder: sortOrder, isSample: isSample, createdAt: createdAt, ownerRaw: ownerRaw,
                              investmentKindRaw: investmentKindRaw, positionsImportKey: positionsImportKey,
                              institution: institution)
    }
}

extension CategoryRecord {
    var importSnapshot: ImportCategorySnapshot {
        ImportCategorySnapshot(id: id, name: name, parentId: parentId, symbolName: symbolName, colorHex: colorHex,
                               isArchived: isArchived, sortOrder: sortOrder)
    }
}
