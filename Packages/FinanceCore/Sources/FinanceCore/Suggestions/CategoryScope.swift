import Foundation

/// Which category groups fit a transaction type, so the picker can show those first and fold the
/// rest away ("Income" shows Salary, not Groceries). Uses only what is already stored — group names
/// and history — so it needs no schema change:
/// - a top-level group is an INCOME group if it is named "Income" (the seeded one) or any of its
///   categories was used by an income transaction;
/// - it is an EXPENSE group if it is not named "Income" or any of its categories was used by an
///   expense (a user who files refunds under Income keeps seeing it for expenses).
/// Transfers have no category. Archived categories are the caller's business (it shows active ones).
public enum CategoryScope {
    public struct Split: Hashable, Sendable {
        /// Top-level group ids that fit the type, in the given order.
        public var fitting: [UUID]
        /// The other top-level group ids, in the given order.
        public var other: [UUID]
    }

    public static func split(categories: [Category], type: TransactionType, history: [Transaction]) -> Split {
        let ids = Set(categories.map(\.id))
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // child -> top-level group (an orphan child is its own group)
        func group(of id: UUID) -> UUID? {
            guard let c = byId[id] else { return nil }
            if let parent = c.parentId, ids.contains(parent) { return parent }
            return c.id
        }
        let topLevel = categories.filter { c in c.parentId.map { !ids.contains($0) } ?? true }

        var usedFor: [UUID: Set<TransactionType>] = [:]
        for t in history where t.type != .transfer {
            if let cid = t.categoryId, let g = group(of: cid) { usedFor[g, default: []].insert(t.type) }
        }

        var fitting: [UUID] = [], other: [UUID] = []
        for g in topLevel {
            let namedIncome = g.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Income") == .orderedSame
            let used = usedFor[g.id] ?? []
            let fits: Bool
            switch type {
            case .income: fits = namedIncome || used.contains(.income)
            case .expense: fits = !namedIncome || used.contains(.expense)
            case .transfer: fits = false
            }
            if fits { fitting.append(g.id) } else { other.append(g.id) }
        }
        // Nothing fits (e.g. the Income group renamed and never used): show everything, unfolded.
        if fitting.isEmpty, type != .transfer { return Split(fitting: other, other: []) }
        return Split(fitting: fitting, other: other)
    }

    /// The top-level group a category belongs to (itself if top-level or orphaned).
    public static func groupId(of categoryId: UUID, in categories: [Category]) -> UUID? {
        let ids = Set(categories.map(\.id))
        guard let c = categories.first(where: { $0.id == categoryId }) else { return nil }
        if let parent = c.parentId, ids.contains(parent) { return parent }
        return c.id
    }

    /// The picker opens the folded "other" groups when the current selection is in one of them.
    public static func unfoldsOther(selection: UUID?, split: Split, categories: [Category]) -> Bool {
        guard let selection, let group = groupId(of: selection, in: categories) else { return false }
        return split.other.contains(group)
    }
}
