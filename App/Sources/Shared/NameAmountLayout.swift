import SwiftUI

/// A name (and its captions) with an amount: side by side with a Spacer, or — at accessibility text
/// sizes — stacked, the amount on its own line, leading. Side by side at AX XL both columns broke
/// words letter by letter ("Cas / h", "$172,55 / 0.98") (F1 sign-off review).
struct NameAmountLayout<Name: View, Amount: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let name: () -> Name
    @ViewBuilder let amount: () -> Amount
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                name()
                amount()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: spacing) {
                name()
                Spacer(minLength: 0)
                amount()
            }
        }
    }
}
