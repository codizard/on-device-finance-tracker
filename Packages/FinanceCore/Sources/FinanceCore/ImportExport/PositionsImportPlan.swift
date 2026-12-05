import Foundation

/// Where one account of a positions file goes (the preview's "Import into" menu).
public enum PositionsImportTarget: Hashable, Sendable {
    case skip
    /// An existing (non-archived, investment) account.
    case existing(accountId: UUID)
    /// "New investment account": created in the same save; kind guessed from the name (§4.5), owner Me.
    case newAccount(name: String)
}

/// Exactly what applying a positions import changes (docs/requirements/PORTFOLIO.md §14.4,
/// PORT-P2-10, P2-GR-5). Pure: the app applies these lists in one save and nothing else. A plan
/// with `canImport == false` has empty change lists, so it can't be half-applied.
public struct PositionsImportPlan: Hashable, Sendable {
    /// Per file account, in file order: what the preview says about it.
    public struct Entry: Hashable, Sendable {
        /// `PositionsFileAccount.id`.
        public var fileAccountKey: String
        public var target: PositionsImportTarget
        /// The app account written to (new accounts included); nil for Skip or a refused entry.
        public var accountId: UUID?
        public var holdingCount: Int
        public var total: Decimal
        /// Why this account is not imported although it has a target; nil when it is (or is skipped).
        public var refusal: String?
        /// The valuation of that day the import replaces (updated in place), if any.
        public var replaced: Valuation?
        /// How many holdings of `replaced` are deleted.
        public var replacedHoldingCount: Int
        /// The account's latest value is on a later day: history only, the balance won't change.
        public var newerValuation: Valuation?
        /// Preview lines: "Replaces the value $97,000.00 you entered for Oct 12", "Older than …"
        /// ("$" amounts; the app formats `factItems` in its currency).
        public var facts: [String]
        public var factItems: [Fact]
    }

    /// A preview fact with its amounts and day, for the app to format in its own currency.
    public enum Fact: Hashable, Sendable {
        case replacesImport(day: Date, value: Decimal, holdingCount: Int)
        case replacesTyped(day: Date, value: Decimal)
        case olderThan(day: Date)

        public func text(money: (Decimal) -> String, day: (Date) -> String) -> String {
            switch self {
            case let .replacesImport(d, value, count):
                return "Replaces the \(day(d)) import (\(money(value)), \(count) holding\(count == 1 ? "" : "s"))"
            case let .replacesTyped(d, value):
                return "Replaces the value \(money(value)) you entered for \(day(d))"
            case let .olderThan(d):
                return "Older than the \(day(d)) value; the account balance won't change"
            }
        }
    }

    /// Only "positionsImportKey" changes on an existing account (P2-GR-5).
    public struct KeyUpdate: Hashable, Sendable {
        public var accountId: UUID
        public var positionsImportKey: String
    }

    public var entries: [Entry]
    /// Problems that block the whole import (two file accounts → one target, a future date).
    public var blockingIssues: [String]

    public var newAccounts: [Account]
    public var keyUpdates: [KeyUpdate]
    public var valuationInserts: [Valuation]
    /// Same-day valuations updated in place (same id, createdAt).
    public var valuationUpdates: [Valuation]
    public var holdingInserts: [Holding]
    /// Exactly the old holdings of the updated valuations.
    public var holdingDeleteIds: [UUID]

    /// Import is enabled: nothing blocks and at least one account is written.
    public var canImport: Bool { blockingIssues.isEmpty && entries.contains { $0.accountId != nil } }

    /// "Imported 20 holdings into 2 accounts for Oct 12."
    public func resultLine(calendar: Calendar, day: Date) -> String {
        let accounts = entries.filter { $0.accountId != nil }.count
        let holdings = holdingInserts.count
        return "Imported \(holdings) holding\(holdings == 1 ? "" : "s") into \(accounts) account\(accounts == 1 ? "" : "s") for \(Self.shortDay(day, calendar: calendar))."
    }

    // MARK: - Making a plan

    /// The plan for importing `file` as of `day`. `targets` is keyed by `PositionsFileAccount.id`;
    /// a missing key means Skip. `now` stamps created/updated records and bounds the date (≤ today).
    public static func make(file: PositionsFile, targets: [String: PositionsImportTarget], day: Date,
                            accounts: [Account], valuations: [Valuation], holdings: [Holding],
                            calendar: Calendar, now: Date) -> PositionsImportPlan {
        var plan = PositionsImportPlan(entries: [], blockingIssues: [], newAccounts: [], keyUpdates: [],
                                       valuationInserts: [], valuationUpdates: [], holdingInserts: [],
                                       holdingDeleteIds: [])
        if calendar.startOfDay(for: day) > calendar.startOfDay(for: now) {
            plan.blockingIssues.append("The as-of date can't be in the future.")
        }
        // One app account per file account: two would overwrite each other's day.
        var byTarget: [PositionsImportTarget: [String]] = [:]
        for fa in file.accounts {
            if let t = targets[fa.id], case .existing = t { byTarget[t, default: []].append(fa.id) }
        }
        let conflicted = Set(byTarget.values.filter { $0.count > 1 }.flatMap { $0 })
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var nextSortOrder = (accounts.map(\.sortOrder).max() ?? -1) + 1
        let note = noteText(file.preset)

        var pending: [(entry: Entry, account: Account, isNew: Bool, rows: [PositionRow], key: String?)] = []
        for fa in file.accounts {
            let target = targets[fa.id] ?? .skip
            var entry = Entry(fileAccountKey: fa.id, target: target, accountId: nil, holdingCount: fa.rows.count,
                              total: fa.total, refusal: nil, replaced: nil, replacedHoldingCount: 0,
                              newerValuation: nil, facts: [], factItems: [])
            let key = importKey(preset: file.preset, fileAccount: fa)
            var resolved: (Account, Bool)?
            switch target {
            case .skip:
                break
            case let .existing(id):
                if conflicted.contains(fa.id) {
                    entry.refusal = "Another account of this file is going into the same account; choose a different one."
                } else if let a = accountById[id] {
                    if a.isArchived { entry.refusal = "\(a.name) is archived." }
                    else if a.type != .investment { entry.refusal = "\(a.name) is not an investment account." }
                    else { resolved = (a, false) }
                } else {
                    entry.refusal = "That account no longer exists."
                }
            case let .newAccount(name):
                let clean = MerchantSuggester.collapse(name)
                let accountName = clean.isEmpty ? defaultAccountName(fa, preset: file.preset) : clean
                let a = Account(name: accountName, type: .investment, sortOrder: nextSortOrder, createdAt: now,
                                owner: .me, investmentKindRaw: guessedKind(forNewAccountNamed: accountName).rawValue,
                                positionsImportKey: key ?? "")
                resolved = (a, true)
            }
            if resolved != nil, let reason = fa.blockedReason {
                entry.refusal = reason
                resolved = nil
            }
            guard let (account, isNew) = resolved else {
                plan.entries.append(entry)
                continue
            }
            if isNew { nextSortOrder += 1 }
            entry.accountId = account.id
            pending.append((entry, account, isNew, fa.rows, key))
        }
        if !conflicted.isEmpty {
            plan.blockingIssues.append("Two accounts of the file are going into the same app account. Choose one app account per file account.")
        }

        for item in pending {
            var entry = item.entry
            let account = item.account
            // Value-family points only (ACC-GR-16): a balance update of that day (an account whose
            // type changed) is never replaced, compared or counted.
            let own = valuations.filter { $0.accountId == account.id && $0.family == .value }
            let replaced = ValueHistory.existing(accountId: account.id, family: .value, day: day, valuations: own,
                                                 calendar: calendar)
            var valuation = ValueHistory.upsert(value: entry.total, day: day, accountId: account.id, note: nil,
                                                source: Valuation.positionsFileSource, existing: own,
                                                calendar: calendar, now: now)
            if valuation.note.isEmpty { valuation.note = note }
            let oldHoldings = replaced.map { ValueHistory.holdingsToDelete(withValuation: $0.id, holdings: holdings) } ?? []
            if let replaced {
                entry.replaced = replaced
                entry.replacedHoldingCount = oldHoldings.count
                let when = shortDay(replaced.date, calendar: calendar)
                if replaced.sourceRaw == Valuation.positionsFileSource {
                    entry.factItems.append(.replacesImport(day: replaced.date, value: replaced.value, holdingCount: oldHoldings.count))
                    entry.facts.append("Replaces the \(when) import (\(PositionsCSV.money(replaced.value)), \(oldHoldings.count) holding\(oldHoldings.count == 1 ? "" : "s"))")
                } else {
                    entry.factItems.append(.replacesTyped(day: replaced.date, value: replaced.value))
                    entry.facts.append("Replaces the value \(PositionsCSV.money(replaced.value)) you entered for \(when)")
                }
            }
            if let latest = ValueHistory.anchor(accountId: account.id, family: .value, valuations: own, asOf: nil,
                                                calendar: calendar)?.valuation,
               calendar.startOfDay(for: latest.date) > calendar.startOfDay(for: day) {
                entry.newerValuation = latest
                entry.factItems.append(.olderThan(day: latest.date))
                entry.facts.append("Older than the \(shortDay(latest.date, calendar: calendar)) value; the account balance won't change")
            }
            plan.entries.append(entry)

            if item.isNew {
                plan.newAccounts.append(account)
            } else if let key = item.key, account.positionsImportKey != key {
                plan.keyUpdates.append(KeyUpdate(accountId: account.id, positionsImportKey: key))
            }
            if replaced == nil { plan.valuationInserts.append(valuation) } else { plan.valuationUpdates.append(valuation) }
            plan.holdingDeleteIds += oldHoldings.map(\.id)
            for (order, row) in item.rows.enumerated() {
                plan.holdingInserts.append(Holding(valuationId: valuation.id, accountId: account.id, symbol: row.symbol,
                                                   name: row.name, quantityText: row.quantityText, priceText: row.priceText,
                                                   value: row.value, costBasisText: row.costBasisText,
                                                   kindRaw: row.kind.rawValue, sortOrder: order, createdAt: now))
            }
        }
        // Keep entries in file order.
        let order = Dictionary(file.accounts.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        plan.entries.sort { (order[$0.fileAccountKey] ?? 0) < (order[$1.fileAccountKey] ?? 0) }

        if !plan.blockingIssues.isEmpty {
            plan.newAccounts = []; plan.keyUpdates = []; plan.valuationInserts = []; plan.valuationUpdates = []
            plan.holdingInserts = []; plan.holdingDeleteIds = []
            for i in plan.entries.indices { plan.entries[i].accountId = nil }
        }
        return plan
    }

    // MARK: - Pre-selection (PORT-P2-12)

    /// The target the preview pre-selects: the account whose `positionsImportKey` matches, else the
    /// only non-archived investment account with the same name (case-insensitive, spaces collapsed),
    /// else Skip. The user's choice in the preview is final.
    public static func suggestedTarget(for fileAccount: PositionsFileAccount, preset: PositionsPreset,
                                       accounts: [Account]) -> PositionsImportTarget {
        let candidates = accounts.filter { !$0.isArchived && $0.type == .investment }
        if let key = importKey(preset: preset, fileAccount: fileAccount) {
            let byKey = candidates.filter { $0.positionsImportKey == key }
            if byKey.count == 1 { return .existing(accountId: byKey[0].id) }
        }
        let name = MerchantSuggester.collapse(fileAccount.fileAccountName).lowercased()
        guard !name.isEmpty else { return .skip }
        let byName = candidates.filter { MerchantSuggester.collapse($0.name).lowercased() == name }
        return byName.count == 1 ? .existing(accountId: byName[0].id) : .skip
    }

    /// Pre-selection for a whole file: `suggestedTarget` per account, never the same app account twice
    /// (a later file account that would repeat one gets Skip).
    public static func suggestedTargets(for file: PositionsFile, accounts: [Account]) -> [String: PositionsImportTarget] {
        var result: [String: PositionsImportTarget] = [:]
        var used = Set<UUID>()
        for fa in file.accounts {
            var t = suggestedTarget(for: fa, preset: file.preset, accounts: accounts)
            if case let .existing(id) = t {
                if used.contains(id) { t = .skip } else { used.insert(id) }
            }
            result[fa.id] = t
        }
        return result
    }

    /// The key of a file account: nil when its id is a name (`idIsName`), else `importKey(preset:fileAccountId:)`.
    public static func importKey(preset: PositionsPreset, fileAccount: PositionsFileAccount) -> String? {
        fileAccount.idIsName ? nil : importKey(preset: preset, fileAccountId: fileAccount.fileAccountId)
    }

    /// `"<preset>:<last 4 characters of the file's account id>"`; nil when the file has no id
    /// (nothing to recognise next time). Never more than 4 characters of the id (P2-GR-16).
    public static func importKey(preset: PositionsPreset, fileAccountId: String) -> String? {
        let id = fileAccountId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        return "\(preset.rawValue):\(id.suffix(4))"
    }

    /// The name a "New investment account" gets by default: the file's account name, else
    /// "<Broker> …1234".
    public static func defaultAccountName(_ fileAccount: PositionsFileAccount, preset: PositionsPreset) -> String {
        let name = MerchantSuggester.collapse(fileAccount.fileAccountName)
        if !name.isEmpty { return name }
        let broker = preset == .generic || preset == .ofx ? "Investments" : preset.displayName
        return fileAccount.maskedId.isEmpty ? broker : "\(broker) \(fileAccount.maskedId)"
    }

    /// The kind a "New investment account" gets: guessed from its name (§4.5's rules, "ROTH IRA" →
    /// Roth IRA), else Brokerage (lead PM decision, P2a: a positions file comes from a brokerage, and
    /// an account without a kind would read "Investment" until edited).
    public static func guessedKind(forNewAccountNamed name: String) -> InvestmentKind {
        let clean = MerchantSuggester.collapse(name)
        // Investment kinds only: "HEALTH SAVINGS ACCOUNT" is an HSA, not a savings account (the
        // transactions import's type guess checks "saving" first).
        let lower = clean.lowercased()
        let words = Set(lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if lower.contains("health savings") || words.contains("hsa") { return .hsa }
        return TransactionCSV.guessAccount(clean).kind ?? .brokerage
    }

    /// The note an imported valuation gets when its note is empty.
    public static func noteText(_ preset: PositionsPreset) -> String {
        switch preset {
        case .generic: return "Imported from a positions file"
        case .ofx: return "Imported from an OFX file"
        default: return "Imported from \(preset.displayName) file"
        }
    }

    static func shortDay(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let m = (c.month ?? 1) - 1
        return "\(months[min(max(m, 0), 11)]) \(c.day ?? 1)"
    }
}
