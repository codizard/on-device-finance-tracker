import SwiftUI

/// Reusable money input bound to a `Decimal?` (nil = empty / not a number).
///
/// Text-based rather than `TextField(value:format:)` because the format-style variant only commits
/// on submit/focus loss, which loses the value if the user taps Save directly. Here the binding is
/// updated on every keystroke.
///
/// - `allowsNegative`: shows a ± button (the decimal pad has no minus key). Use for opening
///   balances; transaction amounts are always positive (direction comes from the type).
/// - `prominent`: large, bold style for the entry screen's first field.
struct AmountField: View {
    let title: String
    @Binding var amount: Decimal?
    var currencyCode: String = Money.defaultCurrencyCode
    var allowsNegative: Bool = false
    var prominent: Bool = false
    /// Shown while the field is empty (e.g. "0"); nil = the title. The value itself starts empty, so
    /// there is nothing to delete before typing (F1).
    var placeholder: String? = nil

    @State private var text: String = ""
    /// Prominent style follows Dynamic Type from these default point sizes.
    @ScaledMetric(relativeTo: .largeTitle) private var prominentFontSize: CGFloat = 48
    @ScaledMetric(relativeTo: .largeTitle) private var prominentSymbolFontSize: CGFloat = 40
    /// Prevents the text->binding->text loop from rewriting what the user is typing.
    @State private var lastPublished: Decimal?

    var body: some View {
        HStack(spacing: 8) {
            if allowsNegative {
                Button {
                    toggleSign()
                } label: {
                    Image(systemName: "plusminus")
                        .frame(minWidth: 32, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Toggle negative")
                .accessibilityHint("Switches the amount between positive and negative")
            }

            Text(currencySymbol)
                .font(prominent ? .system(size: prominentSymbolFontSize, weight: .semibold, design: .rounded) : .body)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(placeholder ?? title, text: $text)
                .keyboardType(.decimalPad)
                .font(prominent ? .system(size: prominentFontSize, weight: .bold, design: .rounded) : .body)
                .minimumScaleFactor(0.5)
                .accessibilityLabel(title)
                .accessibilityValue(amount.map { Money.format($0, currencyCode: currencyCode) } ?? "Empty")
        }
        .onAppear {
            text = Money.editingText(for: amount)
            lastPublished = amount
        }
        .onChange(of: text) { _, newText in
            var parsed = Money.parse(newText)
            if !allowsNegative, let value = parsed, value < 0 {
                parsed = -value
            }
            lastPublished = parsed
            amount = parsed
        }
        .onChange(of: amount) { _, newAmount in
            // Only react to changes made from outside (e.g. OCR prefill), not our own echo.
            guard newAmount != lastPublished else { return }
            lastPublished = newAmount
            text = Money.editingText(for: newAmount)
        }
    }

    private var currencySymbol: String { Self.currencySymbol(for: currencyCode) }

    /// The symbol of the configured currency as written in the current locale ("$", "€", "CA$").
    static func currencySymbol(for currencyCode: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = .current
        formatter.currencyCode = currencyCode
        return formatter.currencySymbol ?? currencyCode
    }

    private func toggleSign() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("-") {
            text = String(trimmed.dropFirst())
        } else {
            text = "-" + trimmed
        }
    }
}

#Preview {
    struct Demo: View {
        @State var amount: Decimal? = Decimal(string: "24.82")
        @State var balance: Decimal? = Decimal(-150)
        var body: some View {
            Form {
                AmountField(title: "Amount", amount: $amount, prominent: true)
                AmountField(title: "Opening balance", amount: $balance, allowsNegative: true)
                Text(amount.map { Money.format($0) } ?? "nil")
            }
        }
    }
    return Demo()
}
