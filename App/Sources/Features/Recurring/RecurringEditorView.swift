import SwiftUI
import SwiftData
import FinanceCore

/// Add / edit a recurring rule. Presented as a sheet, so it owns its NavigationStack.
/// Field rules are checked by `FinanceCore.Validation.errors(for:)`; schedule math stays in FinanceCore.
/// `@MainActor` like the other views; `RecurringProcessor` itself is deliberately not actor-isolated.
@MainActor
struct RecurringEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    /// nil = create a new rule.
    let rule: RecurringRuleRecord?

    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]

    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]

    @Query private var settingsRows: [AppSettingsRecord]
    /// History for `CategoryScope` (which category groups fit the rule's type).
    @Query private var transactions: [TransactionRecord]

    @State private var name: String
    @State private var type: TransactionType
    @State private var amount: Decimal?
    @State private var merchant: String
    @State private var categoryId: UUID?
    @State private var accountId: UUID?
    @State private var toAccountId: UUID?
    @State private var frequencyChoice: FrequencyChoice
    @State private var customEvery: Int
    @State private var customUnit: FrequencyUnit
    /// Twice a month: the two paydays (31 = last day of the month).
    @State private var semiMonthlyFirst: Int
    @State private var semiMonthlySecond: Int
    @State private var startDate: Date
    @State private var hasEndDate: Bool
    @State private var endDate: Date
    @State private var mode: RecurrenceMode
    @State private var isActive: Bool
    /// New rules: the category the editor filled in for income (`CategorySuggester`: the payer's
    /// income history, else the income default). Switching away from Income or typing another payer
    /// replaces it; a category the user picked (even the same one) is never replaced.
    @State private var suggestedCategoryId: UUID?
    /// The suggestion came from that payer's own income history, not the default.
    @State private var suggestionIsHistory = false
    /// The user chose in the category picker (also "None"): no more suggestions.
    @State private var categoryWasPicked = false
    /// Mapped once per data change, not per merchant keystroke.
    @State private var historyCache = RenderCache<Int, [FinanceCore.Transaction]>()
    @State private var categoryCache = RenderCache<Int, [FinanceCore.Category]>()
    @State private var saveErrors: [String] = []
    @State private var isConfirmingDelete = false
    /// Set before deleting so the body stops reading the rule while the sheet dismisses.
    @State private var isDeleting = false

    /// `prefill` (new rules only): the fields of a rule built elsewhere (SUBS1 "Set up as recurring"
    /// from a detected subscription), shown for the user to check; nothing is saved until Save.
    init(rule: RecurringRuleRecord?, prefill: RecurringRule? = nil) {
        self.rule = rule
        let template = rule == nil ? prefill : nil
        let domain = rule?.toDomain() ?? template
        let frequency = domain?.frequency ?? .monthly
        _name = State(initialValue: rule?.name ?? template?.name ?? "")
        _type = State(initialValue: rule?.transactionType ?? template?.type ?? .expense)
        _amount = State(initialValue: rule?.amount ?? template?.amount)
        _merchant = State(initialValue: rule?.merchant ?? template?.merchant ?? "")
        _categoryId = State(initialValue: rule?.categoryId ?? template?.categoryId)
        _accountId = State(initialValue: rule?.accountId ?? template?.accountId)
        _toAccountId = State(initialValue: rule?.toAccountId ?? template?.toAccountId)
        _frequencyChoice = State(initialValue: FrequencyChoice(frequency))
        // Most common US payroll pattern by default: the 15th and the last day.
        let days = frequency.semiMonthlyDays ?? (15, 31)
        _semiMonthlyFirst = State(initialValue: days.first)
        _semiMonthlySecond = State(initialValue: days.second)
        if case let .custom(every, unit) = frequency {
            _customEvery = State(initialValue: max(1, every))
            _customUnit = State(initialValue: unit)
        } else {
            _customEvery = State(initialValue: 1)
            _customUnit = State(initialValue: .month)
        }
        let start = rule?.startDate ?? template?.startDate ?? Date()
        _startDate = State(initialValue: start)
        _hasEndDate = State(initialValue: rule?.endDate != nil)
        _endDate = State(initialValue: rule?.endDate ?? start)
        // New rules default to "Remind me": never move money without the user opting in.
        _mode = State(initialValue: rule?.mode ?? template?.mode ?? .remind)
        _isActive = State(initialValue: rule?.isActive ?? true)
        // A prefilled category is the template's choice: never replaced by the income suggestion.
        _categoryWasPicked = State(initialValue: template?.categoryId != nil)
    }

    // MARK: Income default

    /// Fills a new income rule's empty (or still suggested) category, and removes the suggestion when
    /// the type moves away from Income.
    private func suggestIncomeCategory(for newType: TransactionType) {
        guard rule == nil, !categoryWasPicked, categoryId == nil || categoryId == suggestedCategoryId else { return }
        let suggestion = newType == .income
            ? CategorySuggester.suggest(
                merchant: merchant, type: .income,
                history: historyCache.value(for: DataSignature.transactions(transactions)) { transactions.toDomain() },
                categories: categoryCache.value(for: DataSignature.categories(categories)) { categories.toDomain() })
            : nil
        categoryId = suggestion?.categoryId
        suggestedCategoryId = suggestion?.categoryId
        suggestionIsHistory = suggestion.map { !$0.isGuess } ?? false
    }

    /// The picker's choice is the user's (also "None"): it is never replaced and no longer called a
    /// suggestion.
    private var pickedCategory: Binding<UUID?> {
        Binding(get: { categoryId }, set: { categoryId = $0; suggestedCategoryId = nil; categoryWasPicked = true })
    }

    // MARK: Derived

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Non-archived accounts, plus the rule's current ones so an archived selection still displays.
    private var pickableAccounts: [AccountRecord] {
        accounts.filter { !$0.isArchived || $0.id == accountId || $0.id == toAccountId }
    }

    private var categoryIds: Set<UUID> { Set(categories.map(\.id)) }

    private var parentCategories: [CategoryRecord] {
        categories.filter { category in
            guard !category.isArchived || category.id == categoryId else { return false }
            guard let parentId = category.parentId else { return true }
            return !categoryIds.contains(parentId)
        }
    }

    /// Groups that fit the type first (Income → the Income group), then the rest after a divider.
    private var orderedParentGroups: (fitting: [CategoryRecord], other: [CategoryRecord]) {
        // Each category once (an orphaned child is both "top level" and "has a parent").
        let split = CategoryScope.split(categories: categories.filter { !$0.isArchived || $0.id == categoryId }.toDomain(),
                                        type: type, history: historyCache.value(for: DataSignature.transactions(transactions)) { transactions.toDomain() })
        let byId = Dictionary(parentCategories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (split.fitting.compactMap { byId[$0] }, split.other.compactMap { byId[$0] })
    }

    private func children(of parent: CategoryRecord) -> [CategoryRecord] {
        categories.filter { $0.parentId == parent.id && (!$0.isArchived || $0.id == categoryId) }
    }

    /// Twice a month needs two different days (15 & 15 would be once a month).
    private var semiMonthlyDaysCollide: Bool {
        frequencyChoice == .semiMonthly && semiMonthlyFirst == semiMonthlySecond
    }

    private var frequency: Frequency {
        frequencyChoice.frequency(every: customEvery, unit: customUnit, days: (semiMonthlyFirst, semiMonthlySecond))
    }

    // MARK: Body

    var body: some View {
        if isDeleting {
            Color.clear
        } else if let rule, rule.isGone {
            // Deleted elsewhere (or wiped by restore / erase): leave instead of reading it.
            Color.clear.onAppear { dismiss() }
        } else {
            form
        }
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (e.g. Rent, Netflix)", text: $name)
                        .textInputAutocapitalization(.words)
                    Picker("Type", selection: $type) {
                        ForEach([TransactionType.expense, .income, .transfer], id: \.self) { value in
                            Text(value.recurringUILabel).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    AmountField(title: "Amount", amount: $amount, currencyCode: currencyCode)
                    if type != .transfer {
                        TextField("Merchant (optional)", text: $merchant)
                            .textInputAutocapitalization(.words)
                    }
                }

                Section {
                    if type != .transfer {
                        Picker("Category", selection: pickedCategory) {
                            Text("None").tag(UUID?.none)
                            let groups = orderedParentGroups
                            ForEach(groups.fitting) { parent in
                                Text(parent.name).tag(Optional(parent.id))
                                ForEach(children(of: parent)) { child in
                                    Text("   " + child.name).tag(Optional(child.id))
                                }
                            }
                            if !groups.other.isEmpty {
                                Divider()
                                ForEach(groups.other) { parent in
                                    Text(parent.name).tag(Optional(parent.id))
                                    ForEach(children(of: parent)) { child in
                                        Text("   " + child.name).tag(Optional(child.id))
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("recurring.category")
                    }
                    Picker(type == .transfer ? "From account" : "Account", selection: $accountId) {
                        Text("Choose…").tag(UUID?.none)
                        ForEach(pickableAccounts) { account in
                            Text(account.name).tag(Optional(account.id))
                        }
                    }
                    if type == .transfer {
                        Picker("To account", selection: $toAccountId) {
                            Text("Choose…").tag(UUID?.none)
                            ForEach(pickableAccounts) { account in
                                Text(account.name).tag(Optional(account.id))
                            }
                        }
                    }
                } footer: {
                    if type == .income, let suggestedCategoryId, categoryId == suggestedCategoryId {
                        Text(suggestionIsHistory ? "Last used for this payer."
                                                 : "Suggested for income. Change it if this isn't pay.")
                            .accessibilityIdentifier("recurring.suggestedCategory")
                    }
                }

                Section("Schedule") {
                    Picker("Repeats", selection: $frequencyChoice) {
                        ForEach(FrequencyChoice.allCases) { choice in
                            Text(choice.label).tag(choice)
                        }
                    }
                    if frequencyChoice == .custom {
                        Stepper(value: $customEvery, in: 1...365) {
                            Text("Every \(customEvery)")
                        }
                        Picker("Unit", selection: $customUnit) {
                            ForEach(FrequencyUnit.uiOrder, id: \.self) { unit in
                                Text(unit.uiLabel(plural: customEvery != 1)).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if frequencyChoice == .semiMonthly {
                        Picker(type == .income ? "First payday" : "First day", selection: $semiMonthlyFirst) {
                            ForEach(1...31, id: \.self) { day in
                                Text(MonthDayLabel.text(day).capitalizingFirstLetter).tag(day)
                            }
                        }
                        .accessibilityIdentifier("recurring.semiMonthlyFirst")
                        Picker(type == .income ? "Second payday" : "Second day", selection: $semiMonthlySecond) {
                            ForEach(1...31, id: \.self) { day in
                                Text(MonthDayLabel.text(day).capitalizingFirstLetter).tag(day)
                            }
                        }
                        .accessibilityIdentifier("recurring.semiMonthlySecond")
                        if semiMonthlyDaysCollide {
                            Label("Choose two different days.", systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(Theme.warning)
                        }
                    }
                    DatePicker("Starts", selection: $startDate, displayedComponents: .date)
                    Toggle("Ends", isOn: $hasEndDate)
                    if hasEndDate {
                        DatePicker("End date", selection: $endDate, in: startDate..., displayedComponents: .date)
                    }
                }

                Section {
                    Picker("When due", selection: $mode) {
                        Text("Remind me").tag(RecurrenceMode.remind)
                        Text("Auto-create").tag(RecurrenceMode.autoCreate)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Active", isOn: $isActive)
                } footer: {
                    Text(mode == .autoCreate
                         ? "A transaction is added automatically on each due date, including past dates since the start date."
                         : "Due items appear under Due now; tap Mark paid to record the transaction or Skip.")
                }

                if !saveErrors.isEmpty {
                    Section {
                        ForEach(saveErrors, id: \.self) { message in
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.negative)
                        }
                    }
                }

                if rule != nil {
                    Section {
                        Button("Delete Rule", role: .destructive) { isConfirmingDelete = true }
                    } footer: {
                        Text("Transactions already recorded from this rule are kept.")
                    }
                }
            }
            .keyboardHideBar()
            .navigationTitle(rule == nil ? "New Recurring" : "Edit Recurring")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedName.isEmpty || semiMonthlyDaysCollide)
                }
            }
            .confirmationDialog("Delete this recurring rule?", isPresented: $isConfirmingDelete,
                                titleVisibility: .visible) {
                Button("Delete Rule", role: .destructive) { deleteRule() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Past transactions created from it stay in your history.")
            }
            .onChange(of: type) { _, newType in
                // Keep the field combination valid as the type changes.
                if newType == .transfer { categoryId = nil } else { toAccountId = nil }
                suggestIncomeCategory(for: newType)
            }
            .onChange(of: merchant) { _, _ in
                // The payer's own income history wins over the default.
                if type == .income { suggestIncomeCategory(for: .income) }
            }
            .onAppear {
                // New rule: default to the last-used account, else the first active one.
                guard accountId == nil else { return }
                if let lastUsed = settingsRows.first?.lastUsedAccountId,
                   pickableAccounts.contains(where: { $0.id == lastUsed }) {
                    accountId = lastUsed
                } else {
                    accountId = pickableAccounts.first?.id
                }
            }
        }
    }

    // MARK: Actions

    private func save() {
        if let rule, rule.isGone {
            dismiss()
            return
        }
        guard let accountId else {
            saveErrors = ["Choose an account."]
            return
        }
        let candidate = RecurringRule(
            id: rule?.id ?? UUID(),
            name: trimmedName,
            amount: amount ?? 0,
            type: type,
            categoryId: type == .transfer ? nil : categoryId,
            accountId: accountId,
            toAccountId: type == .transfer ? toAccountId : nil,
            merchant: type == .transfer ? "" : merchant.trimmingCharacters(in: .whitespacesAndNewlines),
            frequency: frequency,
            startDate: startDate,
            endDate: hasEndDate ? max(endDate, startDate) : nil,
            mode: mode,
            lastProcessedDate: rule?.lastProcessedDate,
            isActive: rule?.isActive ?? isActive
        )
        let errors = Validation.errors(for: candidate)
        guard errors.isEmpty else {
            saveErrors = errors.map(\.recurringUIMessage)
            return
        }

        do {
            if let rule {
                try rule.update(from: candidate)
                // Pause/resume goes through the processor so a resume restarts from today.
                RecurringProcessor.setActive(rule, isActive, context: modelContext)
            } else {
                modelContext.insert(try RecurringRuleRecord(candidate))
                try modelContext.save()
            }
        } catch {
            saveErrors = ["Couldn't save this rule. Please try again."]
            return
        }
        // A new or edited auto-create rule may already have due occurrences.
        RecurringProcessor.run(context: modelContext)
        dismiss()
    }

    private func deleteRule() {
        guard let rule, !rule.isGone else { dismiss(); return }
        isDeleting = true
        // Generated transactions keep their recurringRuleId; only the rule goes away.
        modelContext.delete(rule)
        try? modelContext.save()
        dismiss()
    }
}

#Preview {
    RecurringEditorView(rule: nil)
        .modelContainer(PersistenceController.preview)
}

private extension String {
    /// "last day" → "Last day"; "15th" unchanged.
    var capitalizingFirstLetter: String { prefix(1).uppercased() + dropFirst() }
}
