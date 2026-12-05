import Foundation
import SwiftData
import FinanceCore

/// The one write path of budgets (BUDIMP1): the Budgets screen's editor and the budget import both go
/// through it. A category has at most one budget; a limit is > 0. `insert` / `setLimit` stage a change
/// (the caller saves once — the import saves its whole plan in ONE save); `save` / `removeBudget` are
/// the editor's single-budget actions and save at once.
///
/// Not actor-isolated (like the other services): call it with the context you own.
enum BudgetEditing {
    enum Failure: LocalizedError, Equatable {
        case notPositive
        case gone

        var errorDescription: String? {
            switch self {
            case .notPositive: return "A budget is more than 0."
            case .gone: return "This category was removed."
            }
        }
    }

    /// Stages a new budget (no save).
    @discardableResult
    static func insert(_ budget: Budget, createdAt: Date = Date(), context: ModelContext) -> BudgetRecord {
        let record = BudgetRecord(id: budget.id, categoryId: budget.categoryId, monthlyLimit: budget.monthlyLimit, createdAt: createdAt)
        context.insert(record)
        return record
    }

    /// Stages a new limit on an existing budget, only when it differs (no save).
    static func setLimit(_ limit: Decimal, on budget: BudgetRecord) {
        if budget.monthlyLimit != limit { budget.monthlyLimit = limit }
    }

    /// The editor's Save: the category's budget set to `limit` (created when it has none), one save.
    static func save(limit: Decimal, categoryId: UUID, budget: BudgetRecord?, context: ModelContext,
                     now: Date = Date()) throws {
        guard limit > 0 else { throw Failure.notPositive }
        if let budget {
            guard !budget.isGone else { throw Failure.gone }
            setLimit(limit, on: budget)
        } else {
            insert(Budget(categoryId: categoryId, monthlyLimit: limit), createdAt: now, context: context)
        }
        try context.save()
    }

    /// The editor's Remove Budget: that one budget, one save.
    static func removeBudget(_ budget: BudgetRecord, context: ModelContext) throws {
        if !budget.isGone { context.delete(budget) }
        try context.save()
    }
}
