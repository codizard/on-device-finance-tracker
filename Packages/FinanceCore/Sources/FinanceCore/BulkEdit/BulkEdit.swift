import Foundation

/// BULK1 "Change many at once": what a change of many transactions writes, which rows it refuses
/// (with the reason the user sees) and which already are as chosen; the "Apply to similar" matcher;
/// the delete confirmation's totals. Pure: the app applies a plan through `TransactionEditing`.
///
/// A bulk change touches ONE field of each row — the category, the account, the tags (add or remove
/// one tag) or the review flag — and nothing else (it does not clear the review flag the way saving
/// the entry form does: the user confirmed one field, not the whole row).
public enum BulkEdit {
    /// What the user chose in the bottom bar.
    public enum Change: Hashable, Sendable {
        /// nil = Uncategorized.
        case category(UUID?)
        case account(UUID)
        case addTag(String)
        case removeTag(String)
        case markReviewed
        /// MERCH1 "Clean Names…": transaction id → its new name (only the rows the user kept ticked).
        case merchants([UUID: String])
    }

    /// The fields a bulk change can write, as a value (also the Undo snapshot): the four of BULK1 and
    /// the name (MERCH1's Clean Names…).
    public struct Fields: Hashable, Sendable {
        public var categoryId: UUID?
        public var accountId: UUID
        public var tags: [String]
        public var needsReview: Bool
        public var merchant: String

        public init(categoryId: UUID?, accountId: UUID, tags: [String], needsReview: Bool, merchant: String) {
            self.categoryId = categoryId
            self.accountId = accountId
            self.tags = tags
            self.needsReview = needsReview
            self.merchant = merchant
        }

        public init(_ t: Transaction) {
            self.init(categoryId: t.categoryId, accountId: t.accountId, tags: t.tags, needsReview: t.needsReview,
                      merchant: t.merchant)
        }
    }

    /// Why a selected row is left as it is.
    public enum Skip: Hashable, Sendable {
        /// A transfer has no category (the entry form's rule, `ValidationError.transferHasCategory`).
        case transferHasNoCategory
        /// A transfer moves money between two accounts; moving one side alone would change both
        /// balances in a way the user didn't pick — it is changed on its own screen.
        case transferAccount

        public var reason: String {
            switch self {
            case .transferHasNoCategory: return "Transfers have no category."
            case .transferAccount: return "A transfer's accounts are changed one transfer at a time (Edit)."
            }
        }
    }

    public struct Row: Hashable, Sendable {
        public var id: UUID
        /// The row's fields when the plan was made (the app refuses the whole change if the row
        /// differs by the time it is applied: the store changed under the user).
        public var from: Fields
        public var to: Fields
    }

    public struct Skipped: Hashable, Sendable {
        public var id: UUID
        public var skip: Skip
    }

    public struct Plan: Hashable, Sendable {
        public var change: Change
        /// Rows that change, in the input order.
        public var rows: [Row]
        /// Rows refused, with the reason, in the input order.
        public var skipped: [Skipped]
        /// Rows already as chosen (written nothing).
        public var unchanged: [UUID]

        public var isEmpty: Bool { rows.isEmpty }
    }

    /// The plan of `change` for `transactions` (the selection). Nothing outside the selection, and
    /// nothing but the change's one field.
    public static func plan(_ change: Change, for transactions: [Transaction]) -> Plan {
        var plan = Plan(change: change, rows: [], skipped: [], unchanged: [])
        for t in transactions {
            let from = Fields(t)
            var to = from
            switch change {
            case .category(let id):
                if t.type == .transfer { plan.skipped.append(Skipped(id: t.id, skip: .transferHasNoCategory)); continue }
                to.categoryId = id
            case .account(let id):
                if t.type == .transfer { plan.skipped.append(Skipped(id: t.id, skip: .transferAccount)); continue }
                to.accountId = id
            case .addTag(let raw):
                guard let tag = cleanTag(raw) else { plan.unchanged.append(t.id); continue }
                if !t.tags.contains(where: { $0.lowercased() == tag.lowercased() }) { to.tags.append(tag) }
            case .removeTag(let raw):
                guard let tag = cleanTag(raw) else { plan.unchanged.append(t.id); continue }
                to.tags.removeAll { $0.lowercased() == tag.lowercased() }
            case .markReviewed:
                to.needsReview = false
            case .merchants(let names):
                // Only rows with a new name; never an empty one (the cleaner never proposes one).
                guard let name = names[t.id], !MerchantSuggester.collapse(name).isEmpty else { plan.unchanged.append(t.id); continue }
                to.merchant = name
            }
            if to == from {
                plan.unchanged.append(t.id)
            } else {
                plan.rows.append(Row(id: t.id, from: from, to: to))
            }
        }
        return plan
    }

    /// A tag as the entry form keeps it: trimmed, leading `#`s dropped; nil when nothing is left.
    /// (Commas separate tags in the form, so a comma can't be part of one.)
    public static func cleanTag(_ raw: String) -> String? {
        var tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while tag.hasPrefix("#") { tag.removeFirst() }
        tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !tag.contains(",") else { return nil }
        return tag
    }

    /// The tags on the selection, case-insensitively unique (first spelling wins), sorted — what
    /// "Remove a tag" offers.
    public static func tagsInUse(_ transactions: [Transaction]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in transactions {
            for tag in t.tags where seen.insert(tag.lowercased()).inserted { out.append(tag) }
        }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Apply to similar

    /// The transactions "like" `source` for "Change category for all N from …": the same merchant
    /// after `MerchantSuggester.normalize` (case, spaces, accents, apostrophes — the same key as the
    /// suggestions and duplicates) and the same type (an "Amazon" refund is not an "Amazon" purchase);
    /// never transfers, never an empty merchant. Includes `source` itself; newest first (ties: newest
    /// created first), as the list shows them.
    public static func similar(to source: Transaction, in transactions: [Transaction]) -> [Transaction] {
        guard source.type != .transfer else { return [] }
        let key = MerchantSuggester.normalize(source.merchant)
        guard !key.isEmpty else { return [] }
        return transactions
            .filter { $0.type == source.type && MerchantSuggester.normalize($0.merchant) == key }
            .sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.id.uuidString < b.id.uuidString
            }
    }

    // MARK: - Delete confirmation

    /// The money in a selection, for "Delete 5 transactions?": total spent, total received, and the
    /// number of transfers (they move money, so they are counted, not added). Exact `Decimal`.
    public struct Totals: Hashable, Sendable {
        public var count: Int
        public var spent: Decimal
        public var received: Decimal
        public var transfers: Int
    }

    public static func totals(_ transactions: [Transaction]) -> Totals {
        var totals = Totals(count: transactions.count, spent: 0, received: 0, transfers: 0)
        for t in transactions {
            switch t.type {
            case .expense: totals.spent += t.amount
            case .income: totals.received += t.amount
            case .transfer: totals.transfers += 1
            }
        }
        return totals
    }
}
