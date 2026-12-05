import SwiftUI
import Charts
import FinanceCore

// Swift Charts views for the Reports screen. Inputs are FinanceCore report values; the only
// transformation here is `ChartValue.of` (Decimal -> Double) at the chart boundary.
//
// Charts APIs used (all iOS 16 unless noted): BarMark/LineMark/AreaMark with `.value(_:_:unit:)`,
// SectorMark (iOS 17), `.position(by:)`, `.foregroundStyle(by:)`, `chartForegroundStyleScale`,
// `LineMark(x:y:series:)`, `.symbol(.circle)`, `.interpolationMethod(.monotone)`,
// `chartXAxis`/`chartYAxis` with `AxisMarks(values:)`, `AxisValueLabel(format:centered:)`.

enum ChartAxisFormat {
    /// "$1.2K", "$35K" — compact so axis labels never truncate, with the currency like every other
    /// amount in the app (F1).
    static func compact(_ value: Double, currencyCode: String = Money.defaultCurrencyCode,
                        locale: Locale = .current) -> String {
        if #available(iOS 18, *) {
            return value.formatted(.currency(code: currencyCode).notation(.compactName)
                .precision(.significantDigits(1...3)).locale(locale))
        }
        // iOS 17 has no compact currency style: the symbol in front of the compact number.
        let magnitude = abs(value).formatted(.number.notation(.compactName).precision(.significantDigits(1...3))
            .locale(locale))
        return (value < 0 ? "-" : "") + AmountField.currencySymbol(for: currencyCode) + magnitude
    }
}

/// Y axis with compact numeric labels, shared by all bar/line charts (Reports and the A1 trend charts).
struct CompactYAxis: ViewModifier {
    let currencyCode: String

    func body(content: Content) -> some View {
        content.chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(ChartAxisFormat.compact(number, currencyCode: currencyCode))
                    }
                }
            }
        }
    }
}

/// X axis with month labels; thins labels to every other month for long ranges.
struct MonthXAxis: ViewModifier {
    let monthCount: Int

    func body(content: Content) -> some View {
        content.chartXAxis {
            AxisMarks(values: .stride(by: .month, count: monthCount > 6 ? 2 : 1)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
            }
        }
    }
}

extension View {
    func compactYAxis(currencyCode: String) -> some View { modifier(CompactYAxis(currencyCode: currencyCode)) }
    func monthXAxis(monthCount: Int) -> some View { modifier(MonthXAxis(monthCount: monthCount)) }

    /// VoiceOver: the chart reads as one group with a spoken summary; its marks (each labelled with
    /// month + currency amount) stay navigable inside it. No audio graph.
    func chartSummary(_ summary: String) -> some View {
        accessibilityElement(children: .contain)
            .accessibilityLabel(summary)
    }
}

/// Spoken pieces shared by the chart summaries. Display only.
enum ChartSpeech {
    static func month(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).year())
    }

    static func money(_ amount: Decimal, _ currencyCode: String) -> String {
        AmountSpeech.signed(amount, currencyCode: currencyCode)
    }

    /// Plain `String` (not a literal) so chart-mark accessibility modifiers pick the String overload.
    static func join(_ parts: String...) -> String {
        parts.joined(separator: ", ")
    }
}

// MARK: - Spending by category (donut)

struct CategoryDonutChart: View {
    @Environment(\.colorScheme) private var colorScheme
    let rows: [CategorySpend]
    let totalText: String
    var currencyCode: String = Money.defaultCurrencyCode

    private var summary: String {
        let top = rows.prefix(3)
            .map { "\($0.name) \(AmountSpeech.percent($0.fraction)) percent" }
            .joined(separator: ", ")
        return "Spending by category chart, \(rows.count) \(rows.count == 1 ? "category" : "categories"), total \(totalText). Largest: \(top)."
    }

    var body: some View {
        ZStack {
            Chart(rows) { row in
                SectorMark(
                    angle: .value("Amount", ChartValue.of(row.amount)),
                    innerRadius: .ratio(0.62),
                    angularInset: 1.5
                )
                .cornerRadius(3)
                .foregroundStyle(Theme.category(row.colorHex, scheme: colorScheme))
                .accessibilityLabel(row.name)
                .accessibilityValue(ChartSpeech.join(Money.format(row.amount, currencyCode: currencyCode), "\(AmountSpeech.percent(row.fraction)) percent"))
            }
            .chartLegend(.hidden)
            .chartSummary(summary)

            VStack(spacing: 2) {
                Text("Total spent")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(totalText)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: 140)
            .accessibilityElement(children: .combine)
        }
        .frame(height: 240)
        .padding(.vertical, 8)
    }
}

// MARK: - Spending over time (monthly bars)

struct MonthlySpendingChart: View {
    @Environment(\.accentChoice) private var accentChoice
    let points: [PeriodAmount]
    var currencyCode: String = Money.defaultCurrencyCode

    private var summary: String {
        var text = "Monthly spending bar chart, \(points.count) months"
        if let highest = points.max(by: { $0.amount < $1.amount }), highest.amount > 0 {
            text += ". Highest: \(ChartSpeech.month(highest.start)), \(ChartSpeech.money(highest.amount, currencyCode))"
        }
        return text + "."
    }

    var body: some View {
        Chart(points) { point in
            BarMark(
                x: .value("Month", point.start, unit: .month),
                y: .value("Spending", ChartValue.of(point.amount))
            )
            .foregroundStyle(Theme.accent(accentChoice).gradient)
            .cornerRadius(4)
            .accessibilityLabel(ChartSpeech.month(point.start))
            .accessibilityValue(ChartSpeech.money(point.amount, currencyCode))
        }
        .chartSummary(summary)
        .monthXAxis(monthCount: points.count)
        .compactYAxis(currencyCode: currencyCode)
        .frame(height: 240)
        .padding(.vertical, 8)
    }
}

// MARK: - Income vs expense (grouped bars + net line)

struct IncomeExpenseChart: View {
    let points: [IncomeExpensePoint]

    var currencyCode: String = Money.defaultCurrencyCode

    static let incomeLabel = "Income"
    static let expenseLabel = "Expense"
    static let netLabel = "Net"

    private var summary: String {
        var text = "Income versus expense chart, \(points.count) months"
        if let latest = points.last {
            text += ". \(ChartSpeech.month(latest.month)): income \(ChartSpeech.money(latest.income, currencyCode)), spending \(ChartSpeech.money(latest.expense, currencyCode)), net \(ChartSpeech.money(latest.net, currencyCode))"
        }
        return text + "."
    }

    var body: some View {
        Chart {
            ForEach(points) { point in
                BarMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Amount", ChartValue.of(point.income))
                )
                .foregroundStyle(by: .value("Series", Self.incomeLabel))
                .position(by: .value("Series", Self.incomeLabel))
                .cornerRadius(3)
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(point.month), Self.incomeLabel))
                .accessibilityValue(ChartSpeech.money(point.income, currencyCode))

                BarMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Amount", ChartValue.of(point.expense))
                )
                .foregroundStyle(by: .value("Series", Self.expenseLabel))
                .position(by: .value("Series", Self.expenseLabel))
                .cornerRadius(3)
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(point.month), Self.expenseLabel))
                .accessibilityValue(ChartSpeech.money(point.expense, currencyCode))
            }
            ForEach(points) { point in
                LineMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Amount", ChartValue.of(point.net))
                )
                .foregroundStyle(by: .value("Series", Self.netLabel))
                .symbol(.circle)
                .interpolationMethod(.monotone)
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(point.month), Self.netLabel))
                .accessibilityValue(ChartSpeech.money(point.net, currencyCode))
            }
        }
        .chartSummary(summary)
        .chartForegroundStyleScale([
            Self.incomeLabel: Theme.positive,
            Self.expenseLabel: Theme.negative.opacity(0.75),
            Self.netLabel: Theme.info,
        ])
        .chartLegend(position: .bottom, alignment: .leading)
        .monthXAxis(monthCount: points.count)
        .compactYAxis(currencyCode: currencyCode)
        .frame(height: 260)
        .padding(.vertical, 8)
    }
}

// MARK: - Account balances (one line per account)

struct AccountBalancesChart: View {
    let series: [AccountBalanceSeries]
    var currencyCode: String = Money.defaultCurrencyCode

    private var summary: String {
        let count = series.count
        return "Account balances chart, \(count) \(count == 1 ? "account" : "accounts"), one line each."
    }

    var body: some View {
        Chart {
            ForEach(series) { account in
                ForEach(account.points) { point in
                    LineMark(
                        x: .value("Month", point.month, unit: .month),
                        y: .value("Balance", ChartValue.of(point.balance)),
                        // Series keyed by id so two accounts with the same name stay separate lines.
                        series: .value("Account", account.accountId.uuidString)
                    )
                    .foregroundStyle(by: .value("Account name", account.name))
                    .symbol(.circle)
                    .interpolationMethod(.monotone)
                    .accessibilityLabel(ChartSpeech.join(account.name, ChartSpeech.month(point.month)))
                    .accessibilityValue(ChartSpeech.money(point.balance, currencyCode))
                }
            }
        }
        .chartSummary(summary)
        .chartLegend(position: .bottom, alignment: .leading)
        .monthXAxis(monthCount: series.first?.points.count ?? 0)
        .compactYAxis(currencyCode: currencyCode)
        .frame(height: 260)
        .padding(.vertical, 8)
    }
}

// MARK: - Net worth (area + line)

struct NetWorthChart: View {
    @Environment(\.accentChoice) private var accentChoice
    let points: [BalancePoint]
    var currencyCode: String = Money.defaultCurrencyCode

    private var summary: String {
        guard let first = points.first, let last = points.last else { return "Net worth chart, no data." }
        return "Net worth chart, from \(ChartSpeech.money(first.balance, currencyCode)) in \(ChartSpeech.month(first.month)) to \(ChartSpeech.money(last.balance, currencyCode)) in \(ChartSpeech.month(last.month))."
    }

    var body: some View {
        // The ONE y-axis rule of every balance chart (`BalanceTrend.chartDomain`, A2 NIT): near the
        // data like the Accounts page, so the same months look the same in both. The area fills from
        // the bottom of that domain, not from $0.
        let domain = BalanceTrend.chartDomain(points)
        Chart(points) { point in
            AreaMark(
                x: .value("Month", point.month, unit: .month),
                yStart: .value("Net worth", domain.lowerBound),
                yEnd: .value("Net worth", ChartValue.of(point.balance))
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [Theme.accent(accentChoice).opacity(0.30), Theme.accent(accentChoice).opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .interpolationMethod(.monotone)
            .accessibilityHidden(true) // the line below carries the values

            LineMark(
                x: .value("Month", point.month, unit: .month),
                y: .value("Net worth", ChartValue.of(point.balance))
            )
            .foregroundStyle(Theme.accent(accentChoice))
            .symbol(.circle)
            .interpolationMethod(.monotone)
            .accessibilityLabel(ChartSpeech.month(point.month))
            .accessibilityValue(ChartSpeech.money(point.balance, currencyCode))
        }
        .chartSummary(summary)
        .chartYScale(domain: domain)
        .monthXAxis(monthCount: points.count)
        .compactYAxis(currencyCode: currencyCode)
        .frame(height: 240)
        .padding(.vertical, 8)
    }
}
