import SwiftUI
import SwiftData
import FinanceCore

/// One transaction in a list: category badge, merchant (or a fallback title), category · account
/// (or "From → To" for transfers), signed amount, and a paperclip when a receipt is attached.
/// Display-only: callers pass already-resolved category/account records.
struct TransactionRow: View {
    let transaction: TransactionRecord
    let category: CategoryRecord?
    let account: AccountRecord?
    let toAccount: AccountRecord?
    let currencyCode: String

    private var type: TransactionType { transaction.transactionType }

    var title: String {
        let merchant = transaction.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        if !merchant.isEmpty { return merchant }
        if type == .transfer { return "Transfer" }
        return category?.name ?? "Uncategorized"
    }

    var subtitle: String {
        let accountName = account?.name ?? "Unknown account"
        if type == .transfer {
            return "\(accountName) → \(toAccount?.name ?? "Unknown account")"
        }
        return "\(category?.name ?? "Uncategorized") · \(accountName)"
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryBadge(category: category, type: type, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                // Two lines so large Dynamic Type sizes wrap instead of hiding the merchant.
                Text(title)
                    .font(.body)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if transaction.needsReview {
                Circle()
                    .fill(Theme.info)
                    .frame(width: 8, height: 8)
                    .accessibilityElement()
                    .accessibilityLabel("Needs review")
            }
            if transaction.receiptFileName != nil {
                Image(systemName: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Has receipt")
            }
            SignedAmountText(amount: transaction.amount, type: type, currencyCode: currencyCode)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
