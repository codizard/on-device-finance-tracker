import SwiftUI
import SwiftData
import FinanceCore

/// BULK1: the review queue's "Select" sheet — the queue (same person filter, oldest first) as a
/// list in Select mode with the same bottom bar as the transactions list (`BulkActions`). Rows that
/// are marked reviewed leave the list; the Undo banner stays until the sheet closes.
@MainActor
struct ReviewSelectView: View {
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [
        SortDescriptor(\TransactionRecord.date),
        SortDescriptor(\TransactionRecord.createdAt),
    ])
    private var transactions: [TransactionRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    @State private var selection: Set<UUID> = []

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }

    var body: some View {
        let queue = transactions.inView(accounts.ids(for: activeFilter)).filter { !$0.isGone && $0.needsReview }
        let selectedCount = queue.filter { selection.contains($0.id) }.count
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        NavigationStack {
            List {
                ForEach(queue) { record in
                    BulkSelectableRow(
                        isSelected: selection.contains(record.id),
                        row: TransactionRow(
                            transaction: record,
                            category: record.categoryId.flatMap { categoryById[$0] },
                            account: accountById[record.accountId],
                            toAccount: record.toAccountId.flatMap { accountById[$0] },
                            currencyCode: currencyCode
                        )
                    ) {
                        if selection.contains(record.id) { selection.remove(record.id) } else { selection.insert(record.id) }
                    }
                }
            }
            .overlay {
                if queue.isEmpty {
                    ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                           description: Text("No transactions need review."))
                }
            }
            .navigationTitle(selectedCount == 0 ? "Select" : "\(selectedCount) Selected")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectedCount == queue.count && !queue.isEmpty {
                        Button("Deselect All") { selection = [] }
                            .accessibilityIdentifier("bulk.selectAll")
                    } else {
                        Button("Select All \(queue.count)") { selection = Set(queue.map(\.id)) }
                            .accessibilityIdentifier("bulk.selectAll")
                            .disabled(queue.isEmpty)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("bulk.done")
                }
            }
            // Always selecting in this sheet: after a change only the selection is cleared.
            .bulkActions(isSelecting: .constant(true), selection: $selection, shown: queue,
                         categories: categories, accounts: accounts, currencyCode: currencyCode)
        }
    }
}
