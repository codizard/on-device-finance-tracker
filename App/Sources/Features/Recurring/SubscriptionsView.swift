import SwiftUI
import SwiftData
import FinanceCore

// SUBS1 "Subscriptions" (PRODUCT.md, SUBS1 as built): the household's recurring charges — detected in
// history (the recurring suggestions' detection) and already set up as rules — with monthly / yearly
// totals, price changes and a "cancelled?" hint. Every number is FinanceCore's `SubscriptionFinder`.
// Read-only but for the user's two actions: "Set up as recurring" opens the existing editor
// prefilled (its Save is the one write path for rules) and "Not a subscription" adds the id to a
// device-only hidden list (UserDefaults `hiddenSubscriptionIds`).

/// The "Not a subscription" list: JSON `[String]` of subscription ids, like the dismissed recurring
/// suggestions. Unreadable data reads as empty and is never rewritten until the user hides or shows one.
enum SubscriptionsHidden {
    static let key = "hiddenSubscriptionIds"

    static func decode(_ json: String?) -> Set<String> {
        guard let data = json?.data(using: .utf8), let ids = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(ids)
    }

    static func encode(_ ids: Set<String>) -> String {
        guard let data = try? JSONEncoder().encode(ids.sorted()), let json = String(data: data, encoding: .utf8)
        else { return "[]" }
        return json
    }
}

/// Records → `SubscriptionList` for the accounts in view (the screen and the Dashboard card share it).
enum SubscriptionsData {
    static func list(filter: PersonFilter, accounts: [AccountRecord], transactions: [TransactionRecord],
                     rules: [RecurringRuleRecord], hiddenJSON: String?, now: Date = Date(),
                     calendar: Calendar = DashboardSnapshot.calendar) -> SubscriptionList {
        let ids = accounts.ids(for: filter)
        return SubscriptionFinder.find(transactions: transactions.inView(ids).toDomain(),
                                       rules: rules.inView(ids).compactMap { $0.toDomain() },
                                       hidden: SubscriptionsHidden.decode(hiddenJSON), asOf: now, calendar: calendar)
    }

    /// "$17.99 monthly", "$139.00 yearly", "$60.00 every week".
    static func priceText(_ s: Subscription, money: (Decimal) -> String) -> String {
        "\(money(s.amount)) · \(s.frequency.uiLabel.lowercasedFirst)"
    }

    /// "Last charged Oct 3 · next Nov 3" / "Set up · next Dec 3".
    static func datesText(_ s: Subscription, calendar: Calendar, now: Date = Date()) -> String {
        var parts: [String] = []
        if let last = s.lastCharged {
            parts.append("Last charged \(CashForecast.shortDate(last, calendar: calendar))")
        } else {
            parts.append("Not charged yet")
        }
        if let next = s.nextExpected {
            parts.append(next < calendar.startOfDay(for: now)
                         ? "expected \(CashForecast.shortDate(next, calendar: calendar)), not seen yet"
                         : "next \(CashForecast.shortDate(next, calendar: calendar))")
        }
        return parts.joined(separator: " · ")
    }
}

@MainActor
struct SubscriptionsView: View {
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\RecurringRuleRecord.name)]) private var rules: [RecurringRuleRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    /// Read here; written only by "Not a subscription" / "Show again".
    @AppStorage(SubscriptionsHidden.key) private var hiddenJSON: String?

    @State private var editor: Editor?
    @State private var showsHidden = false
    @State private var cache = RenderCache<Key, SubscriptionList>()

    struct Key: Equatable {
        let transactions: Int, rules: Int, accounts: Int
        let hidden: String?, filter: PersonFilter, day: Date
    }

    /// The editor sheet: a new rule prefilled from a detected one, or an existing rule.
    struct Editor: Identifiable {
        let id: String
        let rule: RecurringRuleRecord?
        let prefill: RecurringRule?
    }

    private let calendar = DashboardSnapshot.calendar
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    var body: some View {
        let key = Key(transactions: DataSignature.transactions(transactions), rules: DataSignature.rules(rules),
                      accounts: DataSignature.accounts(accounts), hidden: hiddenJSON, filter: activeFilter,
                      day: calendar.startOfDay(for: Date()))
        let list = cache.value(for: key) {
            SubscriptionsData.list(filter: activeFilter, accounts: accounts, transactions: transactions, rules: rules,
                                   hiddenJSON: hiddenJSON, calendar: calendar)
        }
        let partnerName = settingsRows.first?.partnerName
        let isHousehold = accounts.isHousehold
        let rulesById = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let categoriesById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        content(list, rulesById: rulesById, categoriesById: categoriesById)
            .navigationTitle("Subscriptions")
            .toolbar {
                if isHousehold {
                    ToolbarItem(placement: .primaryAction) {
                        PersonFilterMenu(filter: $personFilter, partnerName: partnerName)
                    }
                }
            }
            .sheet(item: $editor) { target in
                RecurringEditorView(rule: target.rule, prefill: target.prefill)
            }
    }

    @ViewBuilder
    private func content(_ list: SubscriptionList, rulesById: [UUID: RecurringRuleRecord],
                         categoriesById: [UUID: CategoryRecord]) -> some View {
        if list.items.isEmpty && list.hidden.isEmpty {
            ContentUnavailableView {
                Label("No Subscriptions Found", systemImage: "repeat")
            } description: {
                Text("Charges that repeat — streaming, phone, gym — show here once they've been seen a few times.")
            }
            .accessibilityIdentifier("subscriptions.empty")
        } else {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(money(list.monthlyTotal)) a month")
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                        Text("\(money(list.yearlyTotal)) a year · \(countText(list.items.count - list.cancelledCount))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("subscriptions.total")
                } footer: {
                    Text(list.cancelledCount == 0
                         ? "At today's prices. Detected from your history and your recurring expenses."
                         : "At today's prices. Not counted: \(list.cancelledCount == 1 ? "1 that looks" : "\(list.cancelledCount) that look") cancelled.")
                }

                Section {
                    ForEach(list.items) { item in
                        row(item, rule: item.ruleId.flatMap { rulesById[$0] },
                            category: item.categoryId.flatMap { categoriesById[$0] })
                    }
                }

                if !list.hidden.isEmpty {
                    Section {
                        Button(showsHidden ? "Hide the \(list.hidden.count) you marked" : "Show the \(list.hidden.count) you marked") {
                            showsHidden.toggle()
                        }
                        .accessibilityIdentifier("subscriptions.toggleHidden")
                        if showsHidden {
                            ForEach(list.hidden) { item in
                                HStack {
                                    Text(item.name).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Show again") { setHidden(item.id, false) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                    } header: {
                        Text("Not a subscription")
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func countText(_ n: Int) -> String { n == 1 ? "1 subscription" : "\(n) subscriptions" }

    private func row(_ item: Subscription, rule: RecurringRuleRecord?, category: CategoryRecord?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let category {
                    CategoryIcon(category: category)
                } else {
                    CategoryIcon(symbolName: "repeat", colorHex: "#8E8E93")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                    Text(SubscriptionsData.priceText(item, money: money))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(SubscriptionsData.datesText(item, calendar: calendar))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(money(item.monthlyCostRounded))/mo")
                        .monospacedDigit()
                        .lineLimit(1)
                    if item.ruleId != nil {
                        Text("Set up").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            // On the summary only: an identifier on the whole row's VStack would replace the
            // buttons' own ids (`subscriptions.setUp`, `subscriptions.notASubscription`).
            .accessibilityIdentifier("subscriptions.row")
            if let change = item.priceChangeText(money: money, calendar: calendar) {
                Label(change, systemImage: "arrow.up.arrow.down")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("subscriptions.priceChange")
            }
            if let hint = item.cancelledHint {
                Label(hint, systemImage: "questionmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("subscriptions.cancelledHint")
            }
            HStack {
                if let rule {
                    Button {
                        editor = Editor(id: rule.id.uuidString, rule: rule, prefill: nil)
                    } label: {
                        Label("Edit rule", systemImage: "pencil")
                    }
                    .buttonStyle(.bordered)
                } else if let suggestion = item.suggestion {
                    Button {
                        editor = Editor(id: "new-\(item.id)", rule: nil,
                                        prefill: suggestion.makeRule(mode: .remind, calendar: calendar))
                    } label: {
                        Label("Set up as recurring", systemImage: "repeat")
                    }
                    .prominentButton()
                    .accessibilityIdentifier("subscriptions.setUp")
                }
                Spacer(minLength: 0)
                Button {
                    setHidden(item.id, true)
                } label: {
                    Text("Not a subscription")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("subscriptions.notASubscription")
            }
            .controlSize(.small)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
    }

    /// The user's choice only: the one writer of `hiddenSubscriptionIds`.
    private func setHidden(_ id: String, _ hidden: Bool) {
        var ids = SubscriptionsHidden.decode(hiddenJSON)
        if hidden { ids.insert(id) } else { ids.remove(id) }
        hiddenJSON = SubscriptionsHidden.encode(ids)
    }
}

private extension String {
    /// "Monthly" → "monthly"; "Every 2 weeks" → "every 2 weeks".
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
