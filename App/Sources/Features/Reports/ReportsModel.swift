import Foundation
import FinanceCore

// Presentation-side helpers for the Reports screen. No business math: every total, balance and
// bucket comes from `FinanceCore.Reports`. This file only picks date windows and converts
// `Decimal` to `Double` at the Swift Charts boundary.
//
// FinanceCore symbols relied on (verified against Packages/FinanceCore/Sources/FinanceCore/Reports):
//   Reports.spendingByCategory(transactions:categories:in:rollUpToParent:) -> [CategorySpend]
//   Reports.spendingOverTime(transactions:in:bucket:calendar:categoryIds:) -> [PeriodAmount]
//   Reports.spendingOverTimeByCategory(transactions:categories:in:bucket:calendar:top:) -> CategoryTrend (CHART1)
//   ChartSelection.month(for:in:calendar:) / .sliceIndex(forRunningValue:amounts:) (CHART1 picks)
//   Reports.incomeVsExpense(transactions:in:calendar:) -> [IncomeExpensePoint]
//   Reports.accountBalancesOverTime(accounts:transactions:valuations:in:now:calendar:) -> [AccountBalanceSeries]
//   Reports.netWorthOverTime(accounts:transactions:valuations:in:now:calendar:) -> [BalancePoint]
//   (the same two functions draw the Accounts page, Dashboard and account detail charts, ACC-GR-18)

/// The five reports from the spec, in segmented-control order.
enum ReportKind: String, CaseIterable, Identifiable {
    case byCategory
    case overTime
    case incomeVsExpense
    case accountBalances
    case netWorth

    var id: String { rawValue }

    /// Short label that fits a five-segment control on an iPhone.
    var shortTitle: String {
        switch self {
        case .byCategory: return "Category"
        case .overTime: return "Trend"
        case .incomeVsExpense: return "Cash Flow"
        case .accountBalances: return "Accounts"
        case .netWorth: return "Net Worth"
        }
    }

    var title: String {
        switch self {
        case .byCategory: return "Spending by category"
        case .overTime: return "Spending over time"
        case .incomeVsExpense: return "Income vs expense"
        case .accountBalances: return "Account balances"
        case .netWorth: return "Net worth"
        }
    }

    /// "Spending over time" uses its own 6/12-month range instead of the shared period picker.
    var usesPeriodPicker: Bool { self != .overTime }
}

/// Shared period picker values.
enum ReportPeriod: String, CaseIterable, Identifiable {
    case thisMonth
    case last3Months
    case last6Months
    case thisYear
    case last12Months

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisMonth: return "This month"
        case .last3Months: return "Last 3 months"
        case .last6Months: return "Last 6 months"
        case .thisYear: return "This year"
        case .last12Months: return "Last 12 months"
        }
    }

    /// `[start, end)`. Windows end at the end of the current month (never in future months),
    /// so monthly charts do not show empty bars for months that have not happened yet.
    func interval(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .thisMonth: return ReportWindow.trailingMonths(1, now: now, calendar: calendar)
        case .last3Months: return ReportWindow.trailingMonths(3, now: now, calendar: calendar)
        case .last6Months: return ReportWindow.trailingMonths(6, now: now, calendar: calendar)
        case .last12Months: return ReportWindow.trailingMonths(12, now: now, calendar: calendar)
        case .thisYear:
            let currentMonth = ReportWindow.trailingMonths(1, now: now, calendar: calendar)
            let yearStart = calendar.dateInterval(of: .year, for: now)?.start ?? currentMonth.start
            return DateInterval(start: yearStart, end: currentMonth.end)
        }
    }
}

/// Range for the "Spending over time" bar chart.
enum TrendRange: Int, CaseIterable, Identifiable {
    case sixMonths = 6
    case twelveMonths = 12

    var id: Int { rawValue }
    var title: String { "\(rawValue) months" }

    func interval(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        ReportWindow.trailingMonths(rawValue, now: now, calendar: calendar)
    }
}

enum ReportWindow {
    /// The current calendar month plus the `count - 1` months before it.
    static func trailingMonths(_ count: Int, now: Date, calendar: Calendar) -> DateInterval {
        let month = calendar.dateInterval(of: .month, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86_400)
        let start = calendar.date(byAdding: .month, value: -(max(count, 1) - 1), to: month.start) ?? month.start
        return DateInterval(start: start, end: month.end)
    }
}

/// Swift Charts plots `Double`; money stays `Decimal` everywhere else.
enum ChartValue {
    static func of(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }
}

extension Array where Element == CategorySpend {
    /// Display total for the donut's centre label: the sum of the rows FinanceCore returned
    /// (equals the period's total expense, since `spendingByCategory` assigns every expense once).
    var displayTotal: Decimal { reduce(Decimal(0)) { $0 + $1.amount } }
}

/// Which transactions a tapped "Spending by category" row stands for.
enum ReportCategoryFilter: Hashable {
    /// The given category ids (a rolled-up parent includes its children).
    case categories(Set<UUID>)
    /// No category, or a category id that no longer resolves (mirrors FinanceCore's
    /// "dangling id -> uncategorized" rule in `Reports.spendingByCategory`).
    case uncategorized(knownIds: Set<UUID>)

    init(spend: CategorySpend, rolledUp: Bool, categories: [FinanceCore.Category]) {
        guard let id = spend.categoryId else {
            self = .uncategorized(knownIds: Set(categories.map(\.id)))
            return
        }
        var ids: Set<UUID> = [id]
        if rolledUp {
            for c in categories where c.parentId == id { ids.insert(c.id) }
        }
        self = .categories(ids)
    }

    func matches(categoryId: UUID?) -> Bool {
        switch self {
        case let .categories(ids):
            return categoryId.map { ids.contains($0) } ?? false
        case let .uncategorized(known):
            return categoryId.map { !known.contains($0) } ?? true
        }
    }
}
