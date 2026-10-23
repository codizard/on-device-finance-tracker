import Foundation

/// Decides which entry-form fields a scanned receipt fills.
///
/// Rule: a receipt fills every field it has a value for, EXCEPT fields the user has typed or picked
/// themselves in this form session. Defaults the form chose on its own (today's date, the last-used
/// account) are not the user's input, so the receipt replaces them. Editing an existing transaction
/// passes every field as `edited`, so nothing is overwritten silently; the app offers the receipt's
/// values as an explicit "Use receipt values" action instead (`apply(_:to:edited: [])`).
///
/// Replacing a receipt: pass the previous fill (`Previous`). Fields the old receipt filled (and the
/// user hasn't edited since) go back to their pre-receipt `baseline` first, so the new receipt never
/// inherits the old one's merchant category. `revert` does the same for "Remove Receipt".
///
/// Dates compare by calendar day (the parser returns noon on the receipt day; the form holds "now").
/// Merchants compare case- and whitespace-insensitively ("TRADER JOE'S" = "Trader Joe's").
public enum ReceiptAutofill {
    public enum Field: String, CaseIterable, Hashable, Sendable {
        case amount, merchant, date, category, account
    }

    /// The fields the autofill reads and writes. All optional: nil = no value.
    public struct Values: Hashable, Sendable {
        public var amount: Decimal?
        public var merchant: String?
        public var date: Date?
        public var categoryId: UUID?
        public var accountId: UUID?

        public init(amount: Decimal? = nil, merchant: String? = nil, date: Date? = nil,
                    categoryId: UUID? = nil, accountId: UUID? = nil) {
            self.amount = amount
            self.merchant = merchant
            self.date = date
            self.categoryId = categoryId
            self.accountId = accountId
        }
    }

    /// What an earlier receipt did to the form.
    public struct Previous: Hashable, Sendable {
        /// Form values before any receipt filled them.
        public var baseline: Values
        /// Fields the receipt filled.
        public var filled: Set<Field>

        public init(baseline: Values, filled: Set<Field>) {
            self.baseline = baseline
            self.filled = filled
        }
    }

    public struct Result: Hashable, Sendable {
        public var values: Values
        /// Fields whose value now comes from the receipt (and differs from before).
        public var filled: Set<Field>
    }

    /// Merges `receipt` into `current`, skipping `edited` fields and receipt fields that are empty.
    /// `allowsCategory` is false for transfers (they never carry a category). With `previous`, the
    /// old receipt's fills are undone first (see type comment).
    public static func apply(_ receipt: Values, to current: Values, edited: Set<Field>,
                             previous: Previous? = nil, allowsCategory: Bool = true,
                             calendar: Calendar) -> Result {
        let start = previous.map { revert(current, previous: $0, edited: edited) } ?? current
        var values = start
        var filled: Set<Field> = []

        if !edited.contains(.amount), let amount = receipt.amount, amount > 0, amount != start.amount {
            values.amount = amount
            filled.insert(.amount)
        }
        let merchant = clean(receipt.merchant)
        if !edited.contains(.merchant), !merchant.isEmpty,
           merchant.caseInsensitiveCompare(clean(start.merchant)) != .orderedSame {
            values.merchant = merchant
            filled.insert(.merchant)
        }
        if !edited.contains(.date), let date = receipt.date,
           !(start.date.map { calendar.isDate($0, inSameDayAs: date) } ?? false) {
            values.date = date
            filled.insert(.date)
        }
        if allowsCategory, !edited.contains(.category), let id = receipt.categoryId, id != start.categoryId {
            values.categoryId = id
            filled.insert(.category)
        }
        if !edited.contains(.account), let id = receipt.accountId, id != start.accountId {
            values.accountId = id
            filled.insert(.account)
        }
        return Result(values: values, filled: filled)
    }

    /// Undoes a receipt's fills: every field it filled that the user hasn't edited since goes back to
    /// the baseline value.
    public static func revert(_ current: Values, previous: Previous, edited: Set<Field>) -> Values {
        var values = current
        for field in previous.filled where !edited.contains(field) {
            switch field {
            case .amount: values.amount = previous.baseline.amount
            case .merchant: values.merchant = previous.baseline.merchant
            case .date: values.date = previous.baseline.date
            case .category: values.categoryId = previous.baseline.categoryId
            case .account: values.accountId = previous.baseline.accountId
            }
        }
        return values
    }

    /// Fields where the receipt has a value that differs from `current` (for "Use receipt values").
    public static func differences(_ receipt: Values, from current: Values, allowsCategory: Bool = true,
                                   calendar: Calendar) -> Set<Field> {
        apply(receipt, to: current, edited: [], allowsCategory: allowsCategory, calendar: calendar).filled
    }

    /// "amount, merchant and date" — for the "Filled from receipt" caption. Fixed field order.
    public static func describe(_ fields: Set<Field>) -> String {
        let names = Field.allCases.filter(fields.contains).map(\.rawValue)
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    private static func clean(_ s: String?) -> String {
        s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
