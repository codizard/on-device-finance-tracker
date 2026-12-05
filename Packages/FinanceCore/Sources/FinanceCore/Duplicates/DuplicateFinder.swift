import Foundation

/// Finds saved transactions that look like the one being entered, so the entry form can say
/// "already saved" (the same receipt scanned twice, a paycheck typed after recurring auto-created it).
///
/// A match has the same type (expense or income; transfers are never matched), the same amount at
/// currency precision (stored amounts round-trip through SQLite REAL, so compare rounded), the same
/// merchant ignoring case, spacing, apostrophe style and accents (`MerchantSuggester.normalize`; an
/// empty merchant never matches) and the same calendar day.
/// It only informs: nothing is blocked or changed.
public enum DuplicateFinder {
    public static func matches(amount: Decimal, merchant: String, date: Date, type: TransactionType,
                               in transactions: [Transaction], calendar: Calendar) -> [Transaction] {
        guard type != .transfer, amount > 0 else { return [] }
        let key = MerchantSuggester.normalize(merchant)
        guard !key.isEmpty else { return [] }
        let target = rounded(amount)
        return transactions.filter { t in
            t.type == type
                && rounded(t.amount) == target
                && MerchantSuggester.normalize(t.merchant) == key
                && calendar.isDate(t.date, inSameDayAs: date)
        }
    }

    /// MOVE1 "Check my move": the same rule as `matches` as a grouping key (type, amount at 4 dp, normalised
    /// merchant, calendar day), so two saved transactions that `matches` would pair have equal keys. nil for
    /// what `matches` never pairs (a transfer, an empty merchant, an amount ≤ 0).
    public struct Key: Hashable, Sendable {
        public var type: TransactionType
        public var amount: Decimal
        public var merchant: String
        public var day: Date
    }

    public static func key(of t: Transaction, calendar: Calendar) -> Key? {
        guard t.type != .transfer, t.amount > 0 else { return nil }
        let merchant = MerchantSuggester.normalize(t.merchant)
        guard !merchant.isEmpty else { return nil }
        return Key(type: t.type, amount: rounded(t.amount), merchant: merchant, day: calendar.startOfDay(for: t.date))
    }

    /// "Mark paid" on a reminder (`RecurringProcessor.markPaid`): a saved transaction that looks like the
    /// one it would add — the rule's type and amount, its merchant (else its name), the occurrence's
    /// day. nil when Mark paid adds nothing (this rule already has a transaction that day) or for a
    /// transfer. Like the form, it only informs.
    public static func markPaidMatch(rule: RecurringRule, occurrence: Date, in transactions: [Transaction],
                                     calendar: Calendar) -> Transaction? {
        if transactions.contains(where: { $0.recurringRuleId == rule.id && calendar.isDate($0.date, inSameDayAs: occurrence) }) {
            return nil
        }
        return matches(amount: rule.amount, merchant: rule.merchant.isEmpty ? rule.name : rule.merchant,
                       date: occurrence, type: rule.type, in: transactions, calendar: calendar).first
    }

    /// Four places: removes REAL noise (12.7599999…) without merging real cents.
    static func rounded(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 4, .plain)
        return result
    }
}
