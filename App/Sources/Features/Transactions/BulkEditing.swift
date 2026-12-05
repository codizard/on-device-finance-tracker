import SwiftUI
import SwiftData
import FinanceCore

// BULK1 "Change many at once": the Select mode's bottom bar, its sheets and dialogs, and the one Undo
// banner. Every write goes through `TransactionEditing.applyBatch` / `undoBatch` (one save, all or
// nothing) or `TransactionBulkDelete.delete` (the single delete's rules, one save). This file never
// writes a transaction itself (verify.sh BULK1 check). Used by the transactions list (incl. search
// results) and the review queue's Select sheet; the detail's "Apply to similar" uses the banner.

/// What the Undo banner offers: the last bulk change of this screen, in memory only.
struct BulkUndoOffer: Equatable {
    let undo: TransactionEditing.BatchUndo
    let message: String

    /// Undo through `TransactionEditing.undoBatch` (one save); a report when not every row came back.
    @MainActor
    static func perform(_ offer: BulkUndoOffer, in context: ModelContext) -> BulkActions.Report? {
        let all = (try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []
        do {
            let result = try TransactionEditing.undoBatch(offer.undo, records: all, in: context)
            guard result.kept > 0 else { return nil }
            return .init(title: "Undone for \(BulkWords.transactions(result.restored))",
                         message: "\(BulkWords.transactions(result.kept)) changed or deleted since were left as they are.")
        } catch {
            return .init(title: "Couldn't undo", message: "The change couldn't be saved; nothing was changed.")
        }
    }
}

/// "Changed the category of 14 transactions. Undo" — one banner, the last change only.
struct BulkUndoBanner: View {
    let offer: BulkUndoOffer
    let onUndo: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(offer.message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("bulk.undoMessage")
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("bulk.undo")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .accessibilityLabel("Close")
            .accessibilityIdentifier("bulk.undoClose")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

/// Words for a change, shared by the banner, the result alert and the similar sheet.
enum BulkWords {
    static func transactions(_ n: Int) -> String { n == 1 ? "1 transaction" : "\(n) transactions" }

    static func done(_ change: BulkEdit.Change, count: Int) -> String {
        let n = transactions(count)
        switch change {
        case .category: return "Changed the category of \(n)."
        case .account: return "Moved \(n) to another account."
        case .addTag(let tag): return "Added #\(BulkEdit.cleanTag(tag) ?? tag) to \(n)."
        case .removeTag(let tag): return "Removed #\(BulkEdit.cleanTag(tag) ?? tag) from \(n)."
        case .markReviewed: return "Marked \(n) reviewed."
        case .merchants: return "Cleaned up the names of \(n)."
        }
    }

    /// "Trader Joe's · Oct 3 — Transfers have no category." per skipped row (at most 8, then "and N more").
    static func skippedLines(_ skipped: [BulkEdit.Skipped], records: [UUID: TransactionRecord]) -> String {
        var lines = skipped.prefix(8).map { s -> String in
            let r = records[s.id]
            let name = r.map { $0.merchant.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Transfer"
            let date = r?.date.formatted(date: .abbreviated, time: .omitted) ?? ""
            return "\(name) · \(date) — \(s.skip.reason)"
        }
        if skipped.count > 8 { lines.append("and \(skipped.count - 8) more") }
        return lines.joined(separator: "\n")
    }

    static func deleteMessage(_ totals: BulkEdit.Totals, currencyCode: String) -> String {
        var parts: [String] = []
        if totals.spent != 0 { parts.append("\(Money.format(totals.spent, currencyCode: currencyCode)) spent") }
        if totals.received != 0 { parts.append("\(Money.format(totals.received, currencyCode: currencyCode)) received") }
        if totals.transfers > 0 { parts.append(totals.transfers == 1 ? "1 transfer" : "\(totals.transfers) transfers") }
        let money = parts.isEmpty ? "" : parts.joined(separator: ", ") + ". "
        return money + "This can't be undone."
    }
}

/// The Select mode around a list: the bottom bar (Category…, Account…, Tags, Mark reviewed, Delete),
/// its pickers and confirmations, the skipped-rows alert and the Undo banner. `shown` is what the
/// screen shows right now (after search and filters), in its order: only selected rows among them
/// are acted on.
@MainActor
struct BulkActions: ViewModifier {
    @Binding var isSelecting: Bool
    @Binding var selection: Set<UUID>
    let shown: [TransactionRecord]
    let categories: [CategoryRecord]
    let accounts: [AccountRecord]
    let currencyCode: String

    @Environment(\.modelContext) private var modelContext

    @State private var showsCategory = false
    /// MERCH1: Clean Names… for the rows selected when it opened.
    @State private var cleaning: [TransactionRecord]?
    @State private var showsAddTag = false
    @State private var newTag = ""
    @State private var confirmsDelete = false
    @State private var undoOffer: BulkUndoOffer?
    @State private var report: Report?
    /// A report from the category sheet's choice, shown once the sheet is gone (an alert can't be
    /// presented while the sheet is still being dismissed).
    @State private var pendingReport: Report?
    /// A never-chosen id, so the category picker shows no checkmark (the selection has many).
    @State private var noCategory = UUID()

    struct Report: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private var selected: [TransactionRecord] {
        shown.filter { selection.contains($0.id) && !$0.isGone }
    }

    func body(content: Content) -> some View {
        let selected = self.selected
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let offer = undoOffer {
                        BulkUndoBanner(offer: offer, onUndo: { undo(offer) }, onClose: { undoOffer = nil })
                    }
                    if isSelecting { bar(selected) }
                }
            }
            .sheet(isPresented: $showsCategory, onDismiss: {
                report = pendingReport
                pendingReport = nil
            }) {
                NavigationStack {
                    EntryCategoryPicker(
                        selection: Binding(get: { noCategory }, set: { apply(.category($0)) }),
                        categories: categories,
                        type: selected.allSatisfy { $0.transactionType == .income } ? .income : .expense
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showsCategory = false }
                        }
                    }
                }
            }
            .sheet(isPresented: Binding(get: { cleaning != nil }, set: { if !$0 { cleaning = nil } })) {
                CleanNamesSheet(records: cleaning ?? []) { offer in
                    undoOffer = offer
                    finish()
                }
            }
            .alert("Add a tag to \(BulkWords.transactions(selected.count))", isPresented: $showsAddTag) {
                TextField("Tag", text: $newTag)
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("bulk.newTag")
                Button("Add") { apply(.addTag(newTag)) }
                    .disabled(BulkEdit.cleanTag(newTag) == nil)
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Delete \(BulkWords.transactions(selected.count))?",
                isPresented: $confirmsDelete,
                titleVisibility: .visible
            ) {
                Button("Delete \(BulkWords.transactions(selected.count))", role: .destructive) { deleteSelected() }
                    .accessibilityIdentifier("bulk.confirmDelete")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(BulkWords.deleteMessage(BulkEdit.totals(selected.map { $0.toDomain() }), currencyCode: currencyCode))
            }
            .alert(item: $report) { report in
                Alert(title: Text(report.title), message: Text(report.message), dismissButton: .default(Text("OK")))
            }
    }

    // MARK: Bar

    private func bar(_ selected: [TransactionRecord]) -> some View {
        let none = selected.isEmpty
        let tags = BulkEdit.tagsInUse(selected.map { $0.toDomain() })
        return HStack(spacing: 0) {
            barButton("Category", "square.grid.2x2", id: "bulk.category") { showsCategory = true }
                .disabled(none)
            Menu {
                ForEach(accounts.filter { !$0.isArchived }.sorted { $0.sortOrder < $1.sortOrder }) { account in
                    Button(account.name) { apply(.account(account.id)) }
                }
            } label: {
                barLabel("Account", "building.columns")
            }
            .accessibilityIdentifier("bulk.account")
            .disabled(none)
            Menu {
                Button {
                    newTag = ""
                    showsAddTag = true
                } label: {
                    Label("Add a Tag…", systemImage: "plus")
                }
                if !tags.isEmpty {
                    Section("Remove") {
                        ForEach(tags, id: \.self) { tag in
                            Button(role: .destructive) { apply(.removeTag(tag)) } label: { Text("#\(tag)") }
                        }
                    }
                }
            } label: {
                barLabel("Tags", "number")
            }
            .accessibilityIdentifier("bulk.tags")
            .disabled(none)
            barButton("Reviewed", "checkmark.circle", id: "bulk.markReviewed") { apply(.markReviewed) }
                .disabled(none || !selected.contains(where: \.needsReview))
            barButton("Names", "textformat", id: "bulk.cleanNames") { cleaning = selected }
                .disabled(none || selected.allSatisfy { $0.transactionType == .transfer })
            barButton("Delete", "trash", id: "bulk.delete") { confirmsDelete = true }
                .disabled(none)
        }
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func barButton(_ title: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, symbol) }
            .accessibilityIdentifier(id)
    }

    private func barLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).font(.body)
            Text(title).font(.caption2)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: Actions

    private func apply(_ change: BulkEdit.Change) {
        let fromSheet = showsCategory
        showsCategory = false
        defer {
            if fromSheet {
                pendingReport = report
                report = nil
            }
        }
        let records = selected
        let plan = BulkEdit.plan(change, for: records.map { $0.toDomain() })
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var title = BulkWords.done(change, count: plan.rows.count)
        if !plan.rows.isEmpty {
            do {
                let undo = try TransactionEditing.applyBatch(plan, records: records, in: modelContext)
                undoOffer = BulkUndoOffer(undo: undo, message: title)
            } catch {
                report = Report(title: "Nothing was changed",
                                message: "The change couldn't be saved, so every transaction is as it was.")
                return
            }
        } else {
            title = "Nothing to change"
        }
        if !plan.skipped.isEmpty {
            let skippedTitle = plan.skipped.count == 1 ? "1 transaction was left as it is"
                : "\(plan.skipped.count) transactions were left as they are"
            report = Report(title: plan.rows.isEmpty ? skippedTitle : "\(title) \(skippedTitle).",
                            message: BulkWords.skippedLines(plan.skipped, records: byId))
        } else if plan.rows.isEmpty {
            report = Report(title: title, message: "The selected transactions already are as chosen.")
        }
        finish()
    }

    private func deleteSelected() {
        do {
            try TransactionBulkDelete.delete(selected, in: modelContext)
            // An Undo of an earlier change may point at deleted rows; it would only restore the rest.
            undoOffer = nil
        } catch {
            report = Report(title: "Nothing was deleted", message: "The change couldn't be saved, so every transaction is still there.")
            return
        }
        finish()
    }

    private func undo(_ offer: BulkUndoOffer) {
        undoOffer = nil
        report = BulkUndoOffer.perform(offer, in: modelContext)
    }

    private func finish() {
        selection = []
        isSelecting = false
    }
}

extension View {
    func bulkActions(isSelecting: Binding<Bool>, selection: Binding<Set<UUID>>, shown: [TransactionRecord],
                     categories: [CategoryRecord], accounts: [AccountRecord], currencyCode: String) -> some View {
        modifier(BulkActions(isSelecting: isSelecting, selection: selection, shown: shown, categories: categories,
                             accounts: accounts, currencyCode: currencyCode))
    }
}

/// A row in Select mode: a check circle and the transaction; tapping toggles it.
struct BulkSelectableRow: View {
    let isSelected: Bool
    let row: TransactionRow
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                row
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("bulk.row")
    }
}
