import SwiftUI
import SwiftData
import Charts
import FinanceCore

/// Reports (spec §Reports, Monarch-style): five charts behind a segmented control, a shared
/// period picker, and drill-down from a spending category to its transactions.
/// CHART1 "Interactive reports": a touch or drag on a chart picks a slice or month; the readout
/// under the chart shows its numbers and, for spending, links to the transactions behind it. The
/// "By month" rows pick the same month (the way in for VoiceOver and Switch Control).
/// Shown inside the More tab's NavigationStack owned by RootView — do not add another one here.
/// Every number comes from `FinanceCore.Reports`; see ReportsModel.swift for the exact calls.
struct ReportsView: View {
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @Query private var valuationRecords: [ValuationRecord]
    @Query private var holdingRecords: [HoldingRecord]

    @State private var kind: ReportKind
    @State private var period: ReportPeriod
    /// CHART2 item 9: the Trend tab's range, now the same Period menu as the other tabs but limited
    /// to multi-month options. Default stays six months.
    @State private var trendPeriod: ReportPeriod = .last6Months
    @State private var rollUpToParent = true
    /// CHART2 items 5+6: leave the one dominant category (e.g. Housing ~72%) out of the chart and
    /// lists. @State only (never saved); reset when the report, period, range, grouping or person
    /// filter changes.
    @State private var leaveOutDominant = false
    /// CHART2 item 7: the "About net worth" explanation sheet.
    @State private var showsNetWorthInfo = false
    /// CHART1: the picked month (start of month) of the month charts, and the picked slice
    /// (`CategorySpend.id`) of the donut. Cleared when the report, period, range, grouping or person
    /// filter changes, so a pick never outlives the chart it was made on.
    @State private var selectedMonth: Date?
    @State private var selectedCategoryId: String?
    /// Household view, shared with the Dashboard and Transactions (only shown for a household).
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    private let calendar = Calendar.current

    /// More → Reports opens Spending by category for this month; the Accounts page's net worth chart
    /// opens Net worth for the last 12 months (the chart's range, ACC-1).
    init(kind: ReportKind = .byCategory, period: ReportPeriod = .thisMonth) {
        _kind = State(initialValue: kind)
        _period = State(initialValue: period)
    }

    /// Records mapped to FinanceCore values once per data change, not on every render (switching
    /// report, period or the roll-up toggle re-renders but reuses these).
    @State private var domainCache = RenderCache<DomainKey, DomainData>()

    struct DomainKey: Equatable {
        let transactions: Int
        let categories: Int
        let accounts: Int
        let filter: PersonFilter
    }

    struct DomainData {
        let transactions: [FinanceCore.Transaction]
        let categories: [FinanceCore.Category]
        let accounts: [Account]
    }

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private func money(_ amount: Decimal) -> String {
        Money.format(amount, currencyCode: currencyCode)
    }

    var body: some View {
        let key = DomainKey(
            transactions: DataSignature.transactions(transactions),
            categories: DataSignature.categories(categories),
            accounts: DataSignature.accounts(accounts),
            filter: activeFilter
        )
        let domain = domainCache.value(for: key) {
            // The person filter applies once, here: every report sees only the accounts in view.
            let ids = accounts.ids(for: activeFilter)
            return DomainData(
                transactions: transactions.inView(ids).toDomain(),
                categories: categories.toDomain(),
                accounts: (ids.map { ids in accounts.filter { ids.contains($0.id) } } ?? accounts).toDomain()
            )
        }
        let txns = domain.transactions
        let cats = domain.categories
        let accts = domain.accounts

        List {
            // REVIEW1 / YEAR1 / HOUSE1: the summaries, one tap from the top (not a sixth segment: five
            // already fill the control at iPhone widths).
            Section {
                let lastMonth = MonthReview.lastFinishedMonth(now: Date(), calendar: calendar)
                // A month with no income or spending has nothing to review, so hide the row (an
                // empty store would otherwise offer "November in review" over no data). Year at a
                // glance stays: it is the year's overview and holds the tax-time export.
                if MonthReview.hasActivity(in: lastMonth, transactions: txns, calendar: calendar) {
                    NavigationLink {
                        MonthReviewView()
                    } label: {
                        Label("\(lastMonth.formatted(.dateTime.month(.wide))) in review",
                              systemImage: "calendar")
                    }
                    .accessibilityIdentifier("reports.monthReview")
                }
                NavigationLink {
                    YearView()
                } label: {
                    Label("Year at a glance", systemImage: "tablecells")
                }
                .accessibilityIdentifier("reports.year")
                // HOUSE1: only once the partner has a name (a single user never sees it).
                if let partner = Household.partnerNameIfSet(settingsRows.first?.partnerName) {
                    NavigationLink {
                        HouseholdView()
                    } label: {
                        Label("Me & \(partner)", systemImage: "person.2")
                    }
                    .accessibilityIdentifier("reports.household")
                }
            }

            Section {
                Picker("Report", selection: $kind) {
                    ForEach(ReportKind.allCases) { kind in
                        Text(kind.shortTitle).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section {
                // CHART2 item 9: every tab uses the same Period menu row. Trend only offers the
                // multi-month ranges (a single month is not a trend).
                if kind == .overTime {
                    Picker("Period", selection: $trendPeriod) {
                        ForEach(ReportPeriod.multiMonth) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    Picker("Period", selection: $period) {
                        ForEach(ReportPeriod.allCases) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .pickerStyle(.menu)
                }
            } header: {
                Text(kind.title)
            }

            switch kind {
            case .byCategory:
                categorySections(txns: txns, cats: cats)
            case .overTime:
                overTimeSections(txns: txns, cats: cats)
            case .incomeVsExpense:
                incomeExpenseSections(txns: txns)
            case .accountBalances:
                accountBalanceSections(txns: txns, accts: accts)
            case .netWorth:
                netWorthSections(txns: txns, accts: accts)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Reports")
        .onChange(of: kind) {
            resetChartState()
            // Net worth is a trend; on a single month it has no chart to show. Default it to a
            // twelve-month range when the tab opens so the trend is there (the user can still pick
            // any period, and an already-chosen multi-month range is kept).
            if kind == .netWorth, period == .thisMonth { period = .last12Months }
        }
        .onChange(of: period) { resetChartState() }
        .onChange(of: trendPeriod) { resetChartState() }
        .onChange(of: rollUpToParent) { resetChartState() }
        .onChange(of: activeFilter) { resetChartState() }
        .toolbar {
            if accounts.isHousehold {
                ToolbarItem(placement: .primaryAction) {
                    PersonFilterMenu(filter: $personFilter, partnerName: settingsRows.first?.partnerName)
                }
            }
        }
        .sheet(isPresented: $showsNetWorthInfo) {
            NetWorthInfoSheet(lines: netWorthAboutLines(accts))
        }
    }

    // MARK: - Spending by category

    @ViewBuilder
    private func categorySections(txns: [FinanceCore.Transaction], cats: [FinanceCore.Category]) -> some View {
        let interval = period.interval(calendar: calendar)
        let allRows = Reports.spendingByCategory(
            transactions: txns, categories: cats, in: interval, rollUpToParent: rollUpToParent
        )
        // CHART2 items 5+6: when one category (as grouped) is at least half the spending, offer to
        // leave it out so the rest of the donut is readable.
        let dominant = Reports.dominantCategory(allRows)
        let excluding = leaveOutDominant && dominant != nil
        let rows = excluding ? Reports.rows(allRows, excludingId: dominant!.id) : allRows
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if allRows.isEmpty {
            emptySection("No Spending", systemImage: "chart.pie",
                         message: "No expenses in \(period.title.lowercased()).")
        } else {
            Section {
                if let dominant {
                    Toggle("Leave out \(dominant.name)", isOn: $leaveOutDominant)
                        .accessibilityIdentifier("reports.leaveOutDominant")
                }
                CategoryDonutChart(rows: rows, totalText: money(rows.displayTotal),
                                   totalTitle: excluding ? "Total spent, without \(dominant!.name)" : "Total spent",
                                   currencyCode: currencyCode, selectedId: $selectedCategoryId)
                if let selected = rows.first(where: { $0.id == selectedCategoryId }) {
                    ChartSelectionHeader(title: selected.name) { clearSelection() }
                    NavigationLink {
                        ReportCategoryTransactionsView(
                            title: selected.name,
                            filter: ReportCategoryFilter(spend: selected, rolledUp: rollUpToParent, categories: cats),
                            interval: interval,
                            currencyCode: currencyCode
                        )
                    } label: {
                        Text("See transactions")
                    }
                    .accessibilityIdentifier("reports.selectionTransactions")
                } else {
                    selectionHint("Tap the chart to see a category.")
                }
            }

            whatChangedSection(txns: txns, cats: cats)

            Section {
                Toggle("Group into parent categories", isOn: $rollUpToParent)
                ForEach(rows) { row in
                    NavigationLink {
                        ReportCategoryTransactionsView(
                            title: row.name,
                            filter: ReportCategoryFilter(spend: row, rolledUp: rollUpToParent, categories: cats),
                            interval: interval,
                            currencyCode: currencyCode
                        )
                    } label: {
                        categoryRow(row, symbolName: row.categoryId.flatMap { categoryById[$0]?.symbolName })
                    }
                }
            } header: {
                Text("Top categories")
            }
        }
    }

    /// INSIGHT1: "What changed this month" under this month's donut (the lines are always
    /// month-to-date, so only with the This month period). Nothing to say → no section.
    @ViewBuilder
    private func whatChangedSection(txns: [FinanceCore.Transaction], cats: [FinanceCore.Category]) -> some View {
        if period == .thisMonth {
            let insights = Insights.whatChanged(transactions: txns, categories: cats, asOf: Date(), calendar: calendar,
                                                currencyCode: currencyCode)
            if !insights.isEmpty {
                Section {
                    InsightRows(insights: insights, currencyCode: currencyCode)
                } header: {
                    Text("What changed")
                        .accessibilityIdentifier("reports.whatChanged")
                } footer: {
                    Text(InsightRows.footer)
                }
            }
        }
    }

    private func categoryRow(_ row: CategorySpend, symbolName: String?) -> some View {
        HStack(spacing: 12) {
            CategoryIcon(symbolName: symbolName ?? "questionmark", colorHex: row.colorHex, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .lineLimit(2)
                Text(row.fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(money(row.amount))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.name), \(money(row.amount)), \(AmountSpeech.percent(row.fraction)) percent of spending")
    }

    // MARK: - Spending over time

    @ViewBuilder
    private func overTimeSections(txns: [FinanceCore.Transaction], cats: [FinanceCore.Category]) -> some View {
        let interval = trendPeriod.interval(calendar: calendar)
        // CHART2 items 5+6: dominance over the whole range (rolled up to parents, as the bars are).
        let rankedAll = Reports.spendingByCategory(transactions: txns, categories: cats, in: interval, rollUpToParent: true)
        let dominant = Reports.dominantCategory(rankedAll)
        let excluding = leaveOutDominant && dominant != nil
        let effectiveTxns = excluding
            ? Reports.transactions(txns, excludingRolledUpCategory: dominant!.categoryId, categories: cats)
            : txns
        // CHART2 item 4: trim the leading months with no spending so the range starts where the data does.
        let trend = Reports.spendingOverTimeByCategory(
            transactions: effectiveTxns, categories: cats, in: interval, bucket: .month, calendar: calendar
        ).trimmingLeadingEmptyPeriods()
        let points = trend.totals
        let months = points.map(\.start)
        let currentMonth = currentMonthMarker(months)

        if rankedAll.isEmpty {
            emptySection("No Spending", systemImage: "chart.bar",
                         message: "No expenses in \(trendPeriod.title.lowercased()).")
        } else {
            Section {
                if let dominant {
                    Toggle("Leave out \(dominant.name)", isOn: $leaveOutDominant)
                        .accessibilityIdentifier("reports.leaveOutDominant")
                }
                CategoryTrendChart(trend: trend, currencyCode: currencyCode, currentMonth: currentMonth,
                                   selectedMonth: $selectedMonth)
                soFarCaption(months)
                if let selected = points.first(where: { $0.start == selectedMonth }) {
                    ChartSelectionHeader(title: "\(monthTitle(selected.start))\(soFarSuffix(selected.start)) · \(money(selected.amount))") {
                        clearSelection()
                    }
                } else {
                    selectionHint(ChartHighlight.hint)
                }
            }
            if let selected = points.first(where: { $0.start == selectedMonth }) {
                monthCategoriesSection(month: DateInterval(start: selected.start, end: selected.end),
                                       txns: effectiveTxns, cats: cats)
            }
            Section("By month") {
                ForEach(points.reversed()) { point in
                    monthButton(point.start) {
                        HStack {
                            Text(monthTitle(point.start))
                            Spacer()
                            Text(money(point.amount))
                                .monospacedDigit()
                                .foregroundStyle(point.amount == 0 ? Color.secondary : Color.primary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Income vs expense

    @ViewBuilder
    private func incomeExpenseSections(txns: [FinanceCore.Transaction]) -> some View {
        let allPoints = Reports.incomeVsExpense(
            transactions: txns, in: period.interval(calendar: calendar), calendar: calendar
        )
        // CHART2 item 4: start the range at the first month with any income or spending.
        let points = ChartRange.trimmingLeadingEmpty(allPoints) { $0.income == 0 && $0.expense == 0 }
        let months = points.map(\.month)
        let currentMonth = currentMonthMarker(months)

        if points.allSatisfy({ $0.income == 0 && $0.expense == 0 }) {
            emptySection("No Income or Spending", systemImage: "chart.bar.xaxis",
                         message: "Nothing recorded in \(period.title.lowercased()).")
        } else {
            Section {
                IncomeExpenseChart(points: points, currencyCode: currencyCode, currentMonth: currentMonth,
                                   selectedMonth: $selectedMonth)
                soFarCaption(months)
                if let selected = points.first(where: { $0.month == selectedMonth }) {
                    ChartSelectionHeader(title: "\(monthTitle(selected.month))\(soFarSuffix(selected.month))") { clearSelection() }
                    incomeExpenseMetrics(selected)
                        .accessibilityIdentifier("reports.selectionValue")
                } else {
                    selectionHint(ChartHighlight.hint)
                }
            }
            Section("By month") {
                ForEach(points.reversed()) { point in
                    monthButton(point.month) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(monthTitle(point.month))
                                .font(.subheadline.weight(.semibold))
                            incomeExpenseMetrics(point)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    // MARK: - Account balances

    @ViewBuilder
    private func accountBalanceSections(txns: [FinanceCore.Transaction], accts: [Account]) -> some View {
        let active = accts.filter { !$0.isArchived }
        let now = Date()
        let series = Reports.accountBalancesOverTime(
            accounts: active, transactions: txns, valuations: valuationRecords.toDomain(),
            in: period.interval(now: now, calendar: calendar), now: now, calendar: calendar
        )

        if series.isEmpty {
            emptySection("No Accounts", systemImage: "building.columns",
                         message: "Add an account to see its balance over time.")
        } else if AccountBalanceSeries.months(series).count <= 1 {
            // A single-month period is one column of dots on a wide axis — nothing to read. Show a
            // per-account list instead: a coloured dot (matching the chart's palette), the name and
            // the end balance.
            Section {
                ForEach(Array(series.enumerated()), id: \.element.id) { index, account in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Theme.series(index))
                            .frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                        Text(account.name)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let last = account.points.last {
                            Text(money(last.balance))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .layoutPriority(1)
                                .foregroundStyle(last.balance < 0 ? Theme.negative : Color.primary)
                                .accessibilityLabel(AmountSpeech.signed(last.balance, currencyCode: currencyCode))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Balances")
            } footer: {
                let rules = ruleFooters(active)
                if !rules.isEmpty { Text(rules.joined(separator: " ")) }
            }
        } else {
            // CHART2 item 4: trim the leading all-empty months, then (item 1) split into two charts,
            // each with its own y-scale, so a ~$492K home and a ~-$308K mortgage no longer flatten
            // checking and cash to a line at $0.
            let trimmed = ChartRange.trimmingLeadingEmptyMonths(series)
            let sections = Reports.accountChartSections(trimmed, accounts: active)
            let currentMonth = currentMonthMarker(AccountBalanceSeries.months(trimmed), now: now)
            ForEach(sections) { section in
                Section {
                    AccountBalancesChart(series: section.series, colorIndex: section.colorIndex,
                                         identifier: section.group == .cashAndCards
                                             ? "reports.balancesChart" : "reports.balancesChart.\(section.group.rawValue)",
                                         currencyCode: currencyCode, currentMonth: currentMonth,
                                         selectedMonth: $selectedMonth)
                    if let month = selectedMonth, AccountBalanceSeries.months(section.series).contains(month) {
                        ChartSelectionHeader(title: balanceMonthTitle(month, section.series.flatMap(\.points))) {
                            clearSelection()
                        }
                        ForEach(section.series) { account in
                            if let point = account.points.first(where: { $0.month == month }) {
                                HStack {
                                    Text(account.name)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(money(point.balance))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .layoutPriority(1)
                                        .foregroundStyle(point.balance < 0 ? Theme.negative : Color.primary)
                                        .accessibilityLabel(AmountSpeech.signed(point.balance, currencyCode: currencyCode))
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("reports.selectionValue")
                            }
                        }
                    } else {
                        selectionHint(ChartHighlight.hint)
                    }
                } header: {
                    Text(section.group.title)
                }
            }
            Section {
                ForEach(series) { account in
                    HStack {
                        Text(account.name)
                            .lineLimit(1)
                        Spacer()
                        if let last = account.points.last {
                            Text(money(last.balance))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .layoutPriority(1)
                                .foregroundStyle(last.balance < 0 ? Theme.negative : Color.primary)
                                .accessibilityLabel(AmountSpeech.signed(last.balance, currencyCode: currencyCode))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("End of period")
            } footer: {
                let rules = ruleFooters(active)
                if !rules.isEmpty { Text(rules.joined(separator: " ")) }
            }
        }
    }

    static let archivedFooter = "Archived accounts count until their last transaction, value or balance update."

    static let valuesFooter = "Investment accounts use the values you entered; between two values only logged transfers and spending change them."

    /// §7.6 (A2): shown when an account in the report has a balance update.
    static let balancesFooter = "Balances you entered are used; between them, logged transactions change the balance."

    /// The footer lines for these accounts: the values rule when there are investments, the balance
    /// updates rule when a non-investment account has a balance update.
    private func ruleFooters(_ accts: [Account]) -> [String] {
        var lines: [String] = []
        if accts.contains(where: { $0.isValueTracked && !$0.isArchived }) { lines.append(Self.valuesFooter) }
        let updated = Set(valuationRecords.filter { Valuation.family(ofSource: $0.sourceRaw) == .balance }.map(\.accountId))
        if accts.contains(where: { !$0.isValueTracked && updated.contains($0.id) }) { lines.append(Self.balancesFooter) }
        return lines
    }

    // MARK: - Net worth

    @ViewBuilder
    private func netWorthSections(txns: [FinanceCore.Transaction], accts: [Account]) -> some View {
        let now = Date()
        let allPoints = Reports.netWorthOverTime(
            accounts: accts, transactions: txns, valuations: valuationRecords.toDomain(),
            in: period.interval(now: now, calendar: calendar), now: now, calendar: calendar
        )
        // CHART2 item 4: start the chart at the first month with any value.
        let points = ChartRange.trimmingLeadingEmpty(allPoints) { $0.balance == 0 && !$0.isNow }
        let currentMonth = currentMonthMarker(points.map(\.month), now: now)

        if accts.allSatisfy(\.isArchived) || points.isEmpty {
            emptySection("No Accounts", systemImage: "chart.line.uptrend.xyaxis",
                         message: "Add an account to track your net worth.")
        } else {
            Section {
                // CHART2 item 7: one short line is always visible; the dense explanation moves behind
                // an info button.
                HStack(alignment: .top) {
                    if let latest = points.last {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Net worth")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(money(latest.balance))
                                .font(.title2.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .foregroundStyle(latest.balance < 0 ? Theme.negative : Color.primary)
                                .accessibilityLabel(AmountSpeech.signed(latest.balance, currencyCode: currencyCode))
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Spacer(minLength: 8)
                    Button {
                        showsNetWorthInfo = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("About net worth")
                    .accessibilityIdentifier("reports.netWorthInfo")
                }
                Text("Assets minus debts at the end of each month.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("reports.netWorthSummary")
                // One point (this month only) is no trend: the list below has it.
                if points.count >= 2 {
                    NetWorthChart(points: points, currencyCode: currencyCode, currentMonth: currentMonth,
                                  selectedMonth: $selectedMonth)
                    if let index = points.firstIndex(where: { $0.month == selectedMonth }) {
                        let point = points[index]
                        ChartSelectionHeader(title: "\(point.isNow ? "Now" : monthTitle(point.month)) · \(money(point.balance))") {
                            clearSelection()
                        }
                        if index > 0, let change = BalanceTrend(points: [points[index - 1], point]) {
                            Text(change.text(money: money, calendar: calendar))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("reports.selectionValue")
                        }
                    } else {
                        selectionHint(ChartHighlight.hint)
                    }
                }
            }
            Section {
                ForEach(points.reversed()) { point in
                    // With one point there is no chart to pick on: a plain row.
                    monthButton(point.month, enabled: points.count >= 2) {
                        HStack {
                            Text(point.isNow ? "Now" : monthTitle(point.month))
                            Spacer()
                            Text(money(point.balance))
                                .monospacedDigit()
                                .accessibilityLabel(AmountSpeech.signed(point.balance, currencyCode: currencyCode))
                        }
                    }
                }
            } header: {
                Text("By month")
            }
            investmentsSections(txns: txns, accts: accts, now: now)
        }
    }

    /// CHART2 item 7: the full net worth explanation, shown from the info button. The dense text that
    /// used to sit under the chart (how each account counts, the archived-accounts rule, the values /
    /// balance-updates rules) lives here instead.
    private func netWorthAboutLines(_ accts: [Account]) -> [String] {
        ["Assets minus debts at the end of each month.", NetWorthNotice.text, Self.archivedFooter]
            + ruleFooters(accts)
    }

    // MARK: - Investments over time (portfolio P3)

    /// "Investments over time": total investment value by month — `Reports.investmentsOverTime`,
    /// i.e. the net worth derivation over the investment accounts (one derivation, ACC-GR-18) — and
    /// the allocation of their latest positions. Only with an investment account in view.
    @ViewBuilder
    private func investmentsSections(txns: [FinanceCore.Transaction], accts: [Account], now: Date) -> some View {
        let valuations = valuationRecords.toDomain()
        let points = Reports.investmentsOverTime(accounts: accts, transactions: txns, valuations: valuations,
                                                 in: period.interval(now: now, calendar: calendar), now: now,
                                                 calendar: calendar)
        if accts.contains(where: { $0.isValueTracked && !$0.isArchived }), let latest = points.last {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Investments")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(money(latest.balance))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .accessibilityLabel(AmountSpeech.signed(latest.balance, currencyCode: currencyCode))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reports.investmentsTotal")
                if points.count >= 2 {
                    BalanceTrendChart(points: points, title: "Investments", currencyCode: currencyCode)
                        .accessibilityIdentifier("reports.investmentsChart")
                }
                TrendCaption(points: points, subject: "Your investments chart", currencyCode: currencyCode,
                             identifier: "reports.investmentsChange")
                ForEach(points.reversed()) { point in
                    HStack {
                        Text(point.isNow ? "Now" : point.month.formatted(.dateTime.month(.wide).year()))
                        Spacer()
                        Text(money(point.balance))
                            .monospacedDigit()
                            .accessibilityLabel(AmountSpeech.signed(point.balance, currencyCode: currencyCode))
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("reports.investmentsMonth")
                }
            } header: {
                Text("Investments over time")
            } footer: {
                Text(Self.valuesFooter)
            }
            let performance = InvestmentPerformanceSnapshot(accounts: accts, valuations: valuations,
                                                            holdings: holdingRecords.filter { !$0.isGone }.toDomain(),
                                                            calendar: calendar)
            if !performance.allocation.isEmpty {
                Section {
                    GainSummaryRow(summary: performance.summary, currencyCode: currencyCode,
                                   source: performance.datesText, identifier: "reports.investmentsGain")
                    if performance.allocation.total > 0 {
                        AllocationChart(allocation: performance.allocation, currencyCode: currencyCode)
                            .accessibilityIdentifier("reports.allocationChart")
                    }
                    AllocationRows(allocation: performance.allocation, currencyCode: currencyCode,
                                   identifier: "reports.allocationRow")
                } header: {
                    Text("Allocation and gain")
                } footer: {
                    Text(([performance.coverageNote].compactMap { $0 } + [AllocationRows.footer]).joined(separator: " "))
                }
            }
        }
    }

    // MARK: - Shared pieces

    /// `spoken` overrides what VoiceOver reads for the value (e.g. "negative $12.00" for a net).
    private func metric(_ title: String, _ value: String, color: Color, spoken: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(spoken ?? value)")
    }

    // MARK: - CHART1 selection pieces

    private func clearSelection() {
        selectedMonth = nil
        selectedCategoryId = nil
    }

    /// Report / period / range / grouping / filter changed: clear the pick AND the "leave out"
    /// toggle (CHART2 items 5+6: the toggle never outlives the view it was made for).
    private func resetChartState() {
        clearSelection()
        leaveOutDominant = false
    }

    /// CHART2 item 3: the last month of a trailing range when it is the current, still-running
    /// month (drawn "so far"), else nil.
    private func currentMonthMarker(_ months: [Date], now: Date = Date()) -> Date? {
        months.last.flatMap { ChartRange.isCurrentMonth($0, now: now, calendar: calendar) ? $0 : nil }
    }

    /// " (so far)" when `month` is the current, partial month — appended to a pick readout.
    private func soFarSuffix(_ month: Date, now: Date = Date()) -> String {
        ChartRange.isCurrentMonth(month, now: now, calendar: calendar) ? " (so far)" : ""
    }

    /// CHART2 item 3: a caption under a bar chart whose last bar is the current month ("Dec so far").
    @ViewBuilder
    private func soFarCaption(_ months: [Date], now: Date = Date()) -> some View {
        if let month = months.last, ChartRange.isCurrentMonth(month, now: now, calendar: calendar) {
            Text("\(month.formatted(.dateTime.month(.abbreviated))) so far")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("reports.soFarCaption")
        }
    }

    private func monthTitle(_ month: Date) -> String {
        month.formatted(.dateTime.month(.wide).year())
    }

    /// "October 2026" for a month end, "Now" when every account's point in that month is the now point.
    private func balanceMonthTitle(_ month: Date, _ points: [BalancePoint]) -> String {
        let inMonth = points.filter { $0.month == month }
        return !inMonth.isEmpty && inMonth.allSatisfy(\.isNow) ? "Now" : monthTitle(month)
    }

    /// The one-line hint under a chart while nothing is picked.
    private func selectionHint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true) // VoiceOver picks a month from the rows below instead
    }

    /// A "By month" row that picks its month (tap again on the picked one to clear it). Not
    /// `enabled`: the plain row, as before CHART1.
    @ViewBuilder
    private func monthButton<RowLabel: View>(_ month: Date, enabled: Bool = true,
                                             @ViewBuilder label: () -> RowLabel) -> some View {
        if enabled {
            pickRow(month, label: label())
        } else {
            label()
                .accessibilityElement(children: .combine)
        }
    }

    private func pickRow<RowLabel: View>(_ month: Date, label: RowLabel) -> some View {
        let isSelected = selectedMonth == month
        return Button {
            selectedMonth = isSelected ? nil : month
        } label: {
            label
                .contentShape(Rectangle())
                // Merge the row's texts into one element so it reads (and is queryable) as a single
                // button for VoiceOver, instead of its inner Text labels showing as separate elements.
                .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? Color.secondary.opacity(0.15) : nil)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? "Clears the selection" : "Shows this month above")
        .accessibilityIdentifier("reports.month")
    }

    /// Income, Spending and Net of one month, as in the "By month" rows.
    private func incomeExpenseMetrics(_ point: IncomeExpensePoint) -> some View {
        HStack {
            metric("Income", money(point.income), color: Theme.positive)
            Spacer()
            metric("Spending", money(point.expense), color: .primary)
            Spacer()
            metric("Net", money(point.net), color: point.net < 0 ? Theme.negative : Theme.positive,
                   spoken: AmountSpeech.signed(point.net, currencyCode: currencyCode))
        }
        .accessibilityElement(children: .combine)
    }

    /// The picked month's spending by category (grouped into parents), each row opening its
    /// transactions in that month — the same rows and drill-down as Spending by category.
    @ViewBuilder
    private func monthCategoriesSection(month: DateInterval, txns: [FinanceCore.Transaction],
                                        cats: [FinanceCore.Category]) -> some View {
        let rows = Reports.spendingByCategory(transactions: txns, categories: cats, in: month, rollUpToParent: true)
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A month with no spending (early in this month, say) has no section at all.
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    NavigationLink {
                        ReportCategoryTransactionsView(
                            title: row.name,
                            filter: ReportCategoryFilter(spend: row, rolledUp: true, categories: cats),
                            interval: month,
                            currencyCode: currencyCode
                        )
                    } label: {
                        categoryRow(row, symbolName: row.categoryId.flatMap { categoryById[$0]?.symbolName })
                    }
                    .accessibilityIdentifier("reports.selectionCategory")
                }
            } header: {
                Text("\(monthTitle(month.start)) by category")
            }
        }
    }

    private func emptySection(_ title: String, systemImage: String, message: String) -> some View {
        Section {
            ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
                .padding(.vertical, 24)
        }
    }
}

/// CHART2 item 7: the "About net worth" explanation, reached from the info button next to the
/// headline. Keeps the dense text (how each account counts, the archived-accounts rule, the values /
/// balance-updates rules) off the main screen until the user asks for it.
private struct NetWorthInfoSheet: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .navigationTitle("About net worth")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The net worth past-totals notice text (ACC-8a, N4): A1 changed past month-end totals once
/// (an account counts from its start, an archived one until its last activity). The one-time caption
/// was replaced by the always-visible summary line plus the About sheet (CHART2 item 7); the flag is
/// still device-only (not in backups), pinned (GR-9, `PinnedLocationsTests`), and — where anything
/// still writes it — written only if absent, so a value this build can't read is never rewritten.
enum NetWorthNotice {
    static let seenKey = "netWorthPastTotalsNoticeSeen"
    static let text = "Each account counts from the month it started, and an archived account counts up to its last activity."

    static func wasSeen(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: seenKey) != nil }

    /// Records that the caption was shown; true (show it for this visit).
    @discardableResult
    static func markSeen(_ defaults: UserDefaults = .standard) -> Bool {
        if !wasSeen(defaults) { defaults.set(true, forKey: seenKey) }
        return true
    }
}

#Preview {
    NavigationStack { ReportsView() }
        .modelContainer(PersistenceController.preview)
}
