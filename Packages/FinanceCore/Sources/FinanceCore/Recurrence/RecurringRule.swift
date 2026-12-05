import Foundation

public enum FrequencyUnit: String, Codable, Hashable, Sendable, CaseIterable {
    case day
    case week
    case month
}

public enum Frequency: Codable, Hashable, Sendable {
    case weekly
    case biweekly
    case monthly
    case quarterly
    case yearly
    /// Every `every` units (values < 1 are treated as 1).
    case custom(every: Int, unit: FrequencyUnit)
    /// Twice a month on two fixed days (1...31; a day past the month's end means its last day, so
    /// 31 = "last day"), e.g. payroll on the 15th and the last day. Order of the days doesn't matter.
    case semiMonthly(firstDay: Int, secondDay: Int)

    /// Normalised step: either a number of days or a number of months.
    var step: (count: Int, unit: FrequencyUnit) {
        switch self {
        case .weekly: return (7, .day)
        case .biweekly: return (14, .day)
        case .monthly: return (1, .month)
        case .quarterly: return (3, .month)
        case .yearly: return (12, .month)
        case let .custom(every, unit):
            let n = max(1, every)
            switch unit {
            case .day: return (n, .day)
            case .week: return (n * 7, .day)
            case .month: return (n, .month)
            }
        case .semiMonthly:
            // Not a fixed step; `RecurrenceEngine` computes these dates itself. Half a month, for
            // callers that only need an approximate cadence.
            return (15, .day)
        }
    }

    /// The two days of a semi-monthly schedule, clamped to 1...31 and sorted (nil otherwise).
    public var semiMonthlyDays: (first: Int, second: Int)? {
        guard case let .semiMonthly(a, b) = self else { return nil }
        let x = min(max(a, 1), 31), y = min(max(b, 1), 31)
        return (min(x, y), max(x, y))
    }
}

public enum RecurrenceMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Transactions are created automatically when due.
    case autoCreate
    /// Only surfaced as a reminder; nothing is created.
    case remind
}

public struct RecurringRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var amount: Decimal
    public var type: TransactionType
    public var categoryId: UUID?
    public var accountId: UUID
    public var toAccountId: UUID?
    public var merchant: String
    public var frequency: Frequency
    public var startDate: Date
    /// Inclusive (compared by calendar day).
    public var endDate: Date?
    public var mode: RecurrenceMode
    /// Occurrences on or before this instant are considered already handled.
    public var lastProcessedDate: Date?
    public var isActive: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        amount: Decimal,
        type: TransactionType,
        categoryId: UUID? = nil,
        accountId: UUID,
        toAccountId: UUID? = nil,
        merchant: String = "",
        frequency: Frequency,
        startDate: Date,
        endDate: Date? = nil,
        mode: RecurrenceMode = .autoCreate,
        lastProcessedDate: Date? = nil,
        isActive: Bool = true
    ) {
        self.id = id
        self.name = name
        self.amount = amount
        self.type = type
        self.categoryId = categoryId
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.merchant = merchant
        self.frequency = frequency
        self.startDate = startDate
        self.endDate = endDate
        self.mode = mode
        self.lastProcessedDate = lastProcessedDate
        self.isActive = isActive
    }
}

public struct DueItem: Hashable, Sendable {
    public var ruleId: UUID
    public var date: Date
    public var mode: RecurrenceMode

    public init(ruleId: UUID, date: Date, mode: RecurrenceMode) {
        self.ruleId = ruleId
        self.date = date
        self.mode = mode
    }
}
