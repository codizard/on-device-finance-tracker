import SwiftUI
import SwiftData
import FinanceCore

/// SORT1 "Sort uncategorized": the transactions without a category (in view of the person filter, or only
/// an import's rows), grouped by folded merchant and type, biggest first (FinanceCore
/// `UncategorizedGroups`). Each group: its suggested category (the user's own history for the merchant,
/// else the built-in guess), "Choose…" (the entry form's picker) and "Skip" (for this visit). Expanding a
/// group unticks single rows. Every apply is ONE `TransactionEditing.applyBatch` of exactly the group's
/// ticked rows (only their category; never a transfer), with the BULK1 Undo banner (`undoBatch`).
/// Rendering writes nothing; this file never writes a transaction itself (verify.sh BULK1 check).
@MainActor
struct SortUncategorizedView: View {
    /// nil = every uncategorized transaction in view; else only these (the rows an import just added).
    var only: Set<UUID>? = nil

    @Environment(\.modelContext) private var modelContext

    @Query(sort: [
        SortDescriptor(\TransactionRecord.date, order: .reverse),
        SortDescriptor(\TransactionRecord.createdAt, order: .reverse),
    ])
    private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    /// Household view, shared with the Dashboard and Transactions. Read only here.
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone

    /// Uncategorized when the screen opened (the progress line's "of N").
    @State private var start: Int?
    /// Groups skipped on this visit (never stored: they come back next time).
    @State private var skipped: Set<String> = []
    /// Per group: the rows the user unticked.
    @State private var excluded: [String: Set<UUID>] = [:]
    @State private var expanded: Set<String> = []
    @State private var choosing: UncategorizedGroups.Group?
    @State private var undoOffer: BulkUndoOffer?
    @State private var report: BulkActions.Report?
    @State private var pendingReport: BulkActions.Report?
    /// A never-chosen id, so the picker shows no checkmark.
    @State private var noCategory = UUID()

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    /// What one render reads: the rows in view, their domain values and the groups.
    private struct Model {
        let records: [TransactionRecord]
        let domain: [FinanceCore.Transaction]
        let groups: [UncategorizedGroups.Group]
        var remaining: Int { groups.reduce(0) { $0 + $1.count } }
    }

    private func model() -> Model {
        let live = transactions.filter { !$0.isGone }
        let records = live.inView(accounts.ids(for: activeFilter))
        let domain = records.toDomain()
        let groups = UncategorizedGroups.groups(domain, history: live.toDomain(), categories: categories.toDomain(),
                                                only: only)
        return Model(records: records, domain: domain, groups: groups)
    }

    private func categoryName(_ id: UUID) -> String {
        categories.first { $0.id == id }?.name ?? "Uncategorized"
    }

    var body: some View {
        let model = self.model()
        let shown = model.groups.filter { !skipped.contains($0.id) }
        let recordById = Dictionary(model.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        List {
            Section {
                Text(UncategorizedGroups.progressLine(start: start ?? model.remaining, remaining: model.remaining))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("sort.progress")
            } footer: {
                Text("Grouped by merchant, however it is written. Only the category changes; transfers are never listed.")
            }
            ForEach(shown) { group in
                Section {
                    groupHeader(group, model: model)
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded.contains(group.id) },
                        set: { if $0 { expanded.insert(group.id) } else { expanded.remove(group.id) } })) {
                        ForEach(group.transactionIds, id: \.self) { id in
                            if let record = recordById[id] {
                                BulkSelectableRow(
                                    isSelected: !(excluded[group.id]?.contains(id) ?? false),
                                    row: TransactionRow(
                                        transaction: record,
                                        category: record.categoryId.flatMap { categoryById[$0] },
                                        account: accountById[record.accountId],
                                        toAccount: nil,
                                        currencyCode: currencyCode
                                    )
                                ) { toggle(id, in: group) }
                            }
                        }
                    } label: {
                        // On the label, not the DisclosureGroup: a container's identifier replaces the
                        // rows' own ids (bulk.row).
                        Text(tickedLabel(group))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("sort.expand")
                    }
                }
            }
        }
        .overlay {
            if shown.isEmpty {
                if model.groups.isEmpty {
                    ContentUnavailableView("All sorted", systemImage: "checkmark.circle",
                                           description: Text("Every transaction here has a category."))
                        .accessibilityIdentifier("sort.allSorted")
                } else {
                    ContentUnavailableView {
                        Label("Skipped the rest", systemImage: "forward")
                    } description: {
                        Text("\(BulkWords.transactions(model.remaining)) stay without a category for now.")
                    } actions: {
                        Button("Show Skipped") { skipped = [] }
                            .accessibilityIdentifier("sort.showSkipped")
                    }
                }
            }
        }
        .navigationTitle("Sort Uncategorized")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if start == nil { start = model.remaining } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let offer = undoOffer {
                BulkUndoBanner(offer: offer, onUndo: { undo(offer) }, onClose: { undoOffer = nil })
            }
        }
        .sheet(item: $choosing, onDismiss: {
            report = pendingReport
            pendingReport = nil
        }) { group in
            NavigationStack {
                EntryCategoryPicker(
                    selection: Binding(get: { noCategory }, set: { id in
                        choosing = nil
                        if let id { applyGroup(group, categoryId: id, fromSheet: true) }
                    }),
                    categories: categories,
                    type: group.type
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { choosing = nil }
                    }
                }
            }
        }
        .alert(item: $report) { report in
            Alert(title: Text(report.title), message: Text(report.message), dismissButton: .default(Text("OK")))
        }
    }

    // MARK: Group

    private func groupHeader(_ group: UncategorizedGroups.Group, model: Model) -> some View {
        let ticked = group.count - (excluded[group.id]?.count ?? 0)
        let money = Money.formatSigned(group.total, isExpense: group.type == .expense, isIncome: group.type == .income,
                                       currencyCode: currencyCode)
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(group.name) · \(group.count) · \(money)")
                .font(.headline)
                .accessibilityIdentifier("sort.groupTitle")
            if let suggestion = group.suggestion {
                Text(suggestion.source == .history ? "From your earlier transactions at this merchant"
                     : "Suggested from the name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if let suggestion = group.suggestion {
                    Button {
                        applyGroup(group, categoryId: suggestion.categoryId, fromSheet: false)
                    } label: {
                        Text(categoryName(suggestion.categoryId)).lineLimit(1)
                    }
                    .prominentButton()
                    .accessibilityLabel("Sort as \(categoryName(suggestion.categoryId))")
                    .accessibilityIdentifier("sort.suggestion")
                }
                Button("Choose…") { choosing = group }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("sort.choose")
                Spacer(minLength: 0)
                Button("Skip") { skipped.insert(group.id) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("sort.skip")
            }
            .disabled(ticked == 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sort.group")
    }

    private func tickedLabel(_ group: UncategorizedGroups.Group) -> String {
        let off = excluded[group.id]?.count ?? 0
        if off == 0 { return group.count == 1 ? "Show the transaction" : "Show all \(group.count)" }
        return "\(group.count - off) of \(group.count) ticked"
    }

    private func toggle(_ id: UUID, in group: UncategorizedGroups.Group) {
        var off = excluded[group.id] ?? []
        if off.contains(id) { off.remove(id) } else { off.insert(id) }
        excluded[group.id] = off
    }

    // MARK: Actions

    /// One batch of exactly the group's ticked, still-uncategorized rows in view (FinanceCore's plan).
    private func applyGroup(_ group: UncategorizedGroups.Group, categoryId: UUID, fromSheet: Bool) {
        let model = self.model()
        do {
            guard let result = try Self.sort(group, into: categoryId, excluded: excluded[group.id] ?? [],
                                             records: model.records, categories: categories, in: modelContext)
            else { return }
            undoOffer = BulkUndoOffer(undo: result,
                                      message: "Sorted \(BulkWords.transactions(result.rows.count)) into \(categoryName(categoryId)).")
            excluded[group.id] = nil
            expanded.remove(group.id)
        } catch {
            let failure = BulkActions.Report(title: "Nothing was changed",
                                             message: "The change couldn't be saved, so every transaction is as it was.")
            if fromSheet { pendingReport = failure } else { report = failure }
        }
    }

    /// The screen's one write (also called by `SortUncategorizedTests`): `UncategorizedGroups.plan` of the
    /// group's rows among `records` minus `excluded`, through `TransactionEditing.applyBatch` (one save,
    /// only `categoryId`; all or nothing). nil when nothing is left to change.
    static func sort(_ group: UncategorizedGroups.Group, into categoryId: UUID, excluded: Set<UUID>,
                     records: [TransactionRecord], categories: [CategoryRecord],
                     in context: ModelContext) throws -> TransactionEditing.BatchUndo? {
        let live = records.filter { !$0.isGone }
        let plan = UncategorizedGroups.plan(group, categoryId: categoryId, excluded: excluded,
                                            transactions: live.toDomain(), categories: categories.toDomain())
        guard !plan.isEmpty else { return nil }
        let ids = Set(plan.rows.map(\.id))
        return try TransactionEditing.applyBatch(plan, records: live.filter { ids.contains($0.id) }, in: context)
    }

    private func undo(_ offer: BulkUndoOffer) {
        undoOffer = nil
        report = BulkUndoOffer.perform(offer, in: modelContext)
    }
}
