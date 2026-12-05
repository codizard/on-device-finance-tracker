import SwiftUI
import SwiftData
import Charts
import FinanceCore

/// Reports (spec §Reports, Monarch-style): five charts behind a segmented control, a shared
/// period picker, and drill-down from a spending category to its transactions.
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
    @State private var trendRange: TrendRange = .sixMonths
    @State private var rollUpToParent = true
    /// Whether this visit shows the one-time net worth caption (ACC-8a); nil until Net worth shows.
    @State private var showsNetWorthNotice: Bool?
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
                NavigationLink {
                    MonthReviewView()
                } label: {
                    Label("\(MonthReview.lastFinishedMonth(now: Date(), calendar: calendar).formatted(.dateTime.month(.wide))) in review",
                          systemImage: "calendar")
                }
                .accessibilityIdentifier("reports.monthReview")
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
                if kind.usesPeriodPicker {
                    Picker("Period", selection: $period) {
                        ForEach(ReportPeriod.allCases) { period in
                            Text(period.title).tag(period)
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    Picker("Range", selection: $trendRange) {
                        ForEach(TrendRange.allCases) { range in
                            Text(range.title).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text(kind.title)
            }

            switch kind {
            case .byCategory:
                categorySections(txns: txns, cats: cats)
            case .overTime:
                overTimeSections(txns: txns)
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
        .toolbar {
            if accounts.isHousehold {
                ToolbarItem(placement: .primaryAction) {
                    PersonFilterMenu(filter: $personFilter, partnerName: settingsRows.first?.partnerName)
                }
            }
        }
    }

    // MARK: - Spending by category

    @ViewBuilder
    private func categorySections(txns: [FinanceCore.Transaction], cats: [FinanceCore.Category]) -> some View {
        let interval = period.interval(calendar: calendar)
        let rows = Reports.spendingByCategory(
            transactions: txns, categories: cats, in: interval, rollUpToParent: rollUpToParent
        )
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if rows.isEmpty {
            emptySection("No Spending", systemImage: "chart.pie",
                         message: "No expenses in \(period.title.lowercased()).")
        } else {
            Section {
                CategoryDonutChart(rows: rows, totalText: money(rows.displayTotal), currencyCode: currencyCode)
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
    private func overTimeSections(txns: [FinanceCore.Transaction]) -> some View {
        let points = Reports.spendingOverTime(
            transactions: txns, in: trendRange.interval(calendar: calendar), bucket: .month, calendar: calendar
        )

        if points.allSatisfy({ $0.amount == 0 }) {
            emptySection("No Spending", systemImage: "chart.bar",
                         message: "No expenses in the last \(trendRange.title).")
        } else {
            Section {
                MonthlySpendingChart(points: points, currencyCode: currencyCode)
            }
            Section("By month") {
                ForEach(points.reversed()) { point in
                    HStack {
                        Text(point.start.formatted(.dateTime.month(.wide).year()))
                        Spacer()
                        Text(money(point.amount))
                            .monospacedDigit()
                            .foregroundStyle(point.amount == 0 ? Color.secondary : Color.primary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Income vs expense

    @ViewBuilder
    private func incomeExpenseSections(txns: [FinanceCore.Transaction]) -> some View {
        let points = Reports.incomeVsExpense(
            transactions: txns, in: period.interval(calendar: calendar), calendar: calendar
        )

        if points.allSatisfy({ $0.income == 0 && $0.expense == 0 }) {
            emptySection("No Income or Spending", systemImage: "chart.bar.xaxis",
                         message: "Nothing recorded in \(period.title.lowercased()).")
        } else {
            Section {
                IncomeExpenseChart(points: points, currencyCode: currencyCode)
            }
            Section("By month") {
                ForEach(points.reversed()) { point in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(point.month.formatted(.dateTime.month(.wide).year()))
                            .font(.subheadline.weight(.semibold))
                        HStack {
                            metric("Income", money(point.income), color: Theme.positive)
                            Spacer()
                            metric("Spending", money(point.expense), color: .primary)
                            Spacer()
                            metric("Net", money(point.net), color: point.net < 0 ? Theme.negative : Theme.positive,
                                   spoken: AmountSpeech.signed(point.net, currencyCode: currencyCode))
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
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
        } else {
            Section {
                AccountBalancesChart(series: series, currencyCode: currencyCode)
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
        let points = Reports.netWorthOverTime(
            accounts: accts, transactions: txns, valuations: valuationRecords.toDomain(),
            in: period.interval(now: now, calendar: calendar), now: now, calendar: calendar
        )

        if accts.allSatisfy(\.isArchived) || points.isEmpty {
            emptySection("No Accounts", systemImage: "chart.line.uptrend.xyaxis",
                         message: "Add an account to track your net worth.")
        } else {
            Section {
                if showsNetWorthNotice ?? !NetWorthNotice.wasSeen() {
                    Text(NetWorthNotice.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("reports.netWorthNotice")
                        .onAppear {
                            // Seen once: shown for the rest of this visit, not on the next one.
                            if showsNetWorthNotice == nil { showsNetWorthNotice = NetWorthNotice.markSeen() }
                        }
                }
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
                // One point (this month only) is no trend: the list below has it.
                if points.count >= 2 {
                    NetWorthChart(points: points, currencyCode: currencyCode)
                }
            }
            Section {
                ForEach(points.reversed()) { point in
                    HStack {
                        Text(point.isNow ? "Now" : point.month.formatted(.dateTime.month(.wide).year()))
                        Spacer()
                        Text(money(point.balance))
                            .monospacedDigit()
                            .accessibilityLabel(AmountSpeech.signed(point.balance, currencyCode: currencyCode))
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("By month")
            } footer: {
                // N4: archived accounts are in past months; the values rule when there are investments.
                Text(([Self.archivedFooter] + ruleFooters(accts)).joined(separator: " "))
            }
            investmentsSections(txns: txns, accts: accts, now: now)
        }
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

    private func emptySection(_ title: String, systemImage: String, message: String) -> some View {
        Section {
            ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
                .padding(.vertical, 24)
        }
    }
}

/// The one-time caption of Reports → Net worth (ACC-8a, N4): A1 changed past month-end totals once
/// (an account counts from its start, an archived one until its last activity). Shown until the
/// user has seen it once. The flag is device-only (not in backups), pinned (GR-9,
/// `PinnedLocationsTests`), written only when the caption is shown and only if absent — a value
/// this build can't read is never rewritten.
enum NetWorthNotice {
    static let seenKey = "netWorthPastTotalsNoticeSeen"
    static let text = "Past months now count each account only from its start, and archived accounts until their last activity."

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
