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

/// Update Values (PORTFOLIO.md §6.3) and — Accounts & net worth A2 — Update Balances
/// (ACCOUNTS_NET_WORTH.md §7.3): ONE component, two titles. One date for the batch, one empty field
/// per account (no prefill), and above each field what the app has: "Last: $X on Oct 1" for an
/// investment, "In the app: $4,512.20" / "You owe $803.10 in the app" for any other account; once
/// typed, "Not in your transactions: −$42.10" or "Replaces $X you entered for Oct 22". One Save writes
/// every filled row through `ValuationService.record` (one save, all or nothing, ACC-GR-3): a value
/// for an investment, a balance update for every other type — never a transaction (ACC-GR-4).
/// Opened for the accounts in view (Dashboard cards), a section's accounts (Accounts page) or one
/// account (detail).
///
/// A4 (ACC-29…34): "Read from a screenshot" on top fills fields as guesses — one account: only a
/// single best-label candidate, else chips; several: only unique last-4 / exact-name matches, the
/// rest under "Also on the screenshot" with "Choose account". A banner and a sparkle per field say so;
/// a field the user typed in is never replaced by a later read; nothing is saved before Save, and a
/// row saved with its filled text unchanged gets the screenshot source (ACC-33). The image is never
/// kept (ACC-GR-12, `ScreenshotReadRow`).
struct ValueUpdateSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    /// Accounts to show, in order.
    let accountIds: [UUID]

    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var transactions: [TransactionRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var day = Date()
    @State private var texts: [UUID: String] = [:]
    /// A4: what the last screenshot read left (banner, chips, filled fields).
    @State private var screenshot = ScreenshotFill()
    /// Rows the user typed in: a later screenshot read never replaces them (ACC-32).
    @State private var typedRows: Set<UUID> = []
    /// The user picked the date: a screenshot's date doesn't replace it.
    @State private var dayPicked = false
    @State private var saveError: String?
    @State private var isPickingFile = false
    @StateObject private var importFlow = ImportFlowModel()
    @State private var importResult: String?
    @FocusState private var focused: UUID?
    /// The facts above each field map every record: recomputed only when data or the day changes,
    /// not on every keystroke.
    @State private var factsCache = RenderCache<FactsKey, [UUID: UpdateRowFacts]>()

    struct FactsKey: Equatable {
        let accounts: Int
        let transactions: Int
        let valuations: Int
        let day: Date
        let ids: [UUID]
    }

    private var calendar: Calendar { DashboardSnapshot.calendar }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var rows: [AccountRecord] {
        accountIds.compactMap { id in accounts.first { $0.id == id && !$0.isGone } }
    }

    /// Every row is an investment: Update Values (positions file row, value fields). Otherwise
    /// Update Balances.
    private var isValuesSheet: Bool { !rows.isEmpty && rows.allSatisfy { $0.accountType == .investment } }
    /// Ids of this sheet's controls: `values.*` (unchanged since P1) or `balances.*` (A2).
    private var prefix: String { isValuesSheet ? "values" : "balances" }

    private enum Entry { case empty, value(Decimal), invalid(String) }

    /// The number to store for a row: a value as typed (≥ 0), or a balance — for a card −"What you
    /// owe" exactly (ACC-37).
    private func entry(for account: AccountRecord) -> Entry {
        let text = (texts[account.id] ?? "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .empty }
        guard let typed = Money.parse(text) else { return .invalid("Enter a number.") }
        if account.accountType == .investment {
            guard typed >= 0 else { return .invalid("A value can't be negative.") }
            return .value(typed)
        }
        if !BalanceUpdate.allowsNegative(account.accountType), typed < 0 {
            return .invalid("An estimate can't be negative.")
        }
        return .value(BalanceUpdate.storedBalance(typed: typed, type: account.accountType))
    }

    private var canSave: Bool {
        var any = false
        for row in rows {
            switch entry(for: row) {
            case .empty: continue
            case .invalid: return false
            case .value: any = true
            }
        }
        return any
    }

    private var title: String {
        if isValuesSheet { return rows.count == 1 ? "Update Value" : "Update Values" }
        return rows.count == 1 ? "Update Balance" : "Update Balances"
    }

    var body: some View {
        let facts = factsCache.value(for: FactsKey(accounts: DataSignature.accounts(accounts),
                                                   transactions: DataSignature.transactions(transactions),
                                                   valuations: DataSignature.valuations(valuations),
                                                   day: calendar.startOfDay(for: day), ids: accountIds)) {
            let domainTransactions = transactions.toDomain()
            let domainValuations = valuations.toDomain()
            var result: [UUID: UpdateRowFacts] = [:]
            for row in rows {
                result[row.id] = UpdateRowFacts.make(account: row.toDomain(), transactions: domainTransactions,
                                                     valuations: domainValuations, day: day, calendar: calendar)
            }
            return result
        }
        NavigationStack {
          ScrollViewReader { proxy in
            Form {
                // The monthly ritual starts here (PORTFOLIO.md §14.7.1): a positions file fills the
                // values and their holdings; typing a value stays below. Investments only.
                if isValuesSheet {
                    Section {
                        Button {
                            focused = nil
                            importFlow.preferredAccountIds = rows.map(\.id)
                            importFlow.prefersPositions = true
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
                }
                // A4: on top, visible with the keyboard up (§5.6).
                Section {
                    ScreenshotReadRow(idPrefix: prefix, onRead: apply, onStart: { focused = nil })
                    ScreenshotFillRows(fill: screenshot, idPrefix: prefix, currencyCode: currencyCode,
                                       onChip: { candidate in if let row = rows.first { fill(row, with: candidate) } },
                                       choices: choices, onChoose: choose)
                }
                Section {
                    AsOfDatePicker(day: Binding(get: { day }, set: { if $0 != day { day = $0; dayPicked = true } }))
                        .accessibilityIdentifier("\(prefix).date")
                } footer: {
                    Text(isValuesSheet
                         ? "Leave a row empty to keep its value. Transfers you log are added on top of a value."
                         : "Type what the bank says. Leave a row empty to keep its balance. Nothing is added to your "
                           + "transactions; the difference shows in the account's balance updates.")
                }
                ForEach(rows) { account in
                    row(account, facts: facts[account.id])
                }
                if let saveError {
                    Section { Text(saveError).foregroundStyle(Theme.negative) }
                }
            }
            .keyboardHideBar()
            // The lines above a field grow once it is typed in ("Not in your transactions …"): keep
            // the focused field above the keyboard (SESSION_HANDOFF §5, at accessibility sizes it
            // slid under the keyboard).
            .onChange(of: texts) { _, _ in
                guard let focused else { return }
                withAnimation { proxy.scrollTo(Self.fieldScrollId(focused), anchor: .center) }
            }
          }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("\(prefix).save")
                }
            }
            .onAppear { focused = rows.first?.id }
            // The same flow as Import / Export's "Import a file…" (IMP-1): the file says what it is.
            .importFlow(isPicking: $isPickingFile, model: importFlow) { importResult = $0 }
        }
        // Don't lose typed values to a swipe: once anything is typed, only Cancel or Save close it.
        .interactiveDismissDisabled(texts.values.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    /// "+$300.00" / "−$20.00", the sign glued to the amount (U+2060).
    private func signed(_ value: Decimal) -> String {
        (value > 0 ? "+\u{2060}" : value < 0 ? "−\u{2060}" : "") + money(abs(value))
    }

    /// "In the app: $4,512.20" / "You owe $803.10 in the app" (on another day: "… on Oct 20").
    private func appLine(_ account: AccountRecord, _ facts: UpdateRowFacts) -> String {
        let on = calendar.isDateInToday(day) ? "" : " on \(ValueDates.short(day))"
        if BalanceUpdate.asksWhatYouOwe(account.accountType) {
            let owe = BalanceUpdate.typedEquivalent(of: facts.appBalance, type: account.accountType)
            return owe >= 0 ? "You owe \(money(owe)) in the app\(on)."
                : "In the app\(on): a credit of \(money(-owe))."
        }
        return "In the app\(on): \(money(facts.appBalance))."
    }

    @ViewBuilder
    private func row(_ account: AccountRecord, facts: UpdateRowFacts?) -> some View {
        let isValue = account.accountType == .investment
        let entry = entry(for: account)
        Section {
            // What the app has and what a Save would do sit ABOVE the field: below it they were under
            // the keyboard while typing.
            VStack(alignment: .leading, spacing: 2) {
                if isValue {
                    if let last = facts?.last {
                        Text("Last: \(money(last.value)) on \(ValueDates.short(last.date))")
                    } else {
                        Text("No value entered yet.")
                    }
                } else if account.accountType == .property, let facts {
                    // A property's estimate: like a value, its last one (§7.3).
                    if let last = facts.last {
                        Text("Last: \(money(last.value)) on \(ValueDates.short(last.date))")
                            .accessibilityIdentifier("balances.inApp.\(account.name)")
                    } else {
                        Text("No estimate entered yet.")
                            .accessibilityIdentifier("balances.inApp.\(account.name)")
                    }
                } else if let facts {
                    Text(appLine(account, facts))
                        .accessibilityIdentifier("balances.inApp.\(account.name)")
                    if account.accountType == .cash {
                        // Same-day spending is inside the update (§5.2): count at the end of the day.
                        Text("Count what's in your wallet at the end of the day.")
                            .accessibilityIdentifier("balances.cashHint")
                    }
                }
                if case .value(let stored) = entry, let facts {
                    if let replaced = facts.replaces {
                        Text(isValue
                             ? "Replaces \(money(replaced.value)) entered for \(ValueDates.short(replaced.date))."
                             : "Replaces \(money(replaced.value)) you entered for \(ValueDates.short(replaced.date)).")
                            .accessibilityIdentifier("\(prefix).replaces.\(account.name)")
                    } else if let difference = facts.difference(storedBalance: stored) {
                        // A card in what-you-owe terms (A2 polish): "You owe $X less than the app shows".
                        Text(BalanceUpdate.differenceText(difference, type: account.accountType, money: money,
                                                          signed: signed))
                            .accessibilityIdentifier("balances.difference.\(account.name)")
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !isValue && BalanceUpdate.allowsNegative(account.accountType) {
                    // The decimal pad has no minus key: an overdraft, or a card's or loan's credit.
                    Button {
                        toggleSign(account.id)
                    } label: {
                        Image(systemName: "plusminus")
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Toggle negative")
                    .accessibilityHint(BalanceUpdate.asksWhatYouOwe(account.accountType)
                                       ? "A negative amount owed is a credit" : "A negative balance is an overdraft")
                    .accessibilityIdentifier("balances.sign.\(account.name)")
                }
                // The currency symbol in front, like every other amount field (F1).
                Text(AmountField.currencySymbol(for: currencyCode))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                // Only a changed value counts as typed (a TextField writes its text back on focus).
                TextField(fieldTitle(account), text: Binding(get: { texts[account.id] ?? "" },
                                                             set: { if $0 != (texts[account.id] ?? "") {
                                                                 texts[account.id] = $0
                                                                 typedRows.insert(account.id)
                                                             } }))
                    .keyboardType(.decimalPad)
                    .focused($focused, equals: account.id)
                    .monospacedDigit()
                    .accessibilityLabel("\(account.name) \(fieldTitle(account).lowercased())")
                    .accessibilityIdentifier("\(isValue ? "values" : "balances").field.\(account.name)")
                if screenshot.isFromScreenshot(account.id, text: texts[account.id]) {
                    ScreenshotSparkle(id: "\(prefix).sparkle.\(account.name)")
                }
            }
            // Its own scroll id (not the account id: the section's ForEach already uses that).
            .id(Self.fieldScrollId(account.id))
            if case .invalid(let message) = entry {
                Text(message).font(.footnote).foregroundStyle(Theme.negative)
            }
        } header: {
            // As written: an upper-cased "401(K)" isn't the account's name.
            Text([account.name, ownerLabel(account)].compactMap { $0 }.joined(separator: " · "))
                .textCase(nil)
        }
    }

    static func fieldScrollId(_ id: UUID) -> String { "field-" + id.uuidString }

    /// "Value" / "Balance" / "What you owe" / "Estimated value" (§7.3, A3).
    private func fieldTitle(_ account: AccountRecord) -> String { BalanceUpdate.fieldTitle(account.accountType) }

    private func toggleSign(_ id: UUID) {
        let trimmed = (texts[id] ?? "").trimmingCharacters(in: .whitespaces)
        texts[id] = trimmed.hasPrefix("-") ? String(trimmed.dropFirst()) : "-" + trimmed
        typedRows.insert(id)
    }

    // MARK: Screenshot (A4)

    /// Applies a read: fills guesses, never a field the user typed in; nothing is saved.
    private func apply(_ reading: BalanceScreenReader.Reading?) {
        screenshot.startOver()
        guard let reading else {
            screenshot.message = BalanceScreenReader.nothingFoundText
            return
        }
        var filledCount = 0
        if rows.count == 1, let row = rows.first {
            switch BalanceScreenReader.oneAccount(reading, account: row.toDomain()) {
            case .fill(let candidate):
                if typedRows.contains(row.id) {
                    screenshot.chips = [candidate]
                } else if fill(row, with: candidate, mark: false) {
                    filledCount = 1
                }
            case .chips(let chips):
                screenshot.chips = chips
            case .nothing:
                break
            }
        } else {
            let result = BalanceScreenReader.batch(reading, accounts: rows.map { $0.toDomain() })
            var others = result.others
            for row in rows {
                guard let candidate = result.fills[row.id] else { continue }
                if typedRows.contains(row.id) {
                    others.append(candidate)
                } else if fill(row, with: candidate, mark: false) {
                    filledCount += 1
                }
            }
            // Only what one of these accounts could take.
            screenshot.others = others.filter { c in rows.contains { BalanceScreenReader.isEligible(c, for: $0.accountType) } }
                .sorted { $0.id < $1.id }
        }
        if filledCount == 0 && screenshot.chips.isEmpty && screenshot.others.isEmpty {
            // ACC-34: the sheet is unchanged.
            screenshot.message = BalanceScreenReader.nothingFoundText
            return
        }
        guard filledCount > 0 else { return }
        screenshot.banner = BalanceScreenReader.bannerText(filled: filledCount, values: isValuesSheet)
        // The screen's "as of" date is a guess too (never the image's file date), said in the banner.
        if let asOf = reading.asOf, !dayPicked, calendar.startOfDay(for: asOf) <= calendar.startOfDay(for: Date()) {
            day = asOf
            screenshot.dateFilled = true
            screenshot.banner? += " Date from the screenshot: \(ValueDates.short(asOf))."
        }
    }

    /// Fills one row with a candidate (a guess). `mark`: a chip or a chosen account — the banner counts it.
    @discardableResult
    private func fill(_ row: AccountRecord, with candidate: BalanceScreenReader.Candidate, mark: Bool = true) -> Bool {
        guard let text = ScreenshotFill.fieldText(candidate, type: row.accountType) else { return false }
        texts[row.id] = text
        screenshot.filled[row.id] = text
        typedRows.remove(row.id)
        if mark {
            screenshot.chips = []
            screenshot.others.removeAll { $0.id == candidate.id }
            screenshot.message = nil
            let count = rows.filter { screenshot.isFromScreenshot($0.id, text: texts[$0.id]) }.count
            screenshot.banner = BalanceScreenReader.bannerText(filled: count, values: isValuesSheet)
        }
        return true
    }

    private func choices(_ candidate: BalanceScreenReader.Candidate) -> [(id: UUID, name: String)] {
        rows.filter { BalanceScreenReader.isEligible(candidate, for: $0.accountType) }.map { ($0.id, $0.name) }
    }

    private func choose(_ candidate: BalanceScreenReader.Candidate, _ id: UUID) {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        fill(row, with: candidate)
    }

    private func ownerLabel(_ account: AccountRecord) -> String? {
        guard accounts.isHousehold else { return nil }
        return Household.label(for: account.owner, partnerName: settingsRows.first?.partnerName)
    }

    private func save() {
        var entries: [ValuationService.Entry] = []
        for row in rows {
            if case .value(let value) = entry(for: row) {
                entries.append(ValuationService.Entry(accountId: row.id, value: value,
                                                      fromScreenshot: screenshot.isFromScreenshot(row.id, text: texts[row.id])))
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
