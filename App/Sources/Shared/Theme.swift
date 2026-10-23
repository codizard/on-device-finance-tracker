import SwiftUI
import UIKit
import FinanceCore

/// The app's colours and appearance (docs/requirements/THEMES_AND_DASHBOARD.md, Iteration A).
/// Values come from `FinanceCore.ThemePalette`; this file only maps hex → dynamic colours. It is the
/// one place in `App/Sources` allowed to name system colours (`verify.sh` theme check).
enum Theme {
    /// UserDefaults keys (pinned, GR-9). Display preferences of this device: not in backups.
    static let appearanceKey = "appearance"
    static let accentKey = "accentColor"

    static let positive = Color(uiColor: .theme(ThemePalette.positive))
    static let negative = Color(uiColor: .theme(ThemePalette.negative))
    static let warning = Color(uiColor: .theme(ThemePalette.warning))
    /// Informational marks (review flags, the chart "net" series): blue whatever the accent.
    static let info = Color(uiColor: .theme(ThemePalette.info))

    /// Fills that carry a white glyph or label (swipe actions, tiles): the Light value always.
    static let positiveFill = Color(uiColor: .themeFill(ThemePalette.positive))
    static let negativeFill = Color(uiColor: .themeFill(ThemePalette.negative))
    static let warningFill = Color(uiColor: .themeFill(ThemePalette.warning))
    static let infoFill = Color(uiColor: .themeFill(ThemePalette.info))

    static func accent(_ choice: AccentChoice) -> Color { Color(uiColor: .theme(ThemePalette.accent(choice))) }
    static func accentFill(_ choice: AccentChoice) -> Color { Color(uiColor: .themeFill(ThemePalette.accent(choice))) }

    /// A stored category colour as drawn now: contrast-safe variant if needed, the store untouched
    /// (THEME-8).
    static func category(_ storedHex: String, scheme: ColorScheme) -> Color {
        Color(financeHex: CategoryColorContrast.renderHex(storedHex, dark: scheme == .dark))
    }

    static var storedAppearance: AppearanceChoice {
        AppearanceChoice.stored(UserDefaults.standard.string(forKey: appearanceKey))
    }

    static var storedAccent: AccentChoice {
        AccentChoice.stored(UserDefaults.standard.string(forKey: accentKey))
    }

    /// Applies the stored appearance and accent to every window of every scene — including the lock
    /// / privacy cover window — so sheets, alerts and UIKit-presented pickers follow it too (SwiftUI
    /// `.preferredColorScheme` doesn't reach separate windows). Call on launch, after a change, and
    /// when a window is created.
    @MainActor
    static func applyToWindows() {
        let style: UIUserInterfaceStyle
        switch storedAppearance {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        let tint = UIColor.theme(ThemePalette.accent(storedAccent))
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
                window.tintColor = tint
            }
        }
    }
}

extension UIColor {
    convenience init(financeHex hex: String) {
        let (r, g, b) = Contrast.rgb(hex) ?? (0.56, 0.56, 0.58)
        self.init(red: r, green: g, blue: b, alpha: 1)
    }

    /// A text colour that follows Light/Dark and Increase Contrast.
    static func theme(_ color: ThemeColor) -> UIColor {
        UIColor { traits in
            UIColor(financeHex: color.hex(dark: traits.userInterfaceStyle == .dark,
                                          increasedContrast: traits.accessibilityContrast == .high))
        }
    }

    /// A fill under a white glyph: the Light value in every appearance (IC Light with Increase Contrast).
    static func themeFill(_ color: ThemeColor) -> UIColor {
        UIColor { traits in UIColor(financeHex: color.fillHex(increasedContrast: traits.accessibilityContrast == .high)) }
    }
}

private struct AccentChoiceKey: EnvironmentKey {
    static let defaultValue: AccentChoice = .green
}

extension EnvironmentValues {
    /// The user's accent, for the few places that need the colour itself rather than `.tint`
    /// (fills under a white glyph, chart gradients).
    var accentChoice: AccentChoice {
        get { self[AccentChoiceKey.self] }
        set { self[AccentChoiceKey.self] = newValue }
    }
}

/// The app's prominent (filled) button. Its white label sits on the accent, so the fill is the
/// accent's FILL value (Light, or IC Light) in every appearance: the inherited `.tint` is the text
/// value, which in Dark is too light under white (2:1 for Teal). `verify.sh` rejects a bare
/// `.borderedProminent` outside this file.
private struct ProminentButtonStyle: ViewModifier {
    let choice: AccentChoice?
    @Environment(\.accentChoice) private var environmentChoice

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(Theme.accentFill(choice ?? environmentChoice))
    }
}

extension View {
    /// `choice` overrides the environment's accent (the lock cover's window has no app environment).
    func prominentButton(_ choice: AccentChoice? = nil) -> some View {
        modifier(ProminentButtonStyle(choice: choice))
    }
}

/// A menu picker row whose value is drawn in the CURRENT accent. A plain menu `Picker` keeps the
/// tint it was built with (List reuses its UIKit button), so on the screen where the accent is
/// chosen it stayed on the old colour. Looks like the native row: title, value, up/down chevron.
struct TintedMenuPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let label: (Value) -> String
    var identifier: String = ""
    @Environment(\.accentChoice) private var accentChoice
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // The whole row opens the menu, like the native row.
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    // Title and value side by side broke the title mid-word ("Ap-pear-ance").
                    VStack(alignment: .leading, spacing: 4) {
                        titleText
                        HStack(spacing: 4) { valueText.multilineTextAlignment(.leading); chevron }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 4) {
                        titleText
                        Spacer(minLength: 12)
                        valueText.multilineTextAlignment(.trailing)
                        chevron
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }

    private var titleText: some View {
        Text(title).foregroundStyle(Color.primary)
    }

    private var valueText: some View {
        Text(label(selection)).foregroundStyle(Theme.accent(accentChoice))
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.footnote.weight(.medium))
            .foregroundStyle(Theme.accent(accentChoice))
            .accessibilityHidden(true)
    }
}
