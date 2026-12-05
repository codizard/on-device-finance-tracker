import SwiftUI
import SwiftData
import FinanceCore

/// HOUSE1 "Me & partner": each person's income, spending and saved by the owner of the account
/// (Belongs to), joint accounts as their own column, money moved between you, top categories side by
/// side, what joint accounts paid for, and who paid for shared things — every number from FinanceCore
/// `HouseholdReport`. Read-only: the "Split joint 50/50" switch is a view, never stored. Shows both
/// people whatever the person filter (the view is about the two of you; every figure names its
/// person). Pushed from Reports and the Dashboard card (inside their NavigationStack — none here).
@MainActor
struct HouseholdView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var range: HouseholdRange = .month
    @State private var month: Date?
    /// Display only: never stored (HOUSE1).
    @State private var splitJoint: Bool
    @State private var cache = RenderCache<HouseholdData.Key, HouseholdReport>()

    private let calendar = DashboardSnapshot.calendar

    init(splitJoint: Bool = false) {
        _splitJoint = State(initialValue: splitJoint)
    }

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ amount: Decimal) -> String { Money.format(amount, currencyCode: currencyCode) }
    private var partnerName: String { Household.partnerDisplayName(settingsRows.first?.partnerName) }

    private func name(_ owner: AccountOwner) -> String {
        Household.label(for: owner, partnerName: settingsRows.first?.partnerName)
    }

    var body: some View {
        let now = Date()
        let months = HouseholdPeriod.months(dates: transactions.map(\.date), now: now, calendar: calendar)
        let chosenMonth = month.flatMap { m in months.contains(m) ? m : nil } ?? months.first ?? now
        let period = range.period(month: chosenMonth)
        let report = cache.value(for: HouseholdData.key(transactions: transactions, accounts: accounts,
                                                        categories: categories, period: period, now: now,
                                                        calendar: calendar)) {
            HouseholdData.report(accounts: accounts, transactions: transactions, categories: categories,
                                 period: period, now: now, calendar: calendar)
        }

        List {
            Section {
                Picker("Period", selection: $range) {
                    ForEach(HouseholdRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("household.range")
                if range == .month {
                    Picker("Month", selection: Binding(get: { chosenMonth }, set: { month = $0 })) {
                        ForEach(months, id: \.self) { Text($0.formatted(.dateTime.month(.wide).year())).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("household.month")
                }
            } footer: {
                Text("For both of you, whatever the person filter.")
            }

            if !report.hasActivity {
                Section {
                    ContentUnavailableView("Nothing in This Period", systemImage: "person.2",
                                           description: Text("No income, spending or transfers in \(range.phrase(month: chosenMonth))."))
                        .padding(.vertical, 24)
                }
            } else {
                totalsSection(report)
                if report.joint.spending > 0 { splitSection(report) }
                if !report.moves.isEmpty { movesSection(report) }
                topCategoriesSection(report)
                if !report.joint.categories.isEmpty { jointSection(report) }
            }
            sharedSection(report, month: chosenMonth)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Me & \(partnerName)")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Income, spending, saved

    private func totalsSection(_ report: HouseholdReport) -> some View {
        Section {
            if dynamicTypeSize.isAccessibilitySize {
                ForEach(report.columns, id: \.owner) { column in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name(column.owner)).font(.headline)
                        Text("Income \(money(column.income))")
                        Text("Spending \(money(column.spending))")
                        Text("Saved \(savedText(column))")
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("household.column")
                }
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("")
                        ForEach(report.columns, id: \.owner) { column in
                            Text(name(column.owner))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    figureRow("Income", report.columns.map { money($0.income) })
                    figureRow("Spending", report.columns.map { money($0.spending) })
                    figureRow("Saved", report.columns.map(savedText))
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(report.columns.map { column in
                    "\(name(column.owner)): income \(money(column.income)), spending \(money(column.spending)), saved \(savedText(column))"
                }.joined(separator: ". "))
                .accessibilityIdentifier("household.totals")
            }
            Text("Together: income \(money(report.totalIncome)), spending \(money(report.totalSpending)), saved \(money(report.totalSaved)).")
                .font(.subheadline)
                .monospacedDigit()
                .accessibilityIdentifier("household.together")
        } header: {
            Text("Income, spending, saved")
        } footer: {
            Text("Each account's money counts for the person it belongs to (Belongs to in the account). Joint accounts are their own column. Refunds lower spending. Transfers are not spending.")
        }
    }

    /// Joint accounts rarely have income of their own: "—" instead of a "saved" that is only minus
    /// the joint spending.
    private func savedText(_ column: HouseholdReport.Column) -> String {
        column.owner == .joint && column.income == 0 ? "—" : money(column.saved)
    }

    private func figureRow(_ title: String, _ values: [String]) -> some View {
        GridRow {
            Text(title)
                .font(.subheadline)
                .gridColumnAlignment(.leading)
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(value)
                    .font(.subheadline)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
    }

    // MARK: Split joint 50/50 (display only)

    private func splitSection(_ report: HouseholdReport) -> some View {
        let half = report.jointHalf
        return Section {
            Toggle("Split joint 50/50", isOn: $splitJoint)
                .accessibilityIdentifier("household.splitJoint")
            if splitJoint {
                splitRow(name(.me), half: half.me, total: report.me.spending + half.me, id: "household.split.me")
                splitRow(name(.partner), half: half.partner, total: report.partner.spending + half.partner,
                         id: "household.split.partner")
            }
        } footer: {
            Text("A view only: nothing is split or saved. Each person's half of the joint spending is added to their own spending.")
        }
    }

    private func splitRow(_ person: String, half: Decimal, total: Decimal, id: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(person)
                Text("Half of joint: \(money(half))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(money(total))
                .monospacedDigit()
                .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    // MARK: Moved between you

    private func movesSection(_ report: HouseholdReport) -> some View {
        Section {
            ForEach(report.moves) { move in
                HStack {
                    Text("\(name(move.from)) → \(name(move.to))")
                        .accessibilityLabel("From \(name(move.from)) to \(name(move.to))")
                    Spacer(minLength: 8)
                    Text(money(move.amount))
                        .monospacedDigit()
                        .layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("household.move")
            }
        } header: {
            Text("Moved between you")
        } footer: {
            Text("Transfers between two people's accounts (or a joint account). They are not spending or income.")
        }
    }

    // MARK: Top categories side by side

    private func topCategoriesSection(_ report: HouseholdReport) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return Section {
            layout {
                categoryColumn(report.me)
                categoryColumn(report.partner)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Top categories")
        }
    }

    private func categoryColumn(_ column: HouseholdReport.Column) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name(column.owner))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if column.categories.isEmpty {
                Text("No spending")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(column.categories.prefix(HouseholdReport.categoryCount)) { spend in
                VStack(alignment: .leading, spacing: 0) {
                    Text(spend.name)
                        .font(.subheadline)
                        .lineLimit(2)
                    Text(money(spend.amount))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("household.topCategories.\(column.owner.rawValue)")
    }

    // MARK: Paid from joint accounts

    private func jointSection(_ report: HouseholdReport) -> some View {
        Section {
            ForEach(report.joint.categories) { spend in
                HStack {
                    Text(spend.name).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(money(spend.amount))
                        .monospacedDigit()
                        .layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("household.joint")
            }
        } header: {
            Text("Paid from joint accounts")
        }
    }

    // MARK: Who paid for shared things

    private func sharedSection(_ report: HouseholdReport, month: Date) -> some View {
        Section {
            if report.shared.isEmpty {
                Text("Nothing tagged “\(HouseholdReport.sharedTag)” was paid from your own accounts in \(range.phrase(month: month)).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("household.sharedEmpty")
            }
            ForEach(report.shared) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.month.formatted(.dateTime.month(.wide).year()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(line.text(partnerName: partnerName, money: money))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("household.shared.line")
            }
        } header: {
            Text("Who paid for shared things")
        } footer: {
            Text(HouseholdData.sharedFooter(fromJoint: report.sharedFromJoint, money: money))
                .accessibilityIdentifier("household.sharedFooter")
        }
    }
}

/// The view's period control: one month, the last three months, this year.
enum HouseholdRange: String, CaseIterable, Identifiable {
    case month, threeMonths, year

    var id: String { rawValue }

    var title: String {
        switch self {
        case .month: return "Month"
        case .threeMonths: return "3 Months"
        case .year: return "Year"
        }
    }

    func period(month: Date) -> HouseholdPeriod {
        switch self {
        case .month: return .month(month)
        case .threeMonths: return .lastThreeMonths
        case .year: return .thisYear
        }
    }

    /// "October 2026", "the last 3 months", "this year".
    func phrase(month: Date) -> String {
        switch self {
        case .month: return month.formatted(.dateTime.month(.wide).year())
        case .threeMonths: return "the last 3 months"
        case .year: return "this year"
        }
    }
}

/// Records → FinanceCore `HouseholdReport`, for the screen and the Dashboard card. Pure: reads the
/// records it is given, writes nothing. Every account (archived too) and every transaction — the
/// view is for both people, so the person filter does not apply; sample data shows as on every
/// other report.
enum HouseholdData {
    struct Key: Equatable {
        let transactions: Int
        let accounts: Int
        let categories: Int
        let period: HouseholdPeriod
        let day: Date
    }

    static func key(transactions: [TransactionRecord], accounts: [AccountRecord], categories: [CategoryRecord],
                    period: HouseholdPeriod, now: Date, calendar: Calendar) -> Key {
        Key(transactions: DataSignature.transactions(transactions), accounts: DataSignature.accounts(accounts),
            categories: DataSignature.categories(categories), period: period, day: calendar.startOfDay(for: now))
    }

    static func report(accounts: [AccountRecord], transactions: [TransactionRecord], categories: [CategoryRecord],
                       period: HouseholdPeriod, now: Date, calendar: Calendar) -> HouseholdReport {
        HouseholdReport.make(accounts: accounts.toDomain(), transactions: transactions.toDomain(),
                             categories: categories.toDomain(), period: period, now: now, calendar: calendar)
    }

    /// How to tag, and where joint-paid shared costs are.
    static func sharedFooter(fromJoint: Decimal, money: (Decimal) -> String) -> String {
        var parts = ["To count a cost here, add the tag “\(HouseholdReport.sharedTag)” in the transaction's details (Tags) when it was for both of you."]
        parts.append(fromJoint > 0
            ? "Shared costs paid from a joint account (\(money(fromJoint)) in this period) are in the Joint column, not here."
            : "Shared costs paid from a joint account are in the Joint column, not here.")
        return parts.joined(separator: " ")
    }
}
