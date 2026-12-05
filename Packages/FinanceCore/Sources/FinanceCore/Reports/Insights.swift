import Foundation

/// One calm, factual line of "What changed this month" (INSIGHT1). Never judgmental: it says what
/// the numbers are, not whether that is good or bad.
public struct SpendingInsight: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        /// Month-to-date spending in a category is meaningfully above the usual for this day.
        case above
        /// … meaningfully below the usual for this day.
        case below
        /// The category with the largest usual spending is close to its usual.
        case onTrack
        /// Charges at a merchant never seen before this month.
        case newMerchant
    }

    public var kind: Kind
    /// Category (rolled up to its parent); nil = Uncategorized. Unused for `newMerchant`.
    public var categoryId: UUID?
    /// The category's name ("Uncategorized" for none), or the merchant as last written.
    public var name: String
    /// Month-to-date spending (refunds netted) in the category, or at the merchant.
    public var current: Decimal
    /// Average spending over the same days of the baseline months (0 for `newMerchant`).
    public var usual: Decimal
    /// Number of charges (only for `newMerchant`).
    public var count: Int

    public var difference: Decimal { current - usual }

    public var id: String {
        switch kind {
        case .newMerchant: return "merchant:" + name.lowercased()
        default: return "category:" + (categoryId?.uuidString ?? "uncategorized")
        }
    }

    public init(kind: Kind, categoryId: UUID? = nil, name: String, current: Decimal, usual: Decimal, count: Int = 0) {
        self.kind = kind
        self.categoryId = categoryId
        self.name = name
        self.current = current
        self.usual = usual
        self.count = count
    }

    /// The line as shown. `money` formats an amount that is already rounded to whole currency units
    /// (the app shows "$180", not "$180.00": an insight is a sense of size, the exact figures are in
    /// Reports).
    public func text(money: (Decimal) -> String) -> String {
        let subject = categoryId == nil && name == Reports.uncategorizedName
            ? "Uncategorized spending" : "Spending on \(name)"
        switch kind {
        case .above:
            return "\(subject) is \(money(Insights.whole(difference))) above your usual by this day of the month."
        case .below:
            return "\(subject) is \(money(Insights.whole(-difference))) below your usual by this day of the month."
        case .onTrack:
            return "\(subject) is on track with your usual."
        case .newMerchant:
            let total = money(Insights.whole(current))
            return count == 1
                ? "New this month: a \(total) charge at \(name)."
                : "New this month: \(count) charges at \(name), \(total) in all."
        }
    }
}

/// "What changed this month" (INSIGHT1): up to three lines comparing this month-to-date with the
/// same days of the last three months, per category (children rolled up to their parent) and per
/// merchant. Read-only; the app passes the transactions in view (the person filter), or passes all
/// of them with `accountIds`.
///
/// Rules (PRODUCT.md "INSIGHT1 — as built"):
/// - Windows: this month from its 1st to the end of today (`asOf`'s day); each baseline month
///   (the three before it) from its 1st for the same number of days, clamped to that month's end
///   (Mar 31 compares with all of February). Usual = the average of the three, to the cent.
/// - Spending = expenses; transfers never count. A refund — an income whose category is NOT in the
///   group named "Income" (a $40 Dining refund) — lowers that category's spending in its window
///   (never below 0); income in the Income group, or without a category, is income and ignored.
/// - Short history: nothing at all until the first transaction in view is in the third month back
///   or earlier (for November: August or earlier), so a new user's empty months never read as
///   "above your usual".
/// - Meaningful = the difference is at least `minimumDifference(currencyCode:)` (50 in the app's
///   currency; 5,000 in a currency without minor units such as JPY or KRW, whose typical unit is ~100×
///   smaller) AND at least `minimumFraction` (25 %) of the usual. A usual of 0 counts as meaningful
///   above once the spending reaches that minimum.
/// - New merchant = expenses at a merchant (case and spacing ignored) with no expense there before
///   this month, totalling at least the minimum this month.
/// - Order: the two largest changes, then the largest new merchant, then the rest by size; at most
///   three lines. With room left, the category with the largest usual (at least the minimum) that did not
///   change says "on track".
public enum Insights {
    /// The minimum in a currency with minor units (USD, EUR, GBP, …; also KWD and other 3-digit ones).
    public static let minimumDifference: Decimal = 50

    /// `minimumDifference` scaled by the currency's typical unit: × 100 for a currency without minor
    /// units (JPY, KRW, CLP, ISK, …: ISO 4217 minor-unit digits 0). nil / unknown codes: 50.
    public static func minimumDifference(currencyCode: String?) -> Decimal {
        guard let code = currencyCode, minorUnitDigits(code) == 0 else { return minimumDifference }
        return minimumDifference * 100
    }

    /// ISO 4217 minor-unit digits ("USD" 2, "JPY" 0, "KWD" 3), as the system's currency formatter knows them.
    public static func minorUnitDigits(_ currencyCode: String) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.currencyCode = currencyCode
        return formatter.maximumFractionDigits
    }
    public static let minimumFraction: Decimal = Decimal(string: "0.25")!
    public static let maximumLines = 3
    public static let baselineMonths = 3

    public static func whatChanged(transactions: [Transaction], categories: [Category], asOf: Date,
                                   calendar: Calendar, accountIds: Set<UUID>? = nil,
                                   currencyCode: String? = nil) -> [SpendingInsight] {
        let minimum = minimumDifference(currencyCode: currencyCode)
        let txns = transactions.filter { PersonFilter.includes($0, accountIds: accountIds) }
        let windows = self.windows(asOf: asOf, calendar: calendar)
        guard hasEnoughHistory(txns, currentMonthStart: windows.current.start, calendar: calendar) else { return [] }

        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// Rolled-up key: the parent when it exists; a dangling id is Uncategorized (Reports' rule).
        func key(_ categoryId: UUID?) -> UUID? {
            guard let id = categoryId, let c = byId[id] else { return nil }
            if let pid = c.parentId, byId[pid] != nil { return pid }
            return id
        }
        func isRefund(_ t: Transaction) -> Bool {
            guard t.type == .income, let id = t.categoryId, let groupId = key(id), let group = byId[groupId] else { return false }
            return group.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Income") != .orderedSame
        }

        // Per category: spending in the current window and in each baseline window (refunds netted).
        var current: [UUID?: Decimal] = [:]
        var baseline: [[UUID?: Decimal]] = Array(repeating: [:], count: windows.baseline.count)
        for t in txns where t.type == .expense || isRefund(t) {
            let amount = t.type == .expense ? t.amount : -t.amount
            let k = key(t.categoryId)
            if contains(windows.current, t.date) { current[k, default: 0] += amount; continue }
            for (i, w) in windows.baseline.enumerated() where contains(w, t.date) { baseline[i][k, default: 0] += amount }
        }
        let keys = Set(current.keys).union(baseline.flatMap(\.keys))
        var changes: [SpendingInsight] = []
        var steady: [SpendingInsight] = []
        for k in keys {
            let now = max(current[k] ?? 0, 0)
            let total = baseline.reduce(Decimal(0)) { $0 + max($1[k] ?? 0, 0) }
            let usual = round(total / Decimal(windows.baseline.count), scale: 2)
            let name = k.flatMap { byId[$0]?.name } ?? Reports.uncategorizedName
            let diff = now - usual
            if isMeaningful(diff, usual: usual, minimum: minimum) {
                changes.append(SpendingInsight(kind: diff > 0 ? .above : .below, categoryId: k, name: name,
                                               current: now, usual: usual))
            } else if usual >= minimum {
                steady.append(SpendingInsight(kind: .onTrack, categoryId: k, name: name, current: now, usual: usual))
            }
        }
        changes.sort { a, b in
            let da = abs(a.difference), db = abs(b.difference)
            if da != db { return da > db }
            return a.name.lowercased() < b.name.lowercased()
        }
        steady.sort { a, b in a.usual != b.usual ? a.usual > b.usual : a.name.lowercased() < b.name.lowercased() }

        let news = newMerchants(txns, current: windows.current, minimum: minimum)
        var lines = Array(changes.prefix(2))
        lines += news.prefix(1)
        let rest = (Array(changes.dropFirst(2)) + Array(news.dropFirst(1)))
            .sorted { a, b in
                let da = a.kind == .newMerchant ? a.current : abs(a.difference)
                let db = b.kind == .newMerchant ? b.current : abs(b.difference)
                if da != db { return da > db }
                return a.name.lowercased() < b.name.lowercased()
            }
        lines += rest
        lines = Array(lines.prefix(maximumLines))
        if lines.count < maximumLines, let calm = steady.first { lines.append(calm) }
        return lines
    }

    /// The meaningful-difference rule (both thresholds).
    public static func isMeaningful(_ difference: Decimal, usual: Decimal, minimum: Decimal = minimumDifference) -> Bool {
        let size = abs(difference)
        guard size >= minimum else { return false }
        if usual <= 0 { return difference > 0 }
        return size >= usual * minimumFraction
    }

    /// True once the first transaction in view is in the third month before `currentMonthStart` or
    /// earlier (every baseline month had the app in use).
    static func hasEnoughHistory(_ txns: [Transaction], currentMonthStart: Date, calendar: Calendar) -> Bool {
        guard let earliest = txns.map(\.date).min(),
              let oldestBaseline = calendar.date(byAdding: .month, value: -baselineMonths, to: currentMonthStart),
              let firstOfNext = calendar.date(byAdding: .month, value: 1, to: oldestBaseline) else { return false }
        return earliest < firstOfNext
    }

    struct Windows {
        var current: DateInterval
        /// Month −1, −2, −3, each the same number of days as `current`, clamped to its month.
        var baseline: [DateInterval]
    }

    static func windows(asOf: Date, calendar: Calendar) -> Windows {
        let monthStart = calendar.dateInterval(of: .month, for: asOf)?.start ?? calendar.startOfDay(for: asOf)
        let dayStart = calendar.startOfDay(for: asOf)
        let end = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? asOf
        let days = (calendar.dateComponents([.day], from: monthStart, to: dayStart).day ?? 0) + 1
        let baseline = (1...baselineMonths).compactMap { back -> DateInterval? in
            guard let start = calendar.date(byAdding: .month, value: -back, to: monthStart),
                  let monthEnd = calendar.date(byAdding: .month, value: 1, to: start),
                  let sameDays = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
            return DateInterval(start: start, end: min(sameDays, monthEnd))
        }
        return Windows(current: DateInterval(start: monthStart, end: end), baseline: baseline)
    }

    /// Merchants with expenses this month and none before this month, at least `minimum` in all.
    static func newMerchants(_ txns: [Transaction], current: DateInterval,
                             minimum: Decimal = minimumDifference) -> [SpendingInsight] {
        func norm(_ s: String) -> String {
            s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        var seenBefore = Set<String>()
        var now: [String: (name: String, date: Date, count: Int, total: Decimal)] = [:]
        for t in txns where t.type == .expense {
            let k = norm(t.merchant)
            guard !k.isEmpty else { continue }
            if t.date < current.start { seenBefore.insert(k); continue }
            guard contains(current, t.date) else { continue }
            var entry = now[k] ?? (name: t.merchant.trimmingCharacters(in: .whitespaces), date: t.date, count: 0, total: 0)
            if t.date >= entry.date { entry.name = t.merchant.trimmingCharacters(in: .whitespaces); entry.date = t.date }
            entry.count += 1
            entry.total += t.amount
            now[k] = entry
        }
        return now.filter { !seenBefore.contains($0.key) && $0.value.total >= minimum }
            .map { SpendingInsight(kind: .newMerchant, name: $0.value.name, current: $0.value.total, usual: 0,
                                   count: $0.value.count) }
            .sorted { a, b in a.current != b.current ? a.current > b.current : a.name.lowercased() < b.name.lowercased() }
    }

    /// Rounded to whole currency units, half away from zero (display only).
    public static func whole(_ value: Decimal) -> Decimal { round(value, scale: 0) }

    static func contains(_ interval: DateInterval, _ date: Date) -> Bool {
        date >= interval.start && date < interval.end
    }

    static func round(_ value: Decimal, scale: Int) -> Decimal {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, scale, .plain)
        return out
    }
}
