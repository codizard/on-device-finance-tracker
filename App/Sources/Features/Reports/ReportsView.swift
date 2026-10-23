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

    @State private var kind: ReportKind = .byCategory
    @State private var period: ReportPeriod = .thisMonth
    @State private var trendRange: TrendRange = .sixMonths
    @State private var rollUpToParent = true
    /// Household view, shared with the Dashboard and Transactions (only shown for a household).
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    private let calendar = Calendar.current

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
        let series = Reports.accountBalancesOverTime(
            accounts: active, transactions: txns, valuations: valuationRecords.toDomain(),
            in: period.interval(calendar: calendar), calendar: calendar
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
                if active.contains(where: \.isValueTracked) { Text(Self.valuesFooter) }
            }
        }
    }

    static let valuesFooter = "Investment accounts use the values you entered; between two values only logged transfers and spending change them."

    // MARK: - Net worth

    @ViewBuilder
    private func netWorthSections(txns: [FinanceCore.Transaction], accts: [Account]) -> some View {
        let points = Reports.netWorthOverTime(
            accounts: accts, transactions: txns, valuations: valuationRecords.toDomain(),
            in: period.interval(calendar: calendar), calendar: calendar
        )

        if accts.allSatisfy(\.isArchived) || points.isEmpty {
            emptySection("No Accounts", systemImage: "chart.line.uptrend.xyaxis",
                         message: "Add an account to track your net worth.")
        } else {
            Section {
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
                NetWorthChart(points: points, currencyCode: currencyCode)
            }
            Section {
                ForEach(points.reversed()) { point in
                    HStack {
                        Text(point.month.formatted(.dateTime.month(.wide).year()))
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
                if accts.contains(where: { $0.isValueTracked && !$0.isArchived }) { Text(Self.valuesFooter) }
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

#Preview {
    NavigationStack { ReportsView() }
        .modelContainer(PersistenceController.preview)
}
