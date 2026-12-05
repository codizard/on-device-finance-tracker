import Foundation

/// The change a trend chart shows, as words (ACC-2: "Up $12,400 since Oct 2025" — signed with
/// words, never by colour only) and as its VoiceOver summary. Built from a series of
/// `Reports.netWorthOverTime` / `accountBalancesOverTime`: first point → last point. Display text
/// only; money and dates are formatted by the caller's closures / calendar so the app's currency
/// and the tests' fixed calendar both work.
public struct BalanceTrend: Hashable, Sendable {
    public var first: BalancePoint
    public var last: BalancePoint

    /// A trend needs at least two points (ACC-3: fewer → no chart, `startsText` instead).
    public init?(points: [BalancePoint]) {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        self.first = first
        self.last = last
    }

    public var change: Decimal { last.balance - first.balance }

    /// Whole months between the first point's month and the last point's month (≥ 1).
    public func months(calendar: Calendar) -> Int {
        max(calendar.dateComponents([.month], from: first.month, to: last.month).month ?? 1, 1)
    }

    /// "Up $12,400.00 since Oct 2025" / "Down $310.00 since …" / "No change since …". `money`
    /// formats an amount ≥ 0.
    /// `loan`: a loan's words (A3 review) — "Paid down $710.00 since Oct 2025" / "Owe $X more since
    /// …" (`BalanceUpdate.loanChangeText`), never "Up" for less debt.
    public func text(money: (Decimal) -> String, calendar: Calendar, loan: Bool = false) -> String {
        let since = Self.monthYear(first.month, calendar: calendar, wide: false)
        if loan { return BalanceUpdate.loanChangeText(change, since: since, money: money) }
        switch change {
        case let c where c > 0: return "Up \(money(c)) since \(since)"
        case let c where c < 0: return "Down \(money(-c)) since \(since)"
        default: return "No change since \(since)"
        }
    }

    /// The chart's VoiceOver summary: "Net worth, up $4,210.00 over 6 months, from $50,000.00 at the
    /// end of April 2026 to $54,210.00 now." `spoken` reads a signed amount ("negative $12.00").
    public func summary(title: String, spoken: (Decimal) -> String, calendar: Calendar, loan: Bool = false) -> String {
        let n = months(calendar: calendar)
        let span = n == 1 ? "1 month" : "\(n) months"
        let movement: String
        switch change {
        case let c where c > 0: movement = loan ? "paid down \(spoken(c)) over \(span)" : "up \(spoken(c)) over \(span)"
        case let c where c < 0: movement = loan ? "owe \(spoken(-c)) more over \(span)" : "down \(spoken(-c)) over \(span)"
        default: movement = "no change over \(span)"
        }
        let from = Self.monthYear(first.month, calendar: calendar, wide: true)
        let to = last.isNow ? "now" : "at the end of " + Self.monthYear(last.month, calendar: calendar, wide: true)
        return "\(title), \(movement), from \(spoken(first.balance)) at the end of \(from) to \(spoken(last.balance)) \(to)."
    }

    /// ACC-3, fewer than two points: "Your net worth chart starts in October 2026. Each month and
    /// each balance update adds to it." (the approved copy; A2 brings balance updates). `start` = the
    /// month of the only point (or of the chart start).
    public static func startsText(subject: String = "Your net worth chart", start: Date, calendar: Calendar) -> String {
        "\(subject) starts in \(monthYear(start, calendar: calendar, wide: true)). Each month and each balance update adds to it."
    }

    /// The ONE y-axis rule of every balance chart (Reports → Net worth, the Accounts page, the
    /// Dashboard sparkline, the account detail): near the data, never forced to include $0, so the
    /// same months look the same everywhere (A2 NIT: Reports drew from $0 and looked flat where the
    /// Accounts chart looked steep). From the lowest to the highest balance with 10% room on each
    /// side, rounded out to a 1/2/2.5/5 × 10ⁿ step; it crosses 0 only when the data does. A flat or
    /// single-point series gets ±5% (at least ±1). Display only.
    public static func chartDomain(_ points: [BalancePoint]) -> ClosedRange<Double> {
        let values = points.map { NSDecimalNumber(decimal: $0.balance).doubleValue }
        guard let low = values.min(), let high = values.max() else { return 0...1 }
        let span = high - low
        let pad = span > 0 ? span * 0.1 : max(abs(high) * 0.05, 1)
        let step = niceStep((span > 0 ? span : pad * 2) / 4)
        var lower = ((low - pad) / step).rounded(.down) * step
        var upper = ((high + pad) / step).rounded(.up) * step
        if low >= 0, lower < 0 { lower = 0 }
        if high <= 0, upper > 0 { upper = 0 }
        if upper <= lower { upper = lower + step }
        return lower...upper
    }

    /// 1, 2, 2.5 or 5 × 10ⁿ, the smallest at or above `raw` (> 0).
    static func niceStep(_ raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 1 }
        let magnitude = pow(10, (log10(raw)).rounded(.down))
        for m in [1, 2, 2.5, 5, 10] as [Double] where m * magnitude >= raw * 0.999_999 { return m * magnitude }
        return 10 * magnitude
    }

    /// "Oct 2025" / "October 2025" in the calendar's time zone (English, like every app text).
    public static func monthYear(_ date: Date, calendar: Calendar, wide: Bool) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = wide ? "MMMM yyyy" : "MMM yyyy"
        return formatter.string(from: date)
    }
}
