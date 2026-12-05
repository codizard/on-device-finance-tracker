import SwiftUI
import SwiftData
import FinanceCore

/// One account (PORTFOLIO.md §6.2, ACCOUNTS_NET_WORTH.md §5.3 / §7.5): its balance, the point it is
/// based on (an investment's value, any other account's balance update, A2), Update Value / Update
/// Balance and the history of those points. Pushed by value (`AccountRoute.detail`) from the
/// Accounts list and the Dashboard; looks the account up by id, so a restore can't leave it
/// reading a deleted record.
struct AccountDetailView: View {
    let accountId: UUID

    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var transactions: [TransactionRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var holdings: [HoldingRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var isEditing = false
    @State private var isUpdating = false
    @State private var editingValue: ValuationRecord?
    @State private var pendingDelete: Valuation?
    @State private var deleteError: String?
    /// "Holdings as of …" maps every holding: recomputed only when values or holdings change.
    @State private var holdingsCache = RenderCache<HoldingsKey, HoldingsAsOf?>()

    struct HoldingsKey: Equatable {
        let accountId: UUID
        let valuations: Int
        let holdings: Int
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let recentCount = 5
    /// Holdings shown before "Show all N" (PORTFOLIO.md §14.7.3).
    static let holdingsShown = 25

    private var calendar: Calendar { DashboardSnapshot.calendar }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var account: AccountRecord? { accounts.first { $0.id == accountId && !$0.isGone } }

    var body: some View {
        if let account {
            content(account)
        } else {
            ContentUnavailableView("This account is no longer here.", systemImage: "building.columns")
        }
    }

    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    /// "+$300.00" / "−$20.00", the sign glued to the amount (U+2060) so a line never breaks between them.
    private func signed(_ value: Decimal) -> String {
        (value > 0 ? "+\u{2060}" : value < 0 ? "−\u{2060}" : "") + money(abs(value))
    }

    @ViewBuilder
    private func content(_ account: AccountRecord) -> some View {
        let domainAccount = account.toDomain()
        let domainTransactions = transactions.toDomain()
        let domainValuations = valuations.toDomain()
        let balance = Balances.balance(of: domainAccount, transactions: domainTransactions, valuations: domainValuations,
                                       calendar: calendar)
        // The latest point of the account's own family (a value, or a balance update): the balance
        // starts from it. The other family's points are kept and never used (ACC-GR-7).
        let anchor = ValueHistory.anchor(accountId: account.id, family: domainAccount.valuationFamily,
                                         valuations: domainValuations, asOf: nil, calendar: calendar)
        let loggedSince = anchor.map {
            ValueHistory.loggedSince($0, accountId: account.id, transactions: domainTransactions)
        } ?? 0
        let own = transactions
            .filter { $0.accountId == account.id || $0.toAccountId == account.id }
            .sorted { $0.date > $1.date }

        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(money(balance))
                        .font(.largeTitle.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(balance < 0 ? Theme.negative : Color.primary)
                        .accessibilityLabel(AmountSpeech.signed(balance, currencyCode: currencyCode))
                        .accessibilityIdentifier("accountDetail.balance")
                    // ACC-24: "Chase · Checking · Sam".
                    Text(account.subtitle(ownerLabel: ownerLabel(account)))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("accountDetail.subtitle")
                    if domainAccount.isValueTracked {
                        if let anchor {
                            Text("Value as of \(ValueDates.short(anchor.valuation.date))")
                                .font(.subheadline)
                                .accessibilityLabel("Value as of \(ValueDates.spoken(anchor.valuation.date))")
                            if loggedSince != 0 {
                                Text("incl. \(signed(loggedSince)) logged since")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No value entered")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if let anchor {
                        // §5.3: "Updated Oct 22 · incl. −$12.50 logged since".
                        Text(["Updated \(ValueDates.short(anchor.valuation.date))",
                              loggedSince != 0 ? "incl. \(signed(loggedSince)) logged since" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("accountDetail.updated")
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 4)
                if !account.isArchived {
                    Button {
                        isUpdating = true
                    } label: {
                        Label(domainAccount.isValueTracked ? "Update Value" : "Update Balance",
                              systemImage: "square.and.pencil")
                    }
                    .accessibilityIdentifier(domainAccount.isValueTracked ? "accountDetail.updateValue"
                                             : "accountDetail.updateBalance")
                }
            }

            // "Balance over time" right above the history list: an investment's holdings stay near
            // the top (ACC-8 / §7.5).
            if domainAccount.isValueTracked {
                holdingsSection(account, valuations: domainValuations)
            }
            balanceTrendSection(domainAccount, transactions: domainTransactions, valuations: domainValuations)

            // Portfolio P3: gain from the files' cost basis, allocation, change between two values.
            if domainAccount.isValueTracked {
                AccountPerformanceSections(account: domainAccount,
                                           asOf: latestHoldings(account, valuations: domainValuations),
                                           valuations: domainValuations, transactions: domainTransactions,
                                           currencyCode: currencyCode, calendar: calendar)
            }

            valueHistorySection(account, domainAccount, valuations: domainValuations, transactions: domainTransactions)

            Section {
                if own.isEmpty {
                    Text("No transactions in this account yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(own.prefix(Self.recentCount)) { record in
                        transactionRow(record)
                    }
                    if own.count > Self.recentCount {
                        NavigationLink(value: AccountRoute.transactions(account.id)) {
                            Text("Show all \(own.count)")
                        }
                        .accessibilityIdentifier("accountDetail.showAll")
                    }
                }
            } header: {
                Text("Transactions")
            }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }
                    .accessibilityIdentifier("accountDetail.edit")
            }
        }
        .sheet(isPresented: $isEditing) {
            AccountEditorView(account: account, nextSortOrder: account.sortOrder)
        }
        .sheet(isPresented: $isUpdating) {
            ValueUpdateSheet(accountIds: [account.id])
        }
        .sheet(item: $editingValue) { record in
            ValueEditSheet(record: record, accountType: account.accountType)
        }
        .confirmationDialog(pendingDelete?.family == .balance ? "Delete this balance update?" : "Delete this value?",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { value in
            Button(value.family == .balance ? "Delete Balance Update" : "Delete Value", role: .destructive) {
                do {
                    try ValuationService.delete(id: value.id, context: modelContext)
                } catch {
                    deleteError = error.localizedDescription
                }
                pendingDelete = nil
            }
        } message: { value in
            if value.family == .balance {
                Text("Delete the balance update of \(ValueDates.short(value.date))? The account then uses the update "
                     + "before it, or its transactions. Nothing else changes.")
            } else {
            // A value's holdings go with it, in the same save (P2-GR-12): the message names them.
            let count = ValuationService.holdingCount(ofValuation: value.id, context: modelContext)
            let what = count == 0 ? "the value of \(ValueDates.short(value.date))"
                : "the value of \(ValueDates.short(value.date)) and its \(count) holding\(count == 1 ? "" : "s")"
            Text("Delete \(what)? The account then uses the value before it.")
            }
        }
        .alert("Couldn't remove it", isPresented: Binding(get: { deleteError != nil },
                                                                  set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    /// "Balance over time" (ACC-8): the account's last 12 month ends + now from the same derivation
    /// as Reports (`TrendSeries.account`), points from a value entered that month filled, derived
    /// ones hollow, and the change in words. The last point is the balance above.
    @ViewBuilder
    private func balanceTrendSection(_ account: Account, transactions: [FinanceCore.Transaction],
                                     valuations: [Valuation]) -> some View {
        let points = TrendSeries.account(account, transactions: transactions, valuations: valuations, now: Date(),
                                         calendar: calendar)
        // Filled / hollow points when the account has points of its own family (values, or balance
        // updates, A2): filled = entered that month, hollow = worked out.
        let marks = account.isValueTracked || valuations.contains { $0.accountId == account.id && $0.family == .balance }
        if !points.isEmpty {
            Section {
                if points.count >= 2 {
                    BalanceTrendChart(points: points, title: "Balance", marksRecorded: marks,
                                      currencyCode: currencyCode, loan: account.type == .loan)
                        .accessibilityIdentifier("accountDetail.balanceChart")
                }
                // A loan's change in words: "Paid down $710 since …", never "Up" for less debt (A3 review).
                TrendCaption(points: points, subject: "This account's chart", currencyCode: currencyCode,
                             identifier: "accountDetail.balanceChange", loan: account.type == .loan)
            } header: {
                Text("Balance over time")
            } footer: {
                if marks && points.count >= 2 {
                    Text(account.isValueTracked
                         ? "Filled points: a value you entered that month. Hollow: worked out from the value before and your transactions."
                         : "Filled points: a balance you entered that month. Hollow: worked out from your transactions.")
                }
            }
        }
    }

    /// "Holdings as of …" (PORTFOLIO.md §14.7.3): the holdings of the latest value that has any,
    /// largest first. Read-only — no edit affordance (holdings come only from files).
    /// The account's latest positions (cached: it maps every holding).
    private func latestHoldings(_ account: AccountRecord, valuations: [Valuation]) -> HoldingsAsOf? {
        let key = HoldingsKey(accountId: account.id, valuations: DataSignature.valuations(self.valuations),
                              holdings: DataSignature.holdings(holdings))
        return holdingsCache.value(for: key) {
            ValueHistory.holdingsAsOf(accountId: account.id, valuations: valuations,
                                      holdings: holdings.filter { !$0.isGone }.toDomain(), calendar: calendar)
        }
    }

    @ViewBuilder
    private func holdingsSection(_ account: AccountRecord, valuations: [Valuation]) -> some View {
        if let asOf = latestHoldings(account, valuations: valuations) {
            Section {
                ForEach(asOf.holdings.prefix(Self.holdingsShown)) { holding in
                    HoldingRow(holding: holding, currencyCode: currencyCode, showsGain: true)
                }
                if asOf.holdings.count > Self.holdingsShown {
                    NavigationLink(value: AccountRoute.holdings(account.id)) {
                        Text("Show all \(asOf.holdings.count)")
                    }
                    .accessibilityIdentifier("accountDetail.showAllHoldings")
                }
                if let newer = asOf.newerValuation {
                    Text("The account value was updated on \(ValueDates.short(newer.date)); holdings are from \(ValueDates.short(asOf.valuation.date)).")
                        .font(.footnote)
                        .accessibilityIdentifier("accountDetail.holdingsNewer")
                }
                if asOf.totalDiffersFromValue {
                    Text("Holdings add up to \(money(asOf.total)); the value you entered for \(ValueDates.short(asOf.valuation.date)) is \(money(asOf.valuation.value)).")
                        .font(.footnote)
                        .accessibilityIdentifier("accountDetail.holdingsMismatch")
                }
            } header: {
                HoldingsHeader(date: asOf.valuation.date, total: money(asOf.total))
            } footer: {
                Text(HoldingText.footer(positionsImportKey: account.positionsImportKey))
            }
        }
    }

    /// The history of the account's own family (PORT-11, ACC-15): "Value history" of an investment,
    /// "Balance updates" of any other account (shown once it has one). Tap edits, swipe deletes with
    /// one confirmation (PORT-13).
    @ViewBuilder
    private func valueHistorySection(_ account: AccountRecord, _ domainAccount: Account, valuations: [Valuation],
                                     transactions: [FinanceCore.Transaction]) -> some View {
        let entries = ValueHistory.entries(account: domainAccount, valuations: valuations, transactions: transactions,
                                           calendar: calendar)
        let isValue = domainAccount.isValueTracked
        if isValue || !entries.isEmpty {
            Section {
                if entries.isEmpty {
                    Text("Enter the value from your statement or your provider's app. Transfers you log afterwards are added on top.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            editingValue = self.valuations.first { $0.id == entry.valuation.id }
                        } label: {
                            historyRow(entry, isValue: isValue, accountType: domainAccount.type)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(isValue ? "accountDetail.value" : "accountDetail.balanceUpdate")
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                pendingDelete = entry.valuation
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(Theme.negativeFill)
                        }
                    }
                }
            } header: {
                Text(isValue ? "Value history" : "Balance updates")
            } footer: {
                if isValue {
                    if entries.count > 1 {
                        Text("Other = market change and contributions you didn't log (e.g. from payroll).")
                    }
                } else {
                    // §5.3 by type: loans "Interest, escrow and fees…", property "Your estimates…".
                    Text(BalanceUpdate.historyFooter(domainAccount.type))
                        .accessibilityIdentifier("accountDetail.historyFooter")
                }
            }
        }
    }

    private func historyRow(_ entry: ValueHistoryEntry, isValue: Bool, accountType: AccountType) -> some View {
        let v = entry.valuation
        var detail: String?
        var spoken = "\(ValueDates.spoken(v.date)), \(AmountSpeech.signed(v.value, currencyCode: currencyCode))"
        // The rest of a change (§5.3): "Other" for a value (PORT-12), "Not in your transactions" for a
        // balance — a loan's too (A3 review: never "Interest and other +$X") — "Change in value" for a
        // property's estimate.
        let restLabel = BalanceUpdate.otherChangeLabel(isValue ? .investment : accountType)
        // A card speaks in what-you-owe terms (A2 polish): "+$1,245.58" read as owing more.
        let card = !isValue && accountType == .creditCard
        // A loan: "In the app you owed $X", and its change "Paid down $710 since Oct 1" (A3 review).
        let loan = !isValue && accountType == .loan
        func rest(_ other: Decimal) -> String {
            card ? BalanceUpdate.differenceText(other, type: accountType, than: "the app showed", money: money, signed: signed)
                : "\(restLabel) \(signed(other))"
        }
        func spokenRest(_ other: Decimal) -> String {
            card ? rest(other) : "\(restLabel.lowercased()) \(AmountSpeech.signed(other, currencyCode: currencyCode))"
        }
        if let app = entry.appBalance, app == 0, accountType == .loan || accountType == .property {
            // A loan's or a property's first update usually IS its start (created with "What you owe"
            // / "Estimated value", opening 0): no "In the app you owed $0.00 · −$312,400" noise.
            detail = accountType == .loan ? "First statement" : "First estimate"
            spoken += accountType == .loan ? ", first statement" : ", first estimate"
        } else if let app = entry.appBalance, let other = entry.otherChange {
            // The first balance update: compared with the balance the app had for that day.
            let inApp = card || loan ? "In the app you owed \(money(BalanceUpdate.typedEquivalent(of: app, type: accountType)))"
                : "In the app: \(money(app))"
            detail = "\(inApp) · \(rest(other))"
            if card || loan {
                spoken += ", \(inApp.lowercased()), \(spokenRest(other))"
            } else {
                spoken += ", in the app \(AmountSpeech.signed(app, currencyCode: currencyCode)), \(spokenRest(other))"
            }
        } else if let change = entry.change, let logged = entry.loggedFlows, let other = entry.otherChange,
           let previous = entry.previous {
            let since = ValueDates.short(previous.date)
            let movement = card ? BalanceUpdate.oweChangeText(change, since: since, money: money)
                : loan ? BalanceUpdate.loanChangeText(change, since: since, money: money)
                : change == 0 ? "No change since \(since)"
                : "\(change > 0 ? "Up" : "Down") \(money(abs(change))) since \(since)"
            detail = "\(movement) · Logged \(signed(logged)) · \(rest(other))"
            let spokenSince = ValueDates.spoken(previous.date)
            let spokenMovement = card ? BalanceUpdate.oweChangeText(change, since: spokenSince, money: money)
                : loan ? { let t = BalanceUpdate.loanChangeText(change, since: spokenSince, money: money)
                           return t.prefix(1).lowercased() + t.dropFirst() }()
                : change == 0 ? "no change since \(spokenSince)"
                : "\(change > 0 ? "up" : "down") \(AmountSpeech.signed(abs(change), currencyCode: currencyCode)) since "
                    + spokenSince
            spoken += ", \(spokenMovement), logged \(AmountSpeech.signed(logged, currencyCode: currencyCode)), \(spokenRest(other))"
        } else if entry.isShadowed {
            detail = isValue ? "Another value for this day is used." : "Another update for this day is used."
        }
        // PORT-P2-19: an imported value says so.
        let fromFile = v.sourceRaw == Valuation.positionsFileSource || v.sourceRaw == Valuation.valuesFileSource
        if fromFile {
            detail = detail.map { "From file · \($0)" } ?? "From file"
            spoken += v.sourceRaw == Valuation.positionsFileSource ? ", from a positions file" : ", from a values file"
        } else if Valuation.isScreenshotSource(v.sourceRaw) {
            // A4 (ACC-33): the number was read from a screenshot (the image itself is never kept).
            detail = detail.map { "From a screenshot · \($0)" } ?? "From a screenshot"
            spoken += ", from a screenshot"
        }
        return VStack(alignment: .leading, spacing: 2) {
            if dynamicTypeSize.isAccessibilitySize {
                // Side by side the amount split mid-number ("$42,329." / "89").
                Text(ValueDates.short(v.date))
                Text(money(v.value)).monospacedDigit()
            } else {
                HStack {
                    Text(ValueDates.short(v.date))
                    Spacer()
                    Text(money(v.value))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .layoutPriority(1)
                        .foregroundStyle(v.value < 0 ? Theme.negative : Color.primary)
                }
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            if !v.note.isEmpty {
                Text(v.note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken + (v.note.isEmpty ? "" : ", \(v.note)"))
        .accessibilityHint(isValue ? "Edits this value" : "Edits this balance update")
    }

    private func transactionRow(_ record: TransactionRecord) -> some View {
        let byId = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return TransactionRow(
            transaction: record,
            category: record.categoryId.flatMap { id in categories.first { $0.id == id } },
            account: byId[record.accountId],
            toAccount: record.toAccountId.flatMap { byId[$0] },
            currencyCode: currencyCode
        )
    }

    private func ownerLabel(_ account: AccountRecord) -> String? {
        guard accounts.isHousehold else { return nil }
        return Household.label(for: account.owner, partnerName: settingsRows.first?.partnerName)
    }
}

/// All transactions of one account, newest first (read-only rows), pushed from its detail screen.
struct AccountTransactionsView: View {
    let accountId: UUID
    @Query(sort: [SortDescriptor(\TransactionRecord.date, order: .reverse)]) private var transactions: [TransactionRecord]
    @Query private var accounts: [AccountRecord]
    @Query private var categories: [CategoryRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    var body: some View {
        let byId = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let currencyCode = settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
        List(transactions.filter { $0.accountId == accountId || $0.toAccountId == accountId }) { record in
            TransactionRow(
                transaction: record,
                category: record.categoryId.flatMap { id in categories.first { $0.id == id } },
                account: byId[record.accountId],
                toAccount: record.toAccountId.flatMap { byId[$0] },
                currencyCode: currencyCode
            )
        }
        .navigationTitle(byId[accountId]?.name ?? "Transactions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Edit one saved point (value, day, note): a value of an investment, or a balance update (A2: a
/// card's as "What you owe", any sign). A day that already has another point of this account and
/// family is refused (one per day per family).
struct ValueEditSheet: View {
    let record: ValuationRecord
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var amount: Decimal?
    @State private var day: Date
    @State private var note: String
    @State private var message: String?
    /// The family is the point's own (its source), never the account's current type.
    private let isBalance: Bool
    /// What the field shows for a balance update of a card: what you owe (−balance), as typed.
    private let typeAtOpen: AccountType?

    init(record: ValuationRecord, accountType: AccountType? = nil) {
        self.record = record
        let isBalance = Valuation.family(ofSource: record.sourceRaw) == .balance
        self.isBalance = isBalance
        self.typeAtOpen = accountType
        let shown = isBalance && accountType.map(BalanceUpdate.asksWhatYouOwe) == true ? -record.value : record.value
        _amount = State(initialValue: shown)
        _day = State(initialValue: record.date)
        _note = State(initialValue: record.note)
    }

    private var asksWhatYouOwe: Bool { isBalance && typeAtOpen.map(BalanceUpdate.asksWhatYouOwe) == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(title: isBalance ? (typeAtOpen.map(BalanceUpdate.fieldTitle) ?? "Balance") : "Value",
                                amount: $amount,
                                currencyCode: settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode,
                                allowsNegative: isBalance && typeAtOpen.map(BalanceUpdate.allowsNegative) != false)
                    AsOfDatePicker(day: $day)
                    TextField("Note (e.g. Q3 statement)", text: $note)
                }
                if let message {
                    Section { Text(message).foregroundStyle(Theme.negative) }
                }
            }
            .keyboardHideBar()
            .navigationTitle(isBalance ? "Edit Balance Update" : "Edit Value")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(amount == nil)
                }
            }
        }
    }

    private func save() {
        guard let amount, !record.isGone else { dismiss(); return }
        let stored = asksWhatYouOwe ? -amount : amount
        do {
            if try ValuationService.edit(id: record.id, value: stored, day: day, note: note, context: modelContext,
                                         calendar: DashboardSnapshot.calendar) {
                dismiss()
            } else {
                message = isBalance ? "This account already has a balance update for that day. Edit that one instead."
                    : "This account already has a value for that day. Edit that one instead."
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
