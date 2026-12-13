import SwiftUI
import SwiftData
import FinanceCore

/// Recurring rules: Suggested (RecurringDetector), Due now (remind items), Upcoming (next 30 days),
/// All rules — plus a List | Calendar toggle (BillCalendarView month grid).
/// Pushed from MoreView inside the More tab's NavigationStack — no own NavigationStack here.
/// Due / upcoming dates come from `FinanceCore.RecurrenceEngine` (via RecurringProcessor).
/// `@MainActor` (views are main-actor; `RecurringProcessor` is deliberately not actor-isolated so it
/// can also be called from nonisolated helpers on the iOS 17 SDK).
@MainActor
struct RecurringListView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [SortDescriptor(\RecurringRuleRecord.name)])
    private var rules: [RecurringRuleRecord]

    @Query private var accounts: [AccountRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    /// For Mark paid's "Already saved" note only (`DuplicateFinder.markPaidMatch`).
    @Query private var transactions: [TransactionRecord]

    @State private var editor: EditorTarget?
    @State private var pendingDelete: RecurringRuleRecord?
    /// Captured once per appearance so all sections agree on "now".
    @State private var now = Date()

    /// List | Calendar toggle.
    enum DisplayMode: String, Hashable, CaseIterable {
        case list = "List"
        case calendar = "Calendar"
    }
    @State private var displayMode: DisplayMode = .list
    /// Likely recurring items found by `RecurringDetector`; refreshed on appear and after changes
    /// (not per render — detection maps every transaction).
    @State private var suggestions: [RecurringSuggestion] = []
    @State private var actionError: String?
    @AppStorage(RecurringSuggestions.dismissedKey) private var dismissedSuggestionsJSON = "[]"

    static let upcomingDays = 30

    /// The id is captured when the target is created, so a rule deleted from the editor is never
    /// read again (reading a deleted SwiftData model can trap) while the sheet dismisses.
    struct EditorTarget: Identifiable {
        let id: String
        let rule: RecurringRuleRecord?

        static var new: EditorTarget { EditorTarget(id: "new", rule: nil) }
        static func edit(_ rule: RecurringRuleRecord) -> EditorTarget {
            EditorTarget(id: rule.id.uuidString, rule: rule)
        }
    }

    // MARK: Derived

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private var rulesById: [UUID: RecurringRuleRecord] {
        Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// One row per remind rule with something due: its oldest due occurrence + how many are due.
    private var dueRows: [RecurringDueRow] {
        let domain = rules.filter { $0.mode == .remind }.compactMap { $0.toDomain() }
        let items = RecurringProcessor.engine.dueItems(domain, asOf: now)
        var rows: [RecurringDueRow] = []
        var indexByRule: [UUID: Int] = [:]
        for item in items {
            if let index = indexByRule[item.ruleId] {
                rows[index].count += 1
            } else if let record = rulesById[item.ruleId] {
                indexByRule[item.ruleId] = rows.count
                rows.append(RecurringDueRow(rule: record, date: item.date, count: 1))
            }
        }
        if !rows.isEmpty {
            let history = transactions.toDomain()
            for i in rows.indices {
                guard let rule = rows[i].rule.toDomain(),
                      let match = DuplicateFinder.markPaidMatch(rule: rule, occurrence: rows[i].date, in: history,
                                                                calendar: RecurringProcessor.calendar) else { continue }
                rows[i].alreadySaved = DuplicateWarning.sentence(match, accounts: accounts, now: now)
            }
        }
        return rows
    }

    private var upcomingItems: [DueItem] {
        let domain = rules.compactMap { $0.toDomain() }
        return RecurringProcessor.engine.upcoming(domain, from: now, days: Self.upcomingDays)
    }

    private var activeRules: [RecurringRuleRecord] { rules.filter(\.isActive) }
    private var pausedRules: [RecurringRuleRecord] { rules.filter { !$0.isActive } }

    private func accountName(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return accounts.first(where: { $0.id == id })?.name
    }

    private func category(_ id: UUID?) -> CategoryRecord? {
        guard let id else { return nil }
        return categories.first(where: { $0.id == id })
    }

    // MARK: Body

    var body: some View {
        content
            .safeAreaInset(edge: .top) {
                Picker("View", selection: $displayMode) {
                    ForEach(DisplayMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
            .overlay {
                if rules.isEmpty && suggestions.isEmpty && displayMode == .list {
                    ContentUnavailableView {
                        Label("No Recurring Items", systemImage: "repeat")
                    } description: {
                        Text("Add bills, subscriptions, paychecks or transfers that repeat. Choose Auto-create to record them automatically, or Remind me to confirm each one.")
                    } actions: {
                        Button("Add Recurring") { editor = .new }
                            .prominentButton()
                    }
                }
            }
            .navigationTitle("Recurring")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editor = .new
                    } label: {
                        Label("Add Recurring", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $editor, onDismiss: { now = Date(); refreshSuggestions() }) { target in
                RecurringEditorView(rule: target.rule)
            }
            // `presenting:` hands the rule to the action: SwiftUI resets `isPresented` (which clears
            // `pendingDelete`) before the button action runs, so reading `pendingDelete` there is nil.
            .confirmationDialog("Delete this recurring rule?",
                                isPresented: Binding(get: { pendingDelete != nil },
                                                     set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible,
                                presenting: pendingDelete) { rule in
                Button("Delete Rule", role: .destructive) {
                    if !rule.isGone {
                        modelContext.delete(rule)
                        try? modelContext.save()
                    }
                    pendingDelete = nil
                    refreshSuggestions()
                }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: { _ in
                Text("Past transactions created from it stay in your history.")
            }
            .alert("Couldn't add recurring item",
                   isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
                Button("OK", role: .cancel) { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
            .onAppear {
                now = Date()
                refreshSuggestions()
            }
            .onChange(of: rules.count) {
                refreshSuggestions()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch displayMode {
        case .list:
            listContent
        case .calendar:
            BillCalendarView(
                rules: activeRules,
                categoriesById: Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                currencyCode: currencyCode,
                onSelectRule: { rule in editor = .edit(rule) }
            )
        }
    }

    private var listContent: some View {
        List {
            HouseholdWideNote()
            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions) { suggestion in
                        suggestionRow(suggestion)
                    }
                } header: {
                    Text("Suggested")
                } footer: {
                    Text(suggestions.count == 1
                         ? "We found 1 likely recurring item in your history."
                         : "We found \(suggestions.count) likely recurring items in your history.")
                }
            }

            let due = dueRows
            if !due.isEmpty {
                Section {
                    ForEach(due) { row in
                        dueRow(row)
                    }
                } header: {
                    Text("Due now")
                } footer: {
                    Text("Missed occurrences are shown one at a time, oldest first.")
                }
            }

            let upcoming = upcomingItems
            if !upcoming.isEmpty {
                Section("Upcoming · next \(Self.upcomingDays) days") {
                    ForEach(upcoming, id: \.self) { item in
                        if let rule = rulesById[item.ruleId] {
                            Button {
                                editor = .edit(rule)
                            } label: {
                                RecurringRow(rule: rule, category: category(rule.categoryId),
                                             subtitle: item.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                                             currencyCode: currencyCode)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // FORECAST1 / SUBS1: read-only screens built on these rules and the history (they follow
            // the person filter).
            if !rules.isEmpty || !transactions.isEmpty {
                Section("Overview") {
                    NavigationLink {
                        SubscriptionsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Subscriptions", systemImage: "creditcard")
                            Text("Recurring charges, monthly and yearly totals, price changes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("recurring.subscriptions")
                    NavigationLink {
                        CashAheadView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Cash ahead", systemImage: "chart.line.uptrend.xyaxis")
                            Text("Projected balance of checking, savings and cash for the next 30–90 days")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("recurring.cashAhead")
                }
            }

            if !activeRules.isEmpty {
                Section("Active rules") {
                    ForEach(activeRules) { rule in ruleRow(rule) }
                }
            }
            if !pausedRules.isEmpty {
                Section("Paused") {
                    ForEach(pausedRules) { rule in
                        ruleRow(rule).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Suggestions

    private func refreshSuggestions() {
        suggestions = RecurringSuggestions.find(
            context: modelContext,
            dismissed: RecurringSuggestions.decodeDismissed(dismissedSuggestionsJSON),
            now: Date()
        )
    }

    private func accept(_ suggestion: RecurringSuggestion, mode: RecurrenceMode) {
        do {
            try RecurringSuggestions.accept(suggestion, mode: mode, context: modelContext)
        } catch {
            actionError = error.localizedDescription
        }
        now = Date()
        refreshSuggestions()
    }

    private func dismiss(_ suggestion: RecurringSuggestion) {
        var ids = RecurringSuggestions.decodeDismissed(dismissedSuggestionsJSON)
        ids.insert(suggestion.id)
        dismissedSuggestionsJSON = RecurringSuggestions.encodeDismissed(ids)
        suggestions.removeAll { $0.id == suggestion.id }
    }

    private func suggestionRow(_ suggestion: RecurringSuggestion) -> some View {
        let amount = Money.formatSigned(suggestion.typicalAmount,
                                        isExpense: suggestion.type == .expense,
                                        isIncome: suggestion.type == .income,
                                        currencyCode: currencyCode)
        let next = suggestion.nextExpectedDate.formatted(.dateTime.month(.abbreviated).day())
        let hint = RecurringSuggestions.confidenceLabel(suggestion.confidence)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // One consistent marker for every suggestion, so the list reads as "suggested"
                // rather than mixing each guessed category's own colour and glyph.
                CategoryIcon(symbolName: "sparkles", colorHex: "#8E8E93")
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.merchant)
                    Text("\(suggestion.frequency.uiLabel) · next \(next)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(hint) · seen \(suggestion.occurrenceCount) times")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(amount)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
                    .foregroundStyle(suggestion.type == .income ? Theme.positive : Color.primary)
                    .accessibilityLabel(AmountSpeech.transaction(suggestion.typicalAmount, type: suggestion.type,
                                                                 currencyCode: currencyCode))
            }
            .accessibilityElement(children: .combine)

            HStack {
                Button {
                    accept(suggestion, mode: .remind)
                } label: {
                    Label("Remind me", systemImage: "bell")
                        .lineLimit(1)
                }
                .prominentButton()
                .accessibilityLabel("Add as reminder")
                Button {
                    accept(suggestion, mode: .autoCreate)
                } label: {
                    Label("Auto-create", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Add as auto-create")
                Spacer(minLength: 0)
                Button {
                    dismiss(suggestion)
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Dismiss suggestion")
            }
            .controlSize(.small)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
    }

    // MARK: Rows

    private func dueRow(_ row: RecurringDueRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RecurringRow(rule: row.rule, category: category(row.rule.categoryId),
                         subtitle: dueSubtitle(row), currencyCode: currencyCode)
            if let alreadySaved = row.alreadySaved {
                // Like the entry form's warning: informs, never blocks; Skip is the way out if it's the same.
                DuplicateNoteLabel(text: alreadySaved + " Mark paid adds another one; Skip if it's the same.")
                    .accessibilityIdentifier("recurring.markPaidDuplicate")
            }
            HStack {
                Button {
                    RecurringProcessor.markPaid(row.rule, occurrence: row.date, context: modelContext)
                    now = Date()
                } label: {
                    Label("Mark paid", systemImage: "checkmark.circle.fill")
                }
                .prominentButton()
                Button {
                    RecurringProcessor.skip(row.rule, occurrence: row.date, context: modelContext)
                    now = Date()
                } label: {
                    Label("Skip", systemImage: "forward.end")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func dueSubtitle(_ row: RecurringDueRow) -> String {
        let date = row.date.formatted(date: .abbreviated, time: .omitted)
        return row.count > 1 ? "Due \(date) · \(row.count - 1) more due" : "Due \(date)"
    }

    private func ruleRow(_ rule: RecurringRuleRecord) -> some View {
        Button {
            editor = .edit(rule)
        } label: {
            RecurringRow(rule: rule, category: category(rule.categoryId),
                         subtitle: ruleSubtitle(rule), currencyCode: currencyCode)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            // No destructive role: the row must stay until the confirmation dialog is answered.
            Button {
                pendingDelete = rule
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(Theme.negativeFill)
            Button {
                RecurringProcessor.setActive(rule, !rule.isActive, context: modelContext)
                now = Date()
            } label: {
                Label(rule.isActive ? "Pause" : "Resume",
                      systemImage: rule.isActive ? "pause.circle" : "play.circle")
            }
            .tint(rule.isActive ? Theme.warningFill : Theme.positiveFill)
        }
    }

    private func ruleSubtitle(_ rule: RecurringRuleRecord) -> String {
        var parts = [rule.frequencyLabel, rule.mode == .autoCreate ? "Auto" : "Remind"]
        if let account = accountName(rule.accountId) {
            if rule.transactionType == .transfer, let to = accountName(rule.toAccountId) {
                parts.append("\(account) → \(to)")
            } else {
                parts.append(account)
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// A remind rule's oldest unresolved occurrence (`date`) and how many occurrences are due in total.
struct RecurringDueRow: Identifiable {
    let rule: RecurringRuleRecord
    let date: Date
    var count: Int
    /// "Already saved on Oct 1 in Checking." (Mark paid would add a look-alike).
    var alreadySaved: String? = nil
    var id: UUID { rule.id }
}

/// Icon, name, subtitle and signed amount for a rule.
struct RecurringRow: View {
    let rule: RecurringRuleRecord
    let category: CategoryRecord?
    let subtitle: String
    let currencyCode: String

    var body: some View {
        HStack(spacing: 12) {
            if rule.transactionType == .transfer {
                CategoryIcon(symbolName: "arrow.left.arrow.right", colorHex: "#8E8E93")
            } else if let category {
                CategoryIcon(category: category)
            } else {
                CategoryIcon(symbolName: "repeat", colorHex: "#8E8E93")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Money.formatSigned(rule.amount,
                                    isExpense: rule.transactionType == .expense,
                                    isIncome: rule.transactionType == .income,
                                    currencyCode: currencyCode))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
                .foregroundStyle(rule.transactionType == .income ? Theme.positive : Color.primary)
                .accessibilityLabel(AmountSpeech.transaction(rule.amount, type: rule.transactionType,
                                                             currencyCode: currencyCode))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack { RecurringListView() }
        .modelContainer(PersistenceController.preview)
}
