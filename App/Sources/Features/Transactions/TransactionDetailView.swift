import SwiftUI
import SwiftData
import FinanceCore

/// All fields of one transaction, with Edit (entry sheet in edit mode) and Delete.
/// Pushed inside an existing NavigationStack — no own stack.
/// `@MainActor`: `content` presents `TransactionEntryView`, a main-actor view.
@MainActor
struct TransactionDetailView: View {
    let record: TransactionRecord

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query private var categories: [CategoryRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    /// BULK1 "Apply to similar": the same-merchant count for the button.
    @Query private var allTransactions: [TransactionRecord]

    @State private var isEditing = false
    @State private var showsSimilar = false
    @State private var undoOffer: BulkUndoOffer?
    @State private var undoReport: BulkActions.Report?
    @State private var isConfirmingDelete = false
    /// Set before deleting so the body stops reading the record's properties (reading a deleted
    /// SwiftData model can trap) while the view is being popped.
    @State private var isDeleting = false
    /// The headline amount follows Dynamic Type from this default point size.
    @ScaledMetric(relativeTo: .largeTitle) private var amountFontSize: CGFloat = 40

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private func category(_ id: UUID?) -> CategoryRecord? {
        guard let id else { return nil }
        return categories.first(where: { $0.id == id })
    }

    private func account(_ id: UUID?) -> AccountRecord? {
        guard let id else { return nil }
        return accounts.first(where: { $0.id == id })
    }

    /// "Food › Groceries" for a child category, "Food" for a parent.
    private func categoryPath(_ category: CategoryRecord) -> String {
        if let parent = self.category(category.parentId) {
            return "\(parent.name) › \(category.name)"
        }
        return category.name
    }

    var body: some View {
        if isDeleting {
            Color.clear
        } else if record.isGone {
            // Deleted elsewhere (or wiped by restore / erase): leave instead of reading it.
            Color.clear.onAppear { dismiss() }
        } else {
            content
        }
    }

    private var content: some View {
        let type = record.transactionType
        let category = self.category(record.categoryId)
        let row = TransactionRow(
            transaction: record,
            category: category,
            account: account(record.accountId),
            toAccount: account(record.toAccountId),
            currencyCode: currencyCode
        )

        return List {
            if record.needsReview {
                Section {
                    Button {
                        markReviewed()
                    } label: {
                        Label("Mark Reviewed", systemImage: "checkmark.circle")
                    }
                } footer: {
                    Text("Added automatically by a recurring rule, an import or a shortcut. Check it, then mark it reviewed.")
                }
            }

            Section {
                VStack(spacing: 10) {
                    CategoryBadge(category: category, type: type, size: 56)
                    SignedAmountText(amount: record.amount, type: type, currencyCode: currencyCode)
                        .font(.system(size: amountFontSize, weight: .bold, design: .rounded))
                    Text(row.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text(record.date.formatted(date: .complete, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }

            Section {
                LabeledContent("Type", value: TransactionTypeStyle.label(for: type))
                if !record.merchant.isEmpty {
                    LabeledContent(type == .transfer ? "Description" : "Merchant", value: record.merchant)
                }
                if type == .transfer {
                    LabeledContent("From", value: account(record.accountId)?.name ?? "Unknown account")
                    LabeledContent("To", value: account(record.toAccountId)?.name ?? "Unknown account")
                } else {
                    LabeledContent("Category") {
                        HStack(spacing: 8) {
                            CategoryBadge(category: category, type: type, size: 22)
                            Text(category.map { categoryPath($0) } ?? "Uncategorized")
                        }
                    }
                    LabeledContent("Account", value: account(record.accountId)?.name ?? "Unknown account")
                }
                LabeledContent("Date", value: record.date.formatted(date: .abbreviated, time: .omitted))
                if record.recurringRuleId != nil {
                    LabeledContent("Recurring", value: "Created from a recurring rule")
                }
            }

            if !record.notes.isEmpty {
                Section("Notes") {
                    Text(record.notes)
                        .textSelection(.enabled)
                }
            }

            if !record.tags.isEmpty {
                Section("Tags") {
                    Text(record.tags.map { "#\($0)" }.joined(separator: "  "))
                        .foregroundStyle(.tint)
                        .accessibilityLabel(record.tags.joined(separator: ", "))
                }
            }

            if let receiptFileName = record.receiptFileName {
                Section("Receipt") {
                    TransactionReceiptPreview(fileName: receiptFileName, ocrText: record.receiptOCRText)
                }
            }

            if similarCount > 1 {
                Section {
                    Button {
                        showsSimilar = true
                    } label: {
                        Label("Change category for all \(similarCount) from “\(record.merchant)”…",
                              systemImage: "square.stack.3d.up")
                    }
                    .accessibilityIdentifier("detail.applyToSimilar")
                }
            }

            Section {
                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    Label("Delete Transaction", systemImage: "trash")
                }
            }
        }
        .navigationTitle("Transaction")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }
            }
        }
        .sheet(isPresented: $isEditing) {
            TransactionEntryView(editing: record)
        }
        .sheet(isPresented: $showsSimilar) {
            SimilarCategorySheet(sourceId: record.id) { undoOffer = $0 }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let offer = undoOffer {
                BulkUndoBanner(offer: offer, onUndo: {
                    undoOffer = nil
                    undoReport = BulkUndoOffer.perform(offer, in: modelContext)
                }, onClose: { undoOffer = nil })
            }
        }
        .alert(item: $undoReport) { report in
            Alert(title: Text(report.title), message: Text(report.message), dismissButton: .default(Text("OK")))
        }
        .confirmationDialog(
            "Delete this transaction?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { deleteRecord() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }

    /// Transactions from the same merchant (folded) and of the same type, this one included.
    private var similarCount: Int {
        guard record.transactionType != .transfer,
              !record.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
        let live = allTransactions.filter { !$0.isGone }.map { $0.toDomain() }
        return BulkEdit.similar(to: record.toDomain(), in: live).count
    }

    private func markReviewed() {
        guard !record.isGone else { return }
        TransactionEditing.markReviewed([record])
        try? modelContext.save()
    }

    private func deleteRecord() {
        isDeleting = true
        dismiss()
        let receiptFileName = record.receiptFileName
        modelContext.delete(record)
        // Remove the image only once the delete is persisted, so a failed save never orphans the record.
        if (try? modelContext.save()) != nil, let receiptFileName {
            ReceiptStore.deleteUnreferenced([receiptFileName], in: modelContext)
        }
    }
}

/// Receipt section content: tappable thumbnail (via `ReceiptStore`) opening a full-screen zoomable
/// viewer, plus the recognized OCR text.
struct TransactionReceiptPreview: View {
    let fileName: String
    let ocrText: String?

    @State private var isShowingViewer = false

    var body: some View {
        Button {
            isShowingViewer = true
        } label: {
            HStack(spacing: 12) {
                ReceiptThumbnail(fileName: fileName)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Receipt")
                        .foregroundStyle(.primary)
                    Text("Tap to view full size")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("View receipt")
        .fullScreenCover(isPresented: $isShowingViewer) {
            ReceiptImageViewer(fileName: fileName)
        }
        if let ocrText, !ocrText.isEmpty {
            DisclosureGroup("Recognized text") {
                Text(ocrText)
                    .font(.caption)
                    .textSelection(.enabled)
            }
        }
    }
}
