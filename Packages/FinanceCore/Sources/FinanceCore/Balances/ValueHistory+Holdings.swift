import Foundation

/// What the account detail shows under "Holdings as of …" (docs/requirements/PORTFOLIO.md §14.7.3).
public struct HoldingsAsOf: Hashable, Sendable {
    /// The account's latest valuation that has holdings.
    public var valuation: Valuation
    /// Its holdings in display order (`ValueHistory.displayOrder`).
    public var holdings: [Holding]
    /// Σ holding values: the section header total.
    public var total: Decimal
    /// The latest value of a LATER day, when one exists (it has no holdings): "The account value was
    /// updated on Oct 15; holdings are from Oct 12."
    public var newerValuation: Valuation?

    /// True when the user later replaced that day's value by hand: "Holdings add up to $X; the value
    /// you entered for Oct 12 is $Y."
    public var totalDiffersFromValue: Bool { Valuation.normalize(total) != Valuation.normalize(valuation.value) }
}

extension ValueHistory {
    /// The holdings deleted together with valuation `valuationId` (PORT-13 delete, one save; P2-GR-12).
    /// Exactly the holdings that point at it, nothing of any other valuation.
    public static func holdingsToDelete(withValuation valuationId: UUID, holdings: [Holding]) -> [Holding] {
        holdings.filter { $0.valuationId == valuationId }
    }

    /// "Holdings as of …" for an account: the holdings of its latest valuation that has any (same-day
    /// ties by `Valuation.wins`). Orphan holdings (valuation missing) never show. Nil when no
    /// valuation of the account has holdings.
    public static func holdingsAsOf(accountId: UUID, valuations: [Valuation], holdings: [Holding],
                                    calendar: Calendar) -> HoldingsAsOf? {
        var byValuation: [UUID: [Holding]] = [:]
        for h in holdings where h.accountId == accountId { byValuation[h.valuationId, default: []].append(h) }
        // Holdings belong to values (positions imports): only value-family points (ACC-GR-16).
        let own = valuations.filter { $0.accountId == accountId && $0.family == .value }
        var best: (day: Date, v: Valuation)?
        for v in own where byValuation[v.id] != nil {
            let day = calendar.startOfDay(for: v.date)
            if let b = best, day < b.day || (day == b.day && !Valuation.wins(v, over: b.v)) { continue }
            best = (day, v)
        }
        guard let best else { return nil }
        let shown = displayOrder(byValuation[best.v.id] ?? [])
        let total = shown.reduce(Decimal(0)) { $0 + $1.value }
        let newer = anchor(accountId: accountId, family: .value, valuations: own, asOf: nil, calendar: calendar)
            .map(\.valuation)
            .flatMap { calendar.startOfDay(for: $0.date) > best.day ? $0 : nil }
        return HoldingsAsOf(valuation: best.v, holdings: shown, total: total, newerValuation: newer)
    }

    /// Display order: value, largest first; ties keep the file's row order (then id, so it is total).
    public static func displayOrder(_ holdings: [Holding]) -> [Holding] {
        holdings.sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.id.uuidString < b.id.uuidString
        }
    }
}
