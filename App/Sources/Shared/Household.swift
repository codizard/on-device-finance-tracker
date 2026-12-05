import SwiftUI
import SwiftData
import FinanceCore

/// Names and the shared filter control for a household tracked on one phone (`AccountOwner`,
/// `PersonFilter` in FinanceCore). The filter choice is app-wide (`@AppStorage`), so Dashboard,
/// Transactions and Reports always show the same person.
enum Household {
    /// `@AppStorage` key for the selected `PersonFilter`.
    static let filterKey = "personFilter"

    static func partnerDisplayName(_ stored: String?) -> String {
        let name = stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Partner" : name
    }

    /// The partner's name when the user has set one (Settings), else nil. HOUSE1's "Me & partner"
    /// view and its Dashboard card show only then.
    static func partnerNameIfSet(_ stored: String?) -> String? {
        let name = stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    static func label(for owner: AccountOwner, partnerName: String?) -> String {
        switch owner {
        case .me: return "Me"
        case .partner: return partnerDisplayName(partnerName)
        case .joint: return "Joint"
        }
    }

    static func label(for filter: PersonFilter, partnerName: String?) -> String {
        switch filter {
        case .everyone: return "Everyone"
        case .me: return "Me"
        case .partner: return partnerDisplayName(partnerName)
        }
    }

    static func symbol(for filter: PersonFilter) -> String {
        switch filter {
        case .everyone: return "person.2"
        case .me, .partner: return "person"
        }
    }
}

/// Toolbar menu "Everyone ▾ / Me / <Partner>". Shown only for a household (some account is the
/// partner's or joint): a single user never sees it.
struct PersonFilterMenu: View {
    @Binding var filter: PersonFilter
    let partnerName: String?

    var body: some View {
        Menu {
            Picker("Show", selection: $filter) {
                ForEach(PersonFilter.allCases, id: \.self) { option in
                    Label(Household.label(for: option, partnerName: partnerName),
                          systemImage: Household.symbol(for: option))
                        .tag(option)
                }
            }
        } label: {
            // Text, not just an icon (a toolbar shows a Label's icon only): the name of whose data is
            // on screen must always be visible, or one person's numbers read as everyone's.
            HStack(spacing: 4) {
                Image(systemName: Household.symbol(for: filter))
                Text(Household.label(for: filter, partnerName: partnerName))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
        }
        // VoiceOver: "Showing Sam, button" — whose data is on screen, then that it can be changed.
        .accessibilityLabel("Showing \(Household.label(for: filter, partnerName: partnerName))")
        .accessibilityHint("Choose whose transactions to show")
        .accessibilityIdentifier("household.filter")
    }
}

extension Sequence where Element == AccountRecord {
    /// The household filter is worth showing (FinanceCore rule).
    var isHousehold: Bool { PersonFilter.isHousehold(map { $0.toDomain() }) }

    /// Account ids in view for `filter`, or nil for everyone.
    func ids(for filter: PersonFilter) -> Set<UUID>? { filter.accountIds(map { $0.toDomain() }) }
}

extension Sequence where Element == TransactionRecord {
    /// Records in view for these account ids (nil = all).
    func inView(_ accountIds: Set<UUID>?) -> [TransactionRecord] {
        guard accountIds != nil else { return Array(self) }
        return filter { PersonFilter.includes(accountId: $0.accountId, toAccountId: $0.toAccountId, accountIds: accountIds) }
    }
}

extension Sequence where Element == RecurringRuleRecord {
    /// Rules in view for these account ids (nil = all).
    func inView(_ accountIds: Set<UUID>?) -> [RecurringRuleRecord] {
        guard accountIds != nil else { return Array(self) }
        return filter { PersonFilter.includes(accountId: $0.accountId, toAccountId: $0.toAccountId, accountIds: accountIds) }
    }
}

/// One line at the top of a screen that is always household-wide (Budgets, Recurring, Accounts)
/// while the person filter elsewhere shows one person — so "Sam" on the Dashboard is never read
/// as "Sam's budgets". Renders nothing when no person filter is in effect.
struct HouseholdWideNote: View {
    @Query private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone

    var body: some View {
        if accounts.isHousehold, personFilter != .everyone {
            let name = Household.label(for: personFilter, partnerName: settingsRows.first?.partnerName)
            Section {
                Label("Shown for everyone in the household. The \(name) filter applies to the Dashboard, "
                      + "Transactions and Reports.", systemImage: "person.2")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("household.wideNote")
            }
        }
    }
}
