import SwiftUI
import SwiftData
import FinanceCore

/// Monarch-style review flow: steps through transactions flagged `needsReview` (auto-created by a
/// recurring rule, imported from CSV, or logged by the shortcut), oldest first, one card at a time.
/// Actions: Looks good (clear flag), Edit (entry sheet; saving it clears the flag, Cancel keeps it),
/// Delete (confirmed). Toolbar: Mark all reviewed (confirmed).
/// Pushed inside an existing NavigationStack — no own stack.
@MainActor
struct ReviewQueueView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [
        SortDescriptor(\TransactionRecord.date),
        SortDescriptor(\TransactionRecord.createdAt),
    ])
    private var transactions: [TransactionRecord]

    @Query private var categories: [CategoryRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    /// Same person filter as the Dashboard card that opens this queue (its count must match).
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone
    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }

    /// Id-wrapped so the sheet never holds a `@Model` that may be deleted while it is up.
    struct EditTarget: Identifiable { let id: UUID }

    @State private var editTarget: EditTarget?
    /// Remembered separately because `onDismiss` runs after `editTarget` is already nil.
    @State private var lastEditedId: UUID?
    @State private var pendingDeleteId: UUID?
    @State private var isConfirmingMarkAll = false
    /// ALERT1: "Paste a Bank Alert" sheet.
    @State private var showPaste = false
    /// BULK1: the queue as a list in Select mode.
    @State private var showsSelect = false
    /// The card's amount follows Dynamic Type from this default point size.
    @ScaledMetric(relativeTo: .largeTitle) private var amountFontSize: CGFloat = 36

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    /// Flagged, still-live records in view, oldest first. "Mark All Reviewed" acts on these only.
    private var queue: [TransactionRecord] {
        transactions.inView(accounts.ids(for: activeFilter)).filter { !$0.isGone && $0.needsReview }
    }

    private func record(withId id: UUID) -> TransactionRecord? {
        transactions.first(where: { $0.id == id && !$0.isGone })
    }

    var body: some View {
        let queue = self.queue
        Group {
            if let current = queue.first {
                ScrollView {
                    VStack(spacing: 20) {
                        Text(queue.count == 1 ? "1 transaction left" : "\(queue.count) transactions left")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        card(for: current)
                        actions(for: current)
                        pasteButton
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView {
                    Label("All caught up", systemImage: "checkmark.circle")
                } description: {
                    Text("New recurring and imported transactions will show up here for a quick check.")
                } actions: {
                    pasteButton
                }
            }
        }
        .navigationTitle(activeFilter == .everyone
                         ? "Review"
                         : "Review · \(Household.label(for: activeFilter, partnerName: settingsRows.first?.partnerName))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Mark All Reviewed") { isConfirmingMarkAll = true }
                    .disabled(queue.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") { showsSelect = true }
                    .disabled(queue.isEmpty)
                    .accessibilityIdentifier("review.select")
            }
        }
        .sheet(isPresented: $showPaste) { BankAlertPasteView() }
        .sheet(isPresented: $showsSelect) { ReviewSelectView() }
        .sheet(item: $editTarget, onDismiss: finishEditing) { target in
            if let record = record(withId: target.id) {
                TransactionEntryView(editing: record)
            } else {
                // Deleted while the sheet was opening: close instead of showing a blank sheet.
                Color.clear.onAppear { editTarget = nil }
            }
        }
        // `presenting:` hands the id to the action: SwiftUI resets `isPresented` (clearing
        // `pendingDeleteId`) before the button action runs.
        .confirmationDialog(
            pendingDeleteId.flatMap(record(withId:)).map { BankAlertService.Source.of($0.tags) != nil } == true
                ? "Discard this transaction?" : "Delete this transaction?",
            isPresented: Binding(
                get: { pendingDeleteId != nil },
                set: { if !$0 { pendingDeleteId = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteId
        ) { id in
            let fromAlert = record(withId: id).map { BankAlertService.Source.of($0.tags) != nil } ?? false
            Button(fromAlert ? "Discard" : "Delete", role: .destructive) { delete(id: id) }
                .accessibilityIdentifier("review.confirmDelete")
            Button("Cancel", role: .cancel) { pendingDeleteId = nil }
        } message: { id in
            let fromAlert = record(withId: id).map { BankAlertService.Source.of($0.tags) != nil } ?? false
            Text(fromAlert ? "It came from a bank alert. The same alert won't add it again." : "This can't be undone.")
        }
        .confirmationDialog(
            "Mark all \(queue.count) as reviewed?",
            isPresented: $isConfirmingMarkAll,
            titleVisibility: .visible
        ) {
            Button("Mark All Reviewed") { markAllReviewed() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Card

    private func card(for record: TransactionRecord) -> some View {
        let type = record.transactionType
        let category = record.categoryId.flatMap { id in categories.first(where: { $0.id == id }) }
        let account = accounts.first(where: { $0.id == record.accountId })
        let toAccount = record.toAccountId.flatMap { id in accounts.first(where: { $0.id == id }) }
        let row = TransactionRow(
            transaction: record,
            category: category,
            account: account,
            toAccount: toAccount,
            currencyCode: currencyCode
        )
        let alertSource = BankAlertService.Source.of(record.tags)
        let source = alertSource?.label ?? (record.recurringRuleId != nil ? "Recurring" : "Added automatically")
        let symbol = alertSource == .wallet ? "wallet.pass" : alertSource != nil ? "text.bubble"
            : record.recurringRuleId != nil ? "repeat" : "square.and.arrow.down"
        let notes = alertSource == nil ? [] : alertNotes(for: record)

        return VStack(spacing: 12) {
            Label(source, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.info.opacity(0.15), in: Capsule())
                .foregroundStyle(Theme.info)
            CategoryBadge(category: category, type: type, size: 56)
            Text(row.title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            SignedAmountText(amount: record.amount, type: type, currencyCode: currencyCode)
                .font(.system(size: amountFontSize, weight: .bold, design: .rounded))
            VStack(spacing: 4) {
                Text(type == .transfer ? "Transfer" : (category?.name ?? "Uncategorized"))
                Text(type == .transfer
                     ? "\(account?.name ?? "Unknown account") → \(toAccount?.name ?? "Unknown account")"
                     : (account?.name ?? "Unknown account"))
                Text(record.date.formatted(date: .abbreviated, time: .omitted))
            }
            .multilineTextAlignment(.center)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(notes, id: \.self) { DuplicateNoteLabel(text: $0) }
                }
                .accessibilityIdentifier("review.alertNotes")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private func actions(for record: TransactionRecord) -> some View {
        let id = record.id
        return VStack(spacing: 12) {
            Button {
                markReviewed(id: id)
            } label: {
                Label("Mark Reviewed", systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .prominentButton()
            .controlSize(.large)

            HStack(spacing: 12) {
                Button {
                    lastEditedId = id
                    editTarget = EditTarget(id: id)
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button(role: .destructive) {
                    pendingDeleteId = id
                } label: {
                    Label(BankAlertService.Source.of(record.tags) != nil ? "Discard" : "Delete", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    // MARK: Actions

    private func markReviewed(id: UUID) {
        guard let record = record(withId: id) else { return }
        // An edit (IMP-GR-15): `updatedAt` moves, so Undo of an import keeps the row.
        TransactionEditing.markReviewed([record])
        try? modelContext.save()
    }

    /// After the edit sheet closes. Saving the entry form already cleared the flag; a Cancel keeps
    /// the transaction in the queue (it was not confirmed).
    private func finishEditing() {
        // ALERT1: a changed account on an alert's transaction is remembered for that card / sender.
        if let id = lastEditedId, let record = record(withId: id), BankAlertService.Source.of(record.tags) != nil {
            BankAlertService.learnAccount(recordId: id, accountId: record.accountId)
        }
        lastEditedId = nil
    }

    /// "Paste a Bank Alert" (ALERT1): the same parser as the automations, with a preview.
    private var pasteButton: some View {
        Button {
            showPaste = true
        } label: {
            Label("Paste a Bank Alert", systemImage: "doc.on.clipboard")
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("review.pasteAlert")
    }

    /// The alert's notes: account not matched, maybe a transfer (from the alert log), and a saved
    /// transaction that looks like it (checked now, against every other transaction).
    private func alertNotes(for record: TransactionRecord) -> [String] {
        let entry = BankAlertService.entry(for: record.id)
        var out = BankAlertNotes.lines(accountGuessed: entry?.accountGuessed ?? false, lastFour: entry?.lastFour,
                                       possibleTransfer: entry?.possibleTransfer ?? false)
        let others = transactions.filter { !$0.isGone && $0.id != record.id }.toDomain()
        if !DuplicateFinder.alertMatches(amount: record.amount, merchant: record.merchant, date: record.date,
                                         type: record.transactionType, in: others, calendar: .current).isEmpty {
            out.append(BankAlertNotes.looksLikeOne)
        }
        return out
    }

    private func markAllReviewed() {
        TransactionEditing.markReviewed(queue)
        try? modelContext.save()
    }

    private func delete(id: UUID) {
        pendingDeleteId = nil
        guard let record = record(withId: id) else { return }
        let receiptFileName = record.receiptFileName
        modelContext.delete(record)
        // Remove the image only once the delete is persisted, so a failed save never orphans the record.
        if (try? modelContext.save()) != nil, let receiptFileName {
            ReceiptStore.deleteUnreferenced([receiptFileName], in: modelContext)
        }
    }
}

#Preview {
    NavigationStack { ReviewQueueView() }
        .modelContainer(PersistenceController.preview)
}
