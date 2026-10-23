import SwiftUI
import FinanceCore

/// Icon for a transaction row: the category's colored icon, a neutral "transfer" icon for
/// transfers, or a neutral question mark when uncategorized / the category id no longer resolves.
struct CategoryBadge: View {
    let category: CategoryRecord?
    var type: TransactionType = .expense
    var size: CGFloat = 32

    static let neutralColorHex = "#8E8E93"

    var body: some View {
        if type == .transfer {
            CategoryIcon(symbolName: "arrow.left.arrow.right", colorHex: Self.neutralColorHex, size: size)
        } else if let category {
            CategoryIcon(category: category, size: size)
        } else {
            CategoryIcon(symbolName: "questionmark", colorHex: Self.neutralColorHex, size: size)
        }
    }
}

#Preview {
    HStack {
        CategoryBadge(category: nil)
        CategoryBadge(category: nil, type: .transfer)
    }
}
