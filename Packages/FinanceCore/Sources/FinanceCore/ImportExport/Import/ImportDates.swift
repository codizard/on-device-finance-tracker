import Foundation

// Import I2 (docs/requirements/IMPORT.md IMP-13): day-first dates, decided over the whole column —
// never per row, never by guess. Pure.

/// Which number comes first in a numeric date like `03/04/2024`.
public enum ImportDateOrder: String, Codable, Hashable, Sendable, CaseIterable {
    /// `03/04/2024` = March 4 (US).
    case monthFirst
    /// `03/04/2024` = 3 April.
    case dayFirst
}

/// What a date column says about its order.
public enum ImportDateOrderDecision: Hashable, Sendable {
    /// No numeric date in the column needs an order (ISO dates, month names, or every day = month).
    case notNeeded
    /// The column itself says it: some first part is above 12 (day first) or some second part is (month first).
    case decided(ImportDateOrder)
    /// Every date reads both ways and the two readings differ (or the column contradicts itself):
    /// ask once, with this example ("Is 03/04/2024 March 4 or 3 April?").
    case ask(example: String)
}

/// Which day a month-only date ("Jan 2026", "2026-01") stands for — always the user's answer (IMP-13, I2).
public enum ImportMonthDay: String, Codable, Hashable, Sendable, CaseIterable {
    case lastDay
    case firstDay
}

public enum ImportDates {
    /// "Jan 2026", "January 2026", "Jan-2026", "2026-01": (year, month); nil for anything else.
    public static func monthOnly(_ raw: String) -> (year: Int, month: Int)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = s.replacingOccurrences(of: ",", with: " ").split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "/" }).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0].count == 4, let y = Int(parts[0]), parts[1].count <= 2, let m = Int(parts[1]), (1...12).contains(m) { return (y, m) }
        let name = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if let m = PositionsCSV.monthNumber(name), parts[1].count == 4, let y = Int(parts[1]) { return (y, m) }
        return nil
    }

    /// Every filled cell is a month-only date (then the user chooses first or last day, once).
    public static func isMonthColumn(_ texts: [String]) -> Bool {
        let filled = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return !filled.isEmpty && filled.allSatisfy { monthOnly($0) != nil }
    }

    /// The month's first or last day, at noon. With `now`: the "last day" of the month `now` is in is
    /// never a future date — it is today (I2 NIT: "Nov 2026" filled in on Nov 6 is the value as of
    /// today, not a Nov 30 the values import would skip as in the future).
    public static func day(year: Int, month: Int, _ which: ImportMonthDay, calendar: Calendar, now: Date? = nil) -> Date? {
        guard let first = TextParsing.date(year: year, month: month, day: 1, calendar: calendar) else { return nil }
        guard which == .lastDay, let range = calendar.range(of: .day, in: .month, for: first) else { return first }
        if let now, calendar.isDate(now, equalTo: first, toGranularity: .month) {
            let today = calendar.component(.day, from: now)
            if today < range.count { return TextParsing.date(year: year, month: month, day: today, calendar: calendar) }
        }
        return TextParsing.date(year: year, month: month, day: range.count, calendar: calendar)
    }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                             "October", "November", "December"]

    /// A numeric date's two leading parts and year text: `03/04/2024`, `3.4.24`, `03-04-2024`.
    /// nil for `yyyy-…` (ISO / year-first) and anything else.
    static func numericParts(_ raw: String) -> (a: Int, b: Int, year: String)? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let datePart = s.split(separator: " ", maxSplits: 1).first.map(String.init) ?? s
        for sep in ["/", ".", "-"] as [Character] {
            let parts = datePart.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            guard (1...2).contains(parts[0].count), (1...2).contains(parts[1].count),
                  parts[2].count == 2 || parts[2].count == 4,
                  let a = Int(parts[0]), let b = Int(parts[1]), Int(parts[2]) != nil else { return nil }
            return (a, b, parts[2])
        }
        return nil
    }

    /// IMP-13: decided over the whole column. Any first part > 12 → day first; any second part > 12 →
    /// month first; both → the column contradicts itself (ask). None, and some date reads differently
    /// the two ways (day ≠ month) → ask with that date. Otherwise no order is needed.
    public static func decide(_ texts: [String]) -> ImportDateOrderDecision {
        var dayFirstEvidence = false, monthFirstEvidence = false
        var example: String?
        var firstAny: String?
        for t in texts {
            guard let p = numericParts(t) else { continue }
            if firstAny == nil { firstAny = t.trimmingCharacters(in: .whitespaces) }
            if p.a > 12, p.b <= 12 { dayFirstEvidence = true }
            if p.b > 12, p.a <= 12 { monthFirstEvidence = true }
            if example == nil, p.a != p.b, p.a <= 12, p.b <= 12 { example = t.trimmingCharacters(in: .whitespaces) }
        }
        if dayFirstEvidence && monthFirstEvidence { return .ask(example: example ?? firstAny ?? "") }
        if dayFirstEvidence { return .decided(.dayFirst) }
        if monthFirstEvidence { return .decided(.monthFirst) }
        if let example { return .ask(example: example) }
        return .notNeeded
    }

    /// The two readings of an ambiguous example, in words: ("March 4, 2024", "3 April 2024").
    public static func readings(of example: String, calendar: Calendar, now: Date) -> (monthFirst: String, dayFirst: String)? {
        guard let m = ImportParser.day(example, calendar: calendar, now: now, order: .monthFirst),
              let d = ImportParser.day(example, calendar: calendar, now: now, order: .dayFirst) else { return nil }
        func words(_ date: Date, dayFirst: Bool) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            let month = monthNames[max(0, min(11, (c.month ?? 1) - 1))]
            return dayFirst ? "\(c.day ?? 0) \(month) \(c.year ?? 0)" : "\(month) \(c.day ?? 0), \(c.year ?? 0)"
        }
        return (words(m, dayFirst: false), words(d, dayFirst: true))
    }
}
