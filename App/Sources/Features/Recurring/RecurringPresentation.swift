import Foundation
import FinanceCore

// Presentation helpers for recurring rules (labels + editor picker model). No schedule math here.

/// Flat picker model for `FinanceCore.Frequency` (whose `.custom` case carries associated values).
enum FrequencyChoice: String, Hashable, CaseIterable, Identifiable {
    case weekly, biweekly, semiMonthly, monthly, quarterly, yearly, custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .weekly: return "Weekly"
        case .biweekly: return "Every 2 weeks"
        case .semiMonthly: return "Twice a month"
        case .monthly: return "Monthly"
        case .quarterly: return "Quarterly"
        case .yearly: return "Yearly"
        case .custom: return "Custom"
        }
    }

    init(_ frequency: Frequency) {
        switch frequency {
        case .weekly: self = .weekly
        case .biweekly: self = .biweekly
        case .monthly: self = .monthly
        case .quarterly: self = .quarterly
        case .yearly: self = .yearly
        case .custom: self = .custom
        case .semiMonthly: self = .semiMonthly
        }
    }

    func frequency(every: Int, unit: FrequencyUnit, days: (first: Int, second: Int) = (15, 31)) -> Frequency {
        switch self {
        case .weekly: return .weekly
        case .biweekly: return .biweekly
        case .semiMonthly: return .semiMonthly(firstDay: days.first, secondDay: days.second)
        case .monthly: return .monthly
        case .quarterly: return .quarterly
        case .yearly: return .yearly
        case .custom: return .custom(every: max(1, every), unit: unit)
        }
    }
}

extension FrequencyUnit {
    /// Picker order, spelled out rather than relying on `allCases` ordering.
    static let uiOrder: [FrequencyUnit] = [.day, .week, .month]

    func uiLabel(plural: Bool) -> String {
        switch self {
        case .day: return plural ? "days" : "day"
        case .week: return plural ? "weeks" : "week"
        case .month: return plural ? "months" : "month"
        }
    }
}

/// "1st", "2nd", "23rd", and 31 → "last day" (semi-monthly day pickers and labels).
enum MonthDayLabel {
    static func text(_ day: Int) -> String {
        if day >= 31 { return "last day" }
        let suffix: String
        switch (day % 10, day % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(day)\(suffix)"
    }
}

extension Frequency {
    /// "Monthly", "Every 3 weeks", "Twice a month (15th & last day)", ...
    var uiLabel: String {
        if let days = semiMonthlyDays {
            return "Twice a month (\(MonthDayLabel.text(days.first)) & \(MonthDayLabel.text(days.second)))"
        }
        switch self {
        case let .custom(every, unit):
            let n = max(1, every)
            return n == 1 ? "Every \(unit.uiLabel(plural: false))" : "Every \(n) \(unit.uiLabel(plural: true))"
        default:
            return FrequencyChoice(self).label
        }
    }
}

extension TransactionType {
    /// Prefixed to avoid clashing with other features' helpers.
    var recurringUILabel: String {
        switch self {
        case .expense: return "Expense"
        case .income: return "Income"
        case .transfer: return "Transfer"
        }
    }
}

extension ValidationError {
    var recurringUIMessage: String {
        switch self {
        case .nonPositiveAmount: return "Enter an amount greater than zero."
        case .transferMissingDestination: return "Choose the account the transfer goes to."
        case .transferToSameAccount: return "A transfer needs two different accounts."
        case .transferHasCategory: return "Transfers don't have a category."
        case .destinationOnNonTransfer: return "Only transfers have a destination account."
        }
    }
}

extension RecurringRuleRecord {
    /// Readable frequency for list rows; "Unknown schedule" for a corrupt row.
    var frequencyLabel: String {
        guard let frequency: Frequency = try? JSONStorage.decode(frequencyJSON) else { return "Unknown schedule" }
        return frequency.uiLabel
    }
}
