import Foundation
import FinanceCore

/// Layout model for the bill calendar's month grid (presentation only — occurrence dates come from
/// `FinanceCore.RecurrenceEngine`). Uses the processor's Gregorian calendar in the current time
/// zone, with the user's locale and first weekday.
struct BillCalendarMonth: Equatable {
    let calendar: Calendar
    /// Midnight on the 1st of the month.
    let monthStart: Date
    /// Grid cells in order: leading `nil`s pad the first week, then one date (midnight) per day.
    let cells: [Date?]

    static var layoutCalendar: Calendar {
        var calendar = RecurringProcessor.calendar
        calendar.locale = Locale.current
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }

    init(containing date: Date, calendar: Calendar = BillCalendarMonth.layoutCalendar) {
        self.calendar = calendar
        let components = calendar.dateComponents([.year, .month], from: date)
        let start = calendar.date(from: components) ?? calendar.startOfDay(for: date)
        self.monthStart = start

        let weekday = calendar.component(.weekday, from: start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let dayCount = calendar.range(of: .day, in: .month, for: start)?.count ?? 30
        var cells: [Date?] = Array(repeating: nil, count: leading)
        for offset in 0..<dayCount {
            cells.append(calendar.date(byAdding: .day, value: offset, to: start))
        }
        self.cells = cells
    }

    /// Very short weekday symbols ("M", "T", ...) rotated so the locale's first weekday comes first.
    var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return symbols }
        let shift = (calendar.firstWeekday - 1 + 7) % 7
        return Array(symbols[shift...] + symbols[..<shift])
    }

    /// Full weekday names in the same order, for accessibility.
    var weekdayNames: [String] {
        let symbols = calendar.standaloneWeekdaySymbols
        guard symbols.count == 7 else { return symbols }
        let shift = (calendar.firstWeekday - 1 + 7) % 7
        return Array(symbols[shift...] + symbols[..<shift])
    }

    /// The whole month, both ends inclusive (the engine's interval convention).
    var interval: DateInterval {
        let next = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
        return DateInterval(start: monthStart, end: next.addingTimeInterval(-1))
    }

    func shifted(by months: Int) -> BillCalendarMonth {
        let date = calendar.date(byAdding: .month, value: months, to: monthStart) ?? monthStart
        return BillCalendarMonth(containing: date, calendar: calendar)
    }

    func contains(_ date: Date) -> Bool {
        calendar.isDate(date, equalTo: monthStart, toGranularity: .month)
    }

    func dayKey(_ date: Date) -> Date { calendar.startOfDay(for: date) }

    static func == (lhs: BillCalendarMonth, rhs: BillCalendarMonth) -> Bool {
        lhs.monthStart == rhs.monthStart
    }
}

/// One scheduled occurrence of a rule on a calendar day.
struct BillOccurrence: Identifiable {
    let rule: RecurringRuleRecord
    let date: Date
    var id: String { "\(rule.id.uuidString)-\(date.timeIntervalSinceReferenceDate)" }
}

extension BillCalendarMonth {
    /// Occurrences of the given (active) rules in this month, grouped by day key.
    func occurrencesByDay(_ rules: [RecurringRuleRecord]) -> [Date: [BillOccurrence]] {
        let engine = RecurrenceEngine(calendar: calendar)
        var result: [Date: [BillOccurrence]] = [:]
        for record in rules where record.isActive {
            guard let rule = record.toDomain() else { continue }
            for date in engine.occurrences(of: rule, in: interval) {
                result[dayKey(date), default: []].append(BillOccurrence(rule: record, date: date))
            }
        }
        for key in result.keys {
            result[key]?.sort { $0.rule.name.localizedCaseInsensitiveCompare($1.rule.name) == .orderedAscending }
        }
        return result
    }
}
