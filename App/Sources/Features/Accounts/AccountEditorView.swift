import SwiftUI
import SwiftData
import FinanceCore

/// Add / edit an account. Presented as a sheet, so it owns its NavigationStack.
struct AccountEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    /// nil = create a new account.
    let account: AccountRecord?
    let nextSortOrder: Int

    @State private var name: String
    @State private var type: AccountType
    @State private var openingBalance: Decimal?
    @State private var isArchived: Bool
    @State private var owner: AccountOwner
    /// The kind as stored (verbatim: an unknown one from a newer build is kept unless the user picks).
    @State private var kindRaw: String
    @State private var kindPicked = false
    /// New investment account: its first value (PORT-3).
    @State private var currentValue: Decimal?
    @State private var valueDay = Date()
    @State private var saveError: String?
    @Query private var settingsRows: [AppSettingsRecord]
    @Query private var valuations: [ValuationRecord]

    init(account: AccountRecord?, nextSortOrder: Int) {
        self.account = account
        self.nextSortOrder = nextSortOrder
        _name = State(initialValue: account?.name ?? "")
        _type = State(initialValue: account?.accountType ?? .checking)
        _openingBalance = State(initialValue: account?.openingBalance ?? 0)
        _isArchived = State(initialValue: account?.isArchived ?? false)
        _owner = State(initialValue: account?.owner ?? .me)
        _kindRaw = State(initialValue: account?.investmentKindRaw ?? "")
    }

    private var valueCount: Int {
        guard let account else { return 0 }
        return valuations.filter { $0.accountId == account.id }.count
    }

    private var kindSelection: Binding<InvestmentKind?> {
        // A new account starts as Brokerage; an existing one without a kind (or with one from a newer
        // build) shows "Not set" and keeps what is stored until the user picks.
        Binding(get: { InvestmentKind(rawValue: kindRaw) ?? (account == nil && kindRaw.isEmpty ? .brokerage : nil) },
                set: { kindRaw = $0?.rawValue ?? kindRaw; kindPicked = $0 != nil })
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        if let account, account.isGone {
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
                    TextField("Name (e.g. Chase Checking)", text: $name)
                        .textInputAutocapitalization(.words)
                    Picker("Type", selection: $type) {
                        ForEach(AccountType.uiOrder, id: \.self) { accountType in
                            Label(accountType.uiLabel, systemImage: accountType.uiSymbolName)
                                .tag(accountType)
                        }
                    }
                    if type == .investment {
                        Picker("Kind", selection: kindSelection) {
                            if kindSelection.wrappedValue == nil {
                                Text("Not set").tag(InvestmentKind?.none)
                            }
                            ForEach(InvestmentKind.uiOrder, id: \.self) { kind in
                                Text(kind.uiLabel).tag(Optional(kind))
                            }
                        }
                        .accessibilityIdentifier("account.kind")
                    }
                } footer: {
                    if account != nil, type != .investment, valueCount > 0 {
                        Text(valueCount == 1
                             ? "1 value is kept but not used while the type isn't Investment."
                             : "\(valueCount) values are kept but not used while the type isn't Investment.")
                    }
                }

                Section {
                    // A menu, not segments: a long partner name doesn't get cut off, and a single user
                    // sees one quiet row ("Belongs to: Me") instead of a three-way control.
                    Picker("Belongs to", selection: $owner) {
                        ForEach(AccountOwner.allCases, id: \.self) { option in
                            Text(Household.label(for: option, partnerName: settingsRows.first?.partnerName)).tag(option)
                        }
                    }
                    .accessibilityIdentifier("account.owner")
                } footer: {
                    Text("Tracking a partner's money too? Set their accounts to them (name them in Settings) "
                         + "and the Dashboard gets an Everyone · Me · Partner filter. Joint accounts show "
                         + "under Everyone only.")
                }

                if type == .investment && account == nil {
                    Section {
                        // The date first: under the value field it sat under the keyboard while typing.
                        AsOfDatePicker(day: $valueDay)
                        AmountField(title: "Current value", amount: $currentValue)
                            .accessibilityIdentifier("account.currentValue")
                    } header: {
                        Text("Current value")
                    } footer: {
                        Text("From your statement or your provider's app. Keep it current with Update Values; transfers you log are added on top.")
                    }
                } else if type == .investment && valueCount > 0 {
                    Section {
                    } footer: {
                        Text("Its balance follows the values you enter (Update Value on the account).")
                    }
                } else {
                    Section {
                        AmountField(title: "Opening balance", amount: $openingBalance, allowsNegative: true)
                    } header: {
                        Text("Opening balance")
                    } footer: {
                        Text(type == .creditCard
                             ? "For a credit card, enter what you owe as a negative number."
                             : "The balance before the first transaction you record here.")
                    }
                }

                if let saveError {
                    Section { Text(saveError).foregroundStyle(Theme.negative) }
                }

                if account != nil {
                    Section {
                        Toggle("Archived", isOn: $isArchived)
                    } footer: {
                        Text("Archived accounts keep their history but are hidden from pickers and net worth.")
                    }
                }
            }
            .keyboardHideBar()
            .navigationTitle(account == nil ? "New Account" : "Edit Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private func save() {
        if let account, account.isGone {
            dismiss()
            return
        }
        let form = AccountEditing.Form(
            name: trimmedName, type: type, openingBalance: openingBalance ?? 0, isArchived: isArchived, owner: owner,
            pickedKind: kindPicked ? InvestmentKind(rawValue: kindRaw) : nil,
            currentValue: currentValue, valueDay: valueDay)
        do {
            if let account {
                try AccountEditing.update(account, with: form, context: modelContext)
            } else {
                try AccountEditing.create(form, sortOrder: nextSortOrder, context: modelContext,
                                          calendar: DashboardSnapshot.calendar)
            }
            dismiss()
        } catch {
            saveError = "Couldn't save: \(error.localizedDescription)"
        }
    }
}

#Preview {
    AccountEditorView(account: nil, nextSortOrder: 0)
        .modelContainer(PersistenceController.preview)
}
