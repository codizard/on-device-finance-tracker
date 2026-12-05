import SwiftUI
import SwiftData
import FinanceCore

/// BUDIMP1 "Bring your budgets" preview: one screen that says exactly which budgets the file sets,
/// which of your categories each goes to (or "New category", created with the import), what happens to
/// a budget you already have ("Keep yours" — the default — or "Use file's"), and which rows are left
/// out and why. A sheet's columns are chosen here ("Which column is the category / the monthly
/// amount?"). It writes nothing: Import hands the same choices to `BudgetImportService.apply`, which
/// writes that plan in one save. Cancel, a swipe and a restore / erase close it without writing.
@MainActor
struct BudgetImportPreviewView: View {
    let onImported: (String) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var session: BudgetImportService.Session
    /// Lines whose existing budget the user replaces with the file's amount ("Use file's").
    @State private var useFile: Set<Int> = []
    @State private var importError: String?
    @State private var closeAfterError = false
    @State private var isImporting = false

    init(session: BudgetImportService.Session, onImported: @escaping (String) -> Void) {
        _session = State(initialValue: session)
        self.onImported = onImported
    }

    private var plan: BudgetImportPlan { session.plan(useFile: useFile) }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    var body: some View {
        let plan = self.plan
        NavigationStack {
            List {
                Section {
                    Text(plan.summary)
                        .font(.headline)
                        .accessibilityIdentifier("budgetImport.summary")
                    if let month = session.file.month {
                        Text("Amounts from \(month.formatted(.dateTime.month(.wide).year()))"
                             + (session.file.monthCount > 1 ? ", the latest full month in the file." : "."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("budgetImport.month")
                    }
                    Text("Each budget applies to every month. Nothing changes until you tap Import, and you can undo it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(session.fileName)
                } footer: {
                    if session.layout.source.isBestKnown {
                        Text("\(session.layout.source.displayName) (best known layout): check the amounts before you import.")
                            .accessibilityIdentifier("budgetImport.bestKnown")
                    }
                }

                if session.layout.source == .sheet { columnsSection }

                if !plan.lines.isEmpty {
                    Section {
                        ForEach(plan.lines) { line in lineRow(line) }
                    } header: {
                        Text("Budgets (\(plan.lines.count))")
                    }
                }

                if !plan.leftOut.isEmpty {
                    Section {
                        ForEach(plan.leftOut) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name.isEmpty ? "Line \(row.line)" : row.name)
                                Text("Line \(row.line): \(row.reason)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("Left out (\(plan.leftOut.count))")
                    }
                    .accessibilityIdentifier("budgetImport.leftOut")
                }
            }
            .navigationTitle("Import Budgets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { runImport() }
                        .disabled(plan.writesNothing || isImporting)
                        .accessibilityIdentifier("budgetImport.import")
                }
            }
            .alert("Can't import budgets", isPresented: Binding(
                get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) { if closeAfterError { dismiss() } }
            } message: {
                Text(importError ?? "")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in dismiss() }
    }

    // MARK: Pieces

    private var columnsSection: some View {
        let names = session.columnNames
        return Section {
            Picker("Category", selection: column(\.categoryColumn)) {
                ForEach(names.indices, id: \.self) { Text(names[$0]).tag($0) }
            }
            .accessibilityIdentifier("budgetImport.categoryColumn")
            Picker("Monthly amount", selection: column(\.amountColumn)) {
                ForEach(names.indices, id: \.self) { Text(names[$0]).tag($0) }
            }
            .accessibilityIdentifier("budgetImport.amountColumn")
            Picker("Month", selection: monthColumn) {
                Text("None").tag(-1)
                ForEach(names.indices, id: \.self) { Text(names[$0]).tag($0) }
            }
            .accessibilityIdentifier("budgetImport.monthColumn")
        } header: {
            Text("Which column is the category / the monthly amount?")
        } footer: {
            Text("A month column is optional: with one, only the latest full month is used.")
        }
    }

    private func column(_ path: WritableKeyPath<BudgetLayout, Int>) -> Binding<Int> {
        Binding(get: { session.layout[keyPath: path] }, set: { value in
            var layout = session.layout
            layout[keyPath: path] = value
            useFile = []
            session = session.with(layout: layout)
        })
    }

    private var monthColumn: Binding<Int> {
        Binding(get: { session.layout.monthColumn ?? -1 }, set: { value in
            var layout = session.layout
            layout.monthColumn = value < 0 ? nil : value
            useFile = []
            session = session.with(layout: layout)
        })
    }

    private func lineRow(_ line: BudgetImportLine) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.categoryName)
                    Text(subtitle(line))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(money(line.row.amount))
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            if line.hasChoice, let yours = line.yours {
                Picker("Budget for \(line.categoryName)", selection: Binding(
                    get: { useFile.contains(line.row.line) },
                    set: { if $0 { useFile.insert(line.row.line) } else { useFile.remove(line.row.line) } })) {
                    Text("Keep yours (\(money(yours)))").tag(false)
                    Text("Use file's (\(money(line.row.amount)))").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("budgetImport.choice.\(line.row.line)")
            }
        }
    }

    private func subtitle(_ line: BudgetImportLine) -> String {
        let source = line.categoryName == line.row.name ? "" : " (“\(line.row.name)” in the file)"
        switch line.state {
        case .add: return (line.isNew ? "New category" : "No budget yet") + source
        case .keepYours, .useFile: return "Has a budget" + source
        case .same: return "Already this amount" + source
        }
    }

    private func runImport() {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let line = try BudgetImportService.apply(session, useFile: useFile, context: modelContext)
            UIAccessibility.post(notification: .announcement, argument: line)
            onImported(line)
            dismiss()
        } catch {
            closeAfterError = (error as? BudgetImportService.Failure) == .stale
            importError = error.localizedDescription
        }
    }
}

/// BUDIMP1: the last budget import's result line and its Undo (session memory, `BudgetImportService.lastUndo`),
/// on Import / Export and the Budgets screen. Undo asks first and says what it keeps.
@MainActor
struct BudgetImportResultRows: View {
    /// The result line of an import made on this screen (nil: only the Undo of an earlier one).
    let resultLine: String?
    /// Changes whenever an import finished, so the Undo button re-reads `lastUndo`.
    let refresh: Int
    let identifierPrefix: String

    @Environment(\.modelContext) private var modelContext
    @State private var undo: BudgetImportUndo?
    @State private var undoResult: String?
    @State private var isConfirming = false

    var body: some View {
        Group {
            if let resultLine, undoResult == nil {
                Text(resultLine)
                    .font(.footnote)
                    .accessibilityIdentifier("\(identifierPrefix).budgetResult")
            }
            if let undo {
                Button(BudgetImportService.undoTitle(undo)) { isConfirming = true }
                    .font(.footnote)
                    .accessibilityIdentifier("\(identifierPrefix).undoBudgets")
            }
            if let undoResult {
                Text(undoResult)
                    .font(.footnote)
                    .accessibilityIdentifier("\(identifierPrefix).budgetUndoResult")
            }
        }
        .onAppear { undo = BudgetImportService.lastUndo }
        .onChange(of: refresh) {
            undo = BudgetImportService.lastUndo
            undoResult = nil
        }
        .confirmationDialog("Undo the budget import?", isPresented: $isConfirming, titleVisibility: .visible, presenting: undo) { _ in
            Button("Undo budget import", role: .destructive) { runUndo() }
                .accessibilityIdentifier("\(identifierPrefix).confirmUndoBudgets")
            Button("Cancel", role: .cancel) {}
        } message: { undo in
            Text("Removes the \(ImportText.plural(undo.createdBudgets.count, "budget")) it added and the categories it created, "
                 + "and puts back \(ImportText.plural(undo.changes.count, "amount")) it changed. A budget or category you "
                 + "changed since, or one in use, is kept.")
        }
    }

    private func runUndo() {
        do {
            undoResult = try BudgetImportService.undo(context: modelContext)
        } catch {
            undoResult = error.localizedDescription
        }
        undo = BudgetImportService.lastUndo
        UIAccessibility.post(notification: .announcement, argument: undoResult ?? "")
    }
}
