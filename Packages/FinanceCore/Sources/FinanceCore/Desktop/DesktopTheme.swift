import Foundation

/// DESKTOP1: the desktop page's colours come from the same `ThemePalette` as the phone (CSS custom
/// properties, Light / Dark / Increased Contrast via media queries), prepended to the static CSS.
public enum DesktopTheme {
    public static func cssVariables(accent: AccentChoice) -> String {
        let a = ThemePalette.accent(accent)
        func block(dark: Bool, ic: Bool) -> String {
            """
              --accent: \(a.hex(dark: dark, increasedContrast: ic));
              --accent-fill: \(a.fillHex(increasedContrast: ic));
              --positive: \(ThemePalette.positive.hex(dark: dark, increasedContrast: ic));
              --negative: \(ThemePalette.negative.hex(dark: dark, increasedContrast: ic));
              --warning: \(ThemePalette.warning.hex(dark: dark, increasedContrast: ic));
              --info: \(ThemePalette.info.hex(dark: dark, increasedContrast: ic));
            """
        }
        return """
        :root {
        \(block(dark: false, ic: false))
        }
        @media (prefers-color-scheme: dark) { :root {
        \(block(dark: true, ic: false))
        } }
        @media (prefers-contrast: more) { :root {
        \(block(dark: false, ic: true))
        } }
        @media (prefers-color-scheme: dark) and (prefers-contrast: more) { :root {
        \(block(dark: true, ic: true))
        } }

        """
    }
}
