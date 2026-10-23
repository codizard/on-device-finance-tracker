import SwiftUI
import SwiftData
import FinanceCore

/// "As of" dates in text, everywhere a value shows (PORT-6): "Oct 1", with the year when it isn't
/// this year ("Oct 1, 2025").
enum ValueDates {
    static func short(_ date: Date, now: Date = Date(), calendar: Calendar = DashboardSnapshot.calendar) -> String {
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// For VoiceOver: "October 1".
    static func spoken(_ date: Date, now: Date = Date(), calendar: Calendar = DashboardSnapshot.calendar) -> String {
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.wide).day())
        }
        return date.formatted(.dateTime.month(.wide).day().year())
    }
}

/// Update Values (PORTFOLIO.md §6.3): the one way to record what investment accounts are worth.
/// One date for the batch, one empty field per account with its last value under it, one Save.
/// Opened for every investment account in view (Dashboard card, Accounts list) or for one (detail).
struct ValueUpdateSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    /// Accounts to show, in order.
    let accountIds: [UUID]

    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var day = Date()
    @State private var texts: [UUID: String] = [:]
    @State private var saveError: String?
    @State private var isPickingFile = false
    @StateObject private var importFlow = ImportFlowModel()
    @State private var importResult: String?
    @FocusState private var focused: UUID?

    private var calendar: Calendar { DashboardSnapshot.calendar }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var rows: [AccountRecord] {
        accountIds.compactMap { id in accounts.first { $0.id == id && !$0.isGone } }
    }

    private enum Entry { case empty, value(Decimal), invalid(String) }

    private func entry(for id: UUID) -> Entry {
        let text = (texts[id] ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .empty }
        guard let value = Money.parse(text) else { return .invalid("Enter a number.") }
        guard value >= 0 else { return .invalid("A value can't be negative.") }
        return .value(value)
    }

    private var canSave: Bool {
        var any = false
        for row in rows {
            switch entry(for: row.id) {
            case .empty: continue
            case .invalid: return false
            case .value: any = true
            }
        }
        return any
    }

    var body: some View {
        NavigationStack {
            Form {
                // The monthly ritual starts here (PORTFOLIO.md §14.7.1): a positions file fills the
                // values and their holdings; typing a value stays below.
                Section {
                    Button {
                        focused = nil
                        importFlow.pick(present: { isPickingFile = true }, context: modelContext)
                    } label: {
                        Label("Import Positions File…", systemImage: "doc.text.magnifyingglass")
                    }
                    .accessibilityIdentifier("values.importPositions")
                    if let importResult {
                        Text(importResult)
                            .font(.footnote)
                            .accessibilityIdentifier("values.importResult")
                    }
                }
                Section {
                    AsOfDatePicker(day: $day)
                        .accessibilityIdentifier("values.date")
                } footer: {
                    Text("Leave a row empty to keep its value. Transfers you log are added on top of a value.")
                }
                ForEach(rows) { account in
                    row(account)
                }
                if let saveError {
                    Section { Text(saveError).foregroundStyle(Theme.negative) }
                }
            }
            .keyboardHideBar()
            .navigationTitle(rows.count == 1 ? "Update Value" : "Update Values")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("values.save")
                }
            }
            .onAppear { focused = rows.first?.id }
            // The same flow as Import / Export's "Import a file…" (IMP-1): the file says what it is.
            .importFlow(isPicking: $isPickingFile, model: importFlow) { importResult = $0 }
        }
        // Don't lose typed values to a swipe: once anything is typed, only Cancel or Save close it.
        .interactiveDismissDisabled(texts.values.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    @ViewBuilder
    private func row(_ account: AccountRecord) -> some View {
        let domain = valuations.toDomain()
        let last = ValueHistory.anchor(accountId: account.id, valuations: domain, asOf: nil, calendar: calendar)?.valuation
        let replaced = ValueHistory.existing(accountId: account.id, day: day, valuations: domain, calendar: calendar)
        Section {
            // The last value and the replace note sit ABOVE the field: below it they were under the
            // keyboard while typing.
            VStack(alignment: .leading, spacing: 2) {
                if let last {
                    Text("Last: \(Money.format(last.value, currencyCode: currencyCode)) on \(ValueDates.short(last.date))")
                } else {
                    Text("No value entered yet.")
                }
                if let replaced, case .value = entry(for: account.id) {
                    Text("Replaces \(Money.format(replaced.value, currencyCode: currencyCode)) entered for \(ValueDates.short(replaced.date)).")
                        .accessibilityIdentifier("values.replaces.\(account.name)")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            TextField("Value", text: Binding(get: { texts[account.id] ?? "" }, set: { texts[account.id] = $0 }))
                .keyboardType(.decimalPad)
                .focused($focused, equals: account.id)
                .monospacedDigit()
                .accessibilityLabel("\(account.name) value")
                .accessibilityIdentifier("values.field.\(account.name)")
            if case .invalid(let message) = entry(for: account.id) {
                Text(message).font(.footnote).foregroundStyle(Theme.negative)
            }
        } header: {
            // As written: an upper-cased "401(K)" isn't the account's name.
            Text([account.name, ownerLabel(account)].compactMap { $0 }.joined(separator: " · "))
                .textCase(nil)
        }
    }

    private func ownerLabel(_ account: AccountRecord) -> String? {
        guard accounts.isHousehold else { return nil }
        return Household.label(for: account.owner, partnerName: settingsRows.first?.partnerName)
    }

    private func save() {
        var entries: [ValuationService.Entry] = []
        for row in rows {
            if case .value(let value) = entry(for: row.id) {
                entries.append(ValuationService.Entry(accountId: row.id, value: value))
            }
        }
        do {
            try ValuationService.record(entries, day: day, context: modelContext, calendar: calendar)
            dismiss()
        } catch {
            saveError = "Couldn't save: \(error.localizedDescription)"
        }
    }
}

/// The caption under a net worth that includes investment values (PORT-6): "Investment values as
/// of Sep 1" (the oldest value in it), and how many investment accounts have none yet.
enum InvestmentCaption {
    static func text(_ summary: NetWorthSummary) -> String? {
        guard summary.investmentAccounts > 0 else { return nil }
        var parts: [String] = []
        if let oldest = summary.oldestValueDate {
            parts.append("Investment values as of \(ValueDates.short(oldest))")
        }
        if summary.accountsWithoutValue > 0 {
            parts.append(summary.accountsWithoutValue == 1
                         ? "1 investment account has no value yet"
                         : "\(summary.accountsWithoutValue) investment accounts have no value yet")
        }
        return parts.joined(separator: " · ")
    }
}

/// "As of" date (≤ today). At accessibility sizes the label sits above the control: beside a large
/// date it wrapped to "As" / "of".
struct AsOfDatePicker: View {
    @Binding var day: Date
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text("As of")
                DatePicker("As of", selection: $day, in: ...Date(), displayedComponents: .date)
                    .labelsHidden()
            }
        } else {
            DatePicker("As of", selection: $day, in: ...Date(), displayedComponents: .date)
        }
    }
}
