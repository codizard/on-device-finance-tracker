import Foundation
import FinanceCore

/// Thin bridge from SwiftData records to FinanceCore's budget math for one month. Per-category spend
/// and status come from `BudgetCalculator`; this type only maps records and groups results.
struct BudgetMonthSnapshot {
    struct Line: Identifiable {
        let category: CategoryRecord
        /// nil when the category has no budget.
        let budget: BudgetRecord?
        /// Present only when `budget` is set.
        let progress: BudgetProgress?
        /// Expense spend this month (includes direct children for a parent), from BudgetCalculator.
        let spent: Decimal
        var id: UUID { category.id }
    }

    struct CategoryGroup: Identifiable {
        let parent: Line
        let children: [Line]
        var id: UUID { parent.id }
    }

    let groups: [CategoryGroup]
    /// Σ limits of the top-most budgeted categories: a parent's budget already covers its children,
    /// so a child budget under a budgeted parent is not counted again.
    let totalBudgeted: Decimal
    /// Σ spend of those same top-most budgeted categories (same no-double-count rule).
    let totalSpent: Decimal
    /// Overall fraction + status, from `BudgetCalculator.progress(budget:spent:)` on the totals.
    let totalProgress: BudgetProgress
    let hasBudgets: Bool

    init(month: Date, categories: [CategoryRecord], budgets: [BudgetRecord],
         transactions: [TransactionRecord], calendar: Calendar) {
        let calculator = BudgetCalculator(calendar: calendar)
        let domainCategories = categories.toDomain()
        let domainTransactions = transactions.toDomain()
        let budgetByCategory = Dictionary(budgets.map { ($0.categoryId, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(categories.map(\.id))

        func line(_ category: CategoryRecord) -> Line {
            let budget = budgetByCategory[category.id]
            let spent = calculator.spent(categoryId: category.id, categories: domainCategories,
                                         transactions: domainTransactions, month: month)
            let progress = budget.map { BudgetCalculator.progress(budget: $0.toDomain(), spent: spent) }
            return Line(category: category, budget: budget, progress: progress, spent: spent)
        }

        // Archived categories stay visible only while they still carry a budget.
        func visible(_ category: CategoryRecord) -> Bool {
            !category.isArchived || budgetByCategory[category.id] != nil
        }

        // Categories carry no expense/income type, so every parent is listed; budgets only ever count
        // expense transactions (FinanceCore rule).
        // A hidden (archived, unbudgeted) parent is still listed when a visible child sits under it,
        // otherwise that child's budget would vanish from the screen and the totals.
        let parents = categories.filter { category in
            if let parentId = category.parentId, ids.contains(parentId) { return false }
            return visible(category) || categories.contains { $0.parentId == category.id && visible($0) }
        }

        var groups: [CategoryGroup] = []
        var budgeted: Decimal = 0
        var spentTotal: Decimal = 0
        for parent in parents {
            let parentLine = line(parent)
            let childLines = categories
                .filter { $0.parentId == parent.id && visible($0) }
                .map(line)
            groups.append(CategoryGroup(parent: parentLine, children: childLines))

            if let budget = parentLine.budget {
                budgeted += budget.monthlyLimit
                spentTotal += parentLine.spent
            } else {
                for child in childLines {
                    if let budget = child.budget {
                        budgeted += budget.monthlyLimit
                        spentTotal += child.spent
                    }
                }
            }
        }
        self.groups = groups
        self.totalBudgeted = budgeted
        self.totalSpent = spentTotal
        self.totalProgress = BudgetCalculator.progress(
            budget: Budget(categoryId: UUID(), monthlyLimit: budgeted), spent: spentTotal)
        self.hasBudgets = !budgets.isEmpty
    }
}
