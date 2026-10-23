import SwiftUI
import FinanceCore

/// A stored-positive transaction amount rendered with its direction:
/// expense "-$12.00" (primary), income "+$12.00" (green), transfer "$12.00" (secondary).
/// Monarch-style: expenses are not shouted in red; income is highlighted green.
struct SignedAmountText: View {
    let amount: Decimal
    let type: TransactionType
    var currencyCode: String = Money.defaultCurrencyCode

    var body: some View {
        Text(Money.formatSigned(
            amount,
            isExpense: type == .expense,
            isIncome: type == .income,
            currencyCode: currencyCode
        ))
        .monospacedDigit()
        // Single line, shrinks at large Dynamic Type sizes instead of wrapping mid-number, and
        // wins space over the title next to it.
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .layoutPriority(1)
        .foregroundStyle(TransactionTypeStyle.amountColor(for: type))
        // "Expense, $24.82" -> VoiceOver: "Expense, 24 dollars 82 cents" (not "minus …").
        .accessibilityLabel(AmountSpeech.transaction(amount, type: type, currencyCode: currencyCode))
    }
}

/// VoiceOver strings for money. Always the locale currency string (VoiceOver speaks "$24.82" as
/// "24 dollars 82 cents"), never a raw "+" / "−" / "-" prefix, which is read as "plus" / "minus"
/// or skipped. Direction and sign are spoken as words.
enum AmountSpeech {
    /// "Expense, $24.82" / "Income, $2,500.00" / "Transfer, $100.00".
    static func transaction(_ amount: Decimal, type: TransactionType, currencyCode: String) -> String {
        "\(TransactionTypeStyle.label(for: type)), \(Money.format(abs(amount), currencyCode: currencyCode))"
    }

    /// A signed balance or net value: "negative $12.00" / "$12.00".
    static func signed(_ amount: Decimal, currencyCode: String) -> String {
        amount < 0
            ? "negative \(Money.format(-amount, currencyCode: currencyCode))"
            : Money.format(amount, currencyCode: currencyCode)
    }

    /// Progress toward a budget: "62 percent of budget used". `fraction` is spent / limit.
    static func budgetUsed(_ fraction: Decimal) -> String {
        "\(percent(fraction)) percent of budget used"
    }

    /// Whole-number percent of a fraction (0.62 -> "62"), display only.
    static func percent(_ fraction: Decimal) -> String {
        let value = NSDecimalNumber(decimal: fraction * 100).doubleValue
        return value.formatted(.number.precision(.fractionLength(0)))
    }
}

/// Presentation for `TransactionType`. A namespace (not an extension on the FinanceCore enum) so it
/// cannot clash with presentation helpers other features or FinanceCore may add.
enum TransactionTypeStyle {
    /// Segmented-control order.
    static let order: [TransactionType] = [.expense, .income, .transfer]

    static func label(for type: TransactionType) -> String {
        switch type {
        case .expense: return "Expense"
        case .income: return "Income"
        case .transfer: return "Transfer"
        }
    }

    static func amountColor(for type: TransactionType) -> Color {
        switch type {
        case .expense: return .primary
        case .income: return Theme.positive
        case .transfer: return .secondary
        }
    }
}

#Preview {
    VStack(alignment: .trailing, spacing: 8) {
        SignedAmountText(amount: Decimal(string: "24.82")!, type: .expense)
        SignedAmountText(amount: 2500, type: .income)
        SignedAmountText(amount: 100, type: .transfer)
    }
}
