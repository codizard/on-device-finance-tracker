import SwiftUI
import SwiftData
import FinanceCore

/// One account (PORTFOLIO.md §6.2): its balance, and for an investment account the value it is
/// based on, Update Value and the value history. Pushed by value (`AccountRoute.detail`) from the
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
        let anchor = domainAccount.isValueTracked
            ? ValueHistory.anchor(accountId: account.id, valuations: domainValuations, asOf: nil, calendar: calendar)
            : nil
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
                    Text([account.typeLabel, ownerLabel(account)].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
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
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 4)
                if domainAccount.isValueTracked && !account.isArchived {
                    Button {
                        isUpdating = true
                    } label: {
                        Label("Update Value", systemImage: "square.and.pencil")
                    }
                    .accessibilityIdentifier("accountDetail.updateValue")
                }
            }

            if domainAccount.isValueTracked {
                holdingsSection(account, valuations: domainValuations)
                valueHistorySection(account, valuations: domainValuations, transactions: domainTransactions)
            }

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
            ValueEditSheet(record: record)
        }
        .confirmationDialog("Delete this value?", isPresented: Binding(get: { pendingDelete != nil },
                                                                        set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { value in
            Button("Delete Value", role: .destructive) {
                do {
                    try ValuationService.delete(id: value.id, context: modelContext)
                } catch {
                    deleteError = error.localizedDescription
                }
                pendingDelete = nil
            }
        } message: { value in
            // A value's holdings go with it, in the same save (P2-GR-12): the message names them.
            let count = ValuationService.holdingCount(ofValuation: value.id, context: modelContext)
            let what = count == 0 ? "the value of \(ValueDates.short(value.date))"
                : "the value of \(ValueDates.short(value.date)) and its \(count) holding\(count == 1 ? "" : "s")"
            Text("Delete \(what)? The account then uses the value before it.")
        }
        .alert("Couldn't remove the value", isPresented: Binding(get: { deleteError != nil },
                                                                  set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    /// "Holdings as of …" (PORTFOLIO.md §14.7.3): the holdings of the latest value that has any,
    /// largest first. Read-only — no edit affordance (holdings come only from files).
    @ViewBuilder
    private func holdingsSection(_ account: AccountRecord, valuations: [Valuation]) -> some View {
        let key = HoldingsKey(accountId: account.id, valuations: DataSignature.valuations(self.valuations),
                              holdings: DataSignature.holdings(holdings))
        let asOf = holdingsCache.value(for: key) {
            ValueHistory.holdingsAsOf(accountId: account.id, valuations: valuations,
                                      holdings: holdings.filter { !$0.isGone }.toDomain(), calendar: calendar)
        }
        if let asOf {
            Section {
                ForEach(asOf.holdings.prefix(Self.holdingsShown)) { holding in
                    HoldingRow(holding: holding, currencyCode: currencyCode)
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

    @ViewBuilder
    private func valueHistorySection(_ account: AccountRecord, valuations: [Valuation],
                                     transactions: [FinanceCore.Transaction]) -> some View {
        let entries = ValueHistory.entries(accountId: account.id, valuations: valuations, transactions: transactions,
                                           calendar: calendar)
        Section {
            if entries.isEmpty {
                Text("Enter the value from your statement or your provider's app. Transfers you log afterwards are added on top.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    Button {
                        editingValue = self.valuations.first { $0.id == entry.valuation.id }
                    } label: {
                        historyRow(entry)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("accountDetail.value")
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
            Text("Value history")
        } footer: {
            if entries.count > 1 {
                Text("Other = market change and contributions you didn't log (e.g. from payroll).")
            }
        }
    }

    private func historyRow(_ entry: ValueHistoryEntry) -> some View {
        let v = entry.valuation
        var detail: String?
        var spoken = "\(ValueDates.spoken(v.date)), \(AmountSpeech.signed(v.value, currencyCode: currencyCode))"
        if let change = entry.change, let logged = entry.loggedFlows, let other = entry.otherChange,
           let previous = entry.previous {
            let since = ValueDates.short(previous.date)
            let movement = change == 0 ? "No change since \(since)"
                : "\(change > 0 ? "Up" : "Down") \(money(abs(change))) since \(since)"
            detail = "\(movement) · Logged \(signed(logged)) · Other \(signed(other))"
            let spokenMovement = change == 0 ? "no change since \(ValueDates.spoken(previous.date))"
                : "\(change > 0 ? "up" : "down") \(AmountSpeech.signed(abs(change), currencyCode: currencyCode)) since "
                    + ValueDates.spoken(previous.date)
            spoken += ", \(spokenMovement), logged \(AmountSpeech.signed(logged, currencyCode: currencyCode)), "
                + "other \(AmountSpeech.signed(other, currencyCode: currencyCode))"
        } else if entry.isShadowed {
            detail = "Another value for this day is used."
        }
        // PORT-P2-19: an imported value says so.
        let fromFile = v.sourceRaw == Valuation.positionsFileSource || v.sourceRaw == Valuation.valuesFileSource
        if fromFile {
            detail = detail.map { "From file · \($0)" } ?? "From file"
            spoken += v.sourceRaw == Valuation.positionsFileSource ? ", from a positions file" : ", from a values file"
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
        .accessibilityHint("Edits this value")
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

/// Edit one saved value (value, day, note). A day that already has another value of this account
/// is refused (one value per day).
struct ValueEditSheet: View {
    let record: ValuationRecord
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var amount: Decimal?
    @State private var day: Date
    @State private var note: String
    @State private var message: String?

    init(record: ValuationRecord) {
        self.record = record
        _amount = State(initialValue: record.value)
        _day = State(initialValue: record.date)
        _note = State(initialValue: record.note)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(title: "Value", amount: $amount,
                                currencyCode: settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode)
                    AsOfDatePicker(day: $day)
                    TextField("Note (e.g. Q3 statement)", text: $note)
                }
                if let message {
                    Section { Text(message).foregroundStyle(Theme.negative) }
                }
            }
            .keyboardHideBar()
            .navigationTitle("Edit Value")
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
        do {
            if try ValuationService.edit(id: record.id, value: amount, day: day, note: note, context: modelContext,
                                         calendar: DashboardSnapshot.calendar) {
                dismiss()
            } else {
                message = "This account already has a value for that day. Edit that one instead."
            }
        } catch {
            message = error.localizedDescription
        }
    }
}
