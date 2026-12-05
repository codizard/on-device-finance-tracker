import SwiftUI
import FinanceCore

/// INSIGHT1 "What changed this month": the lines FinanceCore `Insights.whatChanged` returns, as
/// calm text rows (a neutral symbol per kind, never red or green: a change is not good or bad).
/// Shared by the Dashboard card and the Reports section. Rows only; the caller owns the Section.
struct InsightRows: View {
    let insights: [SpendingInsight]
    let currencyCode: String

    var body: some View {
        ForEach(insights) { insight in
            Label {
                Text(insight.text(money: { InsightMoney.whole($0, currencyCode: currencyCode) }))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: Self.symbol(insight.kind))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("insight.line")
        }
    }

    static func symbol(_ kind: SpendingInsight.Kind) -> String {
        switch kind {
        case .above: return "arrow.up.right"
        case .below: return "arrow.down.right"
        case .onTrack: return "equal"
        case .newMerchant: return "storefront"
        }
    }

    /// The section footer: what the lines compare.
    static let footer = "This month so far, compared with the same days of the last three months."
}

enum InsightMoney {
    /// "$180": whole currency units (an insight is a sense of size; Reports has the cents).
    static func whole(_ amount: Decimal, currencyCode: String, locale: Locale = .current) -> String {
        amount.formatted(.currency(code: currencyCode).precision(.fractionLength(0)).locale(locale))
    }
}
