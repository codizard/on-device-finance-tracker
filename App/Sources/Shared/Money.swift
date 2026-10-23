import Foundation

/// Money formatting and parsing. Display only — no business math here (that lives in FinanceCore).
/// Always `Decimal`, never `Double`.
enum Money {
    /// Currency for display: the user's choice from Settings (mirrored from
    /// `AppSettingsRecord.currencyCode` into UserDefaults so non-SwiftData call sites follow it),
    /// otherwise the device locale's currency.
    static var defaultCurrencyCode: String {
        UserDefaults.standard.string(forKey: preferredCurrencyKey) ?? localeCurrencyCode
    }

    /// ISO 4217 code of the device locale, falling back to USD.
    static var localeCurrencyCode: String {
        Locale.current.currency?.identifier ?? "USD"
    }

    static let preferredCurrencyKey = "preferredCurrencyCode"

    /// Called by Settings / restore / erase. nil clears the override (back to the locale currency).
    static func setPreferredCurrencyCode(_ code: String?) {
        if let code {
            UserDefaults.standard.set(code, forKey: preferredCurrencyKey)
        } else {
            UserDefaults.standard.removeObject(forKey: preferredCurrencyKey)
        }
    }

    /// "$1,234.56" / "-$12.00" in the given (or current) locale.
    static func format(
        _ amount: Decimal,
        currencyCode: String = Money.defaultCurrencyCode,
        locale: Locale = .current
    ) -> String {
        amount.formatted(.currency(code: currencyCode).locale(locale))
    }

    /// Formats a value that is stored positive, signed for display by direction:
    /// expense -> "-$12.00", income -> "+$12.00", transfer -> "$12.00".
    static func formatSigned(
        _ amount: Decimal,
        isExpense: Bool,
        isIncome: Bool,
        currencyCode: String = Money.defaultCurrencyCode,
        locale: Locale = .current
    ) -> String {
        let magnitude = format(amount < 0 ? -amount : amount, currencyCode: currencyCode, locale: locale)
        if isExpense { return "-" + magnitude }
        if isIncome { return "+" + magnitude }
        return magnitude
    }

    /// Plain decimal text for editing (no currency symbol, no grouping), e.g. "1234.5" -> "1234.50"
    /// in the locale's decimal separator. Returns "" for nil.
    static func editingText(for amount: Decimal?, locale: Locale = .current) -> String {
        guard let amount else { return "" }
        return amount.formatted(
            .number
                .grouping(.never)
                .precision(.fractionLength(0...2))
                .locale(locale)
        )
    }

    /// Lenient parse of user-typed text: strips currency symbols, spaces and grouping separators,
    /// accepts the locale's decimal separator (and "." as a fallback). Returns nil if not a number.
    static func parse(_ text: String, locale: Locale = .current) -> Decimal? {
        let decimalSeparator = locale.decimalSeparator ?? "."
        let groupingSeparator = locale.groupingSeparator ?? ","

        // "." is accepted as a decimal point too, unless the locale uses "." for grouping (de_DE).
        let acceptsDotAsDecimal = groupingSeparator != "."

        var cleaned = ""
        for character in text {
            let s = String(character)
            if character.isNumber && character.isASCII {
                cleaned.append(character)
            } else if s == decimalSeparator || (acceptsDotAsDecimal && s == ".") {
                cleaned.append(".")
            } else if s == "-" || s == "\u{2212}" {
                cleaned.append("-")
            } else if s == groupingSeparator {
                continue
            }
            // Everything else (currency symbols, spaces, letters) is dropped.
        }

        // A lone "-" or "." or a misplaced minus is not a number.
        guard !cleaned.isEmpty, cleaned != "-", cleaned != "." else { return nil }
        if cleaned.dropFirst().contains("-") { return nil }
        if cleaned.filter({ $0 == "." }).count > 1 { return nil }

        // Parse with a fixed POSIX locale since `cleaned` is now normalised to "." decimals.
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }
}
