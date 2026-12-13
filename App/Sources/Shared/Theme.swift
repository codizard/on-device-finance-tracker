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

    /// Inside a hollow chart point (a derived balance, ACC-8): the grouped list row's background.
    static let chartPointFill = Color(uiColor: .secondarySystemGroupedBackground)

    static func accent(_ choice: AccentChoice) -> Color { Color(uiColor: .theme(ThemePalette.accent(choice))) }
    static func accentFill(_ choice: AccentChoice) -> Color { Color(uiColor: .themeFill(ThemePalette.accent(choice))) }

    /// A stored category colour as drawn now: contrast-safe variant if needed, the store untouched
    /// (THEME-8).
    static func category(_ storedHex: String, scheme: ColorScheme) -> Color {
        Color(financeHex: CategoryColorContrast.renderHex(storedHex, dark: scheme == .dark))
    }

    /// Distinct colours for chart series keyed by account (the account-balance lines, and the
    /// single-month account list), where there is no stored colour to use. Swift Charts' own
    /// palette repeats after seven, so an eighth and ninth account reused a hue (Cash and Home both
    /// came out blue). These ten hues stay separable; each clears 3:1 against the grouped-list card
    /// in Light (on white) and Dark (on #1C1C1E). Light/Dark values; the Increase-Contrast slots
    /// reuse them (they already pass).
    private static let seriesColors: [ThemeColor] = [
        ThemeColor("#0A6CFF", "#5AB0FF", "#0A6CFF", "#5AB0FF"),  // blue
        ThemeColor("#B5620F", "#FF9F4A", "#B5620F", "#FF9F4A"),  // orange
        ThemeColor("#177D4C", "#38C96F", "#177D4C", "#38C96F"),  // green
        ThemeColor("#9A3BBE", "#D08BF5", "#9A3BBE", "#D08BF5"),  // purple
        ThemeColor("#0E7F8E", "#3FC9DE", "#0E7F8E", "#3FC9DE"),  // teal
        ThemeColor("#C21E6A", "#FF74A8", "#C21E6A", "#FF74A8"),  // pink
        ThemeColor("#8A5A3C", "#CBA07C", "#8A5A3C", "#CBA07C"),  // brown
        ThemeColor("#4F4FD6", "#9A98FF", "#4F4FD6", "#9A98FF"),  // indigo
        ThemeColor("#CE2318", "#FF8A82", "#CE2318", "#FF8A82"),  // red
        ThemeColor("#7E6A12", "#D8BE3C", "#7E6A12", "#D8BE3C"),  // gold
    ]

    /// The series colour at `index`, wrapping round the palette. Dynamic (follows Light/Dark and
    /// Increase Contrast), so a chart or list need not pass the colour scheme.
    static func series(_ index: Int) -> Color {
        let count = seriesColors.count
        return Color(uiColor: .theme(seriesColors[((index % count) + count) % count]))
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

// `UIColor(financeHex:)`, `.theme(_:)` and `.themeFill(_:)` live in App/SharedWithWidget/ThemeColors.swift
// (compiled into the app and the widget extension, WIDGET1).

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
