import SwiftUI
import SwiftData
import FinanceCore

/// BUDSUG1 "Suggest from my spending": one screen with a suggested monthly budget per top-level expense
/// category ("Groceries · usually $612 · suggest $625"), each with a tick, a stepper for the amount and — where
/// a budget exists — "Keep yours ($600)" (the default) or "Use $625"; categories left out are listed with the
/// reason. It writes nothing: Save hands the choices to `BudgetSuggestionService.apply`, which writes that plan
/// in one save. Cancel, a swipe and a restore / erase close it without writing.
@MainActor
struct BudgetSuggestionsView: View {
    let onSaved: (String) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var session: BudgetSuggestionService.Session?
    @State private var choices: [UUID: BudgetSuggestionChoice] = [:]
    @State private var saveError: String?
    @State private var closeAfterError = false
    @State private var isSaving = false

    init(onSaved: @escaping (String) -> Void) {
        self.onSaved = onSaved
    }

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }
    /// Whole units: "$612", "$625".
    private func whole(_ value: Decimal) -> String {
        value.formatted(.currency(code: currencyCode).precision(.fractionLength(0)))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let session {
                    content(session)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Suggested Budgets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { runSave() }
                        .disabled(session.map { $0.plan(choices).writesNothing } ?? true || isSaving)
                        .accessibilityIdentifier("budgetSuggest.save")
                }
            }
            .alert("Can't save budgets", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) { if closeAfterError { dismiss() } }
            } message: {
                Text(saveError ?? "")
            }
        }
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in dismiss() }
    }

    private func load() {
        guard session == nil else { return }
        if let s = try? BudgetSuggestionService.prepare(context: modelContext, currencyCode: currencyCode) {
            session = s
            choices = BudgetSuggestions.defaultChoices(s.suggestions)
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private func content(_ session: BudgetSuggestionService.Session) -> some View {
        let set = session.suggestions
        let plan = session.plan(choices)
        List {
            Section {
                if set.hasEnoughHistory {
                    Text(set.suggestions.isEmpty ? "No category to suggest yet." : plan.summary)
                        .font(.headline)
                        .accessibilityIdentifier("budgetSuggest.summary")
                    Text(monthsLine(set))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("budgetSuggest.months")
                } else {
                    Text("Not enough history yet")
                        .font(.headline)
                        .accessibilityIdentifier("budgetSuggest.notEnough")
                    Text("Suggestions need at least two full months of transactions. Import your history or keep "
                         + "adding spending, then come back.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if set.usesSampleData {
                    Text("From the sample data.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("budgetSuggest.sample")
                }
            } footer: {
                Text("A suggestion is your usual month (the median) rounded up. Refunds lower it; transfers don't "
                     + "count. Spending of everyone in the household counts. Nothing changes until you tap Save, and "
                     + "you can undo it.")
            }

            if !set.suggestions.isEmpty {
                Section {
                    ForEach(set.suggestions) { row($0) }
                } header: {
                    Text("Suggestions (\(set.suggestions.count))")
                }
            }

            if !set.skipped.isEmpty {
                Section {
                    ForEach(set.skipped) { skip in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skip.name)
                            Text(skip.text(money: whole))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("No suggestion (\(set.skipped.count))")
                }
                .accessibilityIdentifier("budgetSuggest.skipped")
            }
        }
    }

    private func monthsLine(_ set: BudgetSuggestionSet) -> String {
        guard let first = set.months.first, let last = set.months.last else { return "" }
        let style = Date.FormatStyle.dateTime.month(.wide).year()
        return "From \(first.start.formatted(style)) to \(last.start.formatted(style))"
            + " (\(set.months.count) full months)."
    }

    private func choice(_ s: BudgetSuggestion) -> BudgetSuggestionChoice {
        choices[s.categoryId] ?? BudgetSuggestionChoice(amount: s.suggested)
    }

    private func update(_ s: BudgetSuggestion, _ change: (inout BudgetSuggestionChoice) -> Void) {
        var c = choice(s)
        change(&c)
        choices[s.categoryId] = c
    }

    private func row(_ s: BudgetSuggestion) -> some View {
        let c = choice(s)
        let key = s.categoryId.uuidString
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    update(s) { $0.included.toggle() }
                } label: {
                    Image(systemName: c.included ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(c.included ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(c.included ? "Included" : "Not included")
                .accessibilityHint("Includes \(s.name) when you save")
                .accessibilityIdentifier("budgetSuggest.tick.\(s.name)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name)
                    Text("usually \(whole(s.usual)) · suggest \(whole(s.suggested))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("budgetSuggest.row.\(s.name)")
            }
            if c.included {
                if s.isSame {
                    Text("Already your budget.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    if s.existing == nil || c.replaceYours {
                        Stepper {
                            Text(money(c.amount)).monospacedDigit()
                        } onIncrement: {
                            update(s) { $0.amount += s.step }
                        } onDecrement: {
                            update(s) { $0.amount = max($0.amount - s.step, s.step) }
                        }
                        .accessibilityLabel("Budget for \(s.name)")
                        .accessibilityValue(money(c.amount))
                        .accessibilityIdentifier("budgetSuggest.amount.\(s.name)")
                    }
                    if let existing = s.existing {
                        Picker("Budget for \(s.name)", selection: Binding(
                            get: { c.replaceYours }, set: { value in update(s) { $0.replaceYours = value } })) {
                            Text("Keep yours (\(whole(existing.monthlyLimit)))").tag(false)
                            Text("Use \(whole(c.amount))").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("budgetSuggest.choice.\(s.name)")
                    }
                }
            }
        }
    }

    private func runSave() {
        guard let session, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let line = try BudgetSuggestionService.apply(session, choices: choices, context: modelContext)
            UIAccessibility.post(notification: .announcement, argument: line)
            onSaved(line)
            dismiss()
        } catch {
            closeAfterError = (error as? BudgetSuggestionService.Failure) == .stale
            saveError = error.localizedDescription
        }
    }
}

/// BUDSUG1: the last Save's result line and its Undo (session memory, `BudgetSuggestionService.lastUndo`) on
/// the Budgets screen. Undo asks first and says what it keeps.
@MainActor
struct BudgetSuggestionResultRows: View {
    let resultLine: String?
    /// Changes whenever a Save finished, so the Undo button re-reads `lastUndo`.
    let refresh: Int

    @Environment(\.modelContext) private var modelContext
    @State private var undo: BudgetImportUndo?
    @State private var undoResult: String?
    @State private var isConfirming = false

    var body: some View {
        Group {
            if let resultLine, undoResult == nil {
                Text(resultLine)
                    .font(.footnote)
                    .accessibilityIdentifier("budgets.suggestResult")
            }
            if undo != nil {
                Button(BudgetSuggestionService.undoTitle) { isConfirming = true }
                    .font(.footnote)
                    .accessibilityIdentifier("budgets.undoSuggest")
            }
            if let undoResult {
                Text(undoResult)
                    .font(.footnote)
                    .accessibilityIdentifier("budgets.suggestUndoResult")
            }
        }
        .onAppear { undo = BudgetSuggestionService.lastUndo }
        .onChange(of: refresh) {
            undo = BudgetSuggestionService.lastUndo
            undoResult = nil
        }
        .confirmationDialog("Undo the suggested budgets?", isPresented: $isConfirming, titleVisibility: .visible,
                            presenting: undo) { _ in
            Button("Undo suggested budgets", role: .destructive) { runUndo() }
                .accessibilityIdentifier("budgets.confirmUndoSuggest")
            Button("Cancel", role: .cancel) {}
        } message: { undo in
            Text("Removes the \(ImportText.plural(undo.createdBudgets.count, "budget")) it added and puts back "
                 + "\(ImportText.plural(undo.changes.count, "amount")) it changed. A budget you changed since is kept.")
        }
    }

    private func runUndo() {
        do {
            undoResult = try BudgetSuggestionService.undo(context: modelContext)
        } catch {
            undoResult = error.localizedDescription
        }
        undo = BudgetSuggestionService.lastUndo
        UIAccessibility.post(notification: .announcement, argument: undoResult ?? "")
    }
}
