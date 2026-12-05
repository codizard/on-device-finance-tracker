import Foundation

/// One line of an account's value history (newest first): the recorded value and how it changed
/// since the previous day's value, split into what the user logged and the rest. "Other" is never
/// called a gain: it also holds contributions the app never saw (payroll 401(k), PORT-12).
public struct ValueHistoryEntry: Hashable, Sendable, Identifiable {
    public var valuation: Valuation
    /// The value of the previous day that has one (nil for the first value).
    public var previous: Valuation?
    /// `value − previous.value`; nil for the first value.
    public var change: Decimal?
    /// Σ logged transactions dated after the previous value's day, up to this value's day.
    public var loggedFlows: Decimal?
    /// `change − loggedFlows`.
    public var otherChange: Decimal?
    /// Another value of the same day wins over this one (`Valuation.wins`): kept and listed, not used.
    public var isShadowed: Bool
    /// The FIRST balance update of an account (balance family, §5.3): the balance the app had for
    /// that day (opening balance + every transaction dated on or before it). `change` and
    /// `otherChange` are then `value − appBalance` ("Not in your transactions: −$42.00") and
    /// `loggedFlows` is 0 (every logged transaction is already in the app's balance). Nil otherwise.
    public var appBalance: Decimal? = nil

    public var id: UUID { valuation.id }
}

/// Pure rules for recorded values (docs/requirements/PORTFOLIO.md §4.2).
public enum ValueHistory {
    /// The anchor of a value-tracked account: its winning valuation with the latest day on or before
    /// `asOf`'s day (every valuation when `asOf` is nil), and the first instant AFTER that day —
    /// transactions from then on are added on top; earlier ones are included in the value.
    public struct Anchor: Hashable, Sendable {
        public var valuation: Valuation
        public var nextDayStart: Date
    }

    /// Only points of `family` count (ACC-GR-16): a value never anchors a checking account, a
    /// balance update never anchors an investment account (§5.2 rule 3).
    public static func anchor(accountId: UUID, family: ValuationFamily, valuations: [Valuation], asOf: Date?,
                              calendar: Calendar) -> Anchor? {
        let limit = asOf.map { calendar.startOfDay(for: $0) }
        var best: (day: Date, v: Valuation)?
        for v in valuations where v.accountId == accountId && v.family == family {
            let day = calendar.startOfDay(for: v.date)
            if let limit, day > limit { continue }
            if let b = best {
                if day < b.day || (day == b.day && !Valuation.wins(v, over: b.v)) { continue }
            }
            best = (day, v)
        }
        guard let best, let next = calendar.date(byAdding: .day, value: 1, to: best.day) else { return nil }
        return Anchor(valuation: best.v, nextDayStart: next)
    }

    /// Σ transactions on top of the anchor (dated after its day, up to `asOf`): the "incl. +$500
    /// logged since" line of the account detail.
    public static func loggedSince(_ anchor: Anchor, accountId: UUID, transactions: [Transaction],
                                   asOf: Date? = nil) -> Decimal {
        transactions
            .filter { t in t.date >= anchor.nextDayStart && (asOf.map { t.date <= $0 } ?? true) }
            .reduce(Decimal(0)) { $0 + Balances.delta(of: $1, for: accountId) }
    }

    /// The point of `family` already recorded for `accountId` on `day` (the tie winner), if any —
    /// the one an update of that day replaces ("Replaces $X entered for Oct 1", PORT-9). One point
    /// per account per day PER FAMILY (ACC-GR-16): a point of the other family on that day is never
    /// found here, so it is never updated, replaced, compared or counted.
    public static func existing(accountId: UUID, family: ValuationFamily, day: Date, valuations: [Valuation],
                                calendar: Calendar) -> Valuation? {
        valuations
            .filter { $0.accountId == accountId && $0.family == family && calendar.isDate($0.date, inSameDayAs: day) }
            .max { Valuation.wins($1, over: $0) }
    }

    /// The valuation to write for "worth `value` on `day`": one point per account per day per
    /// family (PORT-GR-11, ACC-GR-16; the family is `source`'s). An existing point of that family and
    /// day is updated in place (same id and createdAt); otherwise a new one is dated at local noon of
    /// `day`. The value is rounded to cents. `source` is what wrote it (a positions import passes
    /// `Valuation.positionsFileSource`, Update Balances `Valuation.balanceSource`).
    public static func upsert(value: Decimal, day: Date, accountId: UUID, note: String? = nil,
                              source: String = Valuation.manualSource,
                              existing valuations: [Valuation], calendar: Calendar, now: Date) -> Valuation {
        let rounded = Valuation.normalize(value)
        if var current = existing(accountId: accountId, family: Valuation.family(ofSource: source), day: day,
                                  valuations: valuations, calendar: calendar) {
            current.value = rounded
            if let note { current.note = note }
            current.sourceRaw = source
            current.updatedAt = now
            return current
        }
        let start = calendar.startOfDay(for: day)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start) ?? start
        return Valuation(accountId: accountId, date: noon, value: rounded, note: note ?? "",
                         sourceRaw: source, createdAt: now, updatedAt: now)
    }

    /// The account's history of its own family's points, newest first (PORT-11, ACC-15): values of
    /// an investment account, balance updates of any other. Each day's winner is compared with the
    /// previous day's winner; transactions dated in `(previous day, this day]` are "logged". The first
    /// balance update is compared with the balance the app had for that day (`appBalance`, §5.3);
    /// the first value has no comparison (PORT-11, unchanged).
    public static func entries(account: Account, valuations: [Valuation], transactions: [Transaction],
                               calendar: Calendar) -> [ValueHistoryEntry] {
        let accountId = account.id
        let family = account.valuationFamily
        let own = valuations.filter { $0.accountId == accountId && $0.family == family }
        // Group by day; within a day, winner first.
        var byDay: [Date: [Valuation]] = [:]
        for v in own { byDay[calendar.startOfDay(for: v.date), default: []].append(v) }
        let days = byDay.keys.sorted()
        let touching = transactions.filter { $0.accountId == accountId || $0.toAccountId == accountId }
        var result: [ValueHistoryEntry] = []
        var previous: (winner: Valuation, nextDayStart: Date)?
        for day in days {
            let group = byDay[day]!.sorted { Valuation.wins($0, over: $1) }
            let winner = group[0]
            let nextDayStart = calendar.date(byAdding: .day, value: 1, to: day) ?? day
            var entry = ValueHistoryEntry(valuation: winner, previous: previous?.winner, change: nil,
                                          loggedFlows: nil, otherChange: nil, isShadowed: false)
            if previous == nil, family == .balance {
                // The app's balance for that day: opening balance + every transaction dated on or
                // before it (no anchor: this is the first update).
                let app = touching
                    .filter { $0.date < nextDayStart }
                    .reduce(account.openingBalance) { $0 + Balances.delta(of: $1, for: accountId) }
                entry.appBalance = app
                entry.change = winner.value - app
                entry.loggedFlows = 0
                entry.otherChange = winner.value - app
            }
            if let previous {
                let change = winner.value - previous.winner.value
                let logged = touching
                    .filter { $0.date >= previous.nextDayStart && $0.date < nextDayStart }
                    .reduce(Decimal(0)) { $0 + Balances.delta(of: $1, for: accountId) }
                entry.change = change
                entry.loggedFlows = logged
                entry.otherChange = change - logged
            }
            result.append(entry)
            for shadowed in group.dropFirst() {
                result.append(ValueHistoryEntry(valuation: shadowed, previous: nil, change: nil, loggedFlows: nil,
                                                otherChange: nil, isShadowed: true))
            }
            previous = (winner, nextDayStart)
        }
        // Newest day first; within a day the winner stays first.
        var ordered: [ValueHistoryEntry] = []
        var i = result.count
        while i > 0 {
            var j = i - 1
            while j > 0, result[j].isShadowed { j -= 1 }
            ordered.append(contentsOf: result[j..<i])
            i = j
        }
        return ordered
    }
}
