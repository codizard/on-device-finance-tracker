import SwiftUI
import SwiftData
import Charts
import FinanceCore

// FORECAST1 "Cash ahead" (PRODUCT.md, FORECAST1 as built): the projected balance of the cash accounts
// in view for the next 30 / 60 / 90 days. Every number is FinanceCore's `CashForecast`; this file only
// maps records and draws. Read-only: the one thing it ever writes is the floor (UserDefaults
// `cashAheadFloor`, device-only), and only when the user saves or removes it.

/// The user's warning floor ("warn me below $500"). Stored as canonical decimal text; a value this
/// build can't read means "no floor" and stays untouched until the user chooses (never repaired).
enum CashAheadFloor {
    static let key = "cashAheadFloor"

    static func decode(_ raw: String?) -> Decimal? {
        guard let raw, let value = DecimalText.decimal(raw), value >= 0 else { return nil }
        return value
    }

    static func encode(_ value: Decimal) -> String { "\(value)" }
}

/// Records → `CashForecast` (the Cash ahead screen and the Dashboard card share it).
enum CashAheadData {
    static func forecast(filter: PersonFilter, accounts: [AccountRecord], transactions: [TransactionRecord],
                         valuations: [ValuationRecord], rules: [RecurringRuleRecord], horizon: Int,
                         floor: Decimal?, now: Date = Date(),
                         calendar: Calendar = DashboardSnapshot.calendar) -> CashForecast? {
        CashForecast.make(accounts: accounts.toDomain(), transactions: transactions.toDomain(),
                          valuations: valuations.toDomain(), rules: rules.compactMap { $0.toDomain() },
                          filter: filter, now: now, horizon: horizon, floor: floor, calendar: calendar)
    }

    /// "Checking, Savings and Cash".
    static func accountList(_ ids: [UUID], accounts: [AccountRecord]) -> String {
        let names = ids.compactMap { id in accounts.first { $0.id == id }?.name }
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "the median of Aug, Sep and Oct".
    static func monthsText(_ typical: CashForecast.TypicalSpending, calendar: Calendar) -> String {
        let names = typical.months.map { BalanceTrend.monthYear($0, calendar: calendar, wide: false)
            .components(separatedBy: " ").first ?? "" }
        guard names.count == 3 else { return "" }
        return "\(names[0]), \(names[1]) and \(names[2])"
    }
}

@MainActor
struct CashAheadView: View {
    @Environment(\.accentChoice) private var accentChoice
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var transactions: [TransactionRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var rules: [RecurringRuleRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    /// Household view, shared with the Dashboard (Cash ahead follows it like the Dashboard does).
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    /// Read here; written only by the floor sheet's Save / Remove.
    @AppStorage(CashAheadFloor.key) private var floorText: String?

    @State private var horizon: CashForecast.Horizon = .days30
    @State private var showsTypical = false
    @State private var isEditingFloor = false
    @State private var cache = RenderCache<Key, CashForecast?>()

    struct Key: Equatable {
        let accounts: Int, transactions: Int, valuations: Int, rules: Int
        let horizon: Int, floor: Decimal?, filter: PersonFilter, minute: Date
    }

    private let calendar = DashboardSnapshot.calendar
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    var body: some View {
        let floor = CashAheadFloor.decode(floorText)
        let now = Date()
        let key = Key(accounts: DataSignature.accounts(accounts), transactions: DataSignature.transactions(transactions),
                      valuations: DataSignature.valuations(valuations), rules: DataSignature.rules(rules),
                      horizon: horizon.rawValue, floor: floor, filter: activeFilter,
                      minute: calendar.dateInterval(of: .minute, for: now)?.start ?? now)
        let forecast = cache.value(for: key) {
            CashAheadData.forecast(filter: activeFilter, accounts: accounts, transactions: transactions,
                                   valuations: valuations, rules: rules, horizon: horizon.rawValue, floor: floor,
                                   now: now, calendar: calendar)
        }
        let partnerName = settingsRows.first?.partnerName
        let isHousehold = accounts.isHousehold
        content(forecast, floor: floor)
            .navigationTitle("Cash ahead")
            .toolbar {
                if isHousehold {
                    ToolbarItem(placement: .primaryAction) {
                        PersonFilterMenu(filter: $personFilter, partnerName: partnerName)
                    }
                }
            }
            .sheet(isPresented: $isEditingFloor) {
                CashAheadFloorSheet(current: floor, currencyCode: currencyCode) { newValue in
                    floorText = newValue.map(CashAheadFloor.encode)
                }
            }
    }

    @ViewBuilder
    private func content(_ forecast: CashForecast?, floor: Decimal?) -> some View {
        if let forecast {
            List {
                Section {
                    Picker("Days ahead", selection: $horizon) {
                        ForEach(CashForecast.Horizon.allCases, id: \.self) { h in Text(h.title).tag(h) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("cashAhead.horizon")
                    summary(forecast)
                    CashAheadChart(forecast: forecast, showsTypical: showsTypical && forecast.typical != nil,
                                   currencyCode: currencyCode, height: 200)
                } footer: {
                    Text("Starts from today's balance of \(CashAheadData.accountList(forecast.accountIds, accounts: accounts)) "
                         + "(\(money(forecast.startBalance))) and adds your active recurring items.")
                }

                Section {
                    Toggle("Include typical spending", isOn: $showsTypical)
                        .disabled(forecast.typical == nil)
                        .accessibilityIdentifier("cashAhead.typicalToggle")
                    Button {
                        isEditingFloor = true
                    } label: {
                        LabeledContent("Warn me below", value: floor.map(money) ?? "\(money(0)) (not set)")
                    }
                    .accessibilityIdentifier("cashAhead.floor")
                } footer: {
                    if let typical = forecast.typical {
                        Text("Typical spending: \(money(typical.perDay)) a day — the median of "
                             + "\(CashAheadData.monthsText(typical, calendar: calendar)), not counting recurring items "
                             + "or card spending. Shown as its own dashed line, never mixed into the first one.")
                            .accessibilityIdentifier("cashAhead.typicalText")
                    } else {
                        Text("Typical spending needs 3 full months of history in these accounts.")
                            .accessibilityIdentifier("cashAhead.typicalText")
                    }
                }

                Section {
                    if forecast.events.isEmpty {
                        Text("No recurring items in the next \(forecast.horizon) days.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(forecast.events) { event in eventRow(event) }
                } header: {
                    Text("Coming up")
                } footer: {
                    Text("Card spending counts only through card payments set up as recurring transfers. "
                         + "Investments, loans and property aren't included. Nothing here is saved.")
                }
            }
            .listStyle(.insetGrouped)
        } else {
            ContentUnavailableView {
                Label("No Cash Accounts", systemImage: "banknote")
            } description: {
                Text("Cash ahead projects the balance of checking, savings and cash accounts. Add one in Accounts.")
            }
            .accessibilityIdentifier("cashAhead.empty")
        }
    }

    private func summary(_ forecast: CashForecast) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(forecast.lowestText(money: money, calendar: calendar))
                .font(.headline)
                .accessibilityIdentifier("cashAhead.lowest")
            ForEach(forecast.warnings(typical: false, money: money, calendar: calendar), id: \.self) { line in
                CashAheadWarningLabel(warning: line)
            }
            if showsTypical, let line = forecast.lowestWithTypicalText(money: money, calendar: calendar) {
                Text(line)
                    .font(.subheadline)
                    .accessibilityIdentifier("cashAhead.lowestWithTypical")
                ForEach(forecast.warnings(typical: true, money: money, calendar: calendar), id: \.self) { line in
                    CashAheadWarningLabel(warning: line)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func eventRow(_ event: CashForecast.Event) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(event.name)
                Text(event.isOverdue
                     ? "Due \(CashForecast.shortDate(event.date, calendar: calendar)) · not marked paid yet, counted today"
                     : DashboardView.relativeDay(event.date, calendar: calendar))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Money.formatSigned(event.amount, isExpense: event.amount < 0, isIncome: event.amount > 0,
                                        currencyCode: currencyCode))
                    .monospacedDigit()
                    .foregroundStyle(event.amount > 0 ? Theme.positive : Color.primary)
                Text("Then \(money(event.balanceAfter))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(event.balanceAfter < 0 ? Theme.negative : Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cashAhead.event")
    }
}

/// A warning line: symbol and words, coloured (never colour alone).
struct CashAheadWarningLabel: View {
    let warning: CashForecast.Warning

    var body: some View {
        Label(warning.text, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(warning.belowZero ? Theme.negative : Theme.warning)
            .accessibilityIdentifier("cashAhead.warning")
    }
}

/// The projected balance per day: the recurring line (accent), the typical-spending line (dashed,
/// only when switched on), the floor and $0 as rules. Spoken as one summary.
struct CashAheadChart: View {
    @Environment(\.accentChoice) private var accentChoice
    let forecast: CashForecast
    let showsTypical: Bool
    let currencyCode: String
    var height: CGFloat = 200
    var compact = false

    var body: some View {
        let color = Theme.accent(accentChoice)
        let values = forecast.days.map(\.balance) + (showsTypical ? forecast.days.compactMap(\.withTypical) : [])
        let low = values.min() ?? 0
        Chart {
            ForEach(forecast.days, id: \.date) { day in
                LineMark(x: .value("Day", day.date, unit: .day), y: .value("Balance", ChartValue.of(day.balance)),
                         series: .value("Line", "Recurring"))
                    .foregroundStyle(color)
                    .interpolationMethod(.stepEnd)
            }
            if showsTypical {
                ForEach(forecast.days, id: \.date) { day in
                    if let v = day.withTypical {
                        LineMark(x: .value("Day", day.date, unit: .day), y: .value("Balance", ChartValue.of(v)),
                                 series: .value("Line", "With typical spending"))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                }
            }
            if !compact, let floor = forecast.floor, floor > 0 {
                RuleMark(y: .value("Floor", ChartValue.of(floor)))
                    .foregroundStyle(Theme.warning)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            if low <= 0 {
                RuleMark(y: .value("Zero", 0))
                    .foregroundStyle(Theme.negative)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartLegend(.hidden)
        .modifier(CashAheadAxes(compact: compact, currencyCode: currencyCode))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(height: height)
        .padding(.vertical, compact ? 0 : 4)
        .accessibilityRepresentation {
            Text(summaryText)
        }
    }

    private var summaryText: String {
        let money: (Decimal) -> String = { AmountSpeech.signed($0, currencyCode: currencyCode) }
        let calendar = DashboardSnapshot.calendar
        var parts = ["Cash ahead chart, next \(forecast.horizon) days, from \(money(forecast.startBalance)) today.",
                     forecast.lowestText(money: money, calendar: calendar) + "."]
        if showsTypical, let line = forecast.lowestWithTypicalText(money: money, calendar: calendar) { parts.append(line + ".") }
        return parts.joined(separator: " ")
    }
}

private struct CashAheadAxes: ViewModifier {
    let compact: Bool
    let currencyCode: String

    func body(content: Content) -> some View {
        if compact {
            content.chartXAxis(.hidden).chartYAxis(.hidden)
        } else {
            content.compactYAxis(currencyCode: currencyCode)
        }
    }
}

/// "Warn me below": an amount, Save or Remove. The only writer of `cashAheadFloor` (via `onSave`).
struct CashAheadFloorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: Decimal?
    let currencyCode: String
    let onSave: (Decimal?) -> Void
    @State private var amount: Decimal?

    init(current: Decimal?, currencyCode: String, onSave: @escaping (Decimal?) -> Void) {
        self.current = current
        self.currencyCode = currencyCode
        self.onSave = onSave
        _amount = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(title: "Amount", amount: $amount, currencyCode: currencyCode)
                        .accessibilityIdentifier("cashAhead.floorAmount")
                } footer: {
                    Text("Cash ahead warns you when the projected balance goes below this amount. Kept on this iPhone only.")
                }
                if current != nil {
                    Section {
                        Button("Remove Floor", role: .destructive) {
                            onSave(nil)
                            dismiss()
                        }
                    }
                }
            }
            .keyboardHideBar()
            .navigationTitle("Warn Me Below")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(amount.map { max(0, $0) })
                        dismiss()
                    }
                    .accessibilityIdentifier("cashAhead.floorSave")
                }
            }
        }
    }
}
