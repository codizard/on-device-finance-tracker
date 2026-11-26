import SwiftUI
import SwiftData
import FinanceCore

/// Monarch-style dashboard: this month's cash flow, upcoming bills (14 days), top spending
/// categories, and accounts + net worth. Each card links to the screen that owns that data.
/// Shown inside a NavigationStack owned by RootView — do not add another NavigationStack here.
/// All numbers come from FinanceCore via `DashboardSnapshot`.
/// Which cards show and in which order is the user's layout (`DashboardLayout`, DASH-1…12): read
/// here, written only by `DashboardEditView`. Each card keeps its own condition (review count > 0,
/// transactions exist, an investment account in view).
/// `@MainActor`: its card helpers create `ReviewQueueView` / `RecurringListView`, which are
/// main-actor types (a nonisolated helper calling their init is a compile error on the iOS 17 SDK).
@MainActor
struct DashboardView: View {
    @Environment(\.accentChoice) private var accentChoice
    @Environment(\.colorScheme) private var colorScheme
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var rules: [RecurringRuleRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @Query private var valuations: [ValuationRecord]

    @State private var isPresentingEntry = false
    /// Household view (Everyone / Me / Partner), shared with Transactions and Reports.
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    @State private var isScanningReceipt = false
    @State private var isUpdatingValues = false
    @State private var isEditingLayout = false
    /// Read only: the stored value is never written back here (DASH-11), only by the editor.
    @AppStorage(DashboardLayoutStore.key) private var layoutJSON: String?
    /// The snapshot maps every record and runs FinanceCore; recompute only when data or the day changes.
    @State private var snapshotCache = RenderCache<SnapshotKey, DashboardSnapshot>()

    struct SnapshotKey: Equatable {
        let transactions: Int
        let accounts: Int
        let categories: Int
        let rules: Int
        let valuations: Int
        /// "This month" / "today" / upcoming window move with the calendar day.
        let day: Date
        let filter: PersonFilter
    }

    /// Everything the cards read from the store, computed once in `body`. The cards are built inside
    /// a `ForEach` (the user's order); reading a `@Query` there (directly or through a computed
    /// property) crashed SwiftUI: the query's fetch fired an observation change while the graph was
    /// updating (AttributeGraph precondition failure, HouseholdTests, 2026-10-16). Card helpers read
    /// only this value and the snapshot.
    struct CardContext {
        let currencyCode: String
        let categories: [CategoryRecord]
        let hasTransactions: Bool
        let filterIsEveryone: Bool
        /// "Sam" / "Me": the header label under a person filter.
        let personName: String
        /// Non-archived non-investment accounts in view, in list order.
        let otherAccounts: [AccountRecord]
        /// Non-archived investment accounts in view, in list order.
        let investments: [AccountRecord]
        /// Owner labels on rows (Everyone in a household only).
        let ownerLabels: [UUID: String]
    }

    private func cardContext() -> CardContext {
        let filter = activeFilter
        let partnerName = settingsRows.first?.partnerName
        let inView = accountsInView
        let showOwners = filter == .everyone && accounts.isHousehold
        return CardContext(
            currencyCode: currencyCode,
            categories: categories,
            hasTransactions: !transactions.isEmpty,
            filterIsEveryone: filter == .everyone,
            personName: Household.label(for: filter, partnerName: partnerName),
            otherAccounts: inView.filter { $0.accountType != .investment },
            investments: inView.filter { $0.accountType == .investment },
            ownerLabels: showOwners
                ? Dictionary(inView.map { ($0.id, Household.label(for: $0.owner, partnerName: partnerName)) },
                             uniquingKeysWith: { a, _ in a })
                : [:]
        )
    }

    /// The filter in effect: only a household has one (a single user always sees everything).
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    var body: some View {
        let key = SnapshotKey(
            transactions: DataSignature.transactions(transactions),
            accounts: DataSignature.accounts(accounts),
            categories: DataSignature.categories(categories),
            rules: DataSignature.rules(rules),
            valuations: DataSignature.valuations(valuations),
            day: DashboardSnapshot.calendar.startOfDay(for: Date()),
            filter: activeFilter
        )
        let snapshot = snapshotCache.value(for: key) {
            // The person filter applies once, here: everything below is computed for the accounts
            // (and their transactions and recurring rules) in view.
            let ids = accounts.ids(for: activeFilter)
            return DashboardSnapshot(
                transactions: transactions.inView(ids),
                accounts: ids.map { ids in accounts.filter { ids.contains($0.id) } } ?? accounts,
                categories: categories,
                rules: rules.inView(ids),
                valuations: valuations
            )
        }

        let context = cardContext()
        let layout = DashboardLayout.decode(layoutJSON)

        List {
            if !context.hasTransactions {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Welcome to My Private Tally")
                            .font(.headline)
                            .accessibilityIdentifier("dashboard.welcome")
                        Text("Everything stays on this iPhone. Add your first transaction to see your month at a glance.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Add Transaction") { isPresentingEntry = true }
                            .prominentButton()
                            .padding(.top, 4)
                    }
                    .padding(.vertical, 4)
                }
            }

            // One layout for the household: the person filter changes content only (DASH-9).
            ForEach(layout.visibleCards, id: \.self) { card in
                self.card(card, snapshot: snapshot, context: context)
            }
            if layout.hidesEveryHideableCard {
                Section {
                    // The review card is the only one that can't be hidden: say what is left out.
                    Text(snapshot.reviewCount > 0 ? "All other cards are hidden." : "All cards are hidden.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("dashboard.allHidden")
                }
            }

            // The only way to the editor (DASH-1): the last row.
            Section {
                Button("Edit Dashboard") { isEditingLayout = true }
                    .accessibilityIdentifier("dashboard.edit")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Dashboard")
        .accountDestinations()
        .toolbar {
            // No "+" here: the Add tab is the one way to add (one way to do a thing).
            if accounts.isHousehold {
                ToolbarItem(placement: .primaryAction) {
                    PersonFilterMenu(filter: $personFilter, partnerName: settingsRows.first?.partnerName)
                }
            }
        }
        .sheet(isPresented: $isPresentingEntry) {
            TransactionEntryView()
        }
        .sheet(isPresented: $isScanningReceipt) {
            TransactionEntryView(startsWithScan: true)
        }
        .sheet(isPresented: $isUpdatingValues) {
            ValueUpdateSheet(accountIds: investmentsInView.map(\.id))
        }
        .sheet(isPresented: $isEditingLayout) {
            DashboardEditView()
        }
    }

    // MARK: Cards

    /// One card of the layout, if its own condition holds (a false condition takes no space).
    @ViewBuilder
    private func card(_ card: DashboardCard, snapshot: DashboardSnapshot, context ctx: CardContext) -> some View {
        switch card {
        case .review:
            if snapshot.reviewCount > 0 { reviewCard(count: snapshot.reviewCount) }
        case .scanReceipt:
            scanReceiptCard
        case .month:
            monthCard(snapshot.month, ctx)
        case .comparison:
            if ctx.hasTransactions { comparisonCard(snapshot.comparison, ctx) }
        case .upcoming:
            upcomingCard(snapshot.upcoming, ctx)
        case .topCategories:
            topCategoriesCard(snapshot.topCategories, ctx)
        case .accounts:
            accountsCard(snapshot, ctx)
        case .investments:
            if !ctx.investments.isEmpty { investmentsCard(snapshot, ctx) }
        }
    }

    /// Quick action for the receipt flow (Capture → Confirm → Done).
    private var scanReceiptCard: some View {
        Section {
            Button {
                isScanningReceipt = true
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "doc.viewfinder")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Theme.accentFill(accentChoice), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Scan Receipt")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("Snap it. Amount, merchant, date and category fill in for you.")
                            .font(.caption)
                            // Plain secondary, not the tint's: readable under a tinted button label.
                            .foregroundStyle(Color.secondary)
                    }
                    Spacer()
                    Image(systemName: "camera.fill")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
            }
            .accessibilityHint("Photograph a receipt to add a transaction")
            .accessibilityIdentifier("dashboard.scanReceipt")
        }
    }

    /// "N transactions to review" → the review queue.
    private func reviewCard(count: Int) -> some View {
        Section {
            NavigationLink {
                ReviewQueueView()
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "checklist")
                        .font(.title2)
                        .foregroundStyle(Theme.info)
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(count == 1 ? "1 transaction to review" : "\(count) transactions to review")
                            .font(.headline)
                        Text("Recurring, imported and shortcut transactions waiting for a quick check.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            .accessibilityIdentifier("dashboard.card.review")
        }
    }

    /// This month-to-date vs the same period last month, plus the top category movers.
    private func comparisonCard(_ comparison: DashboardSnapshot.SpendingComparison, _ ctx: CardContext) -> some View {
        // More spending is shown red (up arrow), less spending green (down arrow).
        let isUp = comparison.delta > 0
        let isDown = comparison.delta < 0
        let trendColor: Color = isUp ? Theme.negative : (isDown ? Theme.positive : .secondary)
        let arrow = isUp ? "arrow.up.right" : (isDown ? "arrow.down.right" : "equal")

        return Section {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("This month so far")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(Money.format(comparison.currentExpense, currencyCode: ctx.currencyCode))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: arrow)
                            .accessibilityHidden(true)
                        Text(Self.changeText(comparison))
                            .monospacedDigit()
                    }
                    .font(.headline)
                    .foregroundStyle(trendColor)
                    Text("vs \(Money.format(comparison.previousExpense, currencyCode: ctx.currencyCode)) last month")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.comparisonSpeech(comparison, currencyCode: ctx.currencyCode))

            ForEach(comparison.movers) { mover in
                HStack(spacing: 10) {
                    if let category = mover.category {
                        CategoryIcon(category: category, size: 28)
                    } else {
                        CategoryBadge(category: nil, size: 28)
                    }
                    Text(mover.category?.name ?? "Uncategorized")
                        .lineLimit(2)
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: mover.delta > 0 ? "arrow.up" : "arrow.down")
                            .font(.caption)
                            .accessibilityHidden(true)
                        Text(Money.format(abs(mover.delta), currencyCode: ctx.currencyCode))
                            .monospacedDigit()
                    }
                    .foregroundStyle(mover.delta > 0 ? Theme.negative : Theme.positive)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "\(mover.category?.name ?? "Uncategorized") \(mover.delta > 0 ? "up" : "down") \(Money.format(abs(mover.delta), currencyCode: ctx.currencyCode))"
                )
            }
        } header: {
            Text("Spending vs last month")
                .accessibilityIdentifier("dashboard.card.comparison")
        } footer: {
            Text("Compared with the same days of last month.")
        }
    }

    /// "+12%" / "−8%", or the money difference when last month had no spending.
    static func changeText(_ comparison: DashboardSnapshot.SpendingComparison) -> String {
        if let percent = comparison.percentChange {
            return formatPercentChange(percent)
        }
        return comparison.delta == 0 ? "No change" : "New spending"
    }

    /// VoiceOver: "This month so far $120.00. Spending up 12 percent, versus $107.00 last month."
    static func comparisonSpeech(_ comparison: DashboardSnapshot.SpendingComparison, currencyCode: String) -> String {
        let current = Money.format(comparison.currentExpense, currencyCode: currencyCode)
        let previous = Money.format(comparison.previousExpense, currencyCode: currencyCode)
        let change: String
        if let percent = comparison.percentChange, comparison.delta != 0 {
            change = "Spending \(comparison.delta > 0 ? "up" : "down") \(AmountSpeech.percent(abs(percent))) percent"
        } else {
            change = changeText(comparison)
        }
        return "This month so far \(current). \(change), versus \(previous) last month."
    }

    /// `percentChange` is a fraction (0.12 = 12%). Display only.
    static func formatPercentChange(_ fraction: Decimal) -> String {
        let magnitude = (abs(fraction)).formatted(.percent.precision(.fractionLength(0)))
        if fraction > 0 { return "+" + magnitude }
        if fraction < 0 { return "−" + magnitude }
        return magnitude
    }

    private func monthCard(_ month: MonthSummary, _ ctx: CardContext) -> some View {
        Section {
            NavigationLink {
                TransactionListView()
            } label: {
                HStack(alignment: .top) {
                    metric("Income", Money.format(month.income, currencyCode: ctx.currencyCode), color: Theme.positive)
                    Spacer()
                    metric("Spending", Money.format(month.expense, currencyCode: ctx.currencyCode), color: .primary)
                    Spacer()
                    metric("Net", Money.format(month.net, currencyCode: ctx.currencyCode),
                           color: month.net < 0 ? Theme.negative : Theme.positive,
                           spoken: AmountSpeech.signed(month.net, currencyCode: ctx.currencyCode))
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(Date().formatted(.dateTime.month(.wide).year()))
                .accessibilityIdentifier("dashboard.card.month")
        }
    }

    /// `spoken` overrides what VoiceOver reads for the value (e.g. "negative $12.00" for a net).
    private func metric(_ title: String, _ value: String, color: Color, spoken: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(spoken ?? value)")
    }

    private func upcomingCard(_ items: [DashboardSnapshot.UpcomingItem], _ ctx: CardContext) -> some View {
        Section {
            if items.isEmpty {
                Text("Nothing due in the next \(DashboardSnapshot.upcomingDays) days.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items.prefix(5)) { item in
                    HStack(spacing: 12) {
                        CategoryBadge(
                            category: item.rule.categoryId.flatMap { id in ctx.categories.first(where: { $0.id == id }) },
                            type: item.rule.type,
                            size: 32
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.rule.name.isEmpty ? item.rule.merchant : item.rule.name)
                                .lineLimit(2)
                            Text(Self.relativeDay(item.date))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        SignedAmountText(amount: item.rule.amount, type: item.rule.type, currencyCode: ctx.currencyCode)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            NavigationLink {
                RecurringListView()
            } label: {
                Text("All recurring")
                    .foregroundStyle(.tint)
            }
        } header: {
            Text("Upcoming · next \(DashboardSnapshot.upcomingDays) days")
                .accessibilityIdentifier("dashboard.card.upcoming")
        }
    }

    private func topCategoriesCard(_ spends: [DashboardSnapshot.CategorySpend], _ ctx: CardContext) -> some View {
        Section {
            if spends.isEmpty {
                Text("No spending yet this month.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(spends) { spend in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            CategoryIcon(category: spend.category, size: 28)
                            Text(spend.category.name)
                                .lineLimit(2)
                            Spacer()
                            Text(Money.format(spend.spent, currencyCode: ctx.currencyCode))
                                .monospacedDigit()
                        }
                        ProgressView(value: min(max(spend.barFraction, 0), 1))
                            .tint(Theme.category(spend.category.colorHex, scheme: colorScheme))
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            }
            NavigationLink {
                BudgetsView()
            } label: {
                Text("Budgets")
                    .foregroundStyle(.tint)
            }
        } header: {
            Text("Top spending this month")
                .accessibilityIdentifier("dashboard.card.topCategories")
        }
    }

    /// Non-archived accounts in view (the person filter), in list order.
    private var accountsInView: [AccountRecord] {
        let ids = accounts.ids(for: activeFilter)
        return accounts.filter { !$0.isArchived && (ids?.contains($0.id) ?? true) }
    }

    private var investmentsInView: [AccountRecord] { accountsInView.filter { $0.accountType == .investment } }

    /// Net worth (every account in view, investments included) and the other accounts' rows.
    private func accountsCard(_ snapshot: DashboardSnapshot, _ ctx: CardContext) -> some View {
        // Only the accounts in view: the snapshot's balances / net worth were computed for exactly these.
        let netWorth = snapshot.netWorth
        let others = ctx.otherAccounts
        return Section {
            NavigationLink(value: AccountRoute.list) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Net worth")
                            .font(.headline)
                        Spacer()
                        Text(Money.format(netWorth, currencyCode: ctx.currencyCode))
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(netWorth < 0 ? Theme.negative : Color.primary)
                    }
                    if let caption = InvestmentCaption.text(snapshot.netWorthSummary) {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(["Net worth, \(AmountSpeech.signed(netWorth, currencyCode: ctx.currencyCode))",
                                     InvestmentCaption.text(snapshot.netWorthSummary)].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("dashboard.netWorth")
            }
            ForEach(others) { account in
                NavigationLink(value: AccountRoute.detail(account.id)) {
                    AccountRow(
                        account: account,
                        balance: snapshot.balances[account.id] ?? account.openingBalance,
                        currencyCode: ctx.currencyCode,
                        ownerLabel: ctx.ownerLabels[account.id]
                    )
                }
            }
        } header: {
            // A literal (localized) header, like the other cards: a String header read differently.
            Text(ctx.filterIsEveryone ? "Accounts" : "Accounts · \(ctx.personName)")
                .accessibilityIdentifier("dashboard.card.accounts")
        }
    }

    /// Investments in view with their values' dates, and Update Values (PORTFOLIO.md §6.4). Shown
    /// only when a non-archived investment account is in view.
    private func investmentsCard(_ snapshot: DashboardSnapshot, _ ctx: CardContext) -> some View {
        Section {
            HStack {
                Text("Total")
                    .font(.headline)
                Spacer()
                Text(Money.format(snapshot.netWorthSummary.investments, currencyCode: ctx.currencyCode))
                    .font(.headline)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("dashboard.investmentsTotal")
            ForEach(ctx.investments) { account in
                NavigationLink(value: AccountRoute.detail(account.id)) {
                    AccountRow(
                        account: account,
                        balance: snapshot.balances[account.id] ?? account.openingBalance,
                        currencyCode: ctx.currencyCode,
                        ownerLabel: ctx.ownerLabels[account.id],
                        asOf: snapshot.anchors[account.id].map { "as of \(ValueDates.short($0.date))" } ?? "No value entered"
                    )
                }
            }
            Button {
                isUpdatingValues = true
            } label: {
                Label("Update Values", systemImage: "square.and.pencil")
            }
            .accessibilityIdentifier("dashboard.updateValues")
        } header: {
            Text(ctx.filterIsEveryone ? "Investments" : "Investments · \(ctx.personName)")
                .accessibilityIdentifier("dashboard.card.investments")
        }
    }

    // MARK: Helpers

    static func relativeDay(_ date: Date, calendar: Calendar = DashboardSnapshot.calendar) -> String {
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

#Preview {
    NavigationStack { DashboardView() }
        .modelContainer(PersistenceController.preview)
}
