import Foundation

/// Exact decimal text for numbers read from files (docs/requirements/PORTFOLIO.md §14.4, §14.6.1).
///
/// Share counts and prices are stored as text, not `Decimal`: the store keeps `Decimal` as REAL,
/// which would turn `0.123456789012` shares into noise. The canonical form is the one written to
/// the store, backups and CSV exports, so it must be stable: `.` separator, no grouping, no `+`,
/// no exponent, no trailing fractional zeros, `-` for negatives, `0` for zero. Nothing here goes
/// through `Double`.
public enum DecimalText {
    /// Decimal's mantissa holds 38 significant digits; more could not be kept exactly.
    public static let maxSignificantDigits = 38

    /// What a number cell of an imported file holds after cleaning.
    public enum Cell: Hashable, Sendable {
        /// Empty, `--`, `-`, `n/a`: the file has no number here.
        case none
        /// Canonical decimal text.
        case number(String)
        /// Not a number (or too many digits); the reason is shown with the line number.
        case invalid(String)
    }

    /// Cleans one number cell (§14.6.1): trims; strips `$ € £ ,` and spaces, a leading `+` and a
    /// trailing `%`; `(12.50)` and a trailing `-` mean negative; `--`, `-`, `n/a`, empty mean none.
    /// Anything else that isn't a plain decimal number is `.invalid`.
    public static func cell(_ raw: String) -> Cell {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if trimmed.isEmpty || trimmed == "-" || trimmed == "--" || lowered == "n/a" { return .none }

        var s = String.UnicodeScalarView()
        for ch in trimmed.unicodeScalars {
            switch ch {
            case "$", "€", "£", ",": continue
            default:
                if CharacterSet.whitespacesAndNewlines.contains(ch) { continue }
                s.append(ch)
            }
        }
        var body = String(s)
        var negative = false
        if body.hasPrefix("(") && body.hasSuffix(")") && body.count > 2 {
            negative = true
            body = String(body.dropFirst().dropLast())
        }
        if body.hasSuffix("%") { body.removeLast() }
        if body.hasPrefix("+") {
            body.removeFirst()
        } else if body.hasPrefix("-") {
            negative.toggle()
            body.removeFirst()
        }
        if body.hasSuffix("-") {
            negative.toggle()
            body.removeLast()
        }
        guard let text = canonicalBody(body) else { return .invalid("Not a number: '\(trimmed)'") }
        guard significantDigits(text) <= maxSignificantDigits, decimal(text) != nil else {
            return .invalid("Too many digits: '\(trimmed)'")
        }
        if text == "0" { return .number("0") }
        return .number(negative ? "-" + text : text)
    }

    /// The canonical text of a number cell, nil when it is none or not a number
    /// (`"1,234.5600"` → `"1234.56"`, `"0.12345678"` stays).
    public static func canonical(_ raw: String) -> String? {
        if case let .number(text) = cell(raw) { return text }
        return nil
    }

    /// The exact `Decimal` of canonical text (POSIX), nil for anything that doesn't round-trip.
    public static func decimal(_ text: String) -> Decimal? {
        guard !text.isEmpty, let d = Decimal(string: text, locale: TextParsing.posix), !d.isNaN else { return nil }
        // A value Decimal can't hold exactly (exponent range, > 38 digits) comes back different.
        guard let back = canonicalSigned(d.description), back == canonicalSigned(text) else { return nil }
        return d
    }

    /// Shares as shown: at most 8 decimal places (`.plain`), trailing zeros trimmed. Display only;
    /// the stored text is never rounded.
    public static func displayShares(_ text: String, groupingSeparator: String = "") -> String {
        display(text, maxFractionDigits: 8, groupingSeparator: groupingSeparator)
    }

    /// Prices as shown: at most 4 decimal places, trailing zeros trimmed.
    public static func displayPrice(_ text: String, groupingSeparator: String = "") -> String {
        display(text, maxFractionDigits: 4, groupingSeparator: groupingSeparator)
    }

    /// Rounds canonical text for display. Text that isn't a number (an unknown stored value) is
    /// returned unchanged, so nothing is ever hidden.
    public static func display(_ text: String, maxFractionDigits: Int, groupingSeparator: String = "") -> String {
        guard var value = decimal(text) else { return text }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, max(0, maxFractionDigits), .plain)
        guard var out = canonicalSigned(rounded.description) else { return text }
        if !groupingSeparator.isEmpty { out = group(out, separator: groupingSeparator) }
        return out
    }

    // MARK: - Helpers

    /// Canonical form of unsigned `digits[.digits]`, nil if it isn't one.
    static func canonicalBody(_ body: String) -> String? {
        var intPart = "", fracPart = ""
        var sawDot = false
        for ch in body.unicodeScalars {
            if ch == "." {
                if sawDot { return nil }
                sawDot = true
            } else if ("0"..."9").contains(ch) {
                if sawDot { fracPart.unicodeScalars.append(ch) } else { intPart.unicodeScalars.append(ch) }
            } else {
                return nil
            }
        }
        guard !intPart.isEmpty || !fracPart.isEmpty else { return nil }
        while intPart.hasPrefix("0") { intPart.removeFirst() }
        while fracPart.hasSuffix("0") { fracPart.removeLast() }
        if intPart.isEmpty { intPart = "0" }
        return fracPart.isEmpty ? intPart : intPart + "." + fracPart
    }

    /// Canonical form of an optionally `-`-signed plain number; "-0" becomes "0".
    static func canonicalSigned(_ s: String) -> String? {
        var body = Substring(s)
        let negative = body.hasPrefix("-")
        if negative { body = body.dropFirst() }
        guard let text = canonicalBody(String(body)) else { return nil }
        return negative && text != "0" ? "-" + text : text
    }

    /// Digits from the first non-zero digit to the last non-zero fractional digit (or the end of
    /// the integer part).
    static func significantDigits(_ canonical: String) -> Int {
        let digits = canonical.filter { $0 != "-" && $0 != "." }
        let trimmed = digits.drop { $0 == "0" }
        return max(trimmed.count, 1)
    }

    private static func group(_ s: String, separator: String) -> String {
        var body = Substring(s)
        let sign = body.hasPrefix("-") ? "-" : ""
        if !sign.isEmpty { body = body.dropFirst() }
        let parts = body.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = Array(parts[0])
        var grouped = ""
        for (i, ch) in intPart.enumerated() {
            if i > 0 && (intPart.count - i) % 3 == 0 { grouped += separator }
            grouped.append(ch)
        }
        return sign + grouped + (parts.count > 1 ? "." + parts[1] : "")
    }
}
