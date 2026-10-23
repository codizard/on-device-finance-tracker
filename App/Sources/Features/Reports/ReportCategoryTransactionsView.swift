import SwiftUI
import SwiftData
import FinanceCore

/// Drill-down from "Spending by category": the expenses behind one row, newest first.
/// Pushed inside the More tab's NavigationStack — no own stack.
struct ReportCategoryTransactionsView: View {
    let title: String
    let filter: ReportCategoryFilter
    let interval: DateInterval
    let currencyCode: String

    @Query(sort: [
        SortDescriptor(\TransactionRecord.date, order: .reverse),
        SortDescriptor(\TransactionRecord.createdAt, order: .reverse),
    ])
    private var transactions: [TransactionRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var accounts: [AccountRecord]
    /// The drill-down lists what the report counted: the same person filter.
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone

    /// Same selection rule as `Reports.spendingByCategory`: expenses in `[start, end)`.
    private var matching: [TransactionRecord] {
        let inView = transactions.inView(accounts.ids(for: accounts.isHousehold ? personFilter : .everyone))
        return inView.filter { record in
            record.transactionType == .expense
                && record.date >= interval.start && record.date < interval.end
                && filter.matches(categoryId: record.categoryId)
        }
    }

    /// "12 transactions · Aug 2026 – Oct 2026" (or a single month).
    private func headerText(count: Int) -> String {
        let noun = count == 1 ? "transaction" : "transactions"
        let style = Date.FormatStyle.dateTime.month(.abbreviated).year()
        let first = interval.start.formatted(style)
        let last = interval.end.addingTimeInterval(-1).formatted(style)
        let range = first == last ? first : "\(first) – \(last)"
        return "\(count) \(noun) · \(range)"
    }

    var body: some View {
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let records = matching

        List {
            Section {
                ForEach(records) { record in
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
                }
            } header: {
                Text(headerText(count: records.count))
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if records.isEmpty {
                ContentUnavailableView("No Transactions", systemImage: "list.bullet.rectangle",
                                       description: Text("Nothing in this category for the selected period."))
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
