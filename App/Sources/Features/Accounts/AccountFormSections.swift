import SwiftUI
import FinanceCore

/// The fields of an account, in the order the user thinks "a Chase checking account" (A3 §5.1):
/// Type → Bank / brokerage (not for Cash or Property) → Kind (investment, loan, property) → Name
/// (with a grey suggested name) → Belongs to → the opening balance, or for a new investment / loan /
/// property its current value / what you owe / estimated value. ONE form for Add / Edit Account and
/// onboarding's first account (F1). Only fields: the screen that shows it saves (`AccountEditing`).
struct AccountFormSections: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var name: String
    @Binding var type: AccountType
    /// The kind as the editor shows it, by raw value (nil = "Not set").
    let kindSelection: Binding<String?>
    @Binding var institution: String
    @Binding var owner: AccountOwner
    /// The opening-balance field in its own terms ("What you owed at the start" is positive).
    let openingBalance: Binding<Decimal?>
    /// New investment / loan / property: its first value / what you owe / estimate (PORT-3, ACC-25).
    @Binding var currentValue: Decimal?
    @Binding var valueDay: Date
    let partnerName: String?
    let currencyCode: String
    /// Creating (not editing).
    let isNew: Bool
    /// The household's institutions, most used first (suggestions, ACC-20).
    var usedInstitutions: [String] = []
    /// The grey name Save uses while the name is empty (ACC-21); nil = none.
    var suggestedName: String? = nil
    /// "You already have Chase Checking — add something, e.g. …1234." (Save is disabled then).
    var nameHint: String? = nil
    /// ACC-23: "Chase?" under the empty field of an existing account; tap fills it (nothing written
    /// until Save).
    var institutionChip: String? = nil
    /// Values (value family) recorded for the account being edited (0 for a new one).
    var valueCount: Int = 0
    /// Balance updates (balance family, A2) recorded for the account being edited.
    var balanceUpdateCount: Int = 0
    /// ACC-14: "3 values are kept but not used while the type isn't Investment." for the type shown.
    var keptFooter: String? = nil
    /// Header / footer of the first section (onboarding: "Your first account").
    var header: String? = nil
    var footer: String? = nil
    /// A4 (ACC-29): a new account's "Read from a screenshot" rows on top of its balance section
    /// (nil = none, e.g. onboarding).
    var screenshotRows: AnyView? = nil
    /// A4 (ACC-32): the balance / value field holds the number the screenshot filled (sparkle).
    var fieldFromScreenshot = false

    @FocusState private var institutionFocused: Bool

    /// The Bank / brokerage row: every type but Cash (§5.1) and Property (A3 review: a home's name
    /// comes from its kind). Hidden, the stored text is kept and shown again on a type change back.
    static func showsInstitution(_ type: AccountType) -> Bool { type != .cash && type != .property }

    private var suggestions: [String] {
        guard institutionFocused else { return [] }
        return Institutions.suggestions(typed: institution, used: usedInstitutions)
    }

    var body: some View {
        Section {
            typeRow
            if Self.showsInstitution(type) {
                TextField("Bank / brokerage", text: $institution)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($institutionFocused)
                    .accessibilityIdentifier("account.institution")
                ForEach(Array(suggestions.enumerated()), id: \.element) { index, suggestion in
                    Button {
                        institution = suggestion
                        institutionFocused = false
                    } label: {
                        Label(suggestion, systemImage: "building.columns")
                    }
                    .accessibilityIdentifier("account.institutionSuggestion.\(index)")
                }
                if let institutionChip, institution.isEmpty {
                    Button("\(institutionChip)?") { institution = institutionChip }
                        .accessibilityLabel("Bank: \(institutionChip)? Tap to fill")
                        .accessibilityIdentifier("account.institutionChip")
                }
                if institution.isEmpty && suggestions.isEmpty {
                    Text("Optional — the bank, card issuer or brokerage that holds it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("account.institutionFooter")
                }
            }
            let kinds = AccountKindUI.options(for: type)
            if !kinds.isEmpty {
                Picker("Kind", selection: kindSelection) {
                    if kindSelection.wrappedValue == nil {
                        Text("Not set").tag(String?.none)
                    }
                    ForEach(kinds, id: \.raw) { kind in
                        Text(kind.label).tag(Optional(kind.raw))
                    }
                }
                .accessibilityIdentifier("account.kind")
            }
            // The title stays the label (tests and VoiceOver); the suggestion is the grey prompt.
            TextField("Name (e.g. Chase Checking)", text: $name,
                      prompt: Text(suggestedName ?? "Name (e.g. Chase Checking)"))
                .textInputAutocapitalization(.words)
                .accessibilityIdentifier("account.name")
            if name.trimmingCharacters(in: .whitespaces).isEmpty, let suggestedName {
                Text("Suggested name — Save uses it")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Suggested name, \(suggestedName). Save uses it.")
                    .accessibilityIdentifier("account.nameSuggested")
            }
            if let nameHint {
                Label(nameHint, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("account.nameHint")
            }
        } header: {
            if let header { Text(header) }
        } footer: {
            if !isNew, let keptFooter {
                Text(keptFooter)
                    .accessibilityIdentifier("account.keptFooter")
            } else if let footer {
                Text(footer)
            }
        }

        Section {
            // A menu, not segments: a long partner name doesn't get cut off, and a single user
            // sees one quiet row ("Belongs to: Me") instead of a three-way control.
            Picker("Belongs to", selection: $owner) {
                ForEach(AccountOwner.allCases, id: \.self) { option in
                    Text(Household.label(for: option, partnerName: partnerName)).tag(option)
                }
            }
            .accessibilityIdentifier("account.owner")
        } footer: {
            Text("Tracking a partner's money too? Set their accounts to them (name them in Settings) "
                 + "and the Dashboard gets an Everyone · Me · Partner filter. Joint accounts show "
                 + "under Everyone only.")
        }

        balanceSection
    }

    /// The Type row. At accessibility sizes a menu on its own full-width line whose label wraps (a
    /// Picker row truncated "Checking" to "C…ing", A3 review), like the import's Categories list.
    @ViewBuilder
    private var typeRow: some View {
        let picker = Picker("Type", selection: $type) {
            ForEach(AccountType.uiOrder, id: \.self) { accountType in
                Label(accountType.uiLabel, systemImage: accountType.uiSymbolName)
                    .tag(accountType)
            }
        }
        if dynamicTypeSize.isAccessibilitySize {
            // The whole row is the menu (one control for VoiceOver and taps).
            Menu {
                // Buttons, not the Picker: a Picker inside a Menu renders as a submenu.
                ForEach(AccountType.uiOrder, id: \.self) { accountType in
                    Button {
                        type = accountType
                    } label: {
                        if accountType == type {
                            Label(accountType.uiLabel, systemImage: "checkmark")
                        } else {
                            Label(accountType.uiLabel, systemImage: accountType.uiSymbolName)
                        }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Type").font(.footnote).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline) {
                        Text(type.uiLabel)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Type, \(type.uiLabel)")
            .accessibilityIdentifier("account.type")
        } else {
            picker.accessibilityIdentifier("account.type")
        }
    }

    @ViewBuilder
    private var balanceSection: some View {
        if isNew && (type == .investment || type == .loan || type == .property) {
            Section {
                if let screenshotRows { screenshotRows }
                // The date first: under the value field it sat under the keyboard while typing.
                AsOfDatePicker(day: $valueDay)
                HStack {
                    AmountField(title: firstPointTitle, amount: $currentValue, currencyCode: currencyCode,
                                allowsNegative: type == .loan, placeholder: "0")
                        .accessibilityIdentifier("account.currentValue")
                    if fieldFromScreenshot { ScreenshotSparkle(id: "account.sparkle") }
                }
            } header: {
                Text(firstPointTitle)
            } footer: {
                switch type {
                case .loan:
                    Text("Log your monthly payment as you do today (an expense, e.g. Housing > Mortgage). Update what you owe "
                         + "from your statement. Extra principal: log a transfer to this loan.")
                        .accessibilityIdentifier("account.loanFooter")
                case .property:
                    Text("Your estimate, e.g. from a recent appraisal. Keep it current with Update; the app doesn't look up prices.")
                default:
                    Text("From your statement or your provider's app. Keep it current with Update Values; transfers you log are added on top.")
                }
            }
        } else if type == .investment && valueCount > 0 {
            Section {
            } footer: {
                Text("Its balance follows the values you enter (Update Value on the account).")
            }
        } else {
            let owes = OpeningBalanceEntry.asksWhatYouOwed(type)
            let title = owes ? "What you owed at the start" : type == .property ? "Value at the start" : "Opening balance"
            Section {
                if isNew, let screenshotRows { screenshotRows }
                // Empty with a "0" placeholder for a new account: nothing to delete before typing.
                HStack {
                    AmountField(title: title, amount: openingBalance, currencyCode: currencyCode,
                                allowsNegative: type != .property, placeholder: "0")
                        .accessibilityIdentifier("account.openingBalance")
                    if isNew && fieldFromScreenshot { ScreenshotSparkle(id: "account.sparkle") }
                }
            } header: {
                Text(title)
            } footer: {
                Text(openingFooter(owes: owes))
                    + Text(!isNew && balanceUpdateCount > 0
                           ? " From your latest balance update on, the update sets the balance (Update Balance on the account)."
                           : "")
            }
        }
    }

    private var firstPointTitle: String {
        switch type {
        case .loan: return "What you owe"
        case .property: return "Estimated value"
        default: return "Current value"
        }
    }

    private func openingFooter(owes: Bool) -> String {
        if owes {
            return isNew ? "What you owe on it today. A credit balance: tap ±."
                : "What you owed before the first transaction you record here. A credit balance: tap ±."
        }
        return isNew ? "What's in the account today." : "The balance before the first transaction you record here."
    }
}
