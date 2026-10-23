import Foundation

/// Internal parsing helpers shared by Search, ImportExport and Receipts.
enum TextParsing {
    static let posix = Locale(identifier: "en_US_POSIX")

    /// Parses a plain money string: optional sign, optional `$`, `,` thousands separators,
    /// `(12.50)` accounting negatives. Returns nil for anything else. Exact (no floating point).
    static func decimal(_ raw: String) -> Decimal? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") && s.count > 2 {
            negative = true
            s = String(s.dropFirst().dropLast())
        }
        if s.hasPrefix("-") { negative.toggle(); s.removeFirst() } else if s.hasPrefix("+") { s.removeFirst() }
        if s.hasSuffix("-") { negative.toggle(); s.removeLast() }
        if s.hasPrefix("$") { s.removeFirst() }
        if s.hasPrefix("-") { negative.toggle(); s.removeFirst() } // "$-12"
        s = s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        var sawDot = false, sawDigit = false
        for ch in s.unicodeScalars {
            if ch == "." {
                if sawDot { return nil }
                sawDot = true
            } else if ("0"..."9").contains(ch) {
                sawDigit = true
            } else {
                return nil
            }
        }
        guard sawDigit, let value = Decimal(string: s, locale: posix) else { return nil }
        return negative ? -value : value
    }

    /// Canonical string for a Decimal ("24.82", "-3", "1000.5"); round-trips through `decimal(_:)`.
    static func string(_ d: Decimal) -> String {
        d.description
    }

    /// Validated calendar date at noon (noon keeps the day stable across DST / small tz shifts).
    static func date(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day), year >= 1, year <= 9999 else { return nil }
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day; c.hour = 12
        guard let d = calendar.date(from: c) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: d)
        guard back.year == year, back.month == month, back.day == day else { return nil } // rejects Feb 30
        return d
    }

    /// Strict `yyyy-MM-dd`.
    static func isoDay(_ s: String, calendar: Calendar) -> Date? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, (1...2).contains(parts[1].count), (1...2).contains(parts[2].count),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return date(year: y, month: m, day: d, calendar: calendar)
    }

    /// `M/d/yyyy` (US order). Two-digit years map to 2000+.
    static func usSlashDay(_ s: String, calendar: Calendar) -> Date? {
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let m = Int(parts[0]), let d = Int(parts[1]), var y = Int(parts[2]) else { return nil }
        if parts[2].count == 2 { y += 2000 } else if parts[2].count != 4 { return nil }
        return date(year: y, month: m, day: d, calendar: calendar)
    }

    static func ymdString(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
