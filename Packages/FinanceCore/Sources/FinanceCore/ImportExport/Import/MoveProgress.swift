import Foundation

// MOVE1 "Move from another app" (docs/PRODUCT.md "MOVE1 — as built"): the guided checklist's steps per
// source, the progress DERIVED from what the imports already stored (no stored flag, no schema change) and
// the read-only "Check my move" summary. Pure; writes nothing. Every import still goes through the existing
// flows and their previews; this file only says which file to get, where, and what is already in.

/// Where the household's data comes from (the checklist's source picker).
public enum MoveSource: String, CaseIterable, Hashable, Sendable, Identifiable {
    case monarch, mint, ynab, copilot, rocketMoney, empower, spreadsheet, bankFiles

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .monarch: return "Monarch"
        case .mint: return "Mint"
        case .ynab: return "YNAB"
        case .copilot: return "Copilot"
        case .rocketMoney: return "Rocket Money"
        case .empower: return "Empower"
        case .spreadsheet: return "A spreadsheet"
        case .bankFiles: return "My bank's files"
        }
    }

    /// The money app's transactions format; nil for a spreadsheet and bank files (detected or mapped).
    public var format: ImportFormat? {
        switch self {
        case .monarch: return .monarch
        case .mint: return .mint
        case .ynab: return .ynab
        case .copilot: return .copilot
        case .rocketMoney: return .rocketMoney
        case .empower: return .empower
        case .spreadsheet, .bankFiles: return nil
        }
    }
}

public enum MoveStepKind: String, CaseIterable, Hashable, Sendable {
    case transactions, balances, positions, budgets, startingBalances
}

/// One "how to get the file" line: the existing IMP-39 texts (`ImportKind.howToGet`, the presets'
/// `howToGet`, `ImportKind.bankFileHints`, `ImportKind.mappingHint`) — never a second copy.
public struct MoveHint: Hashable, Sendable {
    public var name: String
    public var text: String
}

public struct MoveStep: Hashable, Sendable, Identifiable {
    public var kind: MoveStepKind
    public var title: String
    public var detail: String
    public var hints: [MoveHint]
    /// What the import flow lists first if it has to ask "Which app or bank is this file from?" (the file
    /// is still detected; nothing is assumed).
    public var expected: [ImportKind]
    /// The step's button opens the existing import flow (false: coming soon, or the starting-balances step).
    public var opensImport: Bool
    /// No import exists for it in this build: the step is text only.
    public var comingSoon: Bool
    /// The step offers the system paste control (a spreadsheet's cells, IMP-35).
    public var offersPaste: Bool
    public var id: String { kind.rawValue }
}

public enum MoveChecklist {
    public static let budgetsDetail = "Your monthly budgets: a category and an amount per row. You see each one in a "
        + "preview first; a budget you already set is kept unless you choose the file's."
    /// BUDSUG1: shown in the Budgets step once transactions are imported (next to "Suggest from my spending…").
    public static let suggestBudgetsHint = "No budget file? Your imported months suggest one per category: your usual "
        + "month, rounded up. You see each one first."

    /// The ordered steps for `source`. Budgets open BUDIMP1's budget import (Budgets → Import budgets…).
    public static func steps(for source: MoveSource) -> [MoveStep] {
        var steps: [MoveStep] = [transactions(source)]
        if source == .monarch { steps.append(balances) }
        if source == .spreadsheet { steps.append(valuesSheet) }
        steps.append(positions)
        if source != .bankFiles { steps.append(budgets(source)) }
        steps.append(startingBalances)
        return steps
    }

    private static func hint(_ kind: ImportKind) -> MoveHint { MoveHint(name: kind.displayName, text: kind.howToGet) }

    private static func transactions(_ source: MoveSource) -> MoveStep {
        let detail = "Your history: accounts, categories and transactions. You see everything in a preview first, "
            + "nothing is added twice, and you can undo the import."
        switch source {
        case .spreadsheet:
            return MoveStep(kind: .transactions, title: "Transactions from your sheet", detail: detail,
                            hints: [MoveHint(name: "Any spreadsheet", text: ImportKind.mappingHint)],
                            expected: [], opensImport: true, comingSoon: false, offersPaste: true)
        case .bankFiles:
            let banks: [ImportFormat] = [.chaseCard, .chaseChecking, .wellsFargo]
            let hints = [MoveHint(name: ImportKind.bankFileHints[0].name, text: ImportKind.bankFileHints[0].text)]
                + banks.map { hint(.transactions($0)) }
                + [MoveHint(name: "Any other bank or card", text: ImportKind.mappingHint)]
            return MoveStep(kind: .transactions, title: "Each account's download", detail: detail + " Pick several "
                                + "files at once: a payment between your checking and your card pairs up.",
                            hints: hints, expected: banks.map { .transactions($0) }, opensImport: true,
                            comingSoon: false, offersPaste: false)
        default:
            let format = source.format ?? .native
            var text = detail
            if source == .monarch {
                text += " Pick the balances file (next step) together with it: each new checking, savings and card "
                    + "account gets its starting balance."
            }
            return MoveStep(kind: .transactions, title: "Transactions", detail: text, hints: [hint(.transactions(format))],
                            expected: [.transactions(format)], opensImport: true, comingSoon: false, offersPaste: false)
        }
    }

    private static let balances = MoveStep(
        kind: .balances, title: "Balances history",
        detail: "Picked with the transactions: the starting balances of the new accounts. On its own: the value "
            + "history of your investment accounts.",
        hints: [hint(.values(.monarchBalances))], expected: [.values(.monarchBalances)], opensImport: true,
        comingSoon: false, offersPaste: false)

    private static let valuesSheet = MoveStep(
        kind: .balances, title: "Values from your sheet",
        detail: "A sheet with a column per investment account and a row per date becomes each account's value "
            + "history.",
        hints: [MoveHint(name: "Any spreadsheet", text: ImportKind.mappingHint), hint(.values(.native))],
        expected: [.values(.native)], opensImport: true, comingSoon: false, offersPaste: true)

    private static let positions = MoveStep(
        kind: .positions, title: "Investment positions",
        detail: "Today's holdings and value of each investment account — Fidelity, Wells Fargo, Chase or another "
            + "brokerage. One file per brokerage.",
        hints: [hint(.positions(nil))], expected: [.positions(nil)], opensImport: true, comingSoon: false,
        offersPaste: false)

    /// The budget hints that fit the source (one source of truth: `BudgetImport.hints`); the sheet hint always.
    private static func budgets(_ source: MoveSource) -> MoveStep {
        let all = BudgetImport.hints.map { MoveHint(name: $0.name, text: $0.text) }
        let wanted: [String]
        switch source {
        case .ynab: wanted = ["YNAB"]
        case .monarch: wanted = ["Monarch"]
        default: wanted = []
        }
        let hints = all.filter { h in wanted.contains { h.name.hasPrefix($0) } || h.name.hasPrefix("Budgets from") }
        return MoveStep(kind: .budgets, title: "Budgets", detail: budgetsDetail, hints: hints,
                        expected: [], opensImport: true, comingSoon: false, offersPaste: false)
    }

    private static let startingBalances = MoveStep(
        kind: .startingBalances, title: "Starting balances",
        detail: "An account that came in without a starting balance shows a wrong balance. Set today's balance once; "
            + "the history stays as imported.",
        hints: [], expected: [], opensImport: false, comingSoon: false, offersPaste: false)
}

// MARK: - Progress (derived)

/// What is already in, read from what the imports stored: imported transactions share one `createdAt`
/// (`ImportService.apply` stamps every inserted row with the import time, IMP-30), values files store
/// points with source `valuesFile`, positions files `positionsFile` and the account's `positionsImportKey`;
/// the source's name comes from the last import's undo record and the remembered "Which account?" answers.
/// The caller leaves sample records out.
public struct MoveProgress: Hashable, Sendable {
    public struct Transactions: Hashable, Sendable {
        public var count: Int
        public var firstDay: Date
        public var lastDay: Date
        /// Known sources ("Monarch", "Chase credit card"), first seen first.
        public var sources: [String]
        /// Some imported rows' source is not recorded any more (an earlier import).
        public var hasUnknownSource: Bool
    }

    public struct Positions: Hashable, Sendable, Identifiable {
        public var accountId: UUID
        /// "Fidelity …5678", else the account's name.
        public var label: String
        public var asOf: Date
        public var id: UUID { accountId }
    }

    public var transactions: Transactions?
    /// Accounts with a value history from a values file.
    public var balancesHistoryAccountIds: [UUID]
    /// The last import set starting balances from a Monarch balances file picked with the transactions.
    public var startingBalancesFromFile: Bool
    public var positions: [Positions]
    /// Accounts with imported transactions, a starting balance of 0 and no balance update.
    public var noStartingBalance: [UUID]

    /// ≥ 2 rows with the same `createdAt` (not recurring): one import's rows. A typed, scanned, pasted-alert
    /// or recurring transaction is saved alone (its own `createdAt`) or carries its rule.
    public static func importBatches(_ transactions: [Transaction]) -> [Date: [Transaction]] {
        Dictionary(grouping: transactions.filter { $0.recurringRuleId == nil }, by: \.createdAt).filter { $0.value.count >= 2 }
    }

    public static func importedIds(_ transactions: [Transaction]) -> Set<UUID> {
        Set(importBatches(transactions).values.flatMap { $0.map(\.id) })
    }

    /// A source's name for the progress line; nil for the balances file (it is its own step).
    public static func sourceName(formatId: String) -> String? {
        if formatId == ValuesPreset.monarchBalances.rawValue { return nil }
        if formatId == ImportFormat.native.id { return "My Private Tally" }
        if formatId.hasPrefix(ImportFormat.custom.id) { return "your own layout" }
        return ImportFormat(id: formatId).displayName
    }

    public static func make(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                            lastImport: ImportUndoRecord?, accountMap: ImportAccountMap?) -> MoveProgress {
        let batches = importBatches(transactions)
        let imported = batches.values.flatMap { $0 }

        // Sources: the last import's formats for its own rows; a remembered "Which account?" answer names
        // the format of every batch with rows in that account.
        var mapped: [UUID: [String]] = [:]
        for (key, accountId) in (accountMap?.entries ?? [:]).sorted(by: { $0.key < $1.key }) {
            let formatId = String(key.split(separator: ":", maxSplits: 1).first ?? "")
            if let name = sourceName(formatId: formatId) { mapped[accountId, default: []].append(name) }
        }
        var sources: [String] = []
        var unknown = false
        for (time, rows) in batches.sorted(by: { $0.key < $1.key }) {
            var names: [String] = []
            if let lastImport, time.timeIntervalSinceReferenceDate == lastImport.importTime {
                names += lastImport.formatIds.compactMap(sourceName)
            }
            for accountId in ImportText.unique(rows.flatMap { [$0.accountId.uuidString] + ($0.toAccountId.map { [$0.uuidString] } ?? []) }) {
                if let id = UUID(uuidString: accountId) { names += mapped[id] ?? [] }
            }
            if names.isEmpty { unknown = true }
            sources += names
        }
        var line: Transactions?
        if let first = imported.map(\.date).min(), let last = imported.map(\.date).max() {
            line = Transactions(count: imported.count, firstDay: first, lastDay: last, sources: ImportText.unique(sources),
                                hasUnknownSource: unknown)
        }

        let live = accounts.filter { !$0.isArchived }
        let liveIds = Set(live.map(\.id))
        let historyIds = Set(valuations.filter { $0.sourceRaw == Valuation.valuesFileSource && liveIds.contains($0.accountId) }
            .map(\.accountId))

        var positions: [Positions] = []
        for account in live where account.type == .investment {
            let points = valuations.filter { $0.accountId == account.id && $0.sourceRaw == Valuation.positionsFileSource }
            guard let newest = points.max(by: { $0.date < $1.date }) else { continue }
            positions.append(Positions(accountId: account.id, label: positionsLabel(account), asOf: newest.date))
        }

        let importedAccountIds = Set(imported.flatMap { [$0.accountId] + ($0.toAccountId.map { [$0] } ?? []) })
        let balanceUpdated = Set(valuations.filter { $0.family == .balance }.map(\.accountId))
        let noStart = live.filter { a in
            needsStartingBalance(a.type) && a.openingBalance == 0 && importedAccountIds.contains(a.id)
                && !balanceUpdated.contains(a.id)
        }.map(\.id)

        return MoveProgress(transactions: line, balancesHistoryAccountIds: live.map(\.id).filter { historyIds.contains($0) },
                            startingBalancesFromFile: lastImport?.formatIds.contains(ValuesPreset.monarchBalances.rawValue) ?? false,
                            positions: positions, noStartingBalance: noStart)
    }

    /// Accounts whose balance is opening balance + transactions (an investment's is its values; a
    /// property's is its value).
    static func needsStartingBalance(_ type: AccountType) -> Bool { type != .investment && type != .property }

    /// "Fidelity …5678" from the positions key (`fidelity:5678`); the account's name for the generic
    /// rules, an OFX download or a key without an id.
    static func positionsLabel(_ account: Account) -> String {
        let parts = account.positionsImportKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let preset = PositionsPreset(rawValue: parts[0]), preset != .generic, preset != .ofx,
              !parts[1].isEmpty else { return account.name }
        return "\(preset.displayName) …\(parts[1])"
    }

    public func isDone(_ kind: MoveStepKind) -> Bool {
        switch kind {
        case .transactions: return transactions != nil
        case .balances: return !balancesHistoryAccountIds.isEmpty || startingBalancesFromFile
        case .positions: return !positions.isEmpty
        case .budgets: return false
        case .startingBalances: return transactions != nil && noStartingBalance.isEmpty
        }
    }

    /// The step's progress line; nil when nothing of it is in yet (budgets: always nil).
    public func line(_ kind: MoveStepKind, calendar: Calendar, now: Date) -> String? {
        switch kind {
        case .transactions:
            guard let t = transactions else { return nil }
            let from: String
            if t.sources.isEmpty {
                from = "imported"
            } else {
                let names = t.sources + (t.hasUnknownSource ? ["other files"] : [])
                from = "from " + MoveText.list(names)
            }
            let first = BalanceTrend.monthYear(t.firstDay, calendar: calendar, wide: false)
            let last = BalanceTrend.monthYear(t.lastDay, calendar: calendar, wide: false)
            return "Transactions: \(ImportText.count(t.count)) \(from), \(first == last ? first : "\(first) – \(last)")"
        case .balances:
            if !balancesHistoryAccountIds.isEmpty {
                return "Balances history: \(ImportText.plural(balancesHistoryAccountIds.count, "account"))"
            }
            return startingBalancesFromFile ? "Balances: starting balances set by the last import" : nil
        case .positions:
            guard !positions.isEmpty else { return nil }
            return "Positions: " + positions.map { "\($0.label) as of \(MoveText.day($0.asOf, calendar: calendar, now: now))" }
                .joined(separator: "; ")
        case .budgets:
            return nil
        case .startingBalances:
            guard transactions != nil else { return nil }
            if noStartingBalance.isEmpty { return "Every imported account has a starting balance" }
            return "Accounts with no starting balance: \(ImportText.count(noStartingBalance.count)) — set them"
        }
    }
}

// MARK: - Check my move (read-only)

public struct MoveCheck: Hashable, Sendable {
    /// An account whose balance today is not the last imported value: transactions dated after it moved it
    /// (the anchor rule of the IMP-11 balance check and the account detail, ACC-10).
    public struct BalanceDrift: Hashable, Sendable, Identifiable {
        public var accountId: UUID
        public var accountName: String
        public var imported: Decimal
        public var importedDay: Date
        public var today: Decimal
        /// Transactions dated after the imported value's day.
        public var rowsAfter: Int
        public var id: UUID { accountId }
        public var difference: Decimal { today - imported }
    }

    /// Months inside an account's imported range without a single transaction.
    public struct Gap: Hashable, Sendable, Identifiable {
        public var accountId: UUID
        public var accountName: String
        /// The first day of each empty month, oldest first.
        public var months: [Date]
        public var id: UUID { accountId }
    }

    /// Transactions `DuplicateFinder` would pair (type, amount, merchant, day), at least one imported, not
    /// all from the same import (one file's two equal coffees are two coffees).
    public struct LookAlike: Hashable, Sendable, Identifiable {
        public var transactionIds: [UUID]
        public var merchant: String
        public var amount: Decimal
        public var type: TransactionType
        public var day: Date
        public var accountNames: [String]
        public var id: UUID { transactionIds[0] }
    }

    public var balances: [BalanceDrift]
    public var gaps: [Gap]
    public var lookAlikes: [LookAlike]

    public var isClear: Bool { balances.isEmpty && gaps.isEmpty && lookAlikes.isEmpty }

    /// The caller leaves sample records out.
    public static func make(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                            calendar: Calendar, now: Date) -> MoveCheck {
        let live = accounts.filter { !$0.isArchived }
        let names = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let importedIds = MoveProgress.importedIds(transactions)
        let fileSources: Set<String> = [Valuation.valuesFileSource, Valuation.positionsFileSource]

        // 1. Balances: the newest imported point is still the anchor today, and transactions after it move it.
        var drifts: [BalanceDrift] = []
        for account in live {
            let family = account.valuationFamily
            guard let anchor = ValueHistory.anchor(accountId: account.id, family: family, valuations: valuations, asOf: now,
                                                   calendar: calendar),
                  fileSources.contains(anchor.valuation.sourceRaw) else { continue }
            let today = Balances.balance(of: account, transactions: transactions, valuations: valuations, calendar: calendar,
                                         asOf: now)
            guard cents(today) != cents(anchor.valuation.value) else { continue }
            let after = transactions.filter { t in
                (t.accountId == account.id || t.toAccountId == account.id) && t.date >= anchor.nextDayStart && t.date <= now
            }.count
            drifts.append(BalanceDrift(accountId: account.id, accountName: account.name, imported: anchor.valuation.value,
                                       importedDay: anchor.valuation.date, today: today, rowsAfter: after))
        }

        // 2. Gaps: per account with imported rows, the empty months between its first and last imported row.
        var gaps: [Gap] = []
        let imported = transactions.filter { importedIds.contains($0.id) }
        for account in live where MoveProgress.needsStartingBalance(account.type) {
            func touches(_ t: Transaction) -> Bool { t.accountId == account.id || t.toAccountId == account.id }
            let own = imported.filter(touches)
            guard let first = own.map(\.date).min(), let last = own.map(\.date).max(),
                  let start = calendar.dateInterval(of: .month, for: first)?.start,
                  let end = calendar.dateInterval(of: .month, for: last)?.start else { continue }
            let filled = Set(transactions.filter(touches).compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
            var months: [Date] = []
            var month = start
            while month <= end {
                if !filled.contains(month) { months.append(month) }
                guard let next = calendar.date(byAdding: .month, value: 1, to: month) else { break }
                month = next
            }
            if !months.isEmpty { gaps.append(Gap(accountId: account.id, accountName: account.name, months: months)) }
        }

        // 3. Look-alikes across files (or a typed one and an imported one).
        var groups: [DuplicateFinder.Key: [Transaction]] = [:]
        for t in transactions {
            if let key = DuplicateFinder.key(of: t, calendar: calendar) { groups[key, default: []].append(t) }
        }
        var lookAlikes: [LookAlike] = []
        for (key, rows) in groups where rows.count >= 2 {
            guard rows.contains(where: { importedIds.contains($0.id) }), Set(rows.map(\.createdAt)).count >= 2 else { continue }
            let sorted = rows.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            lookAlikes.append(LookAlike(transactionIds: sorted.map(\.id), merchant: sorted[0].merchant, amount: sorted[0].amount,
                                        type: key.type, day: key.day,
                                        accountNames: ImportText.unique(sorted.map { names[$0.accountId] ?? "" })))
        }
        lookAlikes.sort { ($0.day, $0.merchant) > ($1.day, $1.merchant) }

        return MoveCheck(balances: drifts, gaps: gaps, lookAlikes: lookAlikes)
    }

    private static func cents(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 2, .plain)
        return result
    }

    /// "Mar 2023, Jul 2024" (at most `limit` months, then "and 3 more").
    public static func monthsText(_ months: [Date], calendar: Calendar, limit: Int = 4) -> String {
        let shown = months.prefix(limit).map { BalanceTrend.monthYear($0, calendar: calendar, wide: false) }
        let more = months.count - shown.count
        return shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }
}

enum MoveText {
    /// "A", "A and B", "A, B and C".
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// "Nov 1" this year, "Nov 1, 2025" another (English, like every app text).
    static func day(_ date: Date, calendar: Calendar, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? "MMM d" : "MMM d, yyyy"
        return formatter.string(from: date)
    }
}
