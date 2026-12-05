import Foundation

/// SORT1 "Sort uncategorized": the transactions without a category, grouped by folded merchant
/// (`MerchantSuggester.normalize`: case, spaces, accents, apostrophes — the key of the suggestions,
/// duplicates and "Apply to similar") and type (an "Amazon" refund is not an "Amazon" purchase),
/// biggest groups first, each with one suggested category. Pure: the app applies a group through
/// `BulkEdit.plan` + `TransactionEditing.applyBatch` (one save, Undo).
///
/// Uncategorized = not a transfer (transfers have no category) and no category, or a category that no
/// longer exists (Reports counts those as "Uncategorized" too). An archived category is a category.
/// Sample rows are listed like any other (BULK1 edits them like any other; the flag is untouched).
public enum UncategorizedGroups {
    /// Where a group's suggestion came from (the screen says "From your history" / "Suggested").
    public enum Source: Hashable, Sendable {
        /// The category of the user's latest same-type transaction from this merchant.
        case history
        /// The built-in keyword guess (`CategoryGuesser`, expenses only).
        case builtIn
    }

    public struct Suggestion: Hashable, Sendable {
        public var categoryId: UUID
        public var source: Source

        public init(categoryId: UUID, source: Source) {
            self.categoryId = categoryId
            self.source = source
        }
    }

    public struct Group: Hashable, Sendable, Identifiable {
        /// "expense|trader joe's" — stable while the merchant and type are.
        public var id: String
        /// The folded merchant ("" = no merchant).
        public var key: String
        /// As the newest row writes it (inner spaces collapsed); "No merchant" when empty.
        public var name: String
        public var type: TransactionType
        /// Newest first (ties: newest created first, then id) — the order the list shows.
        public var transactionIds: [UUID]
        /// Σ amounts, exact.
        public var total: Decimal
        public var suggestion: Suggestion?

        public var count: Int { transactionIds.count }
    }

    /// The display name of a group without a merchant.
    public static let noMerchantName = "No merchant"

    /// true when `t` has no category the user could see (none, or a deleted one) and can have one.
    public static func isUncategorized(_ t: Transaction, categoryIds: Set<UUID>) -> Bool {
        guard t.type != .transfer else { return false }
        guard let id = t.categoryId else { return true }
        return !categoryIds.contains(id)
    }

    /// How many of `transactions` are uncategorized (the Dashboard line, the progress line).
    public static func count(_ transactions: [Transaction], categories: [Category]) -> Int {
        let ids = Set(categories.map(\.id))
        return transactions.reduce(0) { $0 + (isUncategorized($1, categoryIds: ids) ? 1 : 0) }
    }

    /// The groups of the uncategorized rows of `transactions` (optionally only those in `only`), biggest
    /// first: most rows, then the larger total, then the name (A–Z), then the type (expense first).
    /// Suggestions read `history` (every transaction the user has; usually the same array), so a merchant
    /// the user already filed elsewhere suggests that category.
    public static func groups(_ transactions: [Transaction], history: [Transaction]? = nil, categories: [Category],
                              only: Set<UUID>? = nil) -> [Group] {
        let categoryIds = Set(categories.map(\.id))
        let rows = transactions.filter { isUncategorized($0, categoryIds: categoryIds) && (only?.contains($0.id) ?? true) }
        var buckets: [String: [Transaction]] = [:]
        var order: [String] = []
        for t in rows {
            let id = "\(t.type.rawValue)|\(MerchantSuggester.normalize(t.merchant))"
            if buckets[id] == nil { order.append(id); buckets[id] = [] }
            buckets[id]?.append(t)
        }
        let past = history ?? transactions
        var out: [Group] = []
        for id in order {
            let members = (buckets[id] ?? []).sorted(by: newestFirst)
            guard let newest = members.first else { continue }
            let key = MerchantSuggester.normalize(newest.merchant)
            let name = key.isEmpty ? noMerchantName : MerchantSuggester.collapse(newest.merchant)
            out.append(Group(id: id, key: key, name: name, type: newest.type, transactionIds: members.map(\.id),
                             total: members.reduce(Decimal(0)) { $0 + $1.amount },
                             suggestion: suggestion(merchant: key.isEmpty ? "" : newest.merchant, type: newest.type,
                                                    history: past, categories: categories)))
        }
        return out.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            if a.total != b.total { return a.total > b.total }
            let byName = a.name.localizedCaseInsensitiveCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            if a.type != b.type { return a.type == .expense }
            return a.id < b.id
        }
    }

    /// One merchant's suggestion, first that applies:
    /// 1. the category of the user's latest same-type, categorized transaction from this merchant (folded),
    ///    if that category is active (`CategoryMapper.bankHistory` — the rule imports use for bank rows);
    /// 2. a bank's category hint — NOT available: imports don't store the file's category on the row
    ///    (no stored-schema change for SORT1), so this step is skipped;
    /// 3. for expenses, the built-in keyword guess (`CategoryGuesser`, active categories);
    /// 4. else none (never a made-up choice; incomes get no Salary default — an uncategorized income
    ///    after an import is as often a refund as pay).
    public static func suggestion(merchant: String, type: TransactionType, history: [Transaction],
                                  categories: [Category]) -> Suggestion? {
        guard type != .transfer, !MerchantSuggester.normalize(merchant).isEmpty else { return nil }
        if let id = CategoryMapper.bankHistory(description: merchant, type: type, history: history, categories: categories) {
            return Suggestion(categoryId: id, source: .history)
        }
        guard type == .expense,
              let guess = CategoryGuesser.guess(merchant: merchant, categories: categories.filter { !$0.isArchived })
        else { return nil }
        return Suggestion(categoryId: guess.categoryId, source: .builtIn)
    }

    /// The change of applying `categoryId` to `group`: exactly its rows that are still in `transactions`,
    /// still uncategorized and not unticked (`excluded`) — never a transfer, never a row outside the group.
    public static func plan(_ group: Group, categoryId: UUID, excluded: Set<UUID> = [], transactions: [Transaction],
                            categories: [Category]) -> BulkEdit.Plan {
        let categoryIds = Set(categories.map(\.id))
        let byId = Dictionary(transactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = group.transactionIds.compactMap { byId[$0] }
            .filter { !excluded.contains($0.id) && isUncategorized($0, categoryIds: categoryIds) }
        return BulkEdit.plan(.category(categoryId), for: rows)
    }

    /// "38 of 120 sorted" — `start` = uncategorized when the screen opened, `remaining` = now.
    public static func progressLine(start: Int, remaining: Int) -> String {
        let total = max(start, remaining)
        return "\(total - remaining) of \(total) sorted"
    }

    private static func newestFirst(_ a: Transaction, _ b: Transaction) -> Bool {
        if a.date != b.date { return a.date > b.date }
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }
}
