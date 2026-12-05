import SwiftUI
import SwiftData
import FinanceCore

/// BULK1 "Apply to similar": from a transaction's detail, change the category of every transaction
/// from the same merchant (folded: `BulkEdit.similar`, same type) — choose the category, check the
/// preview list, then one `TransactionEditing.applyBatch` (one save). Nothing is written before
/// "Change N". There is no separate "remember" store: new entries and bank alerts already suggest
/// the merchant's latest category (`CategorySuggester`), so they follow the change; the footer says so.
@MainActor
struct SimilarCategorySheet: View {
    let sourceId: UUID
    let onApplied: (BulkUndoOffer) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query private var transactions: [TransactionRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @Query private var accounts: [AccountRecord]

    /// nil = not chosen yet; .some(nil) = Uncategorized.
    @State private var chosen: UUID??
    @State private var failed = false
    @State private var noneChosen = UUID()

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }

    private var source: TransactionRecord? { transactions.first { $0.id == sourceId && !$0.isGone } }

    private var matches: [TransactionRecord] {
        guard let source else { return [] }
        let live = transactions.filter { !$0.isGone }
        let ids = BulkEdit.similar(to: source.toDomain(), in: live.map { $0.toDomain() }).map(\.id)
        let byId = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byId[$0] }
    }

    private func categoryName(_ id: UUID?) -> String {
        id.flatMap { id in categories.first { $0.id == id }?.name } ?? "Uncategorized"
    }

    var body: some View {
        let matches = self.matches
        let plan = chosen.map { BulkEdit.plan(.category($0), for: matches.map { $0.toDomain() }) }
        let changing = Set(plan?.rows.map(\.id) ?? [])
        let accountById = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        EntryCategoryPicker(
                            selection: Binding(get: { chosen ?? noneChosen }, set: { chosen = .some($0) }),
                            categories: categories,
                            type: source?.transactionType ?? .expense
                        )
                    } label: {
                        LabeledContent("New category", value: chosen.map { categoryName($0) } ?? "Choose…")
                    }
                    .accessibilityIdentifier("similar.category")
                } footer: {
                    Text("Every \(source?.transactionType == .income ? "income" : "expense") from “\(source?.merchant ?? "")”, "
                         + "however it is written (capitals, spaces, accents).")
                }

                Section {
                    ForEach(matches) { record in
                        HStack {
                            TransactionRow(
                                transaction: record,
                                category: record.categoryId.flatMap { categoryById[$0] },
                                account: accountById[record.accountId],
                                toAccount: nil,
                                currencyCode: currencyCode
                            )
                            if plan != nil && !changing.contains(record.id) {
                                Text("Already")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("similar.row")
                    }
                } header: {
                    Text(BulkWords.transactions(matches.count))
                } footer: {
                    if let chosen {
                        Text("New entries and bank alerts from this merchant suggest the category of its latest "
                             + "transaction, so they will suggest \(categoryName(chosen)). Imports are not changed.")
                    }
                }
            }
            .navigationTitle("Apply to Similar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(changing.isEmpty ? "Change" : "Change \(changing.count)") { apply(plan, matches) }
                        .disabled(changing.isEmpty)
                        .accessibilityIdentifier("similar.apply")
                }
            }
            .alert("Nothing was changed", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The change couldn't be saved, so every transaction is as it was.")
            }
        }
    }

    private func apply(_ plan: BulkEdit.Plan?, _ matches: [TransactionRecord]) {
        guard let plan, !plan.rows.isEmpty else { return }
        do {
            let undo = try TransactionEditing.applyBatch(plan, records: matches, in: modelContext)
            onApplied(BulkUndoOffer(undo: undo, message: BulkWords.done(plan.change, count: plan.rows.count)))
            dismiss()
        } catch {
            failed = true
        }
    }
}
