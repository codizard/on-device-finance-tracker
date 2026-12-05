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
    /// The type when the sheet opened: the type is written only if the picker changed it (ACC-GR-10).
    private let typeAtOpen: AccountType
    /// "Opening balance" / "What you owed at the start" (positive for a card or loan; A3 review).
    @State private var opening: OpeningBalanceEntry
    @State private var isArchived: Bool
    @State private var owner: AccountOwner
    /// The kind as stored (verbatim: an unknown one from a newer build is kept unless the user picks).
    @State private var kindRaw: String
    @State private var kindPicked = false
    /// The Bank / brokerage field (A3); written only when edited (`institutionEdited`).
    @State private var institution: String
    @State private var institutionEdited = false
    /// New investment / loan / property: its first value / what you owe / estimate (PORT-3, ACC-25).
    @State private var currentValue: Decimal?
    @State private var valueDay = Date()
    @State private var valueDayPicked = false
    @State private var saveError: String?
    /// A4 (ACC-29, -32): a new account's "Read from a screenshot" — what the read left, and the number
    /// it put in the balance / value field (that field is "from a screenshot" while it still holds it).
    @State private var screenshot = ScreenshotFill()
    @State private var screenshotValue: Decimal?
    @Query private var settingsRows: [AppSettingsRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var accounts: [AccountRecord]

    init(account: AccountRecord?, nextSortOrder: Int) {
        self.account = account
        self.nextSortOrder = nextSortOrder
        _name = State(initialValue: account?.name ?? "")
        let type = account?.accountType ?? .checking
        _type = State(initialValue: type)
        typeAtOpen = type
        // A new account starts EMPTY (placeholder "0"; saved as 0 if left empty), so the user doesn't
        // have to delete a 0 before typing (F1).
        _opening = State(initialValue: OpeningBalanceEntry(stored: account?.openingBalance))
        _isArchived = State(initialValue: account?.isArchived ?? false)
        _owner = State(initialValue: account?.owner ?? .me)
        _kindRaw = State(initialValue: account?.investmentKindRaw ?? "")
        _institution = State(initialValue: account?.institution ?? "")
    }

    /// Value-family points of the account (values); balance updates are counted apart (ACC-GR-16).
    private var valueCount: Int {
        guard let account else { return 0 }
        return valuations.filter { $0.accountId == account.id && Valuation.family(ofSource: $0.sourceRaw) == .value }.count
    }

    private var balanceUpdateCount: Int {
        guard let account else { return 0 }
        return valuations.filter { $0.accountId == account.id && Valuation.family(ofSource: $0.sourceRaw) == .balance }.count
    }

    /// ACC-14 for the type shown now (follows the picker before Save).
    private var keptFooter: String? {
        guard let account else { return nil }
        return AccountEditing.keptButUnusedText(accountId: account.id, type: type,
                                                valuations: valuations.filter { $0.accountId == account.id }.toDomain())
    }

    /// The kind shown for the type shown: a new account starts at the type's first kind; an existing
    /// one without a kind for this type (or with one from a newer build) shows "Not set" and keeps
    /// what is stored until the user picks (PORT-GR-9; A3: an existing loan's kind is "Not set").
    private var shownKind: String? {
        let options = AccountKindUI.options(for: type).map(\.raw)
        if options.contains(kindRaw) { return kindRaw }
        return account == nil ? options.first : nil
    }

    private var kindSelection: Binding<String?> {
        Binding(get: { shownKind },
                set: { if let raw = $0, raw != shownKind { kindRaw = raw; kindPicked = true } })
    }

    private var institutionBinding: Binding<String> {
        Binding(get: { institution }, set: { if $0 != institution { institution = $0; institutionEdited = true } })
    }

    private var valueDayBinding: Binding<Date> {
        Binding(get: { valueDay }, set: { if $0 != valueDay { valueDay = $0; valueDayPicked = true } })
    }

    // MARK: Screenshot (A4, new accounts)

    /// A new investment / loan / property records its first point; any other type an opening balance.
    private var tracksPoints: Bool { type == .investment || type == .loan || type == .property }

    /// The number in the balance / value field, in the field's own terms.
    private var shownFieldValue: Decimal? { tracksPoints ? currentValue : opening.shown(for: type) }

    private var fieldFromScreenshot: Bool { screenshotValue != nil && shownFieldValue == screenshotValue }

    @ViewBuilder
    private var screenshotRows: some View {
        ScreenshotReadRow(idPrefix: "account", onRead: applyScreenshot,
                          onStart: { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                                     to: nil, from: nil, for: nil) })
        ScreenshotFillRows(fill: screenshot, idPrefix: "account",
                           currencyCode: settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode,
                           onChip: { fillField($0, chosen: true) })
    }

    private func applyScreenshot(_ reading: BalanceScreenReader.Reading?) {
        screenshot.startOver()
        guard let reading else {
            screenshot.message = BalanceScreenReader.nothingFoundText
            return
        }
        switch BalanceScreenReader.oneAccount(reading, type: type, name: nameToSave) {
        case .fill(let candidate):
            // A number the user typed is never replaced by a read (ACC-32): offered as a chip instead.
            if shownFieldValue != nil && !fieldFromScreenshot {
                screenshot.chips = [candidate]
            } else {
                fillField(candidate, chosen: false)
                if tracksPoints, let asOf = reading.asOf, !valueDayPicked {
                    valueDay = asOf
                    screenshot.banner? += " Date from the screenshot: \(ValueDates.short(asOf))."
                }
            }
        case .chips(let chips):
            screenshot.chips = chips
        case .nothing:
            screenshot.message = BalanceScreenReader.nothingFoundText
        }
    }

    private func fillField(_ candidate: BalanceScreenReader.Candidate, chosen: Bool) {
        guard let value = BalanceScreenReader.fieldValue(candidate, type: type) else { return }
        if tracksPoints { currentValue = value } else { opening.set(value, for: type) }
        screenshotValue = value
        screenshot.chips = []
        screenshot.message = nil
        screenshot.banner = BalanceScreenReader.bannerText(filled: 1, values: type == .investment)
    }

    private var openingBinding: Binding<Decimal?> {
        Binding(get: { opening.shown(for: type) }, set: { opening.set($0, for: type) })
    }

    private var others: [Account] { accounts.filter { $0.id != account?.id }.toDomain() }

    private var usedInstitutions: [String] { Institutions.used(by: accounts.toDomain()) }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The institution as it will be saved for the type shown (hidden rows keep it, but don't name).
    private var namingInstitution: String {
        AccountFormSections.showsInstitution(type) ? institution : ""
    }

    /// The suggestion before the clash rule (ACC-21).
    private var rawSuggestion: String? {
        Institutions.suggestedName(institution: namingInstitution, type: type, kindRaw: shownKind ?? "",
                                   used: usedInstitutions)
    }

    /// The grey name Save uses: never one that another account already has (folded).
    private var suggestedName: String? {
        guard trimmedName.isEmpty, let s = rawSuggestion,
              !Institutions.nameClashes(s, accounts: others, excluding: account?.id) else { return nil }
        return s
    }

    /// The name that would be saved, and the clash hint (Save disabled while it shows).
    private var nameToSave: String { trimmedName.isEmpty ? (suggestedName ?? "") : trimmedName }

    private var nameHint: String? {
        if trimmedName.isEmpty {
            guard let s = rawSuggestion, Institutions.nameClashes(s, accounts: others, excluding: account?.id) else { return nil }
            return Institutions.clashHint(s, type: type)
        }
        // An unchanged name of an existing account is never blocked (older data may have twins).
        if let account, trimmedName == account.name { return nil }
        return Institutions.nameClashes(trimmedName, accounts: others, excluding: account?.id)
            ? Institutions.clashHint(trimmedName, type: type) : nil
    }

    /// ACC-23: the "Chase?" chip of an existing account without an institution.
    private var chip: String? {
        guard let account, !institutionEdited else { return nil }
        return Institutions.chip(accountName: account.name, institution: account.institution, used: usedInstitutions)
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
                AccountFormSections(
                    name: $name, type: $type, kindSelection: kindSelection, institution: institutionBinding,
                    owner: $owner, openingBalance: openingBinding, currentValue: $currentValue, valueDay: valueDayBinding,
                    partnerName: settingsRows.first?.partnerName,
                    currencyCode: settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode,
                    isNew: account == nil, usedInstitutions: usedInstitutions, suggestedName: suggestedName,
                    nameHint: nameHint, institutionChip: chip, valueCount: valueCount,
                    balanceUpdateCount: balanceUpdateCount, keptFooter: keptFooter,
                    screenshotRows: account == nil ? AnyView(screenshotRows) : nil,
                    fieldFromScreenshot: fieldFromScreenshot
                )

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
                        .disabled(nameToSave.isEmpty || nameHint != nil)
                        .accessibilityIdentifier("account.save")
                }
            }
        }
    }

    private func save() {
        if let account, account.isGone {
            dismiss()
            return
        }
        var form = AccountEditing.Form(
            name: nameToSave, type: type, openingBalance: opening.value(for: type), isArchived: isArchived, owner: owner,
            pickedKind: nil, currentValue: currentValue, valueDay: valueDay,
            institution: account == nil ? namingInstitution : (institutionEdited ? institution : nil),
            typeChanged: account == nil || type != typeAtOpen,
            pickedKindRaw: kindPicked || account == nil ? shownKind : nil)
        // A4 (ACC-33): the first point keeps the screenshot source only if its number is still the read one.
        form.currentValueFromScreenshot = account == nil && tracksPoints && fieldFromScreenshot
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
