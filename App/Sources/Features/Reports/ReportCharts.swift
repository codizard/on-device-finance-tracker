import SwiftUI
import Charts
import FinanceCore

// Swift Charts views for the Reports screen. Inputs are FinanceCore report values; the only
// transformation here is `ChartValue.of` (Decimal -> Double) at the chart boundary.
//
// Charts APIs used (all iOS 16 unless noted): BarMark/LineMark/AreaMark with `.value(_:_:unit:)`,
// SectorMark (iOS 17), `.position(by:)`, `.foregroundStyle(by:)`, `chartForegroundStyleScale`,
// `LineMark(x:y:series:)`, `.symbol(.circle)`, `.interpolationMethod(.monotone)`,
// `chartXAxis`/`chartYAxis` with `AxisMarks(values:)`, `AxisValueLabel(format:centered:)`,
// `RuleMark(x:)` and, for CHART1 "Interactive reports", `chartXSelection(value:)` /
// `chartAngleSelection(value:)` (iOS 17).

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

// MARK: - CHART1 selection

/// CHART1: a tap on a month chart picks the month under the finger
/// (`FinanceCore.ChartSelection.month`). A tap, not a drag: the charts sit in a scrolling List, and a
/// drag gesture on a 240 pt chart would swallow scrolls (review finding 1). The pick stays until the
/// readout's Clear button, another row, or another report clears it.
struct MonthSelection: ViewModifier {
    let months: [Date]
    @Binding var selectedMonth: Date?
    @State private var raw: Date?

    func body(content: Content) -> some View {
        content
            .chartXSelection(value: $raw)
            .chartGesture { proxy in
                SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
            }
            .onChange(of: raw) { _, new in
                guard let new,
                      let month = FinanceCore.ChartSelection.month(for: new, in: months, calendar: .current),
                      month != selectedMonth else { return }
                selectedMonth = month
            }
    }
}

extension View {
    func monthSelection(months: [Date], selectedMonth: Binding<Date?>) -> some View {
        modifier(MonthSelection(months: months, selectedMonth: selectedMonth))
    }
}

enum ChartHighlight {
    /// Marks of the picked month (or every mark when nothing is picked) are drawn in full; the rest fade.
    static func opacity(_ month: Date, selected: Date?) -> Double {
        selected == nil || selected == month ? 1 : 0.35
    }

    /// CHART2 item 3: the current, still-running month is drawn "so far" — its bars at reduced
    /// opacity on top of the usual selection fade.
    static func opacity(_ month: Date, selected: Date?, currentMonth: Date?) -> Double {
        let base = opacity(month, selected: selected)
        return month == currentMonth ? base * soFarOpacity : base
    }

    /// The opacity of the current month's "so far" bars.
    static let soFarOpacity: Double = 0.45

    /// The dashed style of a line's last segment when it ends in the current, partial month.
    static let soFarDash = StrokeStyle(lineWidth: 2, dash: [5, 4])

    static let hint = "Tap the chart to see a month."
}

/// The vertical line at the picked month. Hidden from VoiceOver: the readout under the chart says it.
struct SelectedMonthRule: ChartContent {
    let month: Date

    var body: some ChartContent {
        RuleMark(x: .value("Month", month, unit: .month))
            .foregroundStyle(Color.secondary.opacity(0.6))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .accessibilityHidden(true)
    }
}

/// CHART1: the title line of the readout under a chart, with the one way to clear the pick.
struct ChartSelectionHeader: View {
    let title: String
    let onClear: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("reports.selectionTitle")
            Spacer()
            Button(action: onClear) {
                Label("Clear selection", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("reports.clearSelection")
        }
    }
}

// MARK: - Spending by category (donut)

struct CategoryDonutChart: View {
    @Environment(\.colorScheme) private var colorScheme
    let rows: [CategorySpend]
    let totalText: String
    /// The centre label when no slice is picked. CHART2 items 5+6: "Total spent, without Housing"
    /// when the dominant category is left out.
    var totalTitle: String = "Total spent"
    var currencyCode: String = Money.defaultCurrencyCode
    /// CHART1: the touched slice (`CategorySpend.id`), nil = none. Kept after the finger lifts.
    @Binding var selectedId: String?
    @State private var rawAngle: Double?

    private var selectedRow: CategorySpend? {
        selectedId.flatMap { id in rows.first { $0.id == id } }
    }

    private var summary: String {
        let top = rows.prefix(3)
            .map { "\($0.name) \(AmountSpeech.percent($0.fraction)) percent" }
            .joined(separator: ", ")
        return "Spending by category chart, \(rows.count) \(rows.count == 1 ? "category" : "categories"), total \(totalText). Largest: \(top)."
    }

    var body: some View {
        let selected = selectedRow
        ZStack {
            Chart(rows) { row in
                SectorMark(
                    angle: .value("Amount", ChartValue.of(row.amount)),
                    innerRadius: .ratio(0.62),
                    outerRadius: .ratio(selected?.id == row.id ? 1 : 0.94),
                    angularInset: 1.5
                )
                .cornerRadius(3)
                .foregroundStyle(Theme.category(row.colorHex, scheme: colorScheme))
                .opacity(selected == nil || selected?.id == row.id ? 1 : 0.35)
                .accessibilityLabel(row.name)
                .accessibilityValue(ChartSpeech.join(Money.format(row.amount, currencyCode: currencyCode), "\(AmountSpeech.percent(row.fraction)) percent"))
            }
            .chartLegend(.hidden)
            .chartAngleSelection(value: $rawAngle)
            .chartGesture { proxy in
                SpatialTapGesture().onEnded { proxy.selectAngleValue(at: proxy.angle(at: $0.location)) }
            }
            .onChange(of: rawAngle) { _, new in
                guard let new,
                      let index = FinanceCore.ChartSelection.sliceIndex(
                        forRunningValue: new, amounts: rows.map { ChartValue.of($0.amount) }),
                      rows[index].id != selectedId else { return }
                selectedId = rows[index].id
            }
            .chartSummary(summary)
            .accessibilityIdentifier("reports.categoryChart")

            VStack(spacing: 2) {
                Text(selected?.name ?? totalTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text(selected.map { Money.format($0.amount, currencyCode: currencyCode) } ?? totalText)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let selected {
                    Text("\(AmountSpeech.percent(selected.fraction))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 140)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
        .frame(height: 240)
        .padding(.vertical, 8)
    }
}

// MARK: - Spending over time (stacked bars, CHART1)

/// "Spending over time": one bar per month, stacked by the range's largest categories plus "Other"
/// (`Reports.spendingOverTimeByCategory`; each bar's height is the month's total spending).
struct CategoryTrendChart: View {
    @Environment(\.colorScheme) private var colorScheme
    let trend: CategoryTrend
    var currencyCode: String = Money.defaultCurrencyCode
    /// CHART2 item 3: the current, partial month (drawn "so far"), nil when the range ends in a
    /// finished month.
    var currentMonth: Date? = nil
    @Binding var selectedMonth: Date?

    private var summary: String {
        var text = "Monthly spending bar chart, \(trend.totals.count) months, stacked by category"
        if let highest = trend.totals.max(by: { $0.amount < $1.amount }), highest.amount > 0 {
            text += ". Highest: \(ChartSpeech.month(highest.start)), \(ChartSpeech.money(highest.amount, currencyCode))"
        }
        return text + "."
    }

    var body: some View {
        let labels = trend.legendLabels
        Chart {
            ForEach(trend.amounts) { item in
                BarMark(
                    x: .value("Month", item.start, unit: .month),
                    y: .value("Spending", ChartValue.of(item.amount))
                )
                .foregroundStyle(by: .value("Category", labels[item.seriesId] ?? ""))
                .opacity(ChartHighlight.opacity(item.start, selected: selectedMonth, currentMonth: currentMonth))
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(item.start), labels[item.seriesId] ?? ""))
                .accessibilityValue(ChartSpeech.money(item.amount, currencyCode))
            }
            if let selectedMonth {
                SelectedMonthRule(month: selectedMonth)
            }
        }
        .chartForegroundStyleScale(
            domain: trend.series.map { labels[$0.id] ?? $0.name },
            range: trend.series.map { Theme.category($0.colorHex, scheme: colorScheme) }
        )
        .chartLegend(position: .bottom, alignment: .leading)
        .monthSelection(months: trend.totals.map(\.start), selectedMonth: $selectedMonth)
        .chartSummary(summary)
        .monthXAxis(monthCount: trend.totals.count)
        .compactYAxis(currencyCode: currencyCode)
        .frame(height: 260)
        .padding(.vertical, 8)
        .accessibilityIdentifier("reports.trendChart")
    }
}

// MARK: - Income vs expense (grouped bars + net line)

struct IncomeExpenseChart: View {
    let points: [IncomeExpensePoint]

    var currencyCode: String = Money.defaultCurrencyCode
    /// CHART2 item 3: the current, partial month (faded bars, dashed last net segment), nil when the
    /// range ends in a finished month.
    var currentMonth: Date? = nil
    /// CHART1: the touched month (start of month), nil = none.
    @Binding var selectedMonth: Date?

    static let incomeLabel = "Income"
    static let expenseLabel = "Expense"
    static let netLabel = "Net"

    /// Draw the net line's last segment dashed when the range ends in the current, partial month.
    private var dashLast: Bool { currentMonth != nil && points.last?.month == currentMonth && points.count >= 2 }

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
                .opacity(ChartHighlight.opacity(point.month, selected: selectedMonth, currentMonth: currentMonth))
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(point.month), Self.incomeLabel))
                .accessibilityValue(ChartSpeech.money(point.income, currencyCode))

                BarMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Amount", ChartValue.of(point.expense))
                )
                .foregroundStyle(by: .value("Series", Self.expenseLabel))
                .position(by: .value("Series", Self.expenseLabel))
                .cornerRadius(3)
                .opacity(ChartHighlight.opacity(point.month, selected: selectedMonth, currentMonth: currentMonth))
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(point.month), Self.expenseLabel))
                .accessibilityValue(ChartSpeech.money(point.expense, currencyCode))
            }
            // The net line: solid up to the last finished month; its last segment dashed when it
            // ends in the current, partial month (CHART2 item 3).
            ForEach(dashLast ? Array(points.dropLast()) : points) { point in
                LineMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Amount", ChartValue.of(point.net)),
                    series: .value("Series", Self.netLabel)
                )
                .foregroundStyle(by: .value("Series", Self.netLabel))
                .symbol(.circle)
                .interpolationMethod(.monotone)
                .accessibilityLabel(ChartSpeech.join(ChartSpeech.month(point.month), Self.netLabel))
                .accessibilityValue(ChartSpeech.money(point.net, currencyCode))
            }
            if dashLast {
                ForEach(Array(points.suffix(2))) { point in
                    LineMark(
                        x: .value("Month", point.month, unit: .month),
                        y: .value("Amount", ChartValue.of(point.net)),
                        series: .value("Series", "NetSoFar")
                    )
                    .foregroundStyle(Theme.info)
                    .lineStyle(ChartHighlight.soFarDash)
                    .symbol(.circle)
                    .interpolationMethod(.monotone)
                    .accessibilityHidden(true)
                }
            }
            if let selectedMonth {
                SelectedMonthRule(month: selectedMonth)
            }
        }
        .monthSelection(months: points.map(\.month), selectedMonth: $selectedMonth)
        .chartSummary(summary)
        .accessibilityIdentifier("reports.cashFlowChart")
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
    /// CHART2 item 1: each account's stable Theme.series slot (its position in the full account
    /// order), so an account keeps its colour whichever of the two charts it is drawn in.
    var colorIndex: [UUID: Int] = [:]
    /// The chart's accessibility id (the Cash & cards chart keeps `reports.balancesChart`; the
    /// Investments chart gets its own).
    var identifier: String = "reports.balancesChart"
    var currencyCode: String = Money.defaultCurrencyCode
    /// CHART2 item 3: the current, partial month (each line's last segment dashed), nil otherwise.
    var currentMonth: Date? = nil
    /// CHART1: the touched month (start of month), nil = none.
    @Binding var selectedMonth: Date?

    private var months: [Date] { AccountBalanceSeries.months(series) }

    private var summary: String {
        let count = series.count
        return "Account balances chart, \(count) \(count == 1 ? "account" : "accounts"), one line each."
    }

    private func color(_ account: AccountBalanceSeries, _ fallback: Int) -> Color {
        Theme.series(colorIndex[account.accountId] ?? fallback)
    }

    /// This account's last segment is drawn dashed when the range ends in the current, partial month.
    private func dashLast(_ account: AccountBalanceSeries) -> Bool {
        currentMonth != nil && account.points.last?.month == currentMonth && account.points.count >= 2
    }

    var body: some View {
        Chart {
            ForEach(Array(series.enumerated()), id: \.element.id) { index, account in
                ForEach(dashLast(account) ? Array(account.points.dropLast()) : account.points) { point in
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
                if dashLast(account) {
                    ForEach(Array(account.points.suffix(2))) { point in
                        LineMark(
                            x: .value("Month", point.month, unit: .month),
                            y: .value("Balance", ChartValue.of(point.balance)),
                            series: .value("Account", account.accountId.uuidString + "#soFar")
                        )
                        .foregroundStyle(color(account, index))
                        .lineStyle(ChartHighlight.soFarDash)
                        .symbol(.circle)
                        .interpolationMethod(.monotone)
                        .accessibilityHidden(true)
                    }
                }
            }
            if let selectedMonth {
                SelectedMonthRule(month: selectedMonth)
            }
        }
        .monthSelection(months: months, selectedMonth: $selectedMonth)
        .chartSummary(summary)
        .accessibilityIdentifier(identifier)
        // Our own series palette: Swift Charts' default repeats after seven, so an eighth account
        // reused a colour (Cash and Home both blue). One colour per account, stable across both charts.
        .chartForegroundStyleScale(
            domain: series.map(\.name),
            range: series.enumerated().map { color($1, $0) }
        )
        .chartLegend(position: .bottom, alignment: .leading)
        .monthXAxis(monthCount: months.count)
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
    /// CHART2 item 3: the current, partial month (the line's last segment dashed), nil otherwise.
    var currentMonth: Date? = nil
    /// CHART1: the touched month (start of month), nil = none.
    @Binding var selectedMonth: Date?

    private var dashLast: Bool { currentMonth != nil && points.last?.month == currentMonth && points.count >= 2 }

    private var summary: String {
        guard let first = points.first, let last = points.last else { return "Net worth chart, no data." }
        return "Net worth chart, from \(ChartSpeech.money(first.balance, currencyCode)) in \(ChartSpeech.month(first.month)) to \(ChartSpeech.money(last.balance, currencyCode)) in \(ChartSpeech.month(last.month))."
    }

    var body: some View {
        // The ONE y-axis rule of every balance chart (`BalanceTrend.chartDomain`, A2 NIT): near the
        // data like the Accounts page, so the same months look the same in both. The area fills from
        // the bottom of that domain, not from $0.
        let domain = BalanceTrend.chartDomain(points)
        Chart {
            ForEach(points) { point in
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
            }
            // The line: solid up to the last finished month, dashed last segment in the current,
            // partial month (CHART2 item 3).
            ForEach(dashLast ? Array(points.dropLast()) : points) { point in
                LineMark(
                    x: .value("Month", point.month, unit: .month),
                    y: .value("Net worth", ChartValue.of(point.balance)),
                    series: .value("Series", "Net worth")
                )
                .foregroundStyle(Theme.accent(accentChoice))
                .symbol(.circle)
                .interpolationMethod(.monotone)
                .accessibilityLabel(ChartSpeech.month(point.month))
                .accessibilityValue(ChartSpeech.money(point.balance, currencyCode))
            }
            if dashLast {
                ForEach(Array(points.suffix(2))) { point in
                    LineMark(
                        x: .value("Month", point.month, unit: .month),
                        y: .value("Net worth", ChartValue.of(point.balance)),
                        series: .value("Series", "Net worth so far")
                    )
                    .foregroundStyle(Theme.accent(accentChoice))
                    .lineStyle(ChartHighlight.soFarDash)
                    .symbol(.circle)
                    .interpolationMethod(.monotone)
                    .accessibilityHidden(true)
                }
            }
            if let selectedMonth {
                SelectedMonthRule(month: selectedMonth)
            }
        }
        .monthSelection(months: points.map(\.month), selectedMonth: $selectedMonth)
        .chartSummary(summary)
        .accessibilityIdentifier("reports.netWorthChart")
        .chartYScale(domain: domain)
        .monthXAxis(monthCount: points.count)
        .compactYAxis(currencyCode: currencyCode)
        .frame(height: 240)
        .padding(.vertical, 8)
    }
}
