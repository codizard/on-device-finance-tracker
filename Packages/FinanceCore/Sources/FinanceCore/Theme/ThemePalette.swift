import Foundation

/// The user's appearance choice (Settings → Appearance). Stored raw values are pinned (GR-9).
public enum AppearanceChoice: String, CaseIterable, Sendable {
    case system, light, dark

    /// Reads a stored value; anything unknown or missing is `.system` (never rewritten here).
    public static func stored(_ raw: String?) -> AppearanceChoice { raw.flatMap(Self.init(rawValue:)) ?? .system }

    /// What Settings writes: nil (no key) for the default, so "no choice made" stays "no choice".
    public var storedValue: String? { self == .system ? nil : rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// The app's accent colour choice. Stored raw values are pinned (GR-9). No red (negative / over
/// budget), no yellow (fails contrast), no orange (budget "approaching").
public enum AccentChoice: String, CaseIterable, Sendable {
    case green, blue, indigo, purple, teal, graphite

    public static func stored(_ raw: String?) -> AccentChoice { raw.flatMap(Self.init(rawValue:)) ?? .green }

    /// What Settings writes: nil (no key) for the default.
    public var storedValue: String? { self == .green ? nil : rawValue }

    public var displayName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// One app-owned colour in each appearance: Light / Dark / Increased-Contrast Light / IC Dark,
/// as "#RRGGBB". "Text" values are for text, tint, icons and chart marks.
public struct ThemeColor: Hashable, Sendable {
    public let light: String
    public let dark: String
    public let icLight: String
    public let icDark: String

    public init(_ light: String, _ dark: String, _ icLight: String, _ icDark: String) {
        self.light = light; self.dark = dark; self.icLight = icLight; self.icDark = icDark
    }

    public func hex(dark isDark: Bool, increasedContrast: Bool) -> String {
        switch (isDark, increasedContrast) {
        case (false, false): return light
        case (true, false): return dark
        case (false, true): return icLight
        case (true, true): return icDark
        }
    }

    /// Fills that carry a white glyph or label use the Light value in every appearance (IC Light
    /// under Increase Contrast): it is ≥ 4.5:1 against white, so the glyph stays readable.
    public func fillHex(increasedContrast: Bool) -> String { increasedContrast ? icLight : light }
}

/// Every colour the app owns (docs/requirements/THEMES_AND_DASHBOARD.md §4.1). Contrast targets
/// are enforced by `ThemePaletteTests`; views never hold colour literals for these.
public enum ThemePalette {
    public static func accent(_ choice: AccentChoice) -> ThemeColor {
        switch choice {
        case .green: return ThemeColor("#177D5C", "#1EA67A", "#115D44", "#26D19A")
        case .blue: return ThemeColor("#0040DD", "#2B95FF", "#003ED5", "#7DBEFF")
        case .indigo: return ThemeColor("#5856D6", "#8987FF", "#3C39CF", "#B4B2FF")
        case .purple: return ThemeColor("#8944AB", "#C66DF3", "#72388E", "#DBA3F8")
        case .teal: return ThemeColor("#217989", "#40C8E0", "#185964", "#40C8E0")
        case .graphite: return ThemeColor("#6C6C70", "#AEAEB2", "#505053", "#B8B8BC")
        }
    }

    /// Income, under budget, spending down, chart income.
    public static let positive = ThemeColor("#217E38", "#30D158", "#195E2A", "#38D35F")
    /// Negative net / net worth, over budget, spending up, chart expense, errors.
    public static let negative = ThemeColor("#DD0C00", "#FF5B51", "#A50900", "#FF9E98")
    /// Budget approaching, warnings ("Already saved").
    public static let warning = ThemeColor("#A15E00", "#FF9F0A", "#784600", "#FFA417")
    /// Informational marks (review flags, chart "net" series): the blue accent row, whatever the
    /// user's accent.
    public static let info = accent(.blue)

    /// Every token, for the contrast test.
    public static var allColors: [(name: String, color: ThemeColor)] {
        AccentChoice.allCases.map { ("accent \($0.rawValue)", accent($0)) }
            + [("positive", positive), ("negative", negative), ("warning", warning)]
    }

    /// Backgrounds each appearance's text values are checked against.
    public static let lightBackgrounds = ["#FFFFFF", "#F2F2F7"]
    public static let darkBackgrounds = ["#000000", "#1C1C1E", "#2C2C2E"]
}

/// WCAG 2.x contrast.
public enum Contrast {
    /// sRGB "#RRGGBB" → (r, g, b) in 0…1; nil if malformed.
    public static func rgb(_ hex: String) -> (Double, Double, Double)? {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let v = UInt32(value, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    public static func luminance(_ hex: String) -> Double? {
        guard let (r, g, b) = rgb(hex) else { return nil }
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// (L1 + 0.05) / (L2 + 0.05), lighter over darker; 1 for malformed input.
    public static func ratio(_ a: String, _ b: String) -> Double {
        guard let la = luminance(a), let lb = luminance(b) else { return 1 }
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
        func byte(_ c: Double) -> Int { Int((min(max(c, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

/// Category colours are stored data and never rewritten (THEME-8). When one is under 3:1 against
/// the card background of the current appearance, it is drawn with a variant that reaches 3:1 —
/// mixed toward black in Light, toward white in Dark — at render time only.
public enum CategoryColorContrast {
    /// The colours the category editor offers (Apple system palette, light variants). One list for
    /// the app's picker and the contrast tests.
    public static let curated: [String] = [
        "#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#00C7BE", "#30B0C7",
        "#32ADE6", "#007AFF", "#5856D6", "#AF52DE", "#FF2D55", "#A2845E",
        "#8E8E93",
    ]

    /// A glyph drawn ON a stored category colour (the editor's checkmark, the selected icon): white
    /// where white reaches 3:1, else black — never a faint white on yellow.
    public static func glyphHex(onFill fill: String) -> String {
        Contrast.ratio("#FFFFFF", fill) >= minimumRatio ? "#FFFFFF" : "#000000"
    }

    public static let minimumRatio = 3.0
    public static let lightCard = "#FFFFFF"
    public static let darkCard = "#1C1C1E"

    public static func renderHex(_ stored: String, dark: Bool) -> String {
        let card = dark ? darkCard : lightCard
        guard let (r, g, b) = Contrast.rgb(stored) else { return stored }
        if Contrast.ratio(stored, card) >= minimumRatio { return stored }
        let target: Double = dark ? 1 : 0
        for step in 1...20 {
            let t = Double(step) * 0.05
            let candidate = Contrast.hex(r + (target - r) * t, g + (target - g) * t, b + (target - b) * t)
            if Contrast.ratio(candidate, card) >= minimumRatio { return candidate }
        }
        return dark ? "#FFFFFF" : "#000000"
    }
}
