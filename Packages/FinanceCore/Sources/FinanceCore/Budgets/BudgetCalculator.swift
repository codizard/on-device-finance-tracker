import Foundation

public enum BudgetStatus: String, Codable, Hashable, Sendable {
    /// spent < 80% of limit
    case under
    /// 80% <= spent <= 100% of limit
    case approaching
    /// spent > 100% of limit
    case over
}

public struct BudgetProgress: Hashable, Sendable {
    public var budget: Budget
    public var spent: Decimal
    /// May be negative when over budget.
    public var remaining: Decimal
    /// spent / limit (0 when limit is 0 and nothing spent).
    public var fraction: Decimal
    public var status: BudgetStatus
}

public struct BudgetCalculator: Sendable {
    public static let approachingThreshold = Decimal(string: "0.8")!

    public var calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    /// Expense spend in the month containing `month` for `categoryId`, including its direct children.
    public func spent(categoryId: UUID, categories: [Category], transactions: [Transaction], month: Date) -> Decimal {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return 0 }
        var ids: Set<UUID> = [categoryId]
        for c in categories where c.parentId == categoryId { ids.insert(c.id) }
        var total: Decimal = 0
        for t in transactions where t.type == .expense && t.date >= interval.start && t.date < interval.end {
            if let cid = t.categoryId, ids.contains(cid) { total += t.amount }
        }
        return total
    }

    public func progress(for budget: Budget, categories: [Category], transactions: [Transaction], month: Date) -> BudgetProgress {
        let spent = spent(categoryId: budget.categoryId, categories: categories, transactions: transactions, month: month)
        return Self.progress(budget: budget, spent: spent)
    }

    public func progress(for budgets: [Budget], categories: [Category], transactions: [Transaction], month: Date) -> [BudgetProgress] {
        budgets.map { progress(for: $0, categories: categories, transactions: transactions, month: month) }
    }

    public static func progress(budget: Budget, spent: Decimal) -> BudgetProgress {
        let limit = budget.monthlyLimit
        let fraction: Decimal
        if limit > 0 {
            fraction = spent / limit
        } else {
            fraction = spent > 0 ? 1 : 0
        }
        return BudgetProgress(budget: budget, spent: spent, remaining: limit - spent,
                              fraction: fraction, status: status(spent: spent, limit: limit))
    }

    /// Compared without division so 80%/100% boundaries are exact.
    public static func status(spent: Decimal, limit: Decimal) -> BudgetStatus {
        if limit <= 0 { return spent > 0 ? .over : .under }
        if spent > limit { return .over }
        if spent >= limit * approachingThreshold { return .approaching }
        return .under
    }
}
