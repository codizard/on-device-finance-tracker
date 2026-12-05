import Foundation

/// FORECAST1 "Cash ahead": the projected balance of the cash accounts in view (checking, savings,
/// cash) for the next 30 / 60 / 90 days. Read-only and pure: nothing here is stored.
///
/// Rules (PRODUCT.md, FORECAST1 as built):
/// - **Start**: today's balance of every non-archived checking / savings / cash account in view
///   (`Balances.balances`, the same derivation as the Dashboard), summed.
/// - **Recurring only, by default**: every active rule's occurrences after `now` up to the end of the
///   last day, plus occurrences already due and not yet handled (a reminder not marked paid, an
///   auto-create rule not yet run) on today. Income into a cash account adds, an expense from one
///   subtracts, a transfer subtracts on its from side and adds on its to side (a transfer between two
///   cash accounts in view changes nothing; a card payment — a transfer to a card — subtracts).
///   Expenses on a card account don't touch cash: card money reaches cash only through a recurring
///   payment rule (no guessed card payments). Paused rules and rules past their end date add nothing.
/// - **Typical spending** is a separate, optional second line (never mixed into the first): the
///   median of the last 3 full months' daily non-recurring spending from the cash accounts in view.
/// - Days are calendar days (`calendar.date(byAdding: .day…)` from the start of today), so a DST
///   change never adds or drops a day.
public struct CashForecast: Hashable, Sendable {
    /// The choices on the screen.
    public enum Horizon: Int, CaseIterable, Hashable, Sendable {
        case days30 = 30
        case days60 = 60
        case days90 = 90

        public var title: String { "\(rawValue) days" }
    }

    /// One recurring occurrence's effect on the cash in view.
    public struct Event: Hashable, Sendable, Identifiable {
        public var ruleId: UUID
        public var name: String
        public var type: TransactionType
        /// The occurrence instant (the rule's schedule).
        public var date: Date
        /// Start of the day it counts on (today for an overdue one).
        public var day: Date
        /// Signed change of the cash in view: + money in, − money out.
        public var amount: Decimal
        /// Already due and not handled yet (a reminder not marked paid): counted today.
        public var isOverdue: Bool
        /// The balance after this event (events in order).
        public var balanceAfter: Decimal

        public var id: String { "\(ruleId.uuidString)|\(date.timeIntervalSinceReferenceDate)" }
    }

    /// The end-of-day balance of one day.
    public struct Day: Hashable, Sendable {
        /// Start of the day.
        public var date: Date
        /// Recurring items only.
        public var balance: Decimal
        /// `balance` − typical spending × days from today; nil without typical spending.
        public var withTypical: Decimal?
    }

    /// A day and its balance (lowest point, first day under a line).
    public struct Point: Hashable, Sendable {
        public var date: Date
        public var balance: Decimal
    }

    /// The median daily non-recurring spending of the last 3 full months.
    public struct TypicalSpending: Hashable, Sendable {
        /// Per day, rounded to cents.
        public var perDay: Decimal
        /// The three months (first days), oldest first.
        public var months: [Date]
        /// Each month's non-recurring spending / its days, rounded to cents (same order as `months`).
        public var dailyByMonth: [Decimal]
    }

    public var horizon: Int
    /// The cash accounts the forecast covers (in the order given).
    public var accountIds: [UUID]
    /// Today's balance of those accounts, summed.
    public var startBalance: Decimal
    /// Today + `horizon` days (horizon + 1 entries).
    public var days: [Day]
    /// Every counted event, in date order.
    public var events: [Event]
    /// The lowest end-of-day balance of the recurring line (the earliest such day on a tie).
    public var lowest: Point
    /// The first income after the lowest day ("— before Payroll on Dec 15"); nil when none in range.
    public var nextIncomeAfterLowest: Event?
    /// The first day the recurring line is below 0.
    public var firstBelowZero: Point?
    /// The first day the recurring line is below the user's floor (nil without a floor).
    public var firstBelowFloor: Point?
    public var floor: Decimal?
    /// nil when there are not 3 full months of history in view.
    public var typical: TypicalSpending?
    /// The typical line's lowest point and first days under 0 / the floor (nil without `typical`).
    public var lowestWithTypical: Point?
    public var firstBelowZeroWithTypical: Point?
    public var firstBelowFloorWithTypical: Point?

    /// Accounts the forecast covers: checking, savings and cash (not archived).
    public static func coversAccount(_ account: Account) -> Bool {
        guard !account.isArchived else { return false }
        switch account.type {
        case .checking, .savings, .cash: return true
        case .creditCard, .investment, .other, .loan, .property: return false
        }
    }

    /// The forecast for the accounts in view of `filter`. `transactions`, `valuations` and `rules` are
    /// everyone's (the filter applies here). nil when no cash account is in view.
    public static func make(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                            rules: [RecurringRule], filter: PersonFilter, now: Date, horizon: Int,
                            floor: Decimal? = nil, calendar: Calendar) -> CashForecast? {
        let inViewIds = filter.accountIds(accounts)
        let cash = accounts.filter { coversAccount($0) && (inViewIds?.contains($0.id) ?? true) }
        guard !cash.isEmpty else { return nil }
        let cashIds = Set(cash.map(\.id))
        let horizon = max(1, horizon)

        let balances = Balances.balances(accounts: cash, transactions: transactions, valuations: valuations,
                                         calendar: calendar, asOf: now)
        let start = cash.reduce(Decimal(0)) { $0 + (balances[$1.id] ?? 0) }

        let today = calendar.startOfDay(for: now)
        guard let endExclusive = calendar.date(byAdding: .day, value: horizon + 1, to: today) else { return nil }
        let engine = RecurrenceEngine(calendar: calendar)

        func effect(_ rule: RecurringRule) -> Decimal {
            switch rule.type {
            case .income: return cashIds.contains(rule.accountId) ? rule.amount : 0
            case .expense: return cashIds.contains(rule.accountId) ? -rule.amount : 0
            case .transfer:
                var d: Decimal = 0
                if cashIds.contains(rule.accountId) { d -= rule.amount }
                if let to = rule.toAccountId, cashIds.contains(to) { d += rule.amount }
                return d
            }
        }

        // Already-recorded occurrences (ruleId + day) never count twice.
        var recorded = Set<String>()
        for t in transactions {
            if let rid = t.recurringRuleId { recorded.insert(dayKey(rid, t.date, calendar)) }
        }

        var events: [Event] = []
        let byId = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in engine.dueItems(rules.filter(\.isActive), asOf: now) {
            guard let rule = byId[item.ruleId], !recorded.contains(dayKey(rule.id, item.date, calendar)) else { continue }
            let amount = effect(rule)
            guard amount != 0 else { continue }
            events.append(Event(ruleId: rule.id, name: rule.name, type: rule.type, date: item.date, day: today,
                                amount: amount, isOverdue: true, balanceAfter: 0))
        }
        for rule in rules where rule.isActive {
            let amount = effect(rule)
            guard amount != 0 else { continue }
            for d in engine.occurrences(of: rule, in: DateInterval(start: now, end: endExclusive))
            where d > now && d < endExclusive {
                if let last = rule.lastProcessedDate, d <= last { continue }
                if recorded.contains(dayKey(rule.id, d, calendar)) { continue }
                events.append(Event(ruleId: rule.id, name: rule.name, type: rule.type, date: d,
                                    day: calendar.startOfDay(for: d), amount: amount, isOverdue: false,
                                    balanceAfter: 0))
            }
        }
        events.sort { a, b in
            if a.day != b.day { return a.day < b.day }
            if a.isOverdue != b.isOverdue { return a.isOverdue }
            if a.date != b.date { return a.date < b.date }
            if a.name != b.name { return a.name < b.name }
            return a.ruleId.uuidString < b.ruleId.uuidString
        }
        var running = start
        for i in events.indices {
            running += events[i].amount
            events[i].balanceAfter = running
        }

        let typical = typicalSpending(transactions: transactions, cashIds: cashIds, rules: rules, now: now,
                                      calendar: calendar)
        var days: [Day] = []
        var balance = start
        var eventIndex = 0
        for k in 0...horizon {
            guard let day = calendar.date(byAdding: .day, value: k, to: today) else { break }
            while eventIndex < events.count, events[eventIndex].day <= day {
                balance += events[eventIndex].amount
                eventIndex += 1
            }
            days.append(Day(date: day, balance: balance,
                            withTypical: typical.map { balance - $0.perDay * Decimal(k) }))
        }

        func lowestPoint(_ value: (Day) -> Decimal?) -> Point? {
            var best: Point?
            for d in days {
                guard let v = value(d) else { continue }
                if best == nil || v < best!.balance { best = Point(date: d.date, balance: v) }
            }
            return best
        }
        func firstBelow(_ line: Decimal?, _ value: (Day) -> Decimal?) -> Point? {
            guard let line else { return nil }
            for d in days { if let v = value(d), v < line { return Point(date: d.date, balance: v) } }
            return nil
        }
        let lowest = lowestPoint { $0.balance } ?? Point(date: today, balance: start)
        let nextIncome = events.first { $0.type == .income && $0.amount > 0 && $0.day > lowest.date }

        return CashForecast(
            horizon: horizon, accountIds: cash.map(\.id), startBalance: start, days: days, events: events,
            lowest: lowest, nextIncomeAfterLowest: nextIncome,
            firstBelowZero: firstBelow(0) { $0.balance }, firstBelowFloor: firstBelow(floor) { $0.balance },
            floor: floor, typical: typical,
            lowestWithTypical: typical == nil ? nil : lowestPoint { $0.withTypical },
            firstBelowZeroWithTypical: typical == nil ? nil : firstBelow(0) { $0.withTypical },
            firstBelowFloorWithTypical: typical == nil ? nil : firstBelow(floor) { $0.withTypical })
    }

    /// The median of the last 3 full months' daily non-recurring spending from `cashIds`: expenses
    /// not created by a rule (`recurringRuleId == nil`) and not hand-logged copies of an active rule
    /// (same folded merchant / name, `MerchantSuggester.normalize`), per month ÷ its days. Card spending
    /// is not in it (it reaches cash through the card payment rule). nil unless the history in view
    /// starts in the first of those months or earlier (three FULL months).
    public static func typicalSpending(transactions: [Transaction], cashIds: Set<UUID>, rules: [RecurringRule],
                                       now: Date, calendar: Calendar) -> TypicalSpending? {
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
        let months = (1...3).reversed().compactMap { calendar.date(byAdding: .month, value: -$0, to: thisMonth) }
        guard months.count == 3, let windowStart = months.first,
              let secondMonth = calendar.date(byAdding: .month, value: 1, to: windowStart) else { return nil }
        let inView = transactions.filter { cashIds.contains($0.accountId) || $0.toAccountId.map(cashIds.contains) == true }
        guard let earliest = inView.map(\.date).min(), earliest < secondMonth else { return nil }

        let ruleKeys = Set(rules.filter { $0.isActive && $0.type == .expense }.map { rule -> String in
            let m = MerchantSuggester.normalize(rule.merchant)
            return m.isEmpty ? MerchantSuggester.normalize(rule.name) : m
        })
        var daily: [Decimal] = []
        for month in months {
            guard let interval = calendar.dateInterval(of: .month, for: month),
                  let length = calendar.range(of: .day, in: .month, for: month)?.count else { return nil }
            var total: Decimal = 0
            for t in transactions where t.type == .expense && cashIds.contains(t.accountId)
                && t.recurringRuleId == nil && t.date >= interval.start && t.date < interval.end {
                if ruleKeys.contains(MerchantSuggester.normalize(t.merchant)) { continue }
                total += t.amount
            }
            daily.append(RecurringDetector.roundCents(total / Decimal(length)))
        }
        let median = daily.sorted()[1]
        return TypicalSpending(perDay: median, months: months, dailyByMonth: daily)
    }

    static func dayKey(_ ruleId: UUID, _ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(ruleId.uuidString)|\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}

// MARK: - Words

public extension CashForecast {
    /// "Lowest: $412.00 on Dec 14 — before Payroll on Dec 15" (recurring line); "Lowest: $412.00
    /// today" when nothing comes before it.
    func lowestText(money: (Decimal) -> String, calendar: Calendar) -> String {
        Self.lowestText(lowest, nextIncome: nextIncomeAfterLowest, today: today, money: money, calendar: calendar)
    }

    /// The first day of the forecast (start of today).
    var today: Date { days.first?.date ?? lowest.date }

    /// The typical line's lowest ("With typical spending: lowest $–120.00 on Dec 20"); nil without it.
    func lowestWithTypicalText(money: (Decimal) -> String, calendar: Calendar) -> String? {
        guard let low = lowestWithTypical else { return nil }
        return "With typical spending: lowest \(money(low.balance)) \(Self.dayText(low.date, today: today, calendar: calendar))"
    }

    /// A warning line under the lowest point.
    struct Warning: Hashable, Sendable {
        public var text: String
        /// Below $0 (else below the user's floor).
        public var belowZero: Bool
    }

    /// Warning lines for one line (0 first, then the floor when it is crossed earlier or alone).
    func warnings(typical: Bool, money: (Decimal) -> String, calendar: Calendar) -> [Warning] {
        let zero = typical ? firstBelowZeroWithTypical : firstBelowZero
        let underFloor = typical ? firstBelowFloorWithTypical : firstBelowFloor
        let prefix = typical ? "With typical spending, it goes" : "Goes"
        var lines: [Warning] = []
        if let zero {
            lines.append(Warning(text: "\(prefix) below \(money(0)) \(Self.dayText(zero.date, today: today, calendar: calendar)).",
                                 belowZero: true))
        }
        if let underFloor, let floor, floor > 0, zero.map({ underFloor.date < $0.date }) ?? true {
            lines.append(Warning(text: "\(prefix) below your \(money(floor)) floor \(Self.dayText(underFloor.date, today: today, calendar: calendar)).",
                                 belowZero: false))
        }
        return lines
    }

    static func lowestText(_ low: Point, nextIncome: Event?, today: Date, money: (Decimal) -> String,
                           calendar: Calendar) -> String {
        var text = "Lowest: \(money(low.balance)) \(dayText(low.date, today: today, calendar: calendar))"
        if let nextIncome {
            text += " — before \(nextIncome.name) on \(shortDate(nextIncome.day, calendar: calendar))"
        }
        return text
    }

    /// "today", "tomorrow", "on Dec 14".
    static func dayText(_ day: Date, today: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: today)
        let d = calendar.startOfDay(for: day)
        if d == today { return "today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), d == tomorrow { return "tomorrow" }
        return "on \(shortDate(d, calendar: calendar))"
    }

    /// "Dec 14" in the calendar's time zone (English, like every app text; `BalanceTrend.monthYear`).
    static func shortDate(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter.string(from: date)
    }
}
