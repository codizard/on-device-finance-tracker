import Foundation

/// A likely recurring bill, subscription or paycheck found in transaction history.
public struct RecurringSuggestion: Hashable, Sendable, Identifiable {
    /// Stable across runs: `"<normalized merchant>|<type>"`, e.g. `"netflix|expense"`.
    public var id: String
    /// Display name as written on the most recent occurrence (trimmed, inner whitespace collapsed).
    public var merchant: String
    public var type: TransactionType
    /// Median amount, rounded to cents.
    public var typicalAmount: Decimal
    public var frequency: Frequency
    /// Category of the most recent occurrence.
    public var categoryId: UUID?
    /// Account of the most recent occurrence.
    public var accountId: UUID
    public var lastDate: Date
    public var nextExpectedDate: Date
    public var occurrenceCount: Int
    /// 0...1, higher = more certain. See `RecurringDetector` for the formula.
    public var confidence: Double

    public init(id: String, merchant: String, type: TransactionType, typicalAmount: Decimal, frequency: Frequency,
                categoryId: UUID?, accountId: UUID, lastDate: Date, nextExpectedDate: Date, occurrenceCount: Int,
                confidence: Double) {
        self.id = id
        self.merchant = merchant
        self.type = type
        self.typicalAmount = typicalAmount
        self.frequency = frequency
        self.categoryId = categoryId
        self.accountId = accountId
        self.lastDate = lastDate
        self.nextExpectedDate = nextExpectedDate
        self.occurrenceCount = occurrenceCount
        self.confidence = confidence
    }

    /// A new active rule for this suggestion: name = merchant, startDate = `nextExpectedDate`
    /// (so accepting it never back-fills history). `calendar` is accepted for API symmetry with the
    /// engine; the start date is already a concrete instant and is used as-is.
    public func makeRule(mode: RecurrenceMode, calendar: Calendar) -> RecurringRule {
        _ = calendar
        return RecurringRule(name: merchant, amount: typicalAmount, type: type,
                             categoryId: type == .transfer ? nil : categoryId, accountId: accountId,
                             merchant: merchant, frequency: frequency, startDate: nextExpectedDate, mode: mode)
    }
}

/// Finds likely recurring transactions (Monarch-style "we found N recurring").
///
/// Heuristic (deterministic, `asOf` is the only notion of "now"):
/// 1. Non-transfer transactions dated `<= asOf` are grouped by normalized merchant (case/whitespace
///    insensitive, same rule as `MerchantSuggester`) + type. Empty merchants are ignored.
/// 2. Twice a month (`semiMonthlyDays`): dates that stay on two days of the month (e.g. the 15th and
///    the last day, allowing pay moved up to 3 days earlier for weekends) are suggested as
///    `.semiMonthly`, before the biweekly band — their 13–17-day gaps would otherwise look biweekly.
///    Gaps that are all exactly 14 days are biweekly, never twice a month (over a few weeks biweekly
///    dates also sit on two days of the month).
///    Otherwise, day gaps between consecutive occurrences (calendar days) give a median interval, which must
///    fall in a band: weekly 7±3, biweekly 14±3, monthly 30±5, quarterly 91±10, yearly 365±20.
///    Yearly needs >= 2 occurrences; every other frequency needs >= 3.
/// 3. regularity = share of gaps inside the band (must be >= 0.6).
///    amountStability = max(0, 1 - CV / 0.5) where CV = stddev / mean of amounts (CV must be <= 0.35,
///    so groceries-style variable spend is not suggested).
///    countFactor = min(1, 0.6 + 0.1 * occurrences).
///    confidence = countFactor * (0.6 * regularity + 0.4 * amountStability), must be >= 0.5.
/// 4. Dropped when an ACTIVE existing rule has the same normalized merchant (rule.name when its
///    merchant is empty) and type, or when the group's transactions are linked to an active rule.
/// 5. Dropped as stale/cancelled when `asOf` is more than 2 nominal intervals (+ band tolerance)
///    after the last occurrence.
/// Sorted by confidence desc, then occurrence count desc, then id.
public enum RecurringDetector {
    public static let minimumConfidence = 0.5
    public static let minimumRegularity = 0.6
    public static let maximumAmountVariation = 0.35

    struct Band {
        var frequency: Frequency
        var nominalDays: Double
        var tolerance: Double
        var minOccurrences: Int
    }

    static let bands: [Band] = [
        Band(frequency: .weekly, nominalDays: 7, tolerance: 3, minOccurrences: 3),
        Band(frequency: .biweekly, nominalDays: 14, tolerance: 3, minOccurrences: 3),
        Band(frequency: .monthly, nominalDays: 30, tolerance: 5, minOccurrences: 3),
        Band(frequency: .quarterly, nominalDays: 91, tolerance: 10, minOccurrences: 3),
        Band(frequency: .yearly, nominalDays: 365, tolerance: 20, minOccurrences: 2),
    ]

    public static func detect(transactions: [Transaction], existingRules: [RecurringRule], asOf: Date,
                              calendar: Calendar) -> [RecurringSuggestion] {
        let activeRules = existingRules.filter(\.isActive)
        let coveredKeys = Set(activeRules.map { rule -> String in
            let name = MerchantSuggester.normalize(rule.merchant).isEmpty ? rule.name : rule.merchant
            return key(MerchantSuggester.normalize(name), rule.type)
        })
        let activeRuleIds = Set(activeRules.map(\.id))

        var groups: [String: [Transaction]] = [:]
        for t in transactions where t.type != .transfer && t.date <= asOf {
            let m = MerchantSuggester.normalize(t.merchant)
            if m.isEmpty { continue }
            groups[key(m, t.type), default: []].append(t)
        }

        var result: [RecurringSuggestion] = []
        for (id, txs) in groups {
            if coveredKeys.contains(id) { continue }
            if txs.contains(where: { $0.recurringRuleId.map(activeRuleIds.contains) ?? false }) { continue }
            if let s = suggestion(id: id, transactions: txs, asOf: asOf, calendar: calendar) {
                result.append(s)
            }
        }
        return result.sorted { a, b in
            if a.confidence != b.confidence { return a.confidence > b.confidence }
            if a.occurrenceCount != b.occurrenceCount { return a.occurrenceCount > b.occurrenceCount }
            return a.id < b.id
        }
    }

    // MARK: - Internals

    static func key(_ normalizedMerchant: String, _ type: TransactionType) -> String {
        "\(normalizedMerchant)|\(type.rawValue)"
    }

    static func suggestion(id: String, transactions: [Transaction], asOf: Date,
                           calendar: Calendar) -> RecurringSuggestion? {
        // Stable order: by date, then id, so equal-date inputs never reorder between runs.
        let txs = transactions.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        guard txs.count >= 2, let first = txs.first, let last = txs.last else { return nil }

        let gaps: [Double] = zip(txs, txs.dropFirst()).map { a, b in
            Double(dayGap(from: a.date, to: b.date, calendar: calendar))
        }
        let medianGap = median(gaps)
        // Twice a month on fixed days (payroll on the 15th and the last day) has 13–17-day gaps,
        // inside the biweekly band; it is told apart by its dates staying on two days of the month.
        // Every-2-weeks pay is always exactly 14 days apart (same weekday); twice-a-month pay can't
        // keep that across months (13/15/16-day gaps appear). Over a few weeks biweekly dates also
        // stay on two days of the month, so exact-14 gaps decide first.
        // With fewer than 5 dates, a holiday-shifted biweekly payday (13/15) must not tip it either.
        let exactlyBiweekly = gaps.allSatisfy { $0 == 14 } || (txs.count < 5 && gaps.allSatisfy { (13...15).contains($0) })
        if !exactlyBiweekly, let days = semiMonthlyDays(txs.map(\.date), medianGap: medianGap, calendar: calendar) {
            return semiMonthlySuggestion(id: id, txs: txs, days: days, asOf: asOf, calendar: calendar)
        }
        guard let band = bands.first(where: { abs(medianGap - $0.nominalDays) <= $0.tolerance }),
              txs.count >= band.minOccurrences else { return nil }

        let regularity = Double(gaps.filter { abs($0 - band.nominalDays) <= band.tolerance }.count) / Double(gaps.count)
        guard regularity >= minimumRegularity else { return nil }

        let amounts = txs.map(\.amount)
        let cv = coefficientOfVariation(amounts)
        guard cv <= maximumAmountVariation else { return nil }
        let amountStability = max(0, 1 - cv / 0.5)
        let countFactor = min(1, 0.6 + 0.1 * Double(txs.count))
        let confidence = min(1, max(0, countFactor * (0.6 * regularity + 0.4 * amountStability)))
        guard confidence >= minimumConfidence else { return nil }

        // Stale: no occurrence for more than two expected intervals.
        let daysSinceLast = Double(dayGap(from: last.date, to: asOf, calendar: calendar))
        guard daysSinceLast <= 2 * band.nominalDays + band.tolerance else { return nil }

        guard let next = nextDate(after: last.date, anchor: first.date, band: band, calendar: calendar) else { return nil }

        return RecurringSuggestion(
            id: id,
            merchant: MerchantSuggester.collapse(last.merchant),
            type: last.type,
            typicalAmount: roundCents(medianDecimal(amounts)),
            frequency: band.frequency,
            categoryId: last.categoryId,
            accountId: last.accountId,
            lastDate: last.date,
            nextExpectedDate: next,
            occurrenceCount: txs.count,
            confidence: confidence
        )
    }

    /// Weekly/biweekly: last + step days. Month-based: the engine's month-end-clamped schedule anchored
    /// on the first occurrence's day (so a 31st charge seen on Feb 28 is next expected on Mar 31),
    /// taking the first scheduled date more than half an interval after the last occurrence.
    static func nextDate(after last: Date, anchor: Date, band: Band, calendar: Calendar) -> Date? {
        let engine = RecurrenceEngine(calendar: calendar)
        let probe = RecurringRule(name: "", amount: 1, type: .expense, accountId: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                                  frequency: band.frequency, startDate: anchor)
        switch band.frequency.step.unit {
        case .day, .week:
            return calendar.date(byAdding: .day, value: band.frequency.step.count, to: last)
        case .month:
            let threshold = last.addingTimeInterval(band.nominalDays / 2 * 86_400)
            var n = 1
            while n < 10_000, let d = engine.occurrence(n, of: probe) {
                if d > threshold { return d }
                n += 1
            }
            return nil
        }
    }

    // MARK: - Twice a month


    /// The two paydays (31 = last day) if `dates` follow a twice-a-month pattern: at least 4 dates,
    /// median gap 10–20 days, the dates in two groups of days of the month each within 3 days (a
    /// weekend payday moves; dates in the last 3 days of a month count as "last day"), the groups at
    /// least 10 days apart, and no month with more than two dates.
    static func semiMonthlyDays(_ dates: [Date], medianGap: Double, calendar: Calendar) -> (Int, Int)? {
        guard dates.count >= 4, (10...20).contains(medianGap) else { return nil }
        let normalized: [Int] = dates.map { date in
            let day = calendar.component(.day, from: date)
            let length = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
            return day >= length - 2 ? 31 : day
        }
        // Two clusters: split the sorted days at their largest gap.
        let sorted = normalized.sorted()
        guard let split = zip(sorted, sorted.dropFirst()).enumerated().max(by: { ($0.element.1 - $0.element.0) < ($1.element.1 - $1.element.0) })?.offset
        else { return nil }
        let low = Array(sorted[...split]), high = Array(sorted[(split + 1)...])
        guard let lowMax = low.last, let lowMin = low.first, let highMax = high.last, let highMin = high.first,
              lowMax - lowMin <= 3, highMax - highMin <= 3, highMax - lowMax >= 10 else { return nil }
        var perMonth: [String: Int] = [:]
        for date in dates {
            let c = calendar.dateComponents([.year, .month], from: date)
            perMonth["\(c.year ?? 0)-\(c.month ?? 0)", default: 0] += 1
        }
        guard perMonth.values.allSatisfy({ $0 <= 2 }) else { return nil }
        // Each payday is its group's most common day (a weekend payday moves earlier or later);
        // ties go to the later day.
        return (mostCommon(low), mostCommon(high))
    }

    private static func mostCommon(_ days: [Int]) -> Int {
        let counts = Dictionary(days.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? days.last ?? 1
    }

    static func semiMonthlySuggestion(id: String, txs: [Transaction], days: (Int, Int), asOf: Date,
                                      calendar: Calendar) -> RecurringSuggestion? {
        guard let last = txs.last else { return nil }
        let amounts = txs.map(\.amount)
        let cv = coefficientOfVariation(amounts)
        guard cv <= maximumAmountVariation else { return nil }
        // Stale: nothing for more than a month (two expected paydays).
        guard dayGap(from: last.date, to: asOf, calendar: calendar) <= 35 else { return nil }
        let amountStability = max(0, 1 - cv / 0.5)
        let countFactor = min(1, 0.6 + 0.1 * Double(txs.count))
        let confidence = min(1, max(0, countFactor * (0.6 + 0.4 * amountStability)))
        guard confidence >= minimumConfidence else { return nil }

        // Next payday: the first scheduled date after the last one seen (the day after it on).
        let frequency = Frequency.semiMonthly(firstDay: days.0, secondDay: days.1)
        let dayAfter = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last.date)) ?? last.date
        let probe = RecurringRule(name: "", amount: 1, type: .expense,
                                  accountId: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                                  frequency: frequency, startDate: dayAfter)
        guard let next = RecurrenceEngine(calendar: calendar).occurrence(0, of: probe) else { return nil }

        return RecurringSuggestion(
            id: id, merchant: MerchantSuggester.collapse(last.merchant), type: last.type,
            typicalAmount: roundCents(medianDecimal(amounts)), frequency: frequency,
            categoryId: last.categoryId, accountId: last.accountId, lastDate: last.date,
            nextExpectedDate: next, occurrenceCount: txs.count, confidence: confidence
        )
    }

    static func dayGap(from a: Date, to b: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
    }

    static func medianDecimal(_ values: [Decimal]) -> Decimal {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
    }

    /// Statistics only (confidence); money itself never goes through Double.
    static func coefficientOfVariation(_ values: [Decimal]) -> Double {
        let d = values.map { NSDecimalNumber(decimal: $0).doubleValue }
        guard !d.isEmpty else { return 0 }
        let mean = d.reduce(0, +) / Double(d.count)
        guard mean > 0 else { return 0 }
        let variance = d.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(d.count)
        return variance.squareRoot() / mean
    }

    static func roundCents(_ value: Decimal) -> Decimal {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, 2, .plain)
        return out
    }
}
