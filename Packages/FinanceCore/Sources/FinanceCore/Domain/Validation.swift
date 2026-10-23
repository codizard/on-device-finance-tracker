import Foundation

public enum ValidationError: Error, Hashable, Sendable {
    case nonPositiveAmount
    case transferMissingDestination
    case transferToSameAccount
    case transferHasCategory
    case destinationOnNonTransfer
}

public enum Validation {
    /// Returns every rule the field combination violates (empty = valid).
    public static func errors(
        amount: Decimal,
        type: TransactionType,
        categoryId: UUID?,
        accountId: UUID,
        toAccountId: UUID?
    ) -> [ValidationError] {
        var result: [ValidationError] = []
        if amount <= 0 { result.append(.nonPositiveAmount) }
        if type == .transfer {
            if let to = toAccountId {
                if to == accountId { result.append(.transferToSameAccount) }
            } else {
                result.append(.transferMissingDestination)
            }
            if categoryId != nil { result.append(.transferHasCategory) }
        } else if toAccountId != nil {
            result.append(.destinationOnNonTransfer)
        }
        return result
    }

    public static func errors(for transaction: Transaction) -> [ValidationError] {
        errors(amount: transaction.amount, type: transaction.type, categoryId: transaction.categoryId,
               accountId: transaction.accountId, toAccountId: transaction.toAccountId)
    }

    public static func errors(for rule: RecurringRule) -> [ValidationError] {
        errors(amount: rule.amount, type: rule.type, categoryId: rule.categoryId,
               accountId: rule.accountId, toAccountId: rule.toAccountId)
    }

    public static func isValid(_ transaction: Transaction) -> Bool { errors(for: transaction).isEmpty }
    public static func isValid(_ rule: RecurringRule) -> Bool { errors(for: rule).isEmpty }
}
