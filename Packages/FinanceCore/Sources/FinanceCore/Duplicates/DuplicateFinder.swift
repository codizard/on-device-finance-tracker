import Foundation

/// Finds saved transactions that look like the one being entered, so the entry form can say
/// "already saved" (the same receipt scanned twice, a paycheck typed after recurring auto-created it).
///
/// A match has the same type (expense or income; transfers are never matched), the same amount at
/// currency precision (stored amounts round-trip through SQLite REAL, so compare rounded), the same
/// merchant ignoring case and spacing (an empty merchant never matches) and the same calendar day.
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

    /// Four places: removes REAL noise (12.7599999…) without merging real cents.
    static func rounded(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 4, .plain)
        return result
    }
}
