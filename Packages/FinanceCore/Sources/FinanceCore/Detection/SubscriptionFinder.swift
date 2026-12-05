import Foundation

/// SUBS1 "Subscriptions": one recurring charge, either detected in history (the recurring
/// suggestions' detection, `RecurringDetector`) or already set up as an active expense rule.
public struct Subscription: Hashable, Sendable, Identifiable {
    /// "Netflix went from $15.49 to $17.99 on Oct 3".
    public struct PriceChange: Hashable, Sendable {
        public var from: Decimal
        public var to: Decimal
        /// The first charge at the new price.
        public var date: Date
    }

    /// `"<folded merchant>|expense"` (the detector's suggestion id; stable for the hidden list).
    public var id: String
    public var name: String
    /// Set up as this rule (nil = only detected).
    public var ruleId: UUID?
    /// Per charge: the rule's amount, or the latest charge.
    public var amount: Decimal
    public var frequency: Frequency
    public var categoryId: UUID?
    public var accountId: UUID
    public var lastCharged: Date?
    public var nextExpected: Date?
    public var chargeCount: Int
    public var priceChange: PriceChange?
    /// Expected charges that didn't come (past their date + the band's tolerance). Detected only;
    /// a rule is the user's own statement and never gets the hint.
    public var missedCycles: Int
    /// The detector's suggestion behind a detected one ("Set up as recurring" prefills from it).
    public var suggestion: RecurringSuggestion?

    /// "Not seen for 2 cycles — cancelled?": not counted in the totals.
    public var looksCancelled: Bool { missedCycles >= 2 }
    /// Exact (amount × charges a year); monthly = yearly / 12. Round for display only.
    public var yearlyCost: Decimal { amount * SubscriptionFinder.chargesPerYear(frequency) }
    public var monthlyCost: Decimal { yearlyCost / 12 }
    /// `monthlyCost` rounded to cents (a row's "$17.99/mo").
    public var monthlyCostRounded: Decimal { RecurringDetector.roundCents(monthlyCost) }
}

public struct SubscriptionList: Hashable, Sendable {
    /// Most expensive first (monthly cost), then by name.
    public var items: [Subscription]
    /// Σ of the items that don't look cancelled, rounded to cents.
    public var monthlyTotal: Decimal
    public var yearlyTotal: Decimal
    /// Items left out of the totals ("not seen for 2 cycles").
    public var cancelledCount: Int
    /// Found but on the user's "Not a subscription" list.
    public var hidden: [Subscription]
}

/// Finds the household's recurring charges (pure; `asOf` is the only "now").
///
/// - **Detected**: expenses grouped by folded merchant (`MerchantSuggester.normalize`, the detector's
///   key), each group judged by `RecurringDetector.suggestion` (same bands, regularity, amount and
///   confidence rules as the recurring suggestions) **without** its staleness cut: a group that stopped
///   is kept so it can say "not seen for 2 cycles — cancelled?"; it is dropped after 4 missed cycles.
///   Only expenses count: a refund (income from the same merchant) neither adds nor breaks a group.
///   Transactions of an existing rule, and groups whose key is a rule's (active or paused), are not
///   detected again.
/// - **Set up**: every active expense rule, with its amount and schedule; its charges are the rule's
///   transactions and same-merchant expenses (for the last charge and the price change).
/// - **Price change**: charges split into price levels. A charge starts a new level when it differs from
///   the level's first charge by more than 10 % — or, after 3 identical charges, by 5 % or more (a
///   steady price that moves is a price change even under 10 %). Within those bounds it is drift (tax,
///   currency, metered use). The latest level is compared with the latest earlier level of 2+ charges
///   (a one-off charge in between, e.g. a prorated month, is not a change); equal levels → no change.
public enum SubscriptionFinder {
    public static let driftLimit: Decimal = 0.10
    public static let steadyChangeLimit: Decimal = 0.05
    public static let steadyCount = 3
    public static let cancelledAfterMissed = 2
    public static let droppedAfterMissed = 4

    public static func find(transactions: [Transaction], rules: [RecurringRule], hidden: Set<String> = [],
                            asOf: Date, calendar: Calendar) -> SubscriptionList {
        let engine = RecurrenceEngine(calendar: calendar)
        let ruleIds = Set(rules.map(\.id))
        let expenses = transactions.filter { $0.type == .expense && $0.date <= asOf }

        func key(_ name: String) -> String { RecurringDetector.key(MerchantSuggester.normalize(name), .expense) }
        func ruleKey(_ rule: RecurringRule) -> String {
            key(MerchantSuggester.normalize(rule.merchant).isEmpty ? rule.name : rule.merchant)
        }
        let coveredKeys = Set(rules.filter { $0.type == .expense }.map(ruleKey))

        var items: [Subscription] = []
        var usedIds = Set<String>()

        // Set up as rules.
        for rule in rules where rule.isActive && rule.type == .expense {
            let k = ruleKey(rule)
            let id = usedIds.contains(k) ? "rule:\(rule.id.uuidString)" : k
            usedIds.insert(id)
            let charges = expenses.filter { $0.recurringRuleId == rule.id || ($0.recurringRuleId == nil
                && key($0.merchant) == k) }.sorted(by: chargeOrder)
            let horizon = calendar.date(byAdding: .day, value: 800, to: asOf) ?? asOf
            let next = engine.occurrences(of: rule, in: DateInterval(start: asOf, end: horizon)).first { $0 > asOf }
            items.append(Subscription(id: id, name: rule.name, ruleId: rule.id, amount: rule.amount,
                                      frequency: rule.frequency, categoryId: rule.categoryId, accountId: rule.accountId,
                                      lastCharged: charges.last?.date, nextExpected: next, chargeCount: charges.count,
                                      priceChange: priceChange(charges.map { (date: $0.date, amount: $0.amount) }),
                                      missedCycles: 0, suggestion: nil))
        }

        // Detected in history.
        var groups: [String: [Transaction]] = [:]
        for t in expenses {
            if let rid = t.recurringRuleId, ruleIds.contains(rid) { continue }
            let m = MerchantSuggester.normalize(t.merchant)
            guard !m.isEmpty else { continue }
            let k = RecurringDetector.key(m, .expense)
            if coveredKeys.contains(k) { continue }
            groups[k, default: []].append(t)
        }
        for (k, txs) in groups where !usedIds.contains(k) {
            let sorted = txs.sorted(by: chargeOrder)
            guard let last = sorted.last,
                  let s = RecurringDetector.suggestion(id: k, transactions: sorted, asOf: last.date, calendar: calendar)
            else { continue }
            let missed = missedCycles(after: s, asOf: asOf, calendar: calendar)
            if missed >= droppedAfterMissed { continue }
            items.append(Subscription(id: k, name: s.merchant, ruleId: nil, amount: last.amount, frequency: s.frequency,
                                      categoryId: s.categoryId, accountId: s.accountId, lastCharged: s.lastDate,
                                      nextExpected: s.nextExpectedDate, chargeCount: s.occurrenceCount,
                                      priceChange: priceChange(sorted.map { (date: $0.date, amount: $0.amount) }),
                                      missedCycles: missed, suggestion: s))
        }

        items.sort { a, b in
            if a.monthlyCost != b.monthlyCost { return a.monthlyCost > b.monthlyCost }
            if a.name != b.name { return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
            return a.id < b.id
        }
        let shown = items.filter { !hidden.contains($0.id) }
        let counted = shown.filter { !$0.looksCancelled }
        let yearly = counted.reduce(Decimal(0)) { $0 + $1.yearlyCost }
        return SubscriptionList(items: shown,
                                monthlyTotal: RecurringDetector.roundCents(yearly / 12),
                                yearlyTotal: RecurringDetector.roundCents(yearly),
                                cancelledCount: shown.count - counted.count,
                                hidden: items.filter { hidden.contains($0.id) })
    }

    /// Charges a year: weekly 52, every 2 weeks 26, twice a month 24, monthly 12, quarterly 4, yearly 1;
    /// custom every n days 365/n, weeks 52/n, months 12/n.
    public static func chargesPerYear(_ frequency: Frequency) -> Decimal {
        switch frequency {
        case .weekly: return 52
        case .biweekly: return 26
        case .semiMonthly: return 24
        case .monthly: return 12
        case .quarterly: return 4
        case .yearly: return 1
        case let .custom(every, unit):
            let n = Decimal(max(1, every))
            switch unit {
            case .day: return 365 / n
            case .week: return 52 / n
            case .month: return 12 / n
            }
        }
    }

    /// The latest price change (rules in the type's comment), from charges in date order.
    public static func priceChange(_ charges: [(date: Date, amount: Decimal)]) -> Subscription.PriceChange? {
        var levels: [[(date: Date, amount: Decimal)]] = []
        for c in charges {
            if var level = levels.last, sameLevel(level, c.amount) {
                level.append(c)
                levels[levels.count - 1] = level
            } else {
                levels.append([c])
            }
        }
        guard levels.count >= 2, let latest = levels.last, let first = latest.first else { return nil }
        // A metered bill (utilities) varies inside its level: there is no one price to name, and naming the
        // level's first charge would disagree with the row's latest amount. Only a steady new price is a change.
        guard latest.allSatisfy({ $0.amount == first.amount }) else { return nil }
        let earlier = levels.dropLast()
        guard let previous = earlier.last(where: { $0.count >= 2 }) ?? earlier.last, let before = previous.last,
              !sameLevel(previous, first.amount) else { return nil }
        return Subscription.PriceChange(from: before.amount, to: first.amount, date: first.date)
    }

    static func sameLevel(_ level: [(date: Date, amount: Decimal)], _ amount: Decimal) -> Bool {
        guard let ref = level.first?.amount, ref > 0 else { return false }
        let diff = abs(amount - ref) / ref
        if diff > driftLimit { return false }
        if level.count >= steadyCount, level.allSatisfy({ $0.amount == ref }), diff >= steadyChangeLimit { return false }
        return true
    }

    /// Expected dates from `nextExpectedDate` on that are more than the band's tolerance before `asOf`.
    static func missedCycles(after s: RecurringSuggestion, asOf: Date, calendar: Calendar) -> Int {
        guard s.nextExpectedDate < asOf else { return 0 }
        let grace = tolerance(s.frequency)
        let probe = RecurringRule(name: "", amount: 1, type: .expense,
                                  accountId: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                                  frequency: s.frequency, startDate: s.nextExpectedDate)
        return RecurrenceEngine(calendar: calendar)
            .occurrences(of: probe, in: DateInterval(start: s.nextExpectedDate, end: asOf))
            .filter { RecurringDetector.dayGap(from: $0, to: asOf, calendar: calendar) > grace }
            .count
    }

    static func tolerance(_ frequency: Frequency) -> Int {
        switch frequency {
        case .weekly, .biweekly, .semiMonthly: return 3
        case .monthly: return 5
        case .quarterly: return 10
        case .yearly: return 20
        case .custom: return 5
        }
    }

    private static func chargeOrder(_ a: Transaction, _ b: Transaction) -> Bool {
        (a.date, a.id.uuidString) < (b.date, b.id.uuidString)
    }
}

// MARK: - Words

public extension Subscription {
    /// "Netflix went from $15.49 to $17.99 on Oct 3".
    func priceChangeText(money: (Decimal) -> String, calendar: Calendar) -> String? {
        guard let change = priceChange else { return nil }
        return "\(name) went from \(money(change.from)) to \(money(change.to)) on \(CashForecast.shortDate(change.date, calendar: calendar))"
    }

    /// "Not seen for 2 cycles — cancelled?" (nil otherwise).
    var cancelledHint: String? {
        looksCancelled ? "Not seen for \(missedCycles) cycles — cancelled?" : nil
    }
}
