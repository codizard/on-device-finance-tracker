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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var modelContext
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var rules: [RecurringRuleRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    /// Automatic backup's state for the calm line (AB-14).
    @ObservedObject private var autoBackup = AutoBackupModel.shared
    @Query private var valuations: [ValuationRecord]
    @Query private var holdings: [HoldingRecord]

    @State private var isPresentingEntry = false
    /// Household view (Everyone / Me / Partner), shared with Transactions and Reports.
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    @State private var isScanningReceipt = false
    /// Update Balances (Accounts card) / Update Values (Investments card) for the accounts in view (A2).
    @State private var updating: UpdateRequest?
    @State private var isEditingLayout = false
    /// Read only: the stored value is never written back here (DASH-11), only by the editor.
    @AppStorage(DashboardLayoutStore.key) private var layoutJSON: String?
    /// REVIEW1: which month's review was opened. Read only here (written by `MonthReviewView`).
    @AppStorage(MonthReviewNotice.seenKey) private var monthReviewSeen: String?
    /// MOVE1: the empty state's "Move from another app" line was hidden. Read only here (written by the checklist).
    @AppStorage(MoveChecklistNotice.dismissedKey) private var moveLineDismissed = false
    /// The welcome card shows on an empty store until the user taps its ✕ (then it stays hidden).
    @AppStorage("dashboard.welcomeDismissed") private var welcomeDismissed = false
    /// The snapshot maps every record and runs FinanceCore; recompute only when data or the day changes.
    @State private var snapshotCache = RenderCache<SnapshotKey, DashboardSnapshot>()
    /// P3's optional Performance card: gains and allocation of the investments in view (only built
    /// when the card is shown).
    @State private var performanceCache = RenderCache<PerformanceKey, InvestmentPerformanceSnapshot>()
    /// FORECAST1's optional Cash ahead card (30 days; only built when the card is shown).
    @State private var cashAheadCache = RenderCache<CashAheadView.Key, CashForecast?>()
    /// Cash ahead's floor: read only (written by the Cash ahead screen's floor sheet).
    @AppStorage(CashAheadFloor.key) private var cashAheadFloorText: String?
    /// SUBS1's optional Subscriptions card (only built when the card is shown).
    @State private var subscriptionsCache = RenderCache<SubscriptionsView.Key, SubscriptionList>()
    /// Subscriptions' "Not a subscription" list: read only (written by the Subscriptions screen).
    @AppStorage(SubscriptionsHidden.key) private var hiddenSubscriptionsJSON: String?
    /// HOUSE1's optional Household card (this month, both people; only built when the card is shown).
    @State private var householdCache = RenderCache<HouseholdData.Key, HouseholdReport>()

    struct PerformanceKey: Equatable {
        let accounts: Int
        let valuations: Int
        let holdings: Int
        let filter: PersonFilter
    }

    struct SnapshotKey: Equatable {
        let transactions: Int
        let accounts: Int
        let categories: Int
        let rules: Int
        let valuations: Int
        /// "This month" / "today" / upcoming window move with the calendar day.
        let day: Date
        let filter: PersonFilter
        /// INSIGHT1's thresholds scale with the currency.
        let currencyCode: String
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
        /// Non-archived non-investment accounts in view, most money first (debts last).
        let otherAccounts: [AccountRecord]
        /// The same accounts grouped Cash & credit, Property, Loans (each most money first): the order
        /// of the card's Update Balances sheet (§7.2).
        let otherAccountsBySection: [AccountRecord]
        /// Non-archived investment accounts in view, most money first.
        let investments: [AccountRecord]
        /// Owner labels on rows (Everyone in a household only).
        let ownerLabels: [UUID: String]
        /// P3 Performance card's numbers (nil while the card is hidden).
        let performance: InvestmentPerformanceSnapshot?
        /// FORECAST1 Cash ahead card's forecast (nil while the card is hidden or no cash account is in view).
        let cashAhead: CashForecast?
        /// SUBS1 Subscriptions card's list (nil while the card is hidden).
        let subscriptions: SubscriptionList?
        /// HOUSE1 Household card's month (nil while the card is hidden or no partner name is set).
        let household: HouseholdReport?
        /// The toolbar's person filter: shown only in a household, with the partner's name.
        let isHousehold: Bool
        let partnerName: String?
    }

    /// Accounts and investments cards show this many rows, then "See all (N)".
    static let accountsShown = 3

    private func cardContext(_ snapshot: DashboardSnapshot, showsPerformance: Bool, showsCashAhead: Bool,
                             showsSubscriptions: Bool, showsHousehold: Bool) -> CardContext {
        let filter = activeFilter
        let partnerName = settingsRows.first?.partnerName
        // Most money first, debts last (FinanceCore); equal balances keep the list order.
        let listed = accountsInView
        let byId = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let inView = Balances.orderedByBalance(listed.map(\.id), balances: snapshot.balances).compactMap { byId[$0] }
        let showOwners = filter == .everyone && accounts.isHousehold
        return CardContext(
            currencyCode: currencyCode,
            categories: categories,
            hasTransactions: !transactions.isEmpty,
            filterIsEveryone: filter == .everyone,
            personName: Household.label(for: filter, partnerName: partnerName),
            otherAccounts: inView.filter { $0.accountType != .investment },
            otherAccountsBySection: NetWorthSection.allCases.filter { $0 != .investments }.flatMap { section in
                inView.filter { NetWorthSection.of($0.toDomain()) == section }
            },
            investments: inView.filter { $0.accountType == .investment },
            ownerLabels: showOwners
                ? Dictionary(inView.map { ($0.id, Household.label(for: $0.owner, partnerName: partnerName)) },
                             uniquingKeysWith: { a, _ in a })
                : [:],
            performance: showsPerformance ? performance(investments: inView.filter { $0.accountType == .investment }) : nil,
            cashAhead: showsCashAhead ? cashAhead() : nil,
            subscriptions: showsSubscriptions ? subscriptions() : nil,
            household: showsHousehold && Household.partnerNameIfSet(partnerName) != nil ? household() : nil,
            isHousehold: accounts.isHousehold,
            partnerName: partnerName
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
            filter: activeFilter,
            currencyCode: currencyCode
        )
        let snapshot = snapshotCache.value(for: key) {
            // The person filter applies once, here: everything below is computed for the accounts
            // (and their transactions and recurring rules) in view.
            DashboardSnapshot.inView(activeFilter, transactions: transactions, accounts: accounts,
                                     categories: categories, rules: rules, valuations: valuations,
                                     currencyCode: currencyCode)
        }

        let layout = DashboardLayout.decode(layoutJSON)
        let context = cardContext(snapshot, showsPerformance: layout.visibleCards.contains(.performance),
                                  showsCashAhead: layout.visibleCards.contains(.cashAhead),
                                  showsSubscriptions: layout.visibleCards.contains(.subscriptions),
                                  showsHousehold: layout.visibleCards.contains(.household))

        List {
            // Automatic backup's calm line (AB-14): not a card, never dismissible, only when it matters.
            if let line = autoBackup.dashboardLine {
                Section {
                    NavigationLink(value: AutoBackupRoute.settings) {
                        Label(line, systemImage: "externaldrive.badge.exclamationmark")
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("dashboard.autoBackupLine")
                }
            }
            // REVIEW1's calm line on the 1st–5th, until that month's review is opened: not a card.
            if let reviewMonth = MonthReview.readyLineMonth(now: Date(), calendar: DashboardSnapshot.calendar,
                                                            seen: monthReviewSeen,
                                                            lastMonthHasActivity: snapshot.lastMonthHasActivity) {
                Section {
                    NavigationLink {
                        MonthReviewView(month: reviewMonth)
                    } label: {
                        Label("\(reviewMonth.formatted(.dateTime.month(.wide))) in review is ready", systemImage: "calendar")
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("dashboard.monthReviewLine")
                }
            }
            // SORT1's calm line: only from 5 uncategorized transactions; it goes away only by sorting them.
            if snapshot.uncategorizedCount >= DashboardSnapshot.sortLineMinimum {
                Section {
                    NavigationLink {
                        SortUncategorizedView()
                    } label: {
                        Label("\(snapshot.uncategorizedCount.formatted()) transactions have no category — sort them",
                              systemImage: "tray.full")
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("dashboard.sortLine")
                }
            }
            if !context.hasTransactions && !welcomeDismissed {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Welcome to My Private Tally")
                                .font(.headline)
                                .accessibilityIdentifier("dashboard.welcome")
                            Text("Everything stays on this iPhone. Tap + to add your first transaction and see your month at a glance.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        // A quiet ✕ so the greeting never keeps the top of the Dashboard for good.
                        Button {
                            withAnimation { welcomeDismissed = true }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss welcome")
                        .accessibilityIdentifier("dashboard.welcomeDismiss")
                    }
                    .padding(.vertical, 4)
                    if !moveLineDismissed {
                        // MOVE1: the move checklist, for a household arriving from Monarch, Mint, YNAB, …
                        NavigationLink(value: MoveRoute.checklist) {
                            Label("Moving from Monarch, Mint or another app? Bring your data in, step by step",
                                  systemImage: "list.number")
                                .font(.subheadline)
                        }
                        .accessibilityIdentifier("dashboard.moveLine")
                    }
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
        // Room at the bottom so the last row rests clear of the floating "+" (56pt + 20pt padding).
        .contentMargins(.bottom, 76, for: .scrollContent)
        .overlay(alignment: .bottomTrailing) { addButton }
        .navigationTitle("Dashboard")
        .accountDestinations()
        .moveDestinations()
        .navigationDestination(for: AutoBackupRoute.self) { _ in SettingsView(scrollToAutoBackup: true) }
        .toolbar {
            // No "+" here: the Add tab is the one way to add (one way to do a thing).
            // Reads the context computed above, never a @Query (same rule as the cards).
            if context.isHousehold {
                ToolbarItem(placement: .primaryAction) {
                    PersonFilterMenu(filter: $personFilter, partnerName: context.partnerName)
                }
            }
        }
        .sheet(isPresented: $isPresentingEntry) {
            TransactionEntryView()
        }
        .sheet(isPresented: $isScanningReceipt) {
            TransactionEntryView(startsWithScan: true)
        }
        .sheet(item: $updating) { request in
            ValueUpdateSheet(accountIds: request.accountIds)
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
            quickAddCard
        case .month:
            monthCard(snapshot.month, ctx)
        case .comparison:
            if ctx.hasTransactions { comparisonCard(snapshot.comparison, ctx) }
        case .upcoming:
            upcomingCard(snapshot.upcoming, reminders: snapshot.dueReminders, ctx)
        case .topCategories:
            topCategoriesCard(snapshot.topCategories, ctx)
        case .accounts:
            accountsCard(snapshot, ctx)
        case .investments:
            if !ctx.investments.isEmpty { investmentsCard(snapshot, ctx) }
        case .performance:
            if let performance = ctx.performance, performance.allocation.accountsCovered > 0 {
                performanceCard(performance, ctx)
            }
        case .cashAhead:
            if let forecast = ctx.cashAhead { cashAheadCard(forecast, ctx) }
        case .subscriptions:
            if let list = ctx.subscriptions, !list.items.isEmpty { subscriptionsCard(list, ctx) }
        case .whatChanged:
            if !snapshot.insights.isEmpty { whatChangedCard(snapshot.insights, ctx) }
        case .household:
            if let report = ctx.household { householdCard(report, ctx) }
        }
    }

    /// The floating "+" button: the prominent, always-reachable way to add a transaction by hand
    /// (F1 — the old full-width button sat mid-list and scrolled away). Fixed bottom-trailing, over
    /// the content. Keeps the `dashboard.addTransaction` identifier.
    private var addButton: some View {
        Button {
            isPresentingEntry = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Theme.accent(accentChoice), in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)
        }
        .accessibilityLabel("Add Transaction")
        .accessibilityHint("Add a transaction by hand")
        .accessibilityIdentifier("dashboard.addTransaction")
        .padding(.trailing, 20)
        .padding(.bottom, 20)
    }

    /// The quick-add card (card id `scanReceipt`, pinned): Scan Receipt (Capture → Confirm → Done).
    /// Adding by hand is the floating "+" button and the Add tab — not a second button here.
    private var quickAddCard: some View {
        Section {
            // Dark mode: the bordered fill (accent at a low opacity) is faint on black, so the
            // button is the filled accent style there.
            if colorScheme == .dark {
                scanReceiptButton.prominentButton(accentChoice)
            } else {
                scanReceiptButton.buttonStyle(.bordered)
            }
        }
    }

    private var scanReceiptButton: some View {
        Button {
            isScanningReceipt = true
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    // The camera icon left too little width: the title broke mid-word
                    // ("Sca n Recei…"). Title only, wrapping between words.
                    Text("Scan Receipt")
                } else {
                    Label("Scan Receipt", systemImage: "camera.fill")
                }
            }
            .font(.headline)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .accessibilityLabel("Scan Receipt")
        .accessibilityHint("Photograph a receipt to add a transaction")
        .accessibilityIdentifier("dashboard.scanReceipt")
        .padding(.vertical, 2)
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
        let isAX = dynamicTypeSize.isAccessibilitySize

        // Each amount and percent stays on one line (shrinking if needed) so a number never breaks
        // mid-digit ("$3,12 / 4.85"). At accessibility sizes the two columns stack full-width.
        let current = VStack(alignment: .leading, spacing: 4) {
            Text("This month so far")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Money.format(comparison.currentExpense, currencyCode: ctx.currencyCode))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        let change = VStack(alignment: isAX ? .leading : .trailing, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: arrow)
                    .accessibilityHidden(true)
                Text(Self.changeText(comparison))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .font(.headline)
            .foregroundStyle(trendColor)
            Text("vs \(Money.format(comparison.previousExpense, currencyCode: ctx.currencyCode)) last month")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }

        return Section {
            Group {
                if isAX {
                    VStack(alignment: .leading, spacing: 10) { current; change }
                } else {
                    HStack(alignment: .firstTextBaseline) { current; Spacer(); change }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.comparisonSpeech(comparison, currencyCode: ctx.currencyCode))

            ForEach(comparison.movers) { mover in
                let name = HStack(spacing: 10) {
                    if let category = mover.category {
                        CategoryIcon(category: category, size: 28)
                    } else {
                        CategoryBadge(category: nil, size: 28)
                    }
                    Text(mover.category?.name ?? "Uncategorized")
                        .lineLimit(2)
                }
                // One line, shrinking if needed: the amount never breaks mid-number ("$2 / 02.86").
                let amount = HStack(spacing: 4) {
                    Image(systemName: mover.delta > 0 ? "arrow.up" : "arrow.down")
                        .font(.caption)
                        .accessibilityHidden(true)
                    Text(Money.format(abs(mover.delta), currencyCode: ctx.currencyCode))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(mover.delta > 0 ? Theme.negative : Theme.positive)
                Group {
                    if isAX {
                        // Name over amount: side by side left neither enough width.
                        VStack(alignment: .leading, spacing: 4) { name; amount }
                    } else {
                        HStack(spacing: 10) { name; Spacer(); amount }
                    }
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

    /// INSIGHT1: up to three calm lines (FinanceCore `Insights`), the same as Reports shows under
    /// this month's categories. Text only: nothing to tap.
    private func whatChangedCard(_ insights: [SpendingInsight], _ ctx: CardContext) -> some View {
        Section {
            InsightRows(insights: insights, currencyCode: ctx.currencyCode)
        } header: {
            Text("What changed")
                .accessibilityIdentifier("dashboard.card.whatChanged")
        } footer: {
            Text(InsightRows.footer)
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
                let income = metric("Income", Money.format(month.income, currencyCode: ctx.currencyCode), color: Theme.positive)
                let spending = metric("Spending", Money.format(month.expense, currencyCode: ctx.currencyCode), color: .primary)
                let net = metric("Net", Money.format(month.net, currencyCode: ctx.currencyCode),
                                 color: month.net < 0 ? Theme.negative : Theme.positive,
                                 spoken: AmountSpeech.signed(month.net, currencyCode: ctx.currencyCode))
                // At accessibility sizes three columns cut the words and amounts ("In- come $6,30…"):
                // one metric per line.
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) { income; spending; net }
                        .padding(.vertical, 4)
                } else {
                    HStack(alignment: .top) { income; Spacer(); spending; Spacer(); net }
                        .padding(.vertical, 4)
                }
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

    private func upcomingCard(_ items: [DashboardSnapshot.UpcomingItem], reminders: [DashboardSnapshot.DueReminder],
                              _ ctx: CardContext) -> some View {
        Section {
            // "Remind me" rules record nothing until marked paid: say so where the user looks (F1 bug:
            // a reminder looked like missing spending).
            ForEach(reminders.prefix(Self.remindersShown)) { reminder in
                dueReminderRow(reminder, ctx)
            }
            if reminders.count > Self.remindersShown {
                NavigationLink {
                    RecurringListView()
                } label: {
                    Text("\(reminders.count - Self.remindersShown) more due")
                        .foregroundStyle(.tint)
                }
            }
            if items.isEmpty && reminders.isEmpty {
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
                            Text(item.rule.mode == .remind ? "\(Self.relativeDay(item.date)) · Reminder" : Self.relativeDay(item.date))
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

    static let remindersShown = 3

    /// A due reminder: what it is, that it is not counted yet, and Mark paid (records it, the same
    /// write as Recurring → Due now).
    @ViewBuilder
    private func dueReminderRow(_ reminder: DashboardSnapshot.DueReminder, _ ctx: CardContext) -> some View {
        let rule = reminder.rule
        let name = rule.name.isEmpty ? rule.merchant : rule.name
        let due = reminder.count > 1
            ? "\(reminder.count) due, oldest \(Self.relativeDay(reminder.date))"
            : "Due \(Self.relativeDay(reminder.date))"
        let info = HStack(spacing: 12) {
            CategoryBadge(
                category: rule.categoryId.flatMap { id in ctx.categories.first(where: { $0.id == id }) },
                type: rule.type,
                size: 32
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .lineLimit(2)
                Text("\(due) · not counted until you mark it paid")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            SignedAmountText(amount: rule.amount, type: rule.type, currencyCode: ctx.currencyCode)
        }
        .accessibilityElement(children: .combine)
        let button = Button("Mark paid") { markPaid(reminder) }
            .buttonStyle(.bordered)
            .accessibilityLabel("Mark \(name) paid")
            .accessibilityIdentifier("dashboard.markPaid")
        // The button on its own line: next to the amount it squeezed the explanation into a column.
        VStack(alignment: .leading, spacing: 8) {
            info
            if let alreadySaved = reminder.alreadySaved {
                // Like the entry form's warning: informs before the tap, never blocks Mark paid.
                DuplicateNoteLabel(text: alreadySaved + " Mark paid adds another one.")
                    .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 44)
                    .accessibilityIdentifier("dashboard.markPaidDuplicate")
            }
            button.padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 44)
        }
        .padding(.vertical, 2)
    }

    /// Records the reminder's oldest due occurrence (`RecurringProcessor.markPaid`, the one write path
    /// for Mark paid). The record is fetched here, on the tap, not read from a @Query in the card.
    private func markPaid(_ reminder: DashboardSnapshot.DueReminder) {
        let id = reminder.rule.id
        guard let record = (try? modelContext.fetch(FetchDescriptor<RecurringRuleRecord>()))?.first(where: { $0.id == id })
        else { return }
        RecurringProcessor.markPaid(record, occurrence: reminder.date, context: modelContext)
    }

    private func topCategoriesCard(_ spends: [DashboardSnapshot.CategorySpend], _ ctx: CardContext) -> some View {
        Section {
            if spends.isEmpty {
                Text("No spending yet this month.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(spends) { spend in
                    VStack(alignment: .leading, spacing: 6) {
                        NameAmountLayout {
                            HStack(spacing: 10) {
                                if let category = spend.category {
                                    CategoryIcon(category: category, size: 28)
                                } else {
                                    CategoryBadge(category: nil, size: 28)
                                }
                                Text(spend.category?.name ?? Reports.uncategorizedName)
                                    .lineLimit(2)
                            }
                        } amount: {
                            Text(Money.format(spend.spent, currencyCode: ctx.currencyCode))
                                .monospacedDigit()
                        }
                        ProgressView(value: min(max(spend.barFraction, 0), 1))
                            .tint(Theme.category(spend.category?.colorHex ?? Reports.uncategorizedColorHex, scheme: colorScheme))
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

    /// Net worth (every account in view, investments included), the cash & credit total when there
    /// are investments too, and the top accounts by balance with "See all (N)".
    private func accountsCard(_ snapshot: DashboardSnapshot, _ ctx: CardContext) -> some View {
        // Only the accounts in view: the snapshot's balances / net worth were computed for exactly these.
        let netWorth = snapshot.netWorth
        let others = ctx.otherAccounts
        return Section {
            NavigationLink(value: AccountRoute.list) {
                VStack(alignment: .leading, spacing: 2) {
                    NameAmountLayout {
                        Text("Net worth")
                            .font(.headline)
                    } amount: {
                        Text(Money.format(netWorth, currencyCode: ctx.currencyCode))
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(netWorth < 0 ? Theme.negative : Color.primary)
                    }
                    if let assetsDebts = AssetsDebtsCaption.text(snapshot.netWorthSummary, currencyCode: ctx.currencyCode) {
                        Text(assetsDebts)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("dashboard.assetsDebts")
                    }
                    if let caption = InvestmentCaption.text(snapshot.netWorthSummary) {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    netWorthTrend(snapshot.netWorthPoints, ctx)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(["Net worth, \(AmountSpeech.signed(netWorth, currencyCode: ctx.currencyCode))",
                                     AssetsDebtsCaption.spoken(snapshot.netWorthSummary, currencyCode: ctx.currencyCode),
                                     InvestmentCaption.text(snapshot.netWorthSummary),
                                     TrendText.change(snapshot.netWorthPoints, currencyCode: ctx.currencyCode)]
                    .compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("dashboard.netWorth")
            }
            // Without investments the net worth already is this total: one number, not two.
            if !ctx.investments.isEmpty && !others.isEmpty {
                totalRow(snapshot.netWorthSummary.cashAndCredit, ctx, identifier: "dashboard.accountsTotal")
            }
            ForEach(others.prefix(Self.accountsShown)) { account in
                NavigationLink(value: AccountRoute.detail(account.id)) {
                    AccountRow(
                        account: account,
                        balance: snapshot.balances[account.id] ?? account.openingBalance,
                        currencyCode: ctx.currencyCode,
                        ownerLabel: ctx.ownerLabels[account.id],
                        asOf: AccountRow.asOfText(isInvestment: false, anchor: snapshot.anchors[account.id],
                                                  latestTransaction: snapshot.latestTransactionDates[account.id])
                    )
                }
            }
            if others.count > Self.accountsShown {
                seeAllLink(others.count, identifier: "dashboard.accounts.seeAll")
            }
        } header: {
            // A2 (§7.2): Update → Update Balances for every non-investment account in view.
            if others.isEmpty {
                accountsHeader(ctx, count: others.count)
            } else {
                UpdateSectionHeader(hint: "Opens Update Balances for the accounts in view",
                                    identifier: "dashboard.updateBalances") {
                    updating = UpdateRequest(accountIds: ctx.otherAccountsBySection.map(\.id))
                } title: {
                    accountsHeader(ctx, count: others.count)
                }
            }
        }
    }

    /// A literal (localized) header, like the other cards: a String header read differently.
    private func accountsHeader(_ ctx: CardContext, count: Int) -> some View {
        Text(ctx.filterIsEveryone ? "Accounts (\(count))" : "Accounts · \(ctx.personName) (\(count))")
            .accessibilityIdentifier("dashboard.card.accounts")
    }

    /// The Net worth row's trend (ACC-7): the change in words and a small sparkline of the same
    /// series as the Accounts page (accounts in view). Nothing with fewer than two points: the
    /// Accounts page says when the chart starts. At accessibility sizes the line sits under the text.
    @ViewBuilder
    private func netWorthTrend(_ points: [BalancePoint], _ ctx: CardContext) -> some View {
        if let change = TrendText.change(points, currencyCode: ctx.currencyCode) {
            let text = Text(change)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dashboard.netWorthChange")
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    text
                    NetWorthSparkline(points: points).frame(height: 36)
                }
            } else {
                HStack(spacing: 12) {
                    text
                    Spacer(minLength: 8)
                    NetWorthSparkline(points: points).frame(width: 96, height: 28)
                }
            }
        }
    }

    /// "Total  $12,345.00" — the first row of the Investments card and of Accounts with investments.
    private func totalRow(_ total: Decimal, _ ctx: CardContext, identifier: String) -> some View {
        NameAmountLayout {
            Text("Total")
                .font(.headline)
        } amount: {
            Text(Money.format(total, currencyCode: ctx.currencyCode))
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(total < 0 ? Theme.negative : Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Total, \(AmountSpeech.signed(total, currencyCode: ctx.currencyCode))")
        .accessibilityIdentifier(identifier)
    }

    /// "See all (7)" → the Accounts list (every account, sorted the same way).
    private func seeAllLink(_ count: Int, identifier: String) -> some View {
        NavigationLink(value: AccountRoute.list) {
            Text("See all (\(count))")
                .foregroundStyle(.tint)
        }
        .accessibilityIdentifier(identifier)
    }

    /// Investments in view with their values' dates, and Update Values (PORTFOLIO.md §6.4). Shown
    /// only when a non-archived investment account is in view.
    private func investmentsCard(_ snapshot: DashboardSnapshot, _ ctx: CardContext) -> some View {
        Section {
            totalRow(snapshot.netWorthSummary.investments, ctx, identifier: "dashboard.investmentsTotal")
            ForEach(ctx.investments.prefix(Self.accountsShown)) { account in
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
            if ctx.investments.count > Self.accountsShown {
                seeAllLink(ctx.investments.count, identifier: "dashboard.investments.seeAll")
            }
        } header: {
            // ACC-12: the header's Update is the card's only Update control (the in-card "Update
            // Values" row moved here with its id).
            UpdateSectionHeader(hint: "Opens Update Values for the investments in view",
                                identifier: "dashboard.updateValues") {
                updating = UpdateRequest(accountIds: ctx.investments.map(\.id))
            } title: {
                Text(ctx.filterIsEveryone
                     ? "Investments (\(ctx.investments.count))"
                     : "Investments · \(ctx.personName) (\(ctx.investments.count))")
                    .accessibilityIdentifier("dashboard.card.investments")
            }
        }
    }

    /// The investments in view: gains (N of M) and allocation of their latest positions (cached).
    private func performance(investments: [AccountRecord]) -> InvestmentPerformanceSnapshot {
        let key = PerformanceKey(accounts: DataSignature.accounts(accounts), valuations: DataSignature.valuations(valuations),
                                 holdings: DataSignature.holdings(holdings), filter: activeFilter)
        return performanceCache.value(for: key) {
            InvestmentPerformanceSnapshot(accounts: investments.toDomain(), valuations: valuations.toDomain(),
                                          holdings: holdings.filter { !$0.isGone }.toDomain(),
                                          calendar: DashboardSnapshot.calendar)
        }
    }

    /// P3 "Investment performance" (optional, off by default): the unrealized gain of the latest
    /// positions in view (only from the files' cost basis) and their allocation in text.
    private func performanceCard(_ p: InvestmentPerformanceSnapshot, _ ctx: CardContext) -> some View {
        Section {
            GainSummaryRow(summary: p.summary, currencyCode: ctx.currencyCode, source: p.datesText,
                           identifier: "dashboard.performanceGain")
            AllocationRows(allocation: p.allocation, currencyCode: ctx.currencyCode,
                           identifier: "dashboard.allocationRow")
            if let note = p.coverageNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(ctx.filterIsEveryone ? "Investment performance" : "Investment performance · \(ctx.personName)")
                .accessibilityIdentifier("dashboard.card.performance")
        }
    }

    /// The next 30 days of the cash accounts in view (cached; FinanceCore `CashForecast`).
    private func cashAhead() -> CashForecast? {
        let now = Date()
        let calendar = DashboardSnapshot.calendar
        let floor = CashAheadFloor.decode(cashAheadFloorText)
        let key = CashAheadView.Key(accounts: DataSignature.accounts(accounts),
                                    transactions: DataSignature.transactions(transactions),
                                    valuations: DataSignature.valuations(valuations), rules: DataSignature.rules(rules),
                                    horizon: CashForecast.Horizon.days30.rawValue, floor: floor, filter: activeFilter,
                                    minute: calendar.dateInterval(of: .minute, for: now)?.start ?? now)
        return cashAheadCache.value(for: key) {
            CashAheadData.forecast(filter: activeFilter, accounts: accounts, transactions: transactions,
                                   valuations: valuations, rules: rules, horizon: CashForecast.Horizon.days30.rawValue,
                                   floor: floor, now: now, calendar: calendar)
        }
    }

    /// FORECAST1 "Cash ahead" (optional, off by default): the lowest projected balance of the next 30
    /// days, its warnings and a small line; opens the Cash ahead screen.
    private func cashAheadCard(_ forecast: CashForecast, _ ctx: CardContext) -> some View {
        let money: (Decimal) -> String = { Money.format($0, currencyCode: ctx.currencyCode) }
        return Section {
            NavigationLink {
                CashAheadView()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(forecast.lowestText(money: money, calendar: DashboardSnapshot.calendar))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("dashboard.cashAheadLowest")
                    ForEach(forecast.warnings(typical: false, money: money, calendar: DashboardSnapshot.calendar),
                            id: \.self) { line in
                        CashAheadWarningLabel(warning: line)
                    }
                    CashAheadChart(forecast: forecast, showsTypical: false, currencyCode: ctx.currencyCode,
                                   height: 60, compact: true)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(ctx.filterIsEveryone ? "Cash ahead · 30 days" : "Cash ahead · 30 days · \(ctx.personName)")
                .accessibilityIdentifier("dashboard.card.cashAhead")
        }
    }

    /// The subscriptions of the accounts in view (cached; FinanceCore `SubscriptionFinder`).
    private func subscriptions() -> SubscriptionList {
        let key = SubscriptionsView.Key(transactions: DataSignature.transactions(transactions),
                                        rules: DataSignature.rules(rules), accounts: DataSignature.accounts(accounts),
                                        hidden: hiddenSubscriptionsJSON, filter: activeFilter,
                                        day: DashboardSnapshot.calendar.startOfDay(for: Date()))
        return subscriptionsCache.value(for: key) {
            SubscriptionsData.list(filter: activeFilter, accounts: accounts, transactions: transactions, rules: rules,
                                   hiddenJSON: hiddenSubscriptionsJSON)
        }
    }

    /// SUBS1 "Subscriptions" (optional, off by default): the monthly total, the latest price changes
    /// and how many look cancelled; opens the Subscriptions screen.
    private func subscriptionsCard(_ list: SubscriptionList, _ ctx: CardContext) -> some View {
        let money: (Decimal) -> String = { Money.format($0, currencyCode: ctx.currencyCode) }
        let counted = list.items.count - list.cancelledCount
        let changes = list.items.compactMap { $0.priceChangeText(money: money, calendar: DashboardSnapshot.calendar) }
        return Section {
            NavigationLink {
                SubscriptionsView()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(money(list.monthlyTotal)) a month · \(counted == 1 ? "1 subscription" : "\(counted) subscriptions")")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("dashboard.subscriptionsTotal")
                    ForEach(changes.prefix(2), id: \.self) { line in
                        Label(line, systemImage: "arrow.up.arrow.down")
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                    }
                    if list.cancelledCount > 0 {
                        Text(list.cancelledCount == 1 ? "1 looks cancelled" : "\(list.cancelledCount) look cancelled")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(ctx.filterIsEveryone ? "Subscriptions" : "Subscriptions · \(ctx.personName)")
                .accessibilityIdentifier("dashboard.card.subscriptions")
        }
    }

    /// This month for both people (cached; FinanceCore `HouseholdReport`). Every account and
    /// transaction: the card is about the two of you, so the person filter does not apply.
    private func household() -> HouseholdReport {
        let now = Date()
        let calendar = DashboardSnapshot.calendar
        let period = HouseholdPeriod.month(now)
        let key = HouseholdData.key(transactions: transactions, accounts: accounts, categories: categories,
                                    period: period, now: now, calendar: calendar)
        return householdCache.value(for: key) {
            HouseholdData.report(accounts: accounts, transactions: transactions, categories: categories,
                                 period: period, now: now, calendar: calendar)
        }
    }

    /// HOUSE1 "Household" (optional, off by default, only with a partner's name): this month's spending
    /// of Me, the partner and joint accounts, and this month's shared-costs line; opens Me & partner.
    private func householdCard(_ report: HouseholdReport, _ ctx: CardContext) -> some View {
        let money: (Decimal) -> String = { Money.format($0, currencyCode: ctx.currencyCode) }
        let partner = Household.partnerDisplayName(ctx.partnerName)
        return Section {
            NavigationLink {
                HouseholdView()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ForEach(report.columns, id: \.owner) { column in
                            metric(Household.label(for: column.owner, partnerName: ctx.partnerName),
                                   money(column.spending), color: .primary)
                            if column.owner != .joint { Spacer() }
                        }
                    }
                    if let line = report.shared.first {
                        Text(line.text(partnerName: partner, money: money))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("dashboard.householdShared")
                    }
                }
                .padding(.vertical, 2)
            }
            // On the link (the one element VoiceOver and a tap reach), not on the HStack: an id on a
            // container that isn't an element is copied onto every child (three "householdSpending"s).
            .accessibilityIdentifier("dashboard.householdSpending")
        } header: {
            Text("Household · spent this month")
                .accessibilityIdentifier("dashboard.card.household")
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
