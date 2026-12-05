import Foundation

// IMP-30 (a)–(e), IMP-GR-5, IMP-GR-16: "Undo last import". The app keeps ONE `ImportUndoRecord` in
// UserDefaults (`importUndo`, pinned, JSON golden-tested); `ImportUndoPlan` decides — from that record
// and what the store holds now — exactly what may go back. Pure.

/// Every stored field of an account as the import wrote it (accounts have no `updatedAt`, so
/// "unchanged" = every field equal, IMP-30c). Decimals as text, dates as seconds since 2001.
public struct ImportAccountSnapshot: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var typeRaw: String
    public var openingBalance: String
    public var isArchived: Bool
    public var sortOrder: Int
    public var isSample: Bool
    public var createdAt: Double
    public var ownerRaw: String
    public var investmentKindRaw: String
    public var positionsImportKey: String
    /// A3 (ACC-19): part of "unchanged" — an account the import created whose bank name the user set
    /// afterwards is KEPT by Undo (Guardrails review). A record written before A3 has no key: it reads
    /// as "" (what every account had then), so existing `importUndo` records still decode.
    public var institution: String

    public init(id: UUID, name: String, typeRaw: String, openingBalance: Decimal, isArchived: Bool, sortOrder: Int,
                isSample: Bool, createdAt: Date, ownerRaw: String, investmentKindRaw: String, positionsImportKey: String,
                institution: String = "") {
        self.id = id
        self.name = name
        self.typeRaw = typeRaw
        self.openingBalance = "\(ImportPlan.cents(openingBalance))"
        self.isArchived = isArchived
        self.sortOrder = sortOrder
        self.isSample = isSample
        self.createdAt = createdAt.timeIntervalSinceReferenceDate
        self.ownerRaw = ownerRaw
        self.investmentKindRaw = investmentKindRaw
        self.positionsImportKey = positionsImportKey
        self.institution = institution
    }

    /// As written by an import (never sample). The type verbatim (ACC-GR-10).
    public init(_ a: Account) {
        self.init(id: a.id, name: a.name, typeRaw: a.typeRaw, openingBalance: a.openingBalance,
                  isArchived: a.isArchived, sortOrder: a.sortOrder, isSample: false, createdAt: a.createdAt,
                  ownerRaw: a.owner.rawValue, investmentKindRaw: a.investmentKindRaw,
                  positionsImportKey: a.positionsImportKey, institution: a.institution)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, typeRaw, openingBalance, isArchived, sortOrder, isSample, createdAt, ownerRaw, investmentKindRaw
        case positionsImportKey, institution
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        typeRaw = try c.decode(String.self, forKey: .typeRaw)
        openingBalance = try c.decode(String.self, forKey: .openingBalance)
        isArchived = try c.decode(Bool.self, forKey: .isArchived)
        sortOrder = try c.decode(Int.self, forKey: .sortOrder)
        isSample = try c.decode(Bool.self, forKey: .isSample)
        createdAt = try c.decode(Double.self, forKey: .createdAt)
        ownerRaw = try c.decode(String.self, forKey: .ownerRaw)
        investmentKindRaw = try c.decode(String.self, forKey: .investmentKindRaw)
        positionsImportKey = try c.decode(String.self, forKey: .positionsImportKey)
        institution = try c.decodeIfPresent(String.self, forKey: .institution) ?? ""
    }
}

public struct ImportCategorySnapshot: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var parentId: UUID?
    public var symbolName: String
    public var colorHex: String
    public var isArchived: Bool
    public var sortOrder: Int

    public init(id: UUID, name: String, parentId: UUID?, symbolName: String, colorHex: String, isArchived: Bool, sortOrder: Int) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.isArchived = isArchived
        self.sortOrder = sortOrder
    }

    public init(_ c: Category) {
        self.init(id: c.id, name: c.name, parentId: c.parentId, symbolName: c.symbolName, colorHex: c.colorHex,
                  isArchived: c.isArchived, sortOrder: c.sortOrder)
    }
}

/// An existing account's opening balance that Keep today's balance changed (IMP-15): both values.
public struct ImportOpeningBalanceSnapshot: Codable, Hashable, Sendable {
    public var accountId: UUID
    public var accountName: String
    public var previous: String
    public var set: String
    /// Seconds since 2001 of the account's first day: the import's rows dated before it moved the
    /// opening balance (Keep today's balance).
    public var cutoff: Double

    public init(accountId: UUID, accountName: String, previous: Decimal, set: Decimal, cutoff: Date) {
        self.accountId = accountId
        self.accountName = accountName
        self.previous = "\(previous)"
        self.set = "\(set)"
        self.cutoff = cutoff.timeIntervalSinceReferenceDate
    }
}

/// The last import, as UserDefaults `importUndo` keeps it (§9.1; < 2 KB plus ~0.3 KB per created
/// account or category — no per-row ids). The JSON shape is pinned (`WireFormatGoldenTests`).
public struct ImportUndoRecord: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    /// Seconds since 2001 (`Date.timeIntervalSinceReferenceDate`): every inserted row's `createdAt`
    /// and `updatedAt` — unique in the store when written (IMP-30).
    public var importTime: Double
    public var fileNames: [String]
    public var formatIds: [String]
    public var insertedCount: Int
    /// Every account an inserted transaction uses (from- and to-account), sorted.
    public var accountIds: [UUID]
    public var createdAccounts: [ImportAccountSnapshot]
    public var createdCategories: [ImportCategorySnapshot]
    public var openingBalances: [ImportOpeningBalanceSnapshot]
    /// `yyyy-MM-dd` of the oldest and newest inserted row ("" = none), for the Undo line.
    public var firstDay: String
    public var lastDay: String

    public init(id: UUID = UUID(), importTime: Date, fileNames: [String], formatIds: [String], insertedCount: Int,
                accountIds: Set<UUID>, createdAccounts: [ImportAccountSnapshot], createdCategories: [ImportCategorySnapshot],
                openingBalances: [ImportOpeningBalanceSnapshot], firstDay: String, lastDay: String) {
        version = Self.currentVersion
        self.id = id
        self.importTime = importTime.timeIntervalSinceReferenceDate
        self.fileNames = fileNames
        self.formatIds = formatIds
        self.insertedCount = insertedCount
        self.accountIds = accountIds.sorted { $0.uuidString < $1.uuidString }
        self.createdAccounts = createdAccounts
        self.createdCategories = createdCategories
        self.openingBalances = openingBalances
        self.firstDay = firstDay
        self.lastDay = lastDay
    }

    public var importDate: Date { Date(timeIntervalSinceReferenceDate: importTime) }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    /// nil for anything unreadable or of another version (it is then ignored, never rewritten — IMP-GR-7).
    public static func decode(_ data: Data?) -> ImportUndoRecord? {
        guard let data, let record = try? JSONDecoder().decode(ImportUndoRecord.self, from: data),
              record.version == currentVersion else { return nil }
        return record
    }
}

/// What the store holds now, reduced to what undo needs.
public struct ImportUndoStore: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public var id: UUID
        public var accountId: UUID
        public var toAccountId: UUID?
        public var categoryId: UUID?
        public var isSample: Bool
        public var recurringRuleId: UUID?
        public var createdAt: Date
        public var updatedAt: Date
        public var date: Date
        public var amount: Decimal
        public var type: TransactionType

        public init(id: UUID, accountId: UUID, toAccountId: UUID?, categoryId: UUID?, isSample: Bool,
                    recurringRuleId: UUID?, createdAt: Date, updatedAt: Date, date: Date = Date(timeIntervalSinceReferenceDate: 0),
                    amount: Decimal = 0, type: TransactionType = .expense) {
            self.date = date
            self.amount = amount
            self.type = type
            self.id = id
            self.accountId = accountId
            self.toAccountId = toAccountId
            self.categoryId = categoryId
            self.isSample = isSample
            self.recurringRuleId = recurringRuleId
            self.createdAt = createdAt
            self.updatedAt = updatedAt
        }
    }

    public var transactions: [Row]
    public var accounts: [ImportAccountSnapshot]
    public var categories: [ImportCategorySnapshot]
    /// Accounts a rule, a value or a holding uses (any record other than a transaction).
    public var otherAccountReferences: Set<UUID>
    /// Categories a rule or a budget uses.
    public var otherCategoryReferences: Set<UUID>

    public init(transactions: [Row], accounts: [ImportAccountSnapshot], categories: [ImportCategorySnapshot],
                otherAccountReferences: Set<UUID>, otherCategoryReferences: Set<UUID>) {
        self.transactions = transactions
        self.accounts = accounts
        self.categories = categories
        self.otherAccountReferences = otherAccountReferences
        self.otherCategoryReferences = otherCategoryReferences
    }
}

public enum ImportUndoPlan {
    public struct Decision: Hashable, Sendable {
        public var deleteTransactionIds: Set<UUID>
        /// Imported rows changed (or marked reviewed) since: kept.
        public var keptChangedCount: Int
        public var deleteAccountIds: Set<UUID>
        public var keptAccountNames: [String]
        public var deleteCategoryIds: Set<UUID>
        public var keptCategoryNames: [String]
        /// Account id → the previous opening balance to put back.
        public var restoreOpeningBalances: [UUID: Decimal]
        public var keptOpeningBalanceNames: [String]

        /// §6.3 wording: "Removed 3,390 imported transactions. Kept 12 you changed or marked reviewed after importing."
        public var message: String {
            var parts: [String] = []
            let n = deleteTransactionIds.count
            parts.append("Removed \(ImportText.count(n)) imported transaction\(n == 1 ? "" : "s").")
            if keptChangedCount > 0 {
                parts.append("Kept \(ImportText.count(keptChangedCount)) you changed or marked reviewed after importing.")
            }
            for name in keptAccountNames { parts.append("Kept the account \(name): something else uses it or it changed.") }
            for name in keptCategoryNames { parts.append("Kept the category \(name): something else uses it or it changed.") }
            for name in keptOpeningBalanceNames { parts.append("Kept \(name)'s starting balance: you changed it after importing.") }
            return parts.joined(separator: " ")
        }
    }

    public static let refusedMessage = "Undo isn't safe any more: some imported rows were moved or changed, so they can't be "
        + "told apart from others. Nothing was removed."

    static func signed(_ t: ImportUndoStore.Row, for account: UUID) -> Decimal {
        switch t.type {
        case .income: return t.accountId == account ? t.amount : 0
        case .expense: return t.accountId == account ? -t.amount : 0
        case .transfer: return (t.toAccountId == account ? t.amount : 0) - (t.accountId == account ? t.amount : 0)
        }
    }

    /// nil = refused (write nothing): more rows carry the import's time than it inserted, or one of
    /// them fails the field check (sample, from a rule, or `updatedAt` before `createdAt`).
    public static func make(record: ImportUndoRecord, store: ImportUndoStore) -> Decision? {
        let importTime = record.importDate
        let accountSet = Set(record.accountIds)
        // (a) Select exactly the import's rows.
        let selected = store.transactions.filter { t in
            t.createdAt == importTime && accountSet.contains(t.accountId) && (t.toAccountId.map(accountSet.contains) ?? true)
        }
        guard selected.count <= record.insertedCount else { return nil }
        for t in selected where t.isSample || t.recurringRuleId != nil || t.updatedAt < t.createdAt { return nil }
        // Rows outside the account set that carry the import's time would be another writer's: refuse too.
        if store.transactions.contains(where: { $0.createdAt == importTime && !selected.contains($0) && !$0.isSample }) {
            return nil
        }
        // (b) Only unchanged ones go.
        let deletable = selected.filter { $0.updatedAt == importTime }
        let deleteIds = Set(deletable.map(\.id))
        let remaining = store.transactions.filter { !deleteIds.contains($0.id) }

        // (c) Created accounts / categories: every field as written and nothing references them.
        var usedAccounts = store.otherAccountReferences
        var usedCategories = store.otherCategoryReferences
        for t in remaining {
            usedAccounts.insert(t.accountId)
            if let to = t.toAccountId { usedAccounts.insert(to) }
            if let c = t.categoryId { usedCategories.insert(c) }
        }
        let accountsNow = Dictionary(store.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var deleteAccounts = Set<UUID>()
        var keptAccounts: [String] = []
        for written in record.createdAccounts {
            guard let now = accountsNow[written.id] else { continue }   // already gone
            if now == written && !usedAccounts.contains(written.id) { deleteAccounts.insert(written.id) } else { keptAccounts.append(now.name) }
        }
        let categoriesNow = Dictionary(store.categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var deleteCategories = Set<UUID>()
        var keptCategories: [String] = []
        // Children before parents: a created child that goes no longer keeps its created parent.
        let ordered = record.createdCategories.filter { $0.parentId != nil } + record.createdCategories.filter { $0.parentId == nil }
        for written in ordered {
            guard let now = categoriesNow[written.id] else { continue }
            let hasChild = store.categories.contains { $0.parentId == written.id && !deleteCategories.contains($0.id) }
            if now == written && !usedCategories.contains(written.id) && !hasChild {
                deleteCategories.insert(written.id)
            } else {
                keptCategories.append(now.name)
            }
        }

        // (d) Opening balances: back only if still the value the import set. Imported rows from
        // before the account's start that undo KEEPS (changed by the user) still count in the balance,
        // so the restored opening balance leaves them out: previous − Σ their signed amounts — today's
        // balance doesn't move.
        let kept = selected.filter { !deleteIds.contains($0.id) }
        var restore: [UUID: Decimal] = [:]
        var keptBalances: [String] = []
        for change in record.openingBalances {
            guard let now = accountsNow[change.accountId], let set = Decimal(string: change.set),
                  let previous = Decimal(string: change.previous) else { continue }
            if Decimal(string: now.openingBalance).map(ImportPlan.cents) == ImportPlan.cents(set) {
                let cutoff = Date(timeIntervalSinceReferenceDate: change.cutoff)
                let stillThere = kept.filter { $0.date < cutoff }.reduce(Decimal(0)) { sum, t in
                    sum + Self.signed(t, for: change.accountId)
                }
                restore[change.accountId] = previous - stillThere
            } else {
                keptBalances.append(now.name)
            }
        }
        return Decision(deleteTransactionIds: deleteIds, keptChangedCount: selected.count - deletable.count,
                        deleteAccountIds: deleteAccounts, keptAccountNames: keptAccounts,
                        deleteCategoryIds: deleteCategories, keptCategoryNames: keptCategories,
                        restoreOpeningBalances: restore, keptOpeningBalanceNames: keptBalances)
    }
}

/// Small text helpers for import messages (same on every platform).
public enum ImportText {
    /// 3402 → "3,402".
    public static func count(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + out
    }

    /// "1 transaction" / "3,402 transactions".
    public static func plural(_ n: Int, _ word: String, _ plural: String? = nil) -> String {
        "\(count(n)) \(n == 1 ? word : (plural ?? word + "s"))"
    }

    /// The strings in their first order, each once.
    public static func unique(_ strings: [String]) -> [String] {
        var seen = Set<String>()
        return strings.filter { seen.insert($0).inserted }
    }
}
