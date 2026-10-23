import SwiftUI
import FinanceCore

// MARK: - Hex colors

extension Color {
    /// "#RRGGBB" or "RRGGBB" -> Color. Invalid input yields gray.
    /// Named `financeHex` to avoid clashing with any other `Color(hex:)` extension.
    init(financeHex hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else {
            self = .gray
            return
        }
        self.init(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}

// MARK: - Curated pickers (categories)

enum CuratedStyles {
    /// SF Symbols offered in the category editor. All exist in SF Symbols 4 (iOS 16+).
    static let symbols: [String] = [
        "tag.fill", "house.fill", "building.columns.fill", "bolt.fill", "drop.fill", "flame.fill",
        "wifi", "phone.fill", "fork.knife", "cart.fill", "cup.and.saucer.fill", "wineglass.fill",
        "car.fill", "fuelpump.fill", "parkingsign.circle.fill", "bus.fill", "tram.fill", "bicycle",
        "wrench.and.screwdriver.fill", "airplane", "bed.double.fill", "bag.fill", "gift.fill",
        "tshirt.fill", "film.fill", "gamecontroller.fill", "music.note", "book.fill",
        "graduationcap.fill", "cross.case.fill", "heart.fill", "pills.fill", "pawprint.fill",
        "figure.and.child.holdinghands", "dumbbell.fill", "scissors", "repeat", "creditcard.fill",
        "banknote.fill", "briefcase.fill", "dollarsign.circle.fill", "chart.line.uptrend.xyaxis",
        "building.2.fill", "shield.fill", "doc.text.fill", "person.3.fill", "plus.circle.fill",
        "ellipsis.circle.fill",
    ]

    /// "#RRGGBB" colors offered in the category editor (Apple system palette, light variants).
    static let colors: [String] = CategoryColorContrast.curated

    /// VoiceOver names for `colors` (Apple system palette names).
    static let colorNames: [String: String] = [
        "#FF3B30": "Red", "#FF9500": "Orange", "#FFCC00": "Yellow", "#34C759": "Green",
        "#00C7BE": "Mint", "#30B0C7": "Teal", "#32ADE6": "Cyan", "#007AFF": "Blue",
        "#5856D6": "Indigo", "#AF52DE": "Purple", "#FF2D55": "Pink", "#A2845E": "Brown",
        "#8E8E93": "Gray",
    ]

    /// "Red" for a curated color, otherwise "Color FF3B30".
    static func spokenName(forColor hex: String) -> String {
        colorNames[hex.uppercased()] ?? "Color \(hex.replacingOccurrences(of: "#", with: ""))"
    }

    /// "fork.knife" -> "fork knife", "cart.fill" -> "cart": readable icon names for VoiceOver.
    static func spokenName(forSymbol symbol: String) -> String {
        let words = symbol.split(separator: ".").filter { $0 != "fill" && $0 != "circle" }
        return words.isEmpty ? symbol : words.joined(separator: " ")
    }
}

// MARK: - Category icon

/// Colored circle with the category's SF Symbol. Used in category lists, pickers, transaction rows.
struct CategoryIcon: View {
    let symbolName: String
    let colorHex: String
    var size: CGFloat = 32
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Drawn with a contrast-safe variant where the stored colour is too faint (THEME-8).
        let color = Theme.category(colorHex, scheme: colorScheme)
        ZStack {
            Circle()
                .fill(color.opacity(0.18))
            Image(systemName: symbolName)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension CategoryIcon {
    init(category: CategoryRecord, size: CGFloat = 32) {
        self.init(symbolName: category.symbolName, colorHex: category.colorHex, size: size)
    }
}

// MARK: - Account type presentation

extension AccountType {
    /// Picker order. Spelled out (not `allCases`) so the app does not depend on CaseIterable.
    static let uiOrder: [AccountType] = [.checking, .savings, .creditCard, .cash, .investment, .other]

    /// Prefixed `ui` to avoid clashing with any presentation helpers FinanceCore may add.
    var uiLabel: String {
        switch self {
        case .checking: return "Checking"
        case .savings: return "Savings"
        case .creditCard: return "Credit Card"
        case .cash: return "Cash"
        case .investment: return "Investment"
        case .other: return "Other"
        }
    }

    var uiSymbolName: String {
        switch self {
        case .checking: return "building.columns.fill"
        case .savings: return "banknote.fill"
        case .creditCard: return "creditcard.fill"
        case .cash: return "dollarsign.circle.fill"
        case .investment: return "chart.line.uptrend.xyaxis"
        case .other: return "wallet.pass.fill"
        }
    }
}

extension InvestmentKind {
    /// Order in the editor's Kind menu.
    static var uiOrder: [InvestmentKind] { [.brokerage, .retirement401k, .ira, .rothIRA, .hsa, .plan529, .crypto, .other] }

    var uiLabel: String {
        switch self {
        case .brokerage: return "Brokerage"
        case .retirement401k: return "401(k) / 403(b)"
        case .ira: return "Traditional IRA"
        case .rothIRA: return "Roth IRA"
        case .hsa: return "HSA"
        case .plan529: return "529 plan"
        case .crypto: return "Crypto"
        case .other: return "Other"
        }
    }

    /// Short form for row subtitles ("401(k) · Sam").
    var shortLabel: String {
        switch self {
        case .retirement401k: return "401(k)"
        case .ira: return "IRA"
        default: return uiLabel
        }
    }
}

extension AccountRecord {
    /// Row subtitle's type part: the investment kind when there is one ("Roth IRA"), else the type.
    /// An unknown stored kind reads "Investment" (the stored value is untouched, PORT-GR-9).
    var typeLabel: String {
        if accountType == .investment, let kind = InvestmentKind(rawValue: investmentKindRaw) { return kind.shortLabel }
        return accountType.uiLabel
    }
}
