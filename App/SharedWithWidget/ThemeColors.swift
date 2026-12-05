import SwiftUI
import UIKit
import FinanceCore

// WIDGET1: the hex → dynamic colour mapping, compiled into BOTH the app and the widget extension (the
// extension can't compile Shared/Theme.swift, which reaches every window through UIApplication). Values
// come from `FinanceCore.ThemePalette`; with Shared/Theme.swift this is the only file allowed to build a
// colour from components (verify.sh theme check).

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
