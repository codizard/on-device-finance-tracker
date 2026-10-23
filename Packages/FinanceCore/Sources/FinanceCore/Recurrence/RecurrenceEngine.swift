import Foundation

/// Pure recurrence engine. Every occurrence is computed from `startDate` (n-th step), never from the
/// previous occurrence, so month-end clamping re-anchors: Jan 31 → Feb 28/29 → Mar 31.
public struct RecurrenceEngine: Sendable {
    public var calendar: Calendar

    /// Pass a fixed Gregorian calendar (with an explicit time zone) for deterministic results.
    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    /// Hard stop for pathological inputs (e.g. a daily rule from the distant past).
    static let maxIterations = 100_000

    /// The n-th occurrence (n = 0 is `startDate`), ignoring endDate.
    public func occurrence(_ n: Int, of rule: RecurringRule) -> Date? {
        if let days = rule.frequency.semiMonthlyDays {
            return semiMonthlyOccurrence(n, days: days, start: rule.startDate)
        }
        let step = rule.frequency.step
        switch step.unit {
        case .day, .week:
            return calendar.date(byAdding: .day, value: n * step.count, to: rule.startDate)
        case .month:
            return addMonthsClamped(n * step.count, to: rule.startDate)
        }
    }

    /// All occurrences within `interval` (both ends inclusive), respecting startDate, endDate and isActive.
    public func occurrences(of rule: RecurringRule, in interval: DateInterval) -> [Date] {
        guard rule.isActive else { return [] }
        if let days = rule.frequency.semiMonthlyDays {
            return semiMonthlyOccurrences(rule, days: days, in: interval)
        }
        var result: [Date] = []
        var n = 0
        while n < Self.maxIterations, let d = occurrence(n, of: rule) {
            if d > interval.end || isAfterEnd(d, rule) { break }
            if d >= interval.start { result.append(d) }
            n += 1
        }
        return result
    }

    /// Occurrences that have come due (date <= asOf) and were not yet processed
    /// (date > lastProcessedDate). Includes both autoCreate and remind rules, sorted by date.
    public func dueItems(_ rules: [RecurringRule], asOf: Date) -> [DueItem] {
        var items: [DueItem] = []
        for rule in rules {
            let lower = rule.startDate
            guard asOf >= lower else { continue }
            for d in occurrences(of: rule, in: DateInterval(start: lower, end: asOf)) {
                if let last = rule.lastProcessedDate, d <= last { continue }
                items.append(DueItem(ruleId: rule.id, date: d, mode: rule.mode))
            }
        }
        return items.sorted { ($0.date, $0.ruleId.uuidString) < ($1.date, $1.ruleId.uuidString) }
    }

    /// Upcoming occurrences in `(from, from + days]`, e.g. for "upcoming bills (14 days)".
    public func upcoming(_ rules: [RecurringRule], from: Date, days: Int) -> [DueItem] {
        guard let end = calendar.date(byAdding: .day, value: days, to: from) else { return [] }
        var items: [DueItem] = []
        for rule in rules {
            for d in occurrences(of: rule, in: DateInterval(start: from, end: end)) where d > from {
                items.append(DueItem(ruleId: rule.id, date: d, mode: rule.mode))
            }
        }
        return items.sorted { ($0.date, $0.ruleId.uuidString) < ($1.date, $1.ruleId.uuidString) }
    }

    /// Transactions to create for due autoCreate occurrences. Idempotent: an occurrence is skipped when
    /// `existing` already holds a transaction with the same recurringRuleId on the same calendar day.
    /// Remind-mode rules never generate. `createdAt`/`updatedAt` are set to `asOf`.
    public func transactionsToGenerate(_ rules: [RecurringRule], existing: [Transaction], asOf: Date) -> [Transaction] {
        let byId = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        for t in existing {
            if let rid = t.recurringRuleId { seen.insert(key(rid, t.date)) }
        }
        var result: [Transaction] = []
        for item in dueItems(rules, asOf: asOf) where item.mode == .autoCreate {
            guard let rule = byId[item.ruleId] else { continue }
            let k = key(rule.id, item.date)
            if seen.contains(k) { continue }
            seen.insert(k)
            result.append(Transaction(
                date: item.date,
                amount: rule.amount,
                type: rule.type,
                categoryId: rule.type == .transfer ? nil : rule.categoryId,
                merchant: rule.merchant.isEmpty ? rule.name : rule.merchant,
                accountId: rule.accountId,
                toAccountId: rule.type == .transfer ? rule.toAccountId : nil,
                recurringRuleId: rule.id,
                createdAt: asOf,
                updatedAt: asOf
            ))
        }
        return result
    }

    // MARK: - Helpers

    /// Semi-monthly: the n-th of the dates "day A, day B" in each month from the start month on,
    /// skipping the start month's dates before `startDate` (so occurrence 0 is the first one on or
    /// after it). Each day clamps to the month's last day (31 → Feb 28/29) and keeps the start's time.
    /// Equal days (e.g. 31 and 30 in February) are kept as two dates only if they differ.
    func semiMonthlyOccurrence(_ n: Int, days: (first: Int, second: Int), start: Date) -> Date? {
        guard n >= 0 else { return nil }
        // Dates are generated month by month; at most two per month.
        var index = 0
        var monthOffset = 0
        while monthOffset <= Self.maxIterations {
            guard let anchor = addMonthsClamped(monthOffset, to: firstOfMonth(start) ?? start) else { return nil }
            let candidates = [days.first, days.second].compactMap { day(day: $0, inMonthOf: anchor, timeOf: start) }
            var unique: [Date] = []
            for d in candidates where !unique.contains(where: { calendar.isDate($0, inSameDayAs: d) }) {
                unique.append(d)
            }
            for d in unique where calendar.startOfDay(for: d) >= calendar.startOfDay(for: start) {
                if index == n { return d }
                index += 1
            }
            monthOffset += 1
        }
        return nil
    }

    /// Semi-monthly dates in `interval`, month by month from the later of the rule's start and the
    /// interval's start: linear in the window, not in the rule's age (a 20-year-old payroll rule
    /// costs the same as a new one).
    func semiMonthlyOccurrences(_ rule: RecurringRule, days: (first: Int, second: Int), in interval: DateInterval) -> [Date] {
        let from = max(rule.startDate, interval.start)
        guard let firstMonth = firstOfMonth(from) else { return [] }
        let startDay = calendar.startOfDay(for: rule.startDate)
        var result: [Date] = []
        var offset = 0
        while offset <= Self.maxIterations, let anchor = addMonthsClamped(offset, to: firstMonth) {
            if anchor > interval.end { break }
            var seen: [Date] = []
            for day in [days.first, days.second] {
                guard let d = self.day(day: day, inMonthOf: anchor, timeOf: rule.startDate),
                      !seen.contains(where: { calendar.isDate($0, inSameDayAs: d) }) else { continue }
                seen.append(d)
                if isAfterEnd(d, rule) { return result }
                if calendar.startOfDay(for: d) >= startDay, d >= interval.start, d <= interval.end {
                    result.append(d)
                }
            }
            offset += 1
        }
        return result
    }

    private func firstOfMonth(_ date: Date) -> Date? {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date))
    }

    /// `day` (clamped to the month's length) in the month of `anchor`, at the time of day of `time`.
    private func day(day: Int, inMonthOf anchor: Date, timeOf time: Date) -> Date? {
        guard let range = calendar.range(of: .day, in: .month, for: anchor) else { return nil }
        var c = calendar.dateComponents([.year, .month], from: anchor)
        let t = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: time)
        c.day = min(day, range.count)
        c.hour = t.hour
        c.minute = t.minute
        c.second = t.second
        c.nanosecond = t.nanosecond
        return calendar.date(from: c)
    }

    private func key(_ ruleId: UUID, _ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(ruleId.uuidString)|\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    private func isAfterEnd(_ date: Date, _ rule: RecurringRule) -> Bool {
        guard let end = rule.endDate else { return false }
        return calendar.startOfDay(for: date) > calendar.startOfDay(for: end)
    }

    /// Adds months keeping the anchor's day, clamped to the target month's last day, and the anchor's time.
    func addMonthsClamped(_ months: Int, to anchor: Date) -> Date? {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: anchor)
        guard let year = c.year, let month = c.month, let day = c.day else { return nil }
        let total = (year * 12 + (month - 1)) + months
        let targetYear = total >= 0 ? total / 12 : (total - 11) / 12
        let targetMonth = total - targetYear * 12 + 1
        var first = DateComponents()
        first.year = targetYear
        first.month = targetMonth
        first.day = 1
        guard let firstOfMonth = calendar.date(from: first),
              let range = calendar.range(of: .day, in: .month, for: firstOfMonth) else { return nil }
        var target = DateComponents()
        target.year = targetYear
        target.month = targetMonth
        target.day = min(day, range.count)
        target.hour = c.hour
        target.minute = c.minute
        target.second = c.second
        target.nanosecond = c.nanosecond
        return calendar.date(from: target)
    }
}
