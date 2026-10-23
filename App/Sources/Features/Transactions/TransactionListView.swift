import SwiftUI
import SwiftData
import FinanceCore

/// The single transaction list (Monarch-style): grouped by day, newest first.
/// Shown inside a NavigationStack owned by RootView (or pushed from the Dashboard) — no own stack.
struct TransactionListView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [
        SortDescriptor(\TransactionRecord.date, order: .reverse),
        SortDescriptor(\TransactionRecord.createdAt, order: .reverse),
    ])
    private var transactions: [TransactionRecord]

    @Query private var categories: [CategoryRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    // SEARCH (B3 W6): `.searchable(text: $searchText)` on the List; filtering is FinanceCore's
    // `Search.filter(_:text:context:)` (grammar in ARCHITECTURE.md, help in SearchSyntaxHelpView).
    @State private var searchText = ""
    @State private var isShowingSearchHelp = false

    @State private var isPresentingEntry = false
    @State private var pendingDelete: TransactionRecord?

    /// All | Needs review; combined (AND) with the search text.
    enum ReviewFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case needsReview = "Needs Review"
        var id: String { rawValue }
    }

    @State private var reviewFilter: ReviewFilter = .all
    /// Household view, shared with the Dashboard and Reports (only shown for a household).
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    /// Filtered + day-grouped records. Search maps every record to FinanceCore values, so it is
    /// recomputed only when the data, the search text or the filter changes (not on every render).
    @State private var sectionsCache = RenderCache<SectionsKey, VisibleSections>()

    struct SectionsKey: Equatable {
        let transactions: Int
        let categories: Int
        let accounts: Int
        let searchText: String
        let reviewFilter: ReviewFilter
        let personFilter: PersonFilter
    }

    struct VisibleSections {
        let count: Int
        let sections: [DaySection]
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Records after the review filter and search filtering, in the original (newest-first) order.
    private var visibleTransactions: [TransactionRecord] {
        let inView = transactions.inView(accounts.ids(for: activeFilter))
        let base = reviewFilter == .needsReview ? inView.filter { $0.needsReview } : inView
        return searchFiltered(base)
    }

    private func searchFiltered(_ transactions: [TransactionRecord]) -> [TransactionRecord] {
        guard isSearching else { return transactions }
        let context = SearchContext(
            accounts: accounts.toDomain(),
            categories: categories.toDomain(),
            calendar: .current
        )
        let matches = Search.filter(transactions.toDomain(), text: searchText, context: context)
        let matchingIds = Set(matches.map(\.id))
        return transactions.filter { matchingIds.contains($0.id) }
    }

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    struct DaySection: Identifiable {
        let day: Date
        let items: [TransactionRecord]
        var id: Date { day }
    }

    /// Input is already sorted newest first, so sections come out newest first too.
    static func daySections(_ records: [TransactionRecord], calendar: Calendar = .current) -> [DaySection] {
        var order: [Date] = []
        var buckets: [Date: [TransactionRecord]] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.date)
            if buckets[day] == nil {
                order.append(day)
                buckets[day] = []
            }
            buckets[day]?.append(record)
        }
        return order.map { DaySection(day: $0, items: buckets[$0] ?? []) }
    }

    static func dayTitle(_ day: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
    }

    var body: some View {
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let key = SectionsKey(
            transactions: DataSignature.transactions(transactions),
            // Search matches category and account names, and the person filter reads account owners;
            // otherwise they are not read.
            categories: isSearching ? DataSignature.categories(categories) : 0,
            accounts: isSearching || activeFilter != .everyone ? DataSignature.accounts(accounts) : 0,
            searchText: searchText,
            reviewFilter: reviewFilter,
            personFilter: activeFilter
        )
        let visible = sectionsCache.value(for: key) {
            let records = visibleTransactions
            return VisibleSections(count: records.count, sections: Self.daySections(records))
        }

        List {
            if !transactions.isEmpty {
                Section {
                    Picker("Show", selection: $reviewFilter) {
                        ForEach(ReviewFilter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            if isSearching && visible.count > 0 {
                Section {
                    Text("\(visible.count) \(visible.count == 1 ? "result" : "results")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(visible.sections) { section in
                Section(Self.dayTitle(section.day)) {
                    ForEach(section.items) { record in
                        NavigationLink {
                            TransactionDetailView(record: record)
                        } label: {
                            TransactionRow(
                                transaction: record,
                                category: record.categoryId.flatMap { categoryById[$0] },
                                account: accountById[record.accountId],
                                toAccount: record.toAccountId.flatMap { accountById[$0] },
                                currencyCode: currencyCode
                            )
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                toggleReview(record)
                            } label: {
                                if record.needsReview {
                                    Label("Reviewed", systemImage: "checkmark.circle")
                                } else {
                                    Label("Needs Review", systemImage: "circle.fill")
                                }
                            }
                            .tint(Theme.infoFill)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            // Not role: .destructive — that animates the row away before the user
                            // confirms. Deletion happens only after the confirmation dialog.
                            Button {
                                pendingDelete = record
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(Theme.negativeFill)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Merchant, >100, #tag, account:…")
        .overlay {
            if transactions.isEmpty {
                ContentUnavailableView {
                    Label("No Transactions", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Add your first expense or income to get started.")
                } actions: {
                    Button("Add Transaction") { isPresentingEntry = true }
                        .prominentButton()
                }
            } else if isSearching && visible.count == 0 {
                ContentUnavailableView.search(text: searchText)
            } else if visible.count == 0 && activeFilter != .everyone && reviewFilter == .all {
                let name = Household.label(for: activeFilter, partnerName: settingsRows.first?.partnerName)
                ContentUnavailableView(
                    "No Transactions for \(name)",
                    systemImage: "person",
                    description: Text("Transactions count for \(name) when they are on an account that belongs "
                                      + "to \(name) (More → Accounts).")
                )
            } else if visible.count == 0 && reviewFilter == .needsReview {
                ContentUnavailableView(
                    "All caught up",
                    systemImage: "checkmark.circle",
                    description: Text("No transactions need review.")
                )
            }
        }
        .navigationTitle("Transactions")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    isShowingSearchHelp = true
                } label: {
                    Label("Search Tips", systemImage: "questionmark.circle")
                }
            }
            // No "+" here: the Add tab is the one way to add (the empty state keeps its button).
            if accounts.isHousehold {
                ToolbarItem(placement: .primaryAction) {
                    PersonFilterMenu(filter: $personFilter, partnerName: settingsRows.first?.partnerName)
                }
            }
        }
        .sheet(isPresented: $isPresentingEntry) {
            TransactionEntryView()
        }
        .sheet(isPresented: $isShowingSearchHelp) {
            SearchSyntaxHelpView { example in searchText = example }
        }
        .confirmationDialog(
            "Delete this transaction?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { record in
            Button("Delete", role: .destructive) { delete(record) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("This can't be undone.")
        }
    }

    private func toggleReview(_ record: TransactionRecord) {
        guard !record.isGone else { return }
        TransactionEditing.toggleReview(record)
        try? modelContext.save()
    }

    private func delete(_ record: TransactionRecord) {
        let receiptFileName = record.receiptFileName
        modelContext.delete(record)
        if (try? modelContext.save()) != nil, let receiptFileName {
            ReceiptStore.deleteUnreferenced([receiptFileName], in: modelContext)
        }
        pendingDelete = nil
    }
}

#Preview {
    NavigationStack { TransactionListView() }
        .modelContainer(PersistenceController.preview)
}
