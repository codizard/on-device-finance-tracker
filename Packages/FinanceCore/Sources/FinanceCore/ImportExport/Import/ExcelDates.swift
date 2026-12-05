import Foundation

/// Excel serial day numbers (IMP-13, IMP-36). Pure integer arithmetic — no calendar, no time zone.
public enum ExcelDates {
    /// The day of serial `serial` (time of day dropped): 1900 date system — 1 = 1900-01-01, the
    /// fictional 1900-02-29 (60) is no day (nil), 61 = 1900-03-01 — or 1904 system (0 = 1904-01-01).
    public static func civil(serial: Int, date1904: Bool) -> (year: Int, month: Int, day: Int)? {
        let days: Int // since 1970-01-01
        if date1904 {
            guard serial >= 0 else { return nil }
            days = serial + daysFromCivil(1904, 1, 1)
        } else {
            guard serial >= 1, serial != 60 else { return nil }
            days = (serial < 60 ? serial + 1 : serial) + daysFromCivil(1899, 12, 30)
        }
        guard serial <= 2_958_465 else { return nil } // 9999-12-31
        return civilFromDays(days)
    }

    /// ISO `yyyy-MM-dd` of a serial with a fraction ("45931.5"); nil when it isn't one.
    public static func isoDay(_ text: String, date1904: Bool) -> String? {
        let whole = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        guard !whole.isEmpty, whole.count <= 7, whole.allSatisfy({ $0.isASCII && $0.isNumber }), let serial = Int(whole),
              let d = civil(serial: serial, date1904: date1904) else { return nil }
        return String(format: "%04d-%02d-%02d", d.year, d.month, d.day)
    }

    // Howard Hinnant's days_from_civil / civil_from_days (proleptic Gregorian).
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civilFromDays(_ z0: Int) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return (m <= 2 ? y + 1 : y, m, d)
    }
}
