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
    @Query private var holdings: [HoldingRecord]

    @State private var isAddingAccount = false
    /// The Update sheet of one section (A2, §7.1): exactly that section's accounts, in its order.
    @State private var updating: UpdateRequest?
    @State private var showArchived = false

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private var activeAccounts: [AccountRecord] { accounts.filter { !$0.isArchived } }

    /// Most money first, debts last, like the Dashboard (FinanceCore `Balances.orderedByBalance`).
    private func byBalance(_ records: [AccountRecord], _ snapshot: AccountBalanceSnapshot) -> [AccountRecord] {
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Balances.orderedByBalance(records.map(\.id), balances: snapshot.balances).compactMap { byId[$0] }
    }

    var body: some View {
        let snapshot = AccountBalanceSnapshot(accounts: accounts, transactions: transactions, valuations: valuations)
        let balances = snapshot.balances
        let archivedAccounts = byBalance(accounts.filter { $0.isArchived }, snapshot)
        // §7.1 / ACC-26: Cash & credit, Investments, Property, Loans — each non-empty one with its
        // Total (when there is more than one section) and one Update for exactly its accounts.
        let sections = NetWorthSection.allCases.compactMap { section -> AccountSection? in
            let list = byBalance(activeAccounts.filter { NetWorthSection.of($0.toDomain()) == section }, snapshot)
            return list.isEmpty ? nil : AccountSection(section: section, accounts: list)
        }

        List {
            HouseholdWideNote()
            if !activeAccounts.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        NameAmountLayout {
                            Text("Net worth")
                                .font(.headline)
                        } amount: {
                            Text(Money.format(snapshot.netWorth, currencyCode: currencyCode))
                                .font(.headline)
                                .monospacedDigit()
                                .accessibilityIdentifier("accounts.netWorthAmount")
                        }
                        if let assetsDebts = AssetsDebtsCaption.text(snapshot.summary, currencyCode: currencyCode) {
                            Text(assetsDebts)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("accounts.assetsDebts")
                        }
                        if let caption = investmentCaption(snapshot.summary) {
                            Text(caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(["Net worth, \(AmountSpeech.signed(snapshot.netWorth, currencyCode: currencyCode))",
                                         AssetsDebtsCaption.spoken(snapshot.summary, currencyCode: currencyCode),
                                         investmentCaption(snapshot.summary)].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityIdentifier("accounts.netWorth")
                    netWorthTrendRow(snapshot.netWorthPoints)
                }

                ForEach(sections) { group in
                    let section = group.section, list = group.accounts
                    Section {
                        // With one section the net worth above already is its total.
                        if sections.count > 1 {
                            totalRow(subtotal(section, snapshot.summary), identifier: Self.totalId(section))
                        }
                        // P3: the gain of the investments' latest positions, only from the files'
                        // cost basis ("Gain for N of M holdings"); nothing without positions files.
                        if section == .investments {
                            investmentsGainRow(list)
                        }
                        ForEach(list) { account in
                            accountLink(account, snapshot: snapshot)
                        }
                    } header: {
                        // One Update per section (A2, §7.1): Update Balances / Values for exactly these
                        // accounts. The former "Update Values" row is the Investments header button (ACC-12).
                        UpdateSectionHeader(hint: section == .investments ? "Opens Update Values for these accounts"
                                                : "Opens Update Balances for these accounts",
                                            identifier: Self.updateId(section)) {
                            updating = UpdateRequest(accountIds: list.map(\.id))
                        } title: {
                            Text(sections.count == 1 && section == .cashAndCredit ? "Accounts" : section.title)
                        }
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
                    Text("Add any account with +. Keep balances current with Update, from your statement or your bank's app. Values stay on this iPhone.")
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
        .sheet(item: $updating) { request in
            ValueUpdateSheet(accountIds: request.accountIds)
        }
    }

    /// Under the headline (ACC-1…3): the net worth chart of the last 12 month ends + now and the
    /// change in words; a tap opens Reports → Net worth. With one point: when the chart starts.
    @ViewBuilder
    private func netWorthTrendRow(_ points: [BalancePoint]) -> some View {
        if points.count >= 2 {
            NavigationLink(value: AccountRoute.netWorthReport) {
                VStack(alignment: .leading, spacing: 6) {
                    BalanceTrendChart(points: points, title: "Net worth", currencyCode: currencyCode)
                        .accessibilityIdentifier("accounts.netWorthChart")
                    TrendCaption(points: points, currencyCode: currencyCode, identifier: "accounts.netWorthChange")
                }
            }
            .accessibilityHint("Opens the net worth report")
        } else {
            TrendCaption(points: points, currencyCode: currencyCode, identifier: "accounts.netWorthStart")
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

    /// The ids of each section's Update button and Total row (A2's two kept; A3 adds Property, Loans).
    static func updateId(_ section: NetWorthSection) -> String {
        switch section {
        case .cashAndCredit: return "accounts.updateBalances"
        case .investments: return "accounts.updateValues"
        case .property: return "accounts.updateProperty"
        case .loans: return "accounts.updateLoans"
        }
    }

    static func totalId(_ section: NetWorthSection) -> String {
        switch section {
        case .cashAndCredit: return "accounts.cashTotal"
        case .investments: return "accounts.investmentsTotal"
        case .property: return "accounts.propertyTotal"
        case .loans: return "accounts.loansTotal"
        }
    }

    private func subtotal(_ section: NetWorthSection, _ summary: NetWorthSummary) -> Decimal {
        switch section {
        case .cashAndCredit: return summary.cashAndCredit
        case .investments: return summary.investments
        case .property: return summary.property
        case .loans: return summary.loans
        }
    }

    @ViewBuilder
    private func investmentsGainRow(_ list: [AccountRecord]) -> some View {
        let performance = InvestmentPerformanceSnapshot(accounts: list.toDomain(), valuations: valuations.toDomain(),
                                                        holdings: holdings.filter { !$0.isGone }.toDomain(),
                                                        calendar: DashboardSnapshot.calendar)
        if performance.allocation.accountsCovered > 0 {
            GainSummaryRow(summary: performance.summary, currencyCode: currencyCode, source: performance.datesText,
                           identifier: "accounts.investmentsGain")
        }
    }

    /// "Total  $12,345.00", the first row of each section when there is more than one.
    private func totalRow(_ total: Decimal, identifier: String) -> some View {
        NameAmountLayout {
            Text("Total")
                .font(.headline)
        } amount: {
            Text(Money.format(total, currencyCode: currencyCode))
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(total < 0 ? Theme.negative : Color.primary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Total, \(AmountSpeech.signed(total, currencyCode: currencyCode))")
        .accessibilityIdentifier(identifier)
    }

    /// "as of Oct 1" / "No value entered" under an investment account's row (PORT-6); "as of Oct 22"
    /// under any other account with a balance update (A2); else "Last transaction Oct 21" (its latest
    /// transaction), nothing when it has none.
    private func asOfText(_ account: AccountRecord, snapshot: AccountBalanceSnapshot) -> String? {
        AccountRow.asOfText(isInvestment: account.accountType == .investment, anchor: snapshot.anchors[account.id],
                            latestTransaction: snapshot.latestTransactionDates[account.id])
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

/// "Assets $425,007.00 · Debts −$300,800.00" under the net worth (A3 §5.4, ACC-26): shown once there
/// is a debt, so a mortgage never hides in one number.
enum AssetsDebtsCaption {
    static func text(_ s: NetWorthSummary, currencyCode: String) -> String? {
        guard s.debts < 0 else { return nil }
        return "Assets \(Money.format(s.assets, currencyCode: currencyCode)) · Debts \(Money.format(s.debts, currencyCode: currencyCode))"
    }

    static func spoken(_ s: NetWorthSummary, currencyCode: String) -> String? {
        guard s.debts < 0 else { return nil }
        return "assets \(AmountSpeech.signed(s.assets, currencyCode: currencyCode)), debts \(AmountSpeech.signed(s.debts, currencyCode: currencyCode))"
    }
}

/// One section of the Accounts page and its accounts, in order.
struct AccountSection: Identifiable {
    let section: NetWorthSection
    let accounts: [AccountRecord]
    var id: NetWorthSection { section }
}

/// Which accounts an Update sheet opens for (a section's, the Dashboard card's, one account's).
struct UpdateRequest: Identifiable {
    let id = UUID()
    let accountIds: [UUID]
}

/// A section / card header with a trailing **Update** button: icon AND the word (toolbar-style
/// labels render icon-only, SESSION_HANDOFF §5), never upper-cased (A2, ACC-11/-12, §7.1/§7.2).
struct UpdateSectionHeader<Title: View>: View {
    let hint: String
    let identifier: String
    let action: () -> Void
    @ViewBuilder let title: () -> Title

    var body: some View {
        // Side by side when both fit on one line; stacked otherwise (at accessibility sizes the
        // words broke mid-word: "INVEST-MENTS", "Up-date").
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title().fixedSize()
                Spacer(minLength: 8)
                button.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                title()
                button
            }
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "square.and.pencil")
                    .accessibilityHidden(true)
                Text("Update")
            }
            .font(.subheadline.weight(.semibold))
            .textCase(nil)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Update")
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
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
    /// Investment accounts: "as of Oct 1" / "No value entered"; others: "Last transaction Oct 21".
    var asOf: String? = nil

    /// "Last transaction Oct 21" from an account's latest transaction date; nil when it has none.
    /// (F1 said "Updated Oct 21"; since A2 "Update" is the balance action, so the row says what it is.)
    static func updatedText(_ date: Date?) -> String? {
        date.map { "Last transaction \(ValueDates.short($0))" }
    }

    /// The line under a row: an investment's "as of <value day>" / "No value entered" (PORT-6); any
    /// other account's "as of <update day>" once it has a balance update (its balance is based on it,
    /// §7.1); else "Last transaction <date>" (F1).
    static func asOfText(isInvestment: Bool, anchor: Valuation?, latestTransaction: Date?) -> String? {
        if let anchor { return "as of \(ValueDates.short(anchor.date))" }
        return isInvestment ? "No value entered" : updatedText(latestTransaction)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: AccountKindUI.symbol(type: account.accountType, kindRaw: account.investmentKindRaw))
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            NameAmountLayout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name)
                        .font(.body)
                    // ACC-24: "Chase · Checking · Sam".
                    Text(account.subtitle(ownerLabel: ownerLabel))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let asOf {
                        Text(asOf)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            // Spoken "value as of September 30" (PORT-6) / "balance as of …" (A2).
                            .accessibilityLabel(asOf.hasPrefix("as of")
                                                ? (account.accountType == .investment ? "value " : "balance ") + asOf
                                                : asOf)
                    }
                }
            } amount: {
                Text(Money.format(balance, currencyCode: currencyCode))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
                    .foregroundStyle(balance < 0 ? Theme.negative : Color.primary)
                    // "negative $200.00" — for a credit card, the amount owed.
                    .accessibilityLabel(AmountSpeech.signed(balance, currencyCode: currencyCode))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack { AccountListView() }
        .modelContainer(PersistenceController.preview)
}
