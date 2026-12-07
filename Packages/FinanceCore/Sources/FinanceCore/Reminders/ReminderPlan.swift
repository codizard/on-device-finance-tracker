import Foundation

// NOTIFY1 "Reminders on this iPhone": which local notifications to schedule, when, and with which
// text. Pure (no UserNotifications): the app's `ReminderService` turns the plan into requests. The
// plan is rebuilt from the data every time (idempotent), so nothing about it is stored except the
// device-only settings and the budget "sent this month" markers.

/// The user's reminder choices (device-only; UserDefaults in the app). Off by default.
public struct ReminderSettings: Hashable, Sendable {
    /// The master switch (Settings → Reminders).
    public var enabled: Bool
    /// (a) bills due: "Remind me" expense rules on the morning of the due day.
    public var bills: Bool
    /// Time of day for bill and review reminders, minutes after midnight (default 9:00).
    public var minutesAfterMidnight: Int
    /// Also one reminder the day before (same time).
    public var dayBefore: Bool
    /// Also bills that are recorded automatically ("Add automatically" rules).
    public var includeAutomatic: Bool
    /// (b) budget heads-up at 80 % and 100 %, once each per budget per month.
    public var budgets: Bool
    /// (c) "To review" at most once a day while items wait (off by default).
    public var review: Bool

    public static let defaultMinutes = 9 * 60

    public init(enabled: Bool = false, bills: Bool = true, minutesAfterMidnight: Int = ReminderSettings.defaultMinutes,
                dayBefore: Bool = false, includeAutomatic: Bool = false, budgets: Bool = true, review: Bool = false) {
        self.enabled = enabled
        self.bills = bills
        self.minutesAfterMidnight = minutesAfterMidnight
        self.dayBefore = dayBefore
        self.includeAutomatic = includeAutomatic
        self.budgets = budgets
        self.review = review
    }

    /// Hour and minute of `minutesAfterMidnight`, clamped to a real time of day (a damaged value
    /// reads as the default).
    public var timeOfDay: (hour: Int, minute: Int) {
        let m = (0..<(24 * 60)).contains(minutesAfterMidnight) ? minutesAfterMidnight : Self.defaultMinutes
        return (m / 60, m % 60)
    }
}

public enum ReminderKind: String, Hashable, Sendable {
    case bill, budget, review
}

/// One local notification. `fireComponents` nil = deliver now (budget heads-up).
public struct PlannedReminder: Hashable, Sendable {
    public var identifier: String
    public var kind: ReminderKind
    /// The instant in the plan's calendar (for ordering and tests); nil = now.
    public var fireDate: Date?
    /// Year, month, day, hour, minute in the plan's calendar — a floating local time for the trigger,
    /// so a bill stays "9:00 on the due day" across DST and travel.
    public var fireComponents: DateComponents?
    public var title: String
    public var body: String
    /// Where a tap goes.
    public var link: WidgetLink

    public init(identifier: String, kind: ReminderKind, fireDate: Date?, fireComponents: DateComponents?,
                title: String, body: String, link: WidgetLink) {
        self.identifier = identifier
        self.kind = kind
        self.fireDate = fireDate
        self.fireComponents = fireComponents
        self.title = title
        self.body = body
        self.link = link
    }
}

/// Budget heads-ups already sent this month: budget id → highest level sent (80 or 100). A marker of
/// another month counts as none (a new month starts fresh).
public struct BudgetHeadsUpMarkers: Codable, Hashable, Sendable {
    public var month: String
    public var levels: [String: Int]

    public init(month: String = "", levels: [String: Int] = [:]) {
        self.month = month
        self.levels = levels
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    /// nil for anything unreadable (it then counts as "nothing sent", and is only rewritten when a
    /// heads-up is actually sent).
    public static func decode(_ data: Data?) -> BudgetHeadsUpMarkers? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(BudgetHeadsUpMarkers.self, from: data)
    }
}

public enum ReminderPlan {
    /// Every request this app schedules starts with this; the rebuild removes only these.
    public static let identifierPrefix = "com.codizard.financetracker.reminder."
    /// Days ahead that are scheduled at each rebuild.
    public static let horizonDays = 60
    /// iOS keeps at most 64 pending requests per app; one slot stays free for a budget heads-up.
    public static let maxPending = 64
    public static let scheduledLimit = maxPending - 1

    public static let appName = "My Private Tally"

    public struct Input {
        public var settings: ReminderSettings
        public var rules: [RecurringRule]
        /// Rules of the sample data set: never a reminder.
        public var sampleRuleIds: Set<UUID>
        /// Items waiting in To review (the user's own, not sample).
        public var reviewCount: Int
        public var appLockEnabled: Bool
        public var now: Date
        public var calendar: Calendar
        public var format: (Decimal) -> String

        public init(settings: ReminderSettings, rules: [RecurringRule], sampleRuleIds: Set<UUID> = [], reviewCount: Int = 0,
                    appLockEnabled: Bool, now: Date, calendar: Calendar, format: @escaping (Decimal) -> String) {
            self.settings = settings
            self.rules = rules
            self.sampleRuleIds = sampleRuleIds
            self.reviewCount = reviewCount
            self.appLockEnabled = appLockEnabled
            self.now = now
            self.calendar = calendar
            self.format = format
        }
    }

    // MARK: - Scheduled (bills, review)

    /// Everything to schedule now, soonest first, at most `scheduledLimit`. Empty when reminders are off.
    public static func scheduled(_ input: Input) -> [PlannedReminder] {
        guard input.settings.enabled else { return [] }
        var all = bills(input)
        if let review = review(input) { all.append(review) }
        all.sort { lhs, rhs in
            let l = lhs.fireDate ?? .distantPast, r = rhs.fireDate ?? .distantPast
            return l != r ? l < r : lhs.identifier < rhs.identifier
        }
        return Array(all.prefix(scheduledLimit))
    }

    /// The rules that count as bills: active expense rules (never income — e.g. a twice-a-month
    /// payroll — nor transfers), "Remind me" ones and, if chosen, automatic ones; never sample rules.
    public static func billRules(_ input: Input) -> [RecurringRule] {
        input.rules.filter { rule in
            rule.isActive && rule.type == .expense && !input.sampleRuleIds.contains(rule.id)
                && (rule.mode == .remind || input.settings.includeAutomatic)
        }
    }

    /// Bill reminders in `(now, now + horizonDays]`: one on the due day at the chosen time and, if
    /// chosen, one the day before. With App Lock on, the reminders of one moment are merged into one
    /// generic line with no name and no amount.
    public static func bills(_ input: Input) -> [PlannedReminder] {
        guard input.settings.enabled, input.settings.bills else { return [] }
        let calendar = input.calendar
        let engine = RecurrenceEngine(calendar: calendar)
        let today = calendar.startOfDay(for: input.now)
        guard let horizonEnd = calendar.date(byAdding: .day, value: horizonDays, to: input.now),
              let searchEnd = calendar.date(byAdding: .day, value: horizonDays + 2, to: today) else { return [] }
        let (hour, minute) = input.settings.timeOfDay

        struct Item { var rule: RecurringRule; var dayKey: String; var fire: Date; var comps: DateComponents; var isDayBefore: Bool }
        var items: [Item] = []
        for rule in billRules(input) {
            for occurrence in engine.occurrences(of: rule, in: DateInterval(start: today, end: searchEnd)) {
                // Already handled (marked paid, skipped, recorded): no reminder.
                if let last = rule.lastProcessedDate, occurrence <= last { continue }
                let dueDay = calendar.startOfDay(for: occurrence)
                var offsets = [0]
                if input.settings.dayBefore { offsets.append(-1) }
                for offset in offsets {
                    guard let day = calendar.date(byAdding: .day, value: offset, to: dueDay) else { continue }
                    var comps = calendar.dateComponents([.year, .month, .day], from: day)
                    comps.hour = hour
                    comps.minute = minute
                    guard let fire = calendar.date(from: comps), fire > input.now, fire <= horizonEnd else { continue }
                    items.append(Item(rule: rule, dayKey: dayKey(dueDay, calendar: calendar), fire: fire,
                                      comps: comps, isDayBefore: offset != 0))
                }
            }
        }

        if input.appLockEnabled {
            // One generic reminder per moment: "A bill is due today — open My Private Tally".
            let groups = Dictionary(grouping: items) { "\($0.dayKey).\($0.isDayBefore ? "before" : "today")" }
            return groups.compactMap { key, group -> PlannedReminder? in
                guard let first = group.first else { return nil }
                return PlannedReminder(identifier: identifierPrefix + "bill.\(key)", kind: .bill, fireDate: first.fire,
                                       fireComponents: first.comps, title: "",
                                       body: lockedBillText(count: group.count, tomorrow: first.isDayBefore), link: .due)
            }
        }
        return items.map { item in
            let id = identifierPrefix + "bill.\(item.rule.id.uuidString).\(item.dayKey).\(item.isDayBefore ? "before" : "today")"
            return PlannedReminder(identifier: id, kind: .bill, fireDate: item.fire, fireComponents: item.comps, title: "",
                                   body: billText(name: name(of: item.rule), amount: input.format(item.rule.amount),
                                                  tomorrow: item.isDayBefore),
                                   link: .due)
        }
    }

    /// "Rent is due today · $1,800" / "Rent is due tomorrow · $1,800".
    public static func billText(name: String, amount: String, tomorrow: Bool) -> String {
        "\(name) is due \(tomorrow ? "tomorrow" : "today") · \(amount)"
    }

    /// App Lock on: no name, no amount. "A bill is due today — open My Private Tally".
    public static func lockedBillText(count: Int, tomorrow: Bool) -> String {
        let when = tomorrow ? "tomorrow" : "today"
        return count > 1 ? "\(count) bills are due \(when) — open \(appName)" : "A bill is due \(when) — open \(appName)"
    }

    /// (c) One "To review" reminder at the next chosen time (today if still ahead, else tomorrow) while
    /// items wait. The rebuild replaces it, so at most one is ever pending and it never repeats by itself.
    public static func review(_ input: Input) -> PlannedReminder? {
        guard input.settings.enabled, input.settings.review, input.reviewCount > 0 else { return nil }
        let calendar = input.calendar
        let (hour, minute) = input.settings.timeOfDay
        let today = calendar.startOfDay(for: input.now)
        for offset in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            var comps = calendar.dateComponents([.year, .month, .day], from: day)
            comps.hour = hour
            comps.minute = minute
            guard let fire = calendar.date(from: comps), fire > input.now else { continue }
            let body: String
            if input.appLockEnabled {
                body = "Items are waiting in To review — open \(appName)"
            } else {
                body = input.reviewCount == 1 ? "1 item is waiting in To review" : "\(input.reviewCount) items are waiting in To review"
            }
            return PlannedReminder(identifier: identifierPrefix + "review", kind: .review, fireDate: fire,
                                   fireComponents: comps, title: "", body: body, link: .review)
        }
        return nil
    }

    // MARK: - Budget heads-up (delivered now)

    public struct BudgetLine: Hashable, Sendable {
        public var budgetId: UUID
        public var name: String
        public var spent: Decimal
        public var limit: Decimal

        public init(budgetId: UUID, name: String, spent: Decimal, limit: Decimal) {
            self.budgetId = budgetId
            self.name = name
            self.spent = spent
            self.limit = limit
        }

        /// 100 at or past the limit, 80 from 80 %, else 0 (exact, no division). No limit → 0.
        public var level: Int {
            guard limit > 0 else { return 0 }
            if spent >= limit { return 100 }
            if spent >= limit * BudgetCalculator.approachingThreshold { return 80 }
            return 0
        }
    }

    /// The heads-ups to deliver now and the markers to store (nil = nothing sent, don't write). A budget
    /// gets at most one at 80 % and one at 100 % per month; jumping straight past 100 % sends only the
    /// 100 % one. Several at once are merged into one line (calm).
    public static func budgetHeadsUps(settings: ReminderSettings, lines: [BudgetLine], markers: BudgetHeadsUpMarkers?,
                                      appLockEnabled: Bool, now: Date, calendar: Calendar,
                                      format: (Decimal) -> String) -> (reminders: [PlannedReminder], markers: BudgetHeadsUpMarkers?) {
        guard settings.enabled, settings.budgets else { return ([], nil) }
        let month = monthKey(now, calendar: calendar)
        var updated = (markers?.month == month ? markers : nil) ?? BudgetHeadsUpMarkers(month: month)
        var crossed: [(line: BudgetLine, level: Int)] = []
        for line in lines.sorted(by: { ($0.name, $0.budgetId.uuidString) < ($1.name, $1.budgetId.uuidString) }) {
            let level = line.level
            let key = line.budgetId.uuidString
            guard level > 0, level > (updated.levels[key] ?? 0) else { continue }
            updated.levels[key] = level
            crossed.append((line, level))
        }
        guard let first = crossed.first else { return ([], nil) }

        let body: String
        if appLockEnabled {
            body = crossed.contains { $0.level == 100 }
                ? "A budget is used up — open \(appName)"
                : "A budget is close to its limit — open \(appName)"
        } else if crossed.count == 1 {
            body = budgetText(name: first.line.name, level: first.level,
                              spent: format(first.line.spent), limit: format(first.line.limit))
        } else {
            body = "\(crossed.count) budgets need a look this month — open Budgets"
        }
        let id = identifierPrefix + "budget.\(month).\(first.line.budgetId.uuidString).\(first.level)"
        return ([PlannedReminder(identifier: id, kind: .budget, fireDate: nil, fireComponents: nil, title: "",
                                 body: body, link: .budgets)], updated)
    }

    /// "Groceries is close to its budget · $412 of $500" / "Groceries budget used up · $520 of $500".
    public static func budgetText(name: String, level: Int, spent: String, limit: String) -> String {
        level >= 100 ? "\(name) budget used up · \(spent) of \(limit)" : "\(name) is close to its budget · \(spent) of \(limit)"
    }

    // MARK: - Helpers

    static func name(of rule: RecurringRule) -> String {
        let name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let merchant = rule.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        return merchant.isEmpty ? "A bill" : merchant
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func monthKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }
}
