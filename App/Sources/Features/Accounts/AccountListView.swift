import SwiftUI
import SwiftData
import FinanceCore

/// Accounts list with live balances and net worth. Pushed from MoreView (no own NavigationStack).
/// Accounts are archived, never deleted, because transactions reference them by id.
struct AccountListView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]

    @Query private var transactions: [TransactionRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @Query private var valuations: [ValuationRecord]

    @State private var isAddingAccount = false
    @State private var isUpdatingValues = false
    @State private var showArchived = false

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private var activeAccounts: [AccountRecord] { accounts.filter { !$0.isArchived } }
    private var cashAccounts: [AccountRecord] { activeAccounts.filter { $0.accountType != .investment } }
    private var investmentAccounts: [AccountRecord] { activeAccounts.filter { $0.accountType == .investment } }
    private var archivedAccounts: [AccountRecord] { accounts.filter { $0.isArchived } }

    var body: some View {
        let snapshot = AccountBalanceSnapshot(accounts: accounts, transactions: transactions, valuations: valuations)
        let balances = snapshot.balances

        List {
            HouseholdWideNote()
            if !activeAccounts.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Net worth")
                                .font(.headline)
                            Spacer()
                            Text(Money.format(snapshot.netWorth, currencyCode: currencyCode))
                                .font(.headline)
                                .monospacedDigit()
                        }
                        if let caption = investmentCaption(snapshot.summary) {
                            Text(caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(["Net worth, \(AmountSpeech.signed(snapshot.netWorth, currencyCode: currencyCode))",
                                         investmentCaption(snapshot.summary)].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityIdentifier("accounts.netWorth")
                }

                if !cashAccounts.isEmpty {
                    Section(investmentAccounts.isEmpty ? "Accounts" : "Cash & credit") {
                        ForEach(cashAccounts) { account in
                            accountLink(account, snapshot: snapshot)
                        }
                    }
                }

                if !investmentAccounts.isEmpty {
                    Section {
                        ForEach(investmentAccounts) { account in
                            accountLink(account, snapshot: snapshot)
                        }
                        Button {
                            isUpdatingValues = true
                        } label: {
                            Label("Update Values", systemImage: "square.and.pencil")
                        }
                        .accessibilityIdentifier("accounts.updateValues")
                    } header: {
                        HStack {
                            Text("Investments")
                            Spacer()
                            Text(Money.format(snapshot.summary.investments, currencyCode: currencyCode))
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            if !archivedAccounts.isEmpty {
                Section {
                    DisclosureGroup("Archived (\(archivedAccounts.count))", isExpanded: $showArchived) {
                        ForEach(archivedAccounts) { account in
                            NavigationLink(value: AccountRoute.detail(account.id)) {
                                AccountRow(
                                    account: account,
                                    balance: balances[account.id] ?? account.openingBalance,
                                    currencyCode: currencyCode,
                                    ownerLabel: ownerLabel(for: account),
                                    asOf: asOfText(account, snapshot: snapshot)
                                )
                            }
                            .foregroundStyle(.secondary)
                            .swipeActions(edge: .trailing) {
                                Button {
                                    setArchived(account, false)
                                } label: {
                                    Label("Restore", systemImage: "arrow.uturn.backward")
                                }
                                .tint(Theme.infoFill)
                            }
                        }
                    }
                } footer: {
                    Text("Archived accounts keep their history but are hidden from pickers and net worth.")
                }
            }

            if !accounts.isEmpty {
                Section {
                } footer: {
                    Text("Investment accounts (401(k), IRA, HSA, brokerage) are added with + and kept current with Update Values. Values stay on this iPhone.")
                }
            }
        }
        .overlay {
            if activeAccounts.isEmpty && archivedAccounts.isEmpty {
                ContentUnavailableView(
                    "No Accounts",
                    systemImage: "building.columns",
                    description: Text("Add an account to start tracking balances.")
                )
            }
        }
        .navigationTitle("Accounts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isAddingAccount = true
                } label: {
                    Label("Add Account", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $isAddingAccount) {
            AccountEditorView(account: nil, nextSortOrder: (accounts.map(\.sortOrder).max() ?? -1) + 1)
        }
        .sheet(isPresented: $isUpdatingValues) {
            ValueUpdateSheet(accountIds: investmentAccounts.map(\.id))
        }
    }

    private func accountLink(_ account: AccountRecord, snapshot: AccountBalanceSnapshot) -> some View {
        NavigationLink(value: AccountRoute.detail(account.id)) {
            AccountRow(
                account: account,
                balance: snapshot.balances[account.id] ?? account.openingBalance,
                currencyCode: currencyCode,
                ownerLabel: ownerLabel(for: account),
                asOf: asOfText(account, snapshot: snapshot)
            )
        }
        .swipeActions(edge: .trailing) {
            Button {
                setArchived(account, true)
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(Theme.warningFill)
        }
    }

    /// "as of Oct 1" / "No value entered" under an investment account's row (PORT-6).
    private func asOfText(_ account: AccountRecord, snapshot: AccountBalanceSnapshot) -> String? {
        guard account.accountType == .investment else { return nil }
        guard let anchor = snapshot.anchors[account.id] else { return "No value entered" }
        return "as of \(ValueDates.short(anchor.date))"
    }

    private func investmentCaption(_ summary: NetWorthSummary) -> String? {
        InvestmentCaption.text(summary)
    }

    /// "Me" / partner / "Joint" on each row, only once the household has someone besides "me".
    private func ownerLabel(for account: AccountRecord) -> String? {
        guard accounts.isHousehold else { return nil }
        return Household.label(for: account.owner, partnerName: settingsRows.first?.partnerName)
    }

    private func setArchived(_ account: AccountRecord, _ archived: Bool) {
        account.isArchived = archived
        try? modelContext.save()
    }
}

/// One account row: type icon, name, type, balance (negative shown in red; for credit cards a
/// negative balance is the amount owed).
struct AccountRow: View {
    let account: AccountRecord
    let balance: Decimal
    let currencyCode: String
    /// Set for a household: the row also says whose account it is ("Checking · Sam").
    var ownerLabel: String?
    /// Investment accounts: "as of Oct 1" / "No value entered".
    var asOf: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: account.accountType.uiSymbolName)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(.body)
                Text([account.typeLabel, ownerLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let asOf {
                    Text(asOf)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        // Spoken "value as of September 30" (PORT-6).
                        .accessibilityLabel(asOf.hasPrefix("as of") ? "value " + asOf : asOf)
                }
            }
            Spacer()
            Text(Money.format(balance, currencyCode: currencyCode))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
                .foregroundStyle(balance < 0 ? Theme.negative : Color.primary)
                // "negative $200.00" — for a credit card, the amount owed.
                .accessibilityLabel(AmountSpeech.signed(balance, currencyCode: currencyCode))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack { AccountListView() }
        .modelContainer(PersistenceController.preview)
}
