import SwiftUI
import SwiftData
import FinanceCore

/// Monthly budgets per category (one limit per category, applied to every month).
/// Shown inside the Budgets tab's NavigationStack owned by RootView — no own NavigationStack here.
/// All spend / remaining / status values come from `BudgetMonthSnapshot` -> FinanceCore BudgetCalculator.
struct BudgetsView: View {
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]

    @Query private var budgets: [BudgetRecord]
    @Query private var transactions: [TransactionRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    /// Any date inside the displayed month.
    @State private var month = Date()
    @State private var expanded: Set<UUID> = []
    @State private var editing: CategoryRecord?
    /// Budget math maps every record and runs BudgetCalculator per category; recompute only when
    /// the data or the displayed month changes.
    @State private var snapshotCache = RenderCache<SnapshotKey, BudgetMonthSnapshot>()
    /// BUDIMP1 "Import budgets…": the import flow, every file read as budgets.
    @StateObject private var importFlow = ImportFlowModel()
    @State private var isPickingFile = false
    @State private var budgetsResult: String?
    @State private var budgetImports = 0
    /// BUDSUG1 "Suggest from my spending…": the sheet, its result line and a counter for the Undo row.
    @State private var isSuggesting = false
    @State private var suggestResult: String?
    @State private var suggestSaves = 0
    @Environment(\.modelContext) private var modelContext

    struct SnapshotKey: Equatable {
        let transactions: Int
        let categories: Int
        let budgets: Int
        let monthStart: Date
        /// Today's start: anything "current month" derived from the snapshot must not survive midnight.
        let day: Date
    }

    /// Gregorian / device-time-zone calendar, the same one the dashboard uses.
    private var calendar: Calendar { DashboardSnapshot.calendar }

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private var isCurrentMonth: Bool {
        calendar.isDate(month, equalTo: Date(), toGranularity: .month)
    }

    var body: some View {
        let key = SnapshotKey(
            transactions: DataSignature.transactions(transactions),
            categories: DataSignature.categories(categories),
            budgets: DataSignature.budgets(budgets),
            monthStart: calendar.dateInterval(of: .month, for: month)?.start ?? calendar.startOfDay(for: month),
            day: calendar.startOfDay(for: Date())
        )
        let snapshot = snapshotCache.value(for: key) {
            BudgetMonthSnapshot(month: month, categories: categories, budgets: budgets,
                                transactions: transactions, calendar: calendar)
        }
        List {
            HouseholdWideNote()
            Section {
                monthSwitcher
                if snapshot.hasBudgets {
                    summary(snapshot)
                } else if !categories.isEmpty {
                    Button {
                        isSuggesting = true
                    } label: {
                        Label("Suggest from my spending…", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .prominentButton()
                    .accessibilityIdentifier("budgets.suggestEmpty")
                }
            } footer: {
                if !snapshot.hasBudgets {
                    Text("No budgets yet. Get a suggestion for each category from your last three months, or tap a category below to set a monthly limit. Each limit applies to every month, and a parent category's budget includes spending in its subcategories.")
                }
            }

            ForEach(snapshot.groups) { group in
                Section {
                    lineButton(group.parent, isChild: false)
                    if !group.children.isEmpty {
                        DisclosureGroup(isExpanded: expansionBinding(group.id)) {
                            ForEach(group.children) { child in
                                lineButton(child, isChild: true)
                            }
                        } label: {
                            Text("Subcategories (\(group.children.count))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            importSection(hasBudgets: snapshot.hasBudgets)
        }
        .overlay {
            if categories.isEmpty {
                ContentUnavailableView("No Categories", systemImage: "square.grid.2x2",
                                       description: Text("Add categories under More › Categories, then set budgets here."))
            }
        }
        .navigationTitle("Budgets")
        .toolbar {
            if !isCurrentMonth {
                ToolbarItem(placement: .primaryAction) {
                    Button("This Month") { month = Date() }
                }
            }
        }
        .importFlow(isPicking: $isPickingFile, model: importFlow) { line in
            budgetsResult = line
            budgetImports += 1
        }
        .sheet(isPresented: $isSuggesting) {
            BudgetSuggestionsView { line in
                suggestResult = line
                suggestSaves += 1
            }
        }
        .sheet(item: $editing) { category in
            BudgetEditorView(category: category,
                             budget: budgets.first(where: { $0.categoryId == category.id }),
                             currencyCode: currencyCode)
        }
    }

    // MARK: Pieces

    /// BUDIMP1: bring budgets from YNAB, Monarch or a spreadsheet (the preview shows everything first).
    private func importSection(hasBudgets: Bool) -> some View {
        Section {
            if hasBudgets {
                // BUDSUG1: with no budgets the same action is the prominent button at the top (one per screen).
                Button {
                    isSuggesting = true
                } label: {
                    Label("Suggest from my spending…", systemImage: "wand.and.stars")
                }
                .accessibilityIdentifier("budgets.suggest")
            }
            BudgetSuggestionResultRows(resultLine: suggestResult, refresh: suggestSaves)
            Button {
                importFlow.prefersBudgets = true
                importFlow.pick(present: { isPickingFile = true }, context: modelContext)
            } label: {
                Label("Import budgets…", systemImage: "square.and.arrow.down")
            }
            .disabled(importFlow.isBusy)
            .accessibilityIdentifier("budgets.import")
            PasteButton(payloadType: String.self) { strings in
                let text = strings.joined(separator: "\n")
                Task { @MainActor in
                    importFlow.prefersBudgets = true
                    importFlow.paste(text, context: modelContext)
                }
            }
            .accessibilityIdentifier("budgets.paste")
            BudgetImportResultRows(resultLine: budgetsResult, refresh: budgetImports, identifierPrefix: "budgets")
        } footer: {
            Text("Suggestions come from your last three full months. Imports read YNAB (the Plan.csv of Export Plan), "
                 + "Monarch, or any spreadsheet with a category and a monthly amount column. You see every budget, and "
                 + "keep yours where you already have one, before anything changes.")
        }
    }

    private var monthSwitcher: some View {
        HStack {
            Button {
                shiftMonth(-1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("Previous month")
            Spacer()
            Text(month.formatted(.dateTime.month(.wide).year()))
                .font(.headline)
            Spacer()
            Button {
                shiftMonth(1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel("Next month")
        }
        .buttonStyle(.borderless)
    }

    private func summary(_ snapshot: BudgetMonthSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading) {
                    // Only categories with a budget count here; total spending is on the Dashboard.
                    Text("Spent in budgeted categories").font(.caption).foregroundStyle(.secondary)
                    Text(Money.format(snapshot.totalSpent, currencyCode: currencyCode))
                        .font(.title3.weight(.semibold)).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("Budgeted").font(.caption).foregroundStyle(.secondary)
                    Text(Money.format(snapshot.totalBudgeted, currencyCode: currencyCode))
                        .font(.title3.weight(.semibold)).monospacedDigit()
                }
            }
            BudgetBar(fraction: snapshot.totalProgress.fraction, status: snapshot.totalProgress.status)
            if snapshot.totalProgress.status != .under {
                // Status in words too, not only the bar color.
                BudgetStatusLabel(status: snapshot.totalProgress.status)
                    .font(.caption)
                    .accessibilityHidden(true) // the bar's value already says it
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func lineButton(_ line: BudgetMonthSnapshot.Line, isChild: Bool) -> some View {
        Button {
            editing = line.category
        } label: {
            BudgetLineRow(line: line, isChild: isChild, currencyCode: currencyCode)
        }
        .buttonStyle(.plain)
    }

    private func expansionBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { isOn in
                if isOn { expanded.insert(id) } else { expanded.remove(id) }
            }
        )
    }

    private func shiftMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: month) {
            month = next
        }
    }
}

// MARK: - Row

struct BudgetLineRow: View {
    let line: BudgetMonthSnapshot.Line
    let isChild: Bool
    let currencyCode: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                CategoryIcon(category: line.category, size: isChild ? 26 : 32)
                Text(line.category.name)
                    .font(isChild ? .subheadline : .body)
                Spacer()
                if let progress = line.progress {
                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(spacing: 4) {
                            // Shape + color, so "approaching" / "over" is not conveyed by color alone.
                            if let symbol = BudgetStatusStyle.symbol(for: progress.status) {
                                Image(systemName: symbol)
                                    .font(.caption)
                                    .foregroundStyle(BudgetStatusStyle.color(for: progress.status))
                                    .accessibilityHidden(true)
                            }
                            Text(remainingText(progress))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(progress.status == .over ? Theme.negative : Color.primary)
                                .monospacedDigit()
                        }
                        Text("\(Money.format(progress.spent, currencyCode: currencyCode)) of \(Money.format(progress.budget.monthlyLimit, currencyCode: currencyCode))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Set budget")
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                        if line.spent > 0 {
                            Text("\(Money.format(line.spent, currencyCode: currencyCode)) spent")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
            if let progress = line.progress {
                BudgetBar(fraction: progress.fraction, status: progress.status)
            }
        }
        .padding(.leading, isChild ? 8 : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func remainingText(_ progress: BudgetProgress) -> String {
        if progress.remaining < 0 {
            return "\(Money.format(-progress.remaining, currencyCode: currencyCode)) over"
        }
        return "\(Money.format(progress.remaining, currencyCode: currencyCode)) left"
    }
}

/// Progress bar colored by FinanceCore's BudgetStatus. `fraction` is BudgetProgress.fraction
/// (spent / limit, computed in FinanceCore); the Double conversion and clamping are display-only.
struct BudgetBar: View {
    let fraction: Decimal
    let status: BudgetStatus

    private var fillFraction: Double {
        min(max(NSDecimalNumber(decimal: fraction).doubleValue, 0), 1)
    }

    var body: some View {
        ProgressView(value: fillFraction)
            .tint(BudgetStatusStyle.color(for: status))
            // Read as part of the combined row: "62 percent of budget used, approaching limit".
            .accessibilityLabel("Budget")
            .accessibilityValue("\(AmountSpeech.budgetUsed(fraction)), \(BudgetStatusStyle.label(for: status).lowercased())")
    }
}

/// Presentation for FinanceCore's BudgetStatus: color, a shape for non-color cues, and words.
enum BudgetStatusStyle {
    static func color(for status: BudgetStatus) -> Color {
        switch status {
        case .under: return Theme.positive
        case .approaching: return Theme.warning
        case .over: return Theme.negative
        }
    }

    static func symbol(for status: BudgetStatus) -> String? {
        switch status {
        case .under: return nil
        case .approaching: return "exclamationmark.circle.fill"
        case .over: return "exclamationmark.triangle.fill"
        }
    }

    static func label(for status: BudgetStatus) -> String {
        switch status {
        case .under: return "On track"
        case .approaching: return "Approaching limit"
        case .over: return "Over budget"
        }
    }
}

/// "⚠︎ Over budget" — icon + text in the status color (the text stays readable via the icon).
struct BudgetStatusLabel: View {
    let status: BudgetStatus

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = BudgetStatusStyle.symbol(for: status) {
                Image(systemName: symbol)
                    .foregroundStyle(BudgetStatusStyle.color(for: status))
                    .accessibilityHidden(true)
            }
            Text(BudgetStatusStyle.label(for: status))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Editor

/// Set / change / remove the monthly limit for one category. Sheet, so it owns its NavigationStack.
struct BudgetEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let category: CategoryRecord
    let budget: BudgetRecord?
    let currencyCode: String

    @State private var limit: Decimal?
    @State private var isConfirmingRemove = false

    init(category: CategoryRecord, budget: BudgetRecord?, currencyCode: String) {
        self.category = category
        self.budget = budget
        self.currencyCode = currencyCode
        _limit = State(initialValue: budget?.monthlyLimit)
    }

    private var isValid: Bool { (limit ?? 0) > 0 }

    var body: some View {
        if category.isGone {
            // Wiped by restore / erase while the sheet was open: leave instead of reading it.
            Color.clear.onAppear { dismiss() }
        } else {
            form
        }
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        CategoryIcon(category: category)
                        Text(category.name).font(.headline)
                    }
                    AmountField(title: "Monthly limit", amount: $limit, currencyCode: currencyCode)
                } footer: {
                    Text(category.parentId == nil
                         ? "Applies to every month and includes spending in this category's subcategories."
                         : "Applies to every month.")
                }
                if budget != nil {
                    Section {
                        Button("Remove Budget", role: .destructive) { isConfirmingRemove = true }
                    }
                }
            }
            .navigationTitle(budget == nil ? "Set Budget" : "Edit Budget")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!isValid)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .confirmationDialog("Remove this budget?", isPresented: $isConfirmingRemove, titleVisibility: .visible) {
            Button("Remove Budget", role: .destructive) { remove() }
        } message: {
            Text("The monthly limit for \(category.name) is removed. Your transactions are not changed.")
        }
    }

    private func save() {
        guard let limit, limit > 0 else { return }
        guard !category.isGone, budget?.isGone != true else { dismiss(); return }
        // The one budget write path (BUDIMP1): the import uses it too.
        try? BudgetEditing.save(limit: limit, categoryId: category.id, budget: budget, context: modelContext)
        dismiss()
    }

    private func remove() {
        if let budget { try? BudgetEditing.removeBudget(budget, context: modelContext) }
        dismiss()
    }
}

#Preview {
    NavigationStack { BudgetsView() }
        .modelContainer(PersistenceController.preview)
}
