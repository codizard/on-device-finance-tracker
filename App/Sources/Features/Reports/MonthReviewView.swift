import SwiftUI
import SwiftData
import FinanceCore

/// REVIEW1 "Month in review": one screen summing up the last finished month — income, spending,
/// saved (and the rate), the top categories against their budgets, the five biggest expenses and
/// the net worth change. Every number is FinanceCore's `MonthReview` (Reports' functions).
/// Read-only, and no share button (privacy: a picture of a month's money is not something the app
/// hands to other apps). Pushed from Reports and from the Dashboard's line; inside the caller's
/// NavigationStack — no NavigationStack here.
struct MonthReviewView: View {
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var budgets: [BudgetRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    @Environment(\.accentChoice) private var accentChoice

    /// Any date in the month to review; nil = the last finished month.
    var month: Date?

    private let calendar = DashboardSnapshot.calendar

    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ amount: Decimal) -> String { Money.format(amount, currencyCode: currencyCode) }

    var body: some View {
        let now = Date()
        let shown = month ?? MonthReview.lastFinishedMonth(now: now, calendar: calendar)
        let ids = accounts.ids(for: activeFilter)
        let txns = transactions.inView(ids).toDomain()
        let accts = (ids.map { ids in accounts.filter { ids.contains($0.id) } } ?? accounts).toDomain()
        let review = MonthReview.make(month: shown, transactions: txns, categories: categories.toDomain(),
                                      budgets: budgets.map { $0.toDomain() }, accounts: accts,
                                      valuations: valuations.toDomain(), now: now, calendar: calendar)
        let title = review.month.start.formatted(.dateTime.month(.wide).year())
        let accountName = Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })

        List {
            if !review.hasActivity {
                Section {
                    ContentUnavailableView("Nothing in \(title)", systemImage: "calendar",
                                           description: Text("No income or spending was recorded that month."))
                        .padding(.vertical, 24)
                }
            } else {
                Section {
                    row("Income", money(review.income), id: "review.income")
                    row("Spending", money(review.spending), id: "review.spending")
                    row(review.saved < 0 ? "Spent more than came in" : "Saved",
                        money(abs(review.saved)), id: "review.saved")
                    if let rate = review.savingRate, review.saved >= 0 {
                        row("Share of income saved", rate.formatted(.percent.precision(.fractionLength(0))),
                            id: "review.rate")
                    }
                } header: {
                    Text(title)
                }

                Section {
                    ForEach(review.categories) { line in
                        categoryRow(line, showsBudget: activeFilter == .everyone, monthSpending: review.spending)
                    }
                } header: {
                    Text(review.categoryTotal > review.categories.count
                         ? "Top \(review.categories.count) of \(review.categoryTotal) categories" : "Categories")
                } footer: {
                    Text(activeFilter == .everyone
                         ? "Budgets are today's monthly limits."
                         : "Budgets are for the whole household, so they are not compared here.")
                }

                Section("Biggest expenses") {
                    ForEach(review.biggestExpenses) { t in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.merchant.isEmpty ? "Expense" : t.merchant)
                                    .lineLimit(2)
                                Text("\(t.date.formatted(.dateTime.month(.abbreviated).day())) · \(accountName[t.accountId] ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(money(t.amount))
                                .monospacedDigit()
                                .layoutPriority(1)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("review.expense")
                    }
                }
            }

            netWorthSection(review)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("\(review.month.start.formatted(.dateTime.month(.wide))) in review")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // The Dashboard line is done once its month's review was opened (written only then).
            let lastMonth = MonthReview.lastFinishedMonth(now: now, calendar: calendar)
            MonthReviewNotice.opened(month: shown, now: now, calendar: calendar,
                                     lastMonthHasActivity: MonthReview.hasActivity(in: lastMonth, transactions: txns,
                                                                                   calendar: calendar))
        }
    }

    @ViewBuilder
    private func netWorthSection(_ review: MonthReview) -> some View {
        if let end = review.netWorthEnd {
            Section {
                row("End of month", money(end), id: "review.netWorthEnd")
                if let change = review.netWorthChange {
                    row(change < 0 ? "Down" : "Up", money(abs(change)), id: "review.netWorthChange")
                }
            } header: {
                Text("Net worth")
            } footer: {
                Text(review.netWorthChange == nil
                     ? "Your net worth chart starts this month, so there is no change to show yet."
                     : "Compared with the end of the month before, as in Reports → Net worth.")
            }
        }
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func categoryRow(_ line: MonthReview.CategoryLine, showsBudget: Bool, monthSpending: Decimal) -> some View {
        // The bar measures spent against its budget when it has one (the row text shows "… over"),
        // otherwise against the month's total spending. Over-budget fills full in Theme.negative.
        let usesBudget = showsBudget && (line.budget ?? 0) > 0
        let fraction: Double
        let over: Bool
        if usesBudget, let budget = line.budget {
            fraction = ChartValue.of(line.spent) / ChartValue.of(budget)
            over = line.spent > budget
        } else {
            fraction = monthSpending > 0 ? ChartValue.of(line.spent) / ChartValue.of(monthSpending) : 0
            over = false
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.name)
                        .lineLimit(2)
                    if showsBudget, let budget = line.budget {
                        Text(budgetText(spent: line.spent, budget: budget))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text(money(line.spent))
                    .monospacedDigit()
                    .layoutPriority(1)
            }
            shareBar(fraction: fraction, over: over)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.category")
    }

    /// A thin proportion bar under a category row. Decorative (`accessibilityHidden`): the row text
    /// already states the amount and the budget status in words.
    private func shareBar(fraction: Double, over: Bool) -> some View {
        let clamped = min(max(fraction, 0), 1)
        let fill = over ? Theme.negative : Theme.accent(accentChoice)
        return GeometryReader { geo in
            Capsule()
                .fill(fill.opacity(0.18))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(fill)
                        .frame(width: clamped > 0 ? max(geo.size.width * clamped, 3) : 0)
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    /// "Budget $500 · $40 left" / "Budget $500 · $120 over" — words, not colour.
    private func budgetText(spent: Decimal, budget: Decimal) -> String {
        let difference = budget - spent
        let tail = difference >= 0 ? "\(money(difference)) left" : "\(money(-difference)) over"
        return "Budget \(money(budget)) · \(tail)"
    }
}

/// REVIEW1's one-time Dashboard line ("October in review is ready"): which month's review was
/// opened. Device-only (not in backups), pinned (GR-9, `PinnedLocationsTests`). Written only when the
/// user opens the review of the month the line offers, and only if the stored value differs — so
/// opening a review on any other day, or again, writes nothing.
enum MonthReviewNotice {
    static let seenKey = "monthInReviewSeen"

    static func seen(_ defaults: UserDefaults = .standard) -> String? { defaults.string(forKey: seenKey) }

    /// The month the Dashboard line offers now, or nil (FinanceCore's rule).
    static func lineMonth(now: Date, calendar: Calendar, lastMonthHasActivity: Bool,
                          defaults: UserDefaults = .standard) -> Date? {
        MonthReview.readyLineMonth(now: now, calendar: calendar, seen: seen(defaults),
                                   lastMonthHasActivity: lastMonthHasActivity)
    }

    /// Opening `month`'s review: records it as seen when it is the month the line offers.
    static func opened(month: Date, now: Date, calendar: Calendar, lastMonthHasActivity: Bool,
                       defaults: UserDefaults = .standard) {
        guard let offered = lineMonth(now: now, calendar: calendar, lastMonthHasActivity: lastMonthHasActivity,
                                      defaults: defaults),
              calendar.isDate(offered, equalTo: month, toGranularity: .month) else { return }
        defaults.set(MonthReview.seenValue(for: offered, calendar: calendar), forKey: seenKey)
    }
}
