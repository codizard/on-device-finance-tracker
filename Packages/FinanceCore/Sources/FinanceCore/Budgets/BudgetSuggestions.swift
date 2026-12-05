import Foundation

// BUDSUG1 "Suggest budgets from my spending" (docs/PRODUCT.md "BUDSUG1 — as built"). Pure: reads values,
// writes nothing. The app's `BudgetSuggestionService` writes the plan through `BudgetEditing` in one save.

/// One suggested monthly budget for a top-level expense category (its subcategories rolled up — a parent's
/// budget includes its children, `BudgetCalculator.spent`).
public struct BudgetSuggestion: Hashable, Sendable, Identifiable {
    public var categoryId: UUID
    public var name: String
    /// Spending per counted month, oldest first (refunds netted, never below 0).
    public var monthly: [Decimal]
    /// The median of `monthly`, to the cent ("usually $612").
    public var usual: Decimal
    /// `usual` rounded up to a calm number ("suggest $625").
    public var suggested: Decimal
    /// The step of `suggested`'s tier (10 / 25 / 50, × 100 in a currency without minor units), for the stepper.
    public var step: Decimal
    /// The category's budget today, if any ("Keep yours ($600)").
    public var existing: Budget?
    public var id: UUID { categoryId }

    /// The existing budget is already the suggested amount: nothing to choose.
    public var isSame: Bool { existing?.monthlyLimit == suggested }
}

/// A category with spending that gets no suggestion, with the reason (listed, never silent).
public struct BudgetSuggestionSkip: Hashable, Sendable, Identifiable {
    public enum Reason: Hashable, Sendable {
        case archived
        /// No budget of its own, but these subcategories have one.
        case budgetedSubcategories([String])
        /// Spending in only `months` of the `of` months read.
        case fewMonths(Int, of: Int)
        /// The usual is under this minimum.
        case small(Decimal)
    }

    public var categoryId: UUID
    public var name: String
    public var reason: Reason
    public var id: UUID { categoryId }

    /// "Spending in only 1 of the last 3 months." — `money` formats an amount in the app's currency.
    public func text(money: (Decimal) -> String) -> String {
        switch reason {
        case .archived: return "Archived."
        case let .budgetedSubcategories(names): return "You budget its subcategories (\(names.joined(separator: ", ")))."
        case let .fewMonths(n, of): return "Spending in only \(n) of the last \(of) months."
        case let .small(minimum): return "Usually under \(money(minimum)) a month."
        }
    }
}

public struct BudgetSuggestionSet: Hashable, Sendable {
    /// The full months read, oldest first (at most 3; only months the history covers).
    public var months: [DateInterval]
    public var suggestions: [BudgetSuggestion]
    public var skipped: [BudgetSuggestionSkip]
    /// Sample transactions were used (the store has no other transactions).
    public var usesSampleData: Bool

    /// Fewer than 2 full months of history: no suggestion at all.
    public var hasEnoughHistory: Bool { months.count >= BudgetSuggestions.minimumMonths }
}

/// The user's choice on one row (the preview's state).
public struct BudgetSuggestionChoice: Hashable, Sendable {
    /// The tick: this row takes part.
    public var included: Bool
    /// The amount (the suggestion, or the stepper's value).
    public var amount: Decimal
    /// For a category with a budget: "Use $625" instead of "Keep yours" (the default).
    public var replaceYours: Bool

    public init(included: Bool = true, amount: Decimal, replaceYours: Bool = false) {
        self.included = included
        self.amount = amount
        self.replaceYours = replaceYours
    }
}

/// What Apply writes: new budgets and changed limits only. Never a delete, never a category.
public struct BudgetSuggestionPlan: Hashable, Sendable {
    public var newBudgets: [Budget]
    public var changes: [BudgetChange]
    /// Ticked rows with a budget whose "Keep yours" stays.
    public var keptCount: Int

    public var writesNothing: Bool { newBudgets.isEmpty && changes.isEmpty }

    /// "Adds 5 budgets, changes 1 of yours; keeps 2 of yours."
    public var summary: String {
        var parts: [String] = []
        if !newBudgets.isEmpty { parts.append("adds \(BudgetImport.plural(newBudgets.count, "budget"))") }
        if !changes.isEmpty { parts.append("changes \(changes.count) of yours") }
        if keptCount > 0 { parts.append("keeps \(keptCount) of yours") }
        guard !parts.isEmpty else { return "Nothing to save." }
        let text = parts.joined(separator: ", ") + "."
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// The undo record of this plan (the same shape as a budget import's: no category is ever created).
    public func undoRecord(name: String, time: Date) -> BudgetImportUndo {
        BudgetImportUndo(fileName: name, time: time, createdCategories: [], createdBudgets: newBudgets, changes: changes)
    }
}

/// BUDSUG1 rules:
/// - Months: the last 3 FULL months before `asOf`'s month, only those on or after the month of the first
///   transaction in scope (a new user's empty months are not "no spending"). Fewer than 2: nothing.
/// - Spending per month = expenses; transfers never count; a refund (an income whose category is not in the
///   top-level group named "Income", Insights' rule) lowers the month's spending, never below 0.
/// - Key = the top-level category (children rolled up), as a parent's budget includes its children. A parent
///   with no budget whose subcategory has one is skipped ("You budget its subcategories"), so a suggestion
///   never budgets the same spending twice. Uncategorized, Income and archived categories get none.
/// - Usual = the median of the counted months (zero months included). Skipped: spending in fewer than 2 of
///   them, or a usual under 20 (2,000 in a currency without minor units).
/// - Suggested = usual rounded UP: to 10 under 200, to 25 under 1,000, to 50 from 1,000 (× 100 without minor units).
/// - Scope: every account (budgets are household-wide; the person filter is never applied). When the store
///   has transactions that are not sample data, sample transactions are left out; with only sample data,
///   they are used (exploring the app).
public enum BudgetSuggestions {
    public static let monthsRead = 3
    public static let minimumMonths = 2
    public static let minimumSpendingMonths = 2
    public static let minimumUsual: Decimal = 20

    /// × 100 for a currency without minor units (JPY, KRW, …), like `Insights.minimumDifference(currencyCode:)`.
    public static func unitScale(currencyCode: String?) -> Decimal {
        guard let code = currencyCode, Insights.minorUnitDigits(code) == 0 else { return 1 }
        return 100
    }

    /// The rounding step for `amount`: 10 under 200, 25 under 1,000, else 50 (all × `scale`).
    public static func step(for amount: Decimal, scale: Decimal = 1) -> Decimal {
        if amount < 200 * scale { return 10 * scale }
        if amount < 1000 * scale { return 25 * scale }
        return 50 * scale
    }

    /// `amount` rounded UP to its tier's step ($612 → $625, $195 → $200, $1,010 → $1,050; exact stays).
    public static func roundUp(_ amount: Decimal, scale: Decimal = 1) -> Decimal {
        let step = step(for: amount, scale: scale)
        var quotient = amount / step
        var rounded = Decimal()
        NSDecimalRound(&rounded, &quotient, 0, .up)
        return rounded * step
    }

    /// The median (the mean of the middle two for an even count); 0 for none.
    public static func median(_ values: [Decimal]) -> Decimal {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return Insights.round((sorted[mid - 1] + sorted[mid]) / 2, scale: 2)
    }

    /// The full months read for `asOf`, oldest first, limited to the history's months.
    public static func months(asOf: Date, earliest: Date?, calendar: Calendar) -> [DateInterval] {
        guard let earliest, let current = calendar.dateInterval(of: .month, for: asOf),
              let first = calendar.dateInterval(of: .month, for: earliest) else { return [] }
        var out: [DateInterval] = []
        for back in (1...monthsRead).reversed() {
            guard let start = calendar.date(byAdding: .month, value: -back, to: current.start),
                  let interval = calendar.dateInterval(of: .month, for: start) else { continue }
            if interval.start >= first.start { out.append(interval) }
        }
        return out
    }

    public static func suggest(transactions: [Transaction], categories: [Category], budgets: [Budget],
                               sampleTransactionIds: Set<UUID> = [], asOf: Date, calendar: Calendar,
                               currencyCode: String? = nil) -> BudgetSuggestionSet {
        let hasReal = transactions.contains { !sampleTransactionIds.contains($0.id) }
        let usesSample = !hasReal && !transactions.isEmpty
        let txns = hasReal ? transactions.filter { !sampleTransactionIds.contains($0.id) } : transactions
        let months = self.months(asOf: asOf, earliest: txns.map(\.date).min(), calendar: calendar)
        guard months.count >= minimumMonths else {
            return BudgetSuggestionSet(months: months, suggestions: [], skipped: [], usesSampleData: usesSample)
        }
        let scale = unitScale(currencyCode: currencyCode)
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func key(_ categoryId: UUID?) -> UUID? {
            guard let id = categoryId, let c = byId[id] else { return nil }
            if let pid = c.parentId, byId[pid] != nil { return pid }
            return id
        }
        func isIncomeGroup(_ id: UUID) -> Bool {
            byId[id]?.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Income") == .orderedSame
        }

        var spending: [UUID: [Decimal]] = [:]
        for t in txns where t.type == .expense || t.type == .income {
            guard let k = key(t.categoryId), !isIncomeGroup(k) else { continue }
            guard let i = months.firstIndex(where: { t.date >= $0.start && t.date < $0.end }) else { continue }
            spending[k, default: Array(repeating: 0, count: months.count)][i] += t.type == .expense ? t.amount : -t.amount
        }

        let budgetByCategory = Dictionary(budgets.map { ($0.categoryId, $0) }, uniquingKeysWith: { a, _ in a })
        var suggestions: [BudgetSuggestion] = []
        var skipped: [BudgetSuggestionSkip] = []
        for (id, raw) in spending {
            guard let category = byId[id] else { continue }
            let monthly = raw.map { max($0, 0) }
            guard monthly.contains(where: { $0 > 0 }) else { continue } // refunds only: nothing to budget
            let usual = median(monthly)
            func skip(_ reason: BudgetSuggestionSkip.Reason) { skipped.append(BudgetSuggestionSkip(categoryId: id, name: category.name, reason: reason)) }
            let existing = budgetByCategory[id]
            if category.isArchived && existing == nil { skip(.archived); continue }
            if existing == nil {
                let budgetedChildren = categories.filter { $0.parentId == id && budgetByCategory[$0.id] != nil }
                if !budgetedChildren.isEmpty {
                    skip(.budgetedSubcategories(budgetedChildren.map(\.name).sorted()))
                    continue
                }
            }
            let spendingMonths = monthly.filter { $0 > 0 }.count
            if spendingMonths < minimumSpendingMonths {
                skip(.fewMonths(spendingMonths, of: months.count)); continue
            }
            if usual < minimumUsual * scale { skip(.small(minimumUsual * scale)); continue }
            let suggested = roundUp(usual, scale: scale)
            suggestions.append(BudgetSuggestion(categoryId: id, name: category.name, monthly: monthly, usual: usual,
                                                suggested: suggested, step: step(for: suggested, scale: scale),
                                                existing: existing))
        }
        suggestions.sort { a, b in a.usual != b.usual ? a.usual > b.usual : a.name.lowercased() < b.name.lowercased() }
        skipped.sort { $0.name.lowercased() < $1.name.lowercased() }
        return BudgetSuggestionSet(months: months, suggestions: suggestions, skipped: skipped, usesSampleData: usesSample)
    }

    /// The default choices: every row ticked at its suggestion, "Keep yours" where a budget exists.
    public static func defaultChoices(_ set: BudgetSuggestionSet) -> [UUID: BudgetSuggestionChoice] {
        Dictionary(set.suggestions.map { ($0.categoryId, BudgetSuggestionChoice(amount: $0.suggested)) },
                   uniquingKeysWith: { a, _ in a })
    }

    /// Exactly what Apply writes for `choices` (a row without a choice uses the default). `idSeed`: the new
    /// budgets' ids derive from it and the category, so the preview's plan and the written one are the same.
    public static func plan(_ set: BudgetSuggestionSet, choices: [UUID: BudgetSuggestionChoice],
                            idSeed: UUID) -> BudgetSuggestionPlan {
        var newBudgets: [Budget] = []
        var changes: [BudgetChange] = []
        var kept = 0
        for s in set.suggestions {
            let choice = choices[s.categoryId] ?? BudgetSuggestionChoice(amount: s.suggested)
            guard choice.included, choice.amount > 0 else { continue }
            if let existing = s.existing {
                if choice.replaceYours, choice.amount != existing.monthlyLimit {
                    changes.append(BudgetChange(budgetId: existing.id, categoryId: s.categoryId,
                                                from: existing.monthlyLimit, to: choice.amount))
                } else if !choice.replaceYours, existing.monthlyLimit != choice.amount {
                    kept += 1
                }
            } else {
                newBudgets.append(Budget(id: derivedId(idSeed, categoryId: s.categoryId), categoryId: s.categoryId,
                                         monthlyLimit: choice.amount))
            }
        }
        return BudgetSuggestionPlan(newBudgets: newBudgets, changes: changes, keptCount: kept)
    }

    static func derivedId(_ seed: UUID, categoryId: UUID) -> UUID {
        var bytes = seed.uuid
        let other = categoryId.uuid
        withUnsafeMutableBytes(of: &bytes) { p in
            withUnsafeBytes(of: other) { q in for i in 0..<16 { p[i] ^= q[i] } }
        }
        return UUID(uuid: bytes)
    }
}
