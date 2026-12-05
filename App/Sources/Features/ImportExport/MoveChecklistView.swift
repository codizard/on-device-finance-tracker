import SwiftUI
import SwiftData
import FinanceCore

// MOVE1 "Move from another app" (docs/PRODUCT.md "MOVE1 — as built"): a guided checklist per source and a
// read-only "Check my move". Both only READ: progress is derived from what the imports stored
// (FinanceCore `MoveProgress` / `MoveCheck`); every import goes through the existing flow and its preview
// (`ImportFlowModel`); every fix opens the screen that already owns it (account detail, Update Balances, the
// transaction editor). The one thing written here is the device-only "hide from the Dashboard" flag, and
// only when that button is tapped.

/// Pushed by value on the More and Dashboard stacks (`.moveDestinations()`), and in onboarding's sheet.
enum MoveRoute: Hashable {
    case checklist, check
}

/// Device-only (pinned, `PinnedLocationsTests`): the Dashboard's empty-state line was hidden. Written only by
/// the checklist's "Hide from the Dashboard" button; read by the Dashboard.
enum MoveChecklistNotice {
    static let dismissedKey = "moveChecklistDismissed"
}

extension View {
    func moveDestinations() -> some View {
        navigationDestination(for: MoveRoute.self) { route in
            switch route {
            case .checklist: MoveChecklistView()
            case .check: MoveCheckView()
            }
        }
    }
}

/// The records the two screens read, without sample data, mapped once per render.
struct MoveData {
    let accounts: [Account]
    let transactions: [FinanceCore.Transaction]
    let valuations: [Valuation]

    init(accounts: [AccountRecord], transactions: [TransactionRecord], valuations: [ValuationRecord]) {
        self.accounts = accounts.filter { !$0.isSample }.toDomain()
        self.transactions = transactions.filter { !$0.isSample }.toDomain()
        self.valuations = valuations.filter { !$0.isSample }.toDomain()
    }

    /// Reads the last import's undo record and the remembered "Which account?" answers (never writes).
    func progress() -> MoveProgress {
        MoveProgress.make(accounts: accounts, transactions: transactions, valuations: valuations,
                          lastImport: ImportService.lastUndo(), accountMap: ImportService.rememberedChoices().accountMap)
    }

    func check(now: Date = Date()) -> MoveCheck {
        MoveCheck.make(accounts: accounts, transactions: transactions, valuations: valuations,
                       calendar: DashboardSnapshot.calendar, now: now)
    }

    /// The picker's first source: what the last import was, else Monarch (the household's old app).
    static func initialSource(_ record: ImportUndoRecord?) -> MoveSource {
        for id in record?.formatIds ?? [] {
            if let source = MoveSource.allCases.first(where: { $0.format?.id == id }) { return source }
            if id.hasPrefix(ImportFormat.custom.id) { return .spreadsheet }
            if ImportFormat(id: id).preset != nil || ImportFormat(id: id).isBankFile { return .bankFiles }
        }
        return .monarch
    }
}

struct MoveAccountsRequest: Identifiable {
    let id = UUID()
    let accountIds: [UUID]
}

@MainActor
struct MoveChecklistView: View {
    /// Onboarding: each import's result line (its "Your data is in" step).
    var onImported: ((String) -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accountRecords: [AccountRecord]
    @Query private var transactionRecords: [TransactionRecord]
    @Query private var valuationRecords: [ValuationRecord]
    @AppStorage(MoveChecklistNotice.dismissedKey) private var dismissed = false

    /// The picker's choice (never stored; nil = derived from the last import).
    @State private var source: MoveSource?

    init(source: MoveSource? = nil, onImported: ((String) -> Void)? = nil) {
        _source = State(initialValue: source)
        self.onImported = onImported
    }

    @StateObject private var importFlow = ImportFlowModel()
    @State private var isPicking = false
    @State private var resultLines: [String] = []
    @State private var updating: MoveAccountsRequest?
    /// BUDSUG1: "Suggest from my spending…" in the Budgets step once transactions are in.
    @State private var isSuggesting = false

    var body: some View {
        let data = MoveData(accounts: accountRecords, transactions: transactionRecords, valuations: valuationRecords)
        let progress = data.progress()
        let current = source ?? MoveData.initialSource(ImportService.lastUndo())
        let steps = MoveChecklist.steps(for: current)
        let now = Date()

        List {
            Section {
                Picker("My data is in", selection: Binding(get: { current }, set: { source = $0 })) {
                    ForEach(MoveSource.allCases) { s in Text(s.displayName).tag(s) }
                }
                .accessibilityIdentifier("move.source")
            } footer: {
                Text("Follow the steps in order. Each one opens the import with its preview: nothing is added until you "
                     + "tap Import, nothing is added twice, and you can undo an import in Import / Export.")
            }

            if !resultLines.isEmpty {
                Section {
                    ForEach(Array(resultLines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.footnote)
                    }
                }
                .accessibilityIdentifier("move.results")
            }

            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepSection(step, number: index + 1, progress: progress, now: now)
            }

            Section {
                NavigationLink(value: MoveRoute.check) {
                    Label("Check my move", systemImage: "checklist")
                }
                .accessibilityIdentifier("move.checkLink")
            } footer: {
                Text("Balances that don't match, months with no transactions and look-alike pairs, each with where to "
                     + "fix it. It only reads.")
            }

            if !dismissed {
                Section {
                    Button("Hide from the Dashboard") { dismissed = true }
                        .accessibilityIdentifier("move.hide")
                } footer: {
                    Text("This checklist stays in More → Import / Export.")
                }
            }
        }
        .navigationTitle("Move from another app")
        .navigationBarTitleDisplayMode(.inline)
        .importFlow(isPicking: $isPicking, model: importFlow) { line in
            resultLines.append(line)
            onImported?(line)
        }
        .sheet(item: $updating) { request in
            ValueUpdateSheet(accountIds: request.accountIds)
        }
        .sheet(isPresented: $isSuggesting) {
            BudgetSuggestionsView { line in
                resultLines.append(line)
                onImported?(line)
            }
        }
    }

    @ViewBuilder
    private func stepSection(_ step: MoveStep, number: Int, progress: MoveProgress, now: Date) -> some View {
        let done = progress.isDone(step.kind)
        Section {
            HStack(spacing: 10) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                    .foregroundStyle(done ? Theme.positive : Color.secondary)
                    .font(.title3)
                    .accessibilityHidden(true)
                Text(step.title).font(.headline)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Step \(number): \(step.title)\(done ? ", done" : "")")
            // On the title row, not the Section: a Section's identifier is given to every row in it and
            // replaces their own ids (move.import.…, move.paste.…, move.progress.…).
            .accessibilityIdentifier("move.step.\(step.kind.rawValue)")
            Text(step.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let line = progress.line(step.kind, calendar: DashboardSnapshot.calendar, now: now) {
                Text(line)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("move.progress.\(step.kind.rawValue)")
            }
            ForEach(step.hints, id: \.self) { hint in
                VStack(alignment: .leading, spacing: 2) {
                    Text(hint.name).font(.footnote.weight(.semibold))
                    Text(hint.text).font(.footnote).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if step.opensImport {
                Button {
                    start(step)
                } label: {
                    Label(buttonTitle(step), systemImage: "square.and.arrow.down")
                }
                .disabled(importFlow.isBusy)
                .accessibilityIdentifier("move.import.\(step.kind.rawValue)")
            }
            if step.kind == .budgets, progress.transactions != nil {
                // BUDSUG1: no budget file? The imported history suggests them (its own preview, one save).
                Button {
                    isSuggesting = true
                } label: {
                    Label("Suggest from my spending…", systemImage: "wand.and.stars")
                }
                .accessibilityIdentifier("move.suggestBudgets")
                Text(MoveChecklist.suggestBudgetsHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if step.offersPaste {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    Task { @MainActor in importFlow.paste(text, context: context) }
                }
                .accessibilityIdentifier("move.paste.\(step.kind.rawValue)")
            }
            if step.kind == .startingBalances, !progress.noStartingBalance.isEmpty {
                Button("Set starting balances") { updating = MoveAccountsRequest(accountIds: progress.noStartingBalance) }
                    .accessibilityIdentifier("move.setBalances")
            }
        } footer: {
            if step.offersPaste { Text(ImportKind.pasteHint) }
        }
    }

    private func buttonTitle(_ step: MoveStep) -> String {
        switch step.kind {
        case .transactions: return "Import transactions…"
        case .balances: return "Import balances…"
        case .positions: return "Import positions…"
        case .budgets: return "Import budgets…"
        case .startingBalances: return ""
        }
    }

    /// The existing import flow, pointed at the step: if the file doesn't say what it is, the format list
    /// shows the step's kinds first; a positions step prefers an OFX's investment statements.
    private func start(_ step: MoveStep) {
        importFlow.expectedKinds = step.expected
        importFlow.prefersPositions = step.kind == .positions
        importFlow.prefersBudgets = step.kind == .budgets   // BUDIMP1: every file is read as budgets
        importFlow.pick(present: { isPicking = true }, context: context)
    }
}

/// "Check my move": read-only. Each line opens the place that fixes it.
@MainActor
struct MoveCheckView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accountRecords: [AccountRecord]
    @Query private var transactionRecords: [TransactionRecord]
    @Query private var valuationRecords: [ValuationRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    @StateObject private var importFlow = ImportFlowModel()
    @State private var isPicking = false
    @State private var resultLine: String?
    @State private var editing: MoveEditTarget?

    static let lookAlikesShown = 50

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    var body: some View {
        let data = MoveData(accounts: accountRecords, transactions: transactionRecords, valuations: valuationRecords)
        let check = data.check()
        let calendar = DashboardSnapshot.calendar

        List {
            Section {
                if check.isClear {
                    Label("Nothing to fix: balances match the last imported values, no month is empty and no pair looks "
                          + "the same.", systemImage: "checkmark.circle")
                        .accessibilityIdentifier("move.check.clear")
                }
            } footer: {
                Text("This only reads: nothing here changes your data. Tap a line to fix it where it lives.")
            }

            Section {
                ForEach(check.balances) { drift in
                    NavigationLink(value: AccountRoute.detail(drift.accountId)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(drift.accountName).font(.subheadline.weight(.semibold))
                            Text("\(money(drift.today)) today; the last imported value was \(money(drift.imported)) on "
                                 + "\(drift.importedDay.formatted(date: .abbreviated, time: .omitted)). "
                                 + "\(ImportText.plural(drift.rowsAfter, "transaction")) after it.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("move.check.balance")
                }
                Button("Compare balances with your file…") {
                    importFlow.expectedKinds = [.values(.monarchBalances)]
                    importFlow.pick(present: { isPicking = true }, context: context)
                }
                .accessibilityIdentifier("move.check.compare")
                if let resultLine { Text(resultLine).font(.footnote) }
            } header: {
                Text("Balances")
            } footer: {
                Text("For checking, savings and cards, pick the transactions file again (with Monarch's balances file): "
                     + "the preview shows each account's balance next to the file's, and nothing is added twice.")
            }

            if !check.gaps.isEmpty {
                Section {
                    ForEach(check.gaps) { gap in
                        NavigationLink(value: AccountRoute.transactions(gap.accountId)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(gap.accountName).font(.subheadline.weight(.semibold))
                                Text("No transactions in " + MoveCheck.monthsText(gap.months, calendar: calendar))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("move.check.gap")
                    }
                } header: {
                    Text("Months with no transactions")
                } footer: {
                    Text("An empty month inside the imported range may be a missing download. Import that month's file: "
                         + "what is already in is not added again.")
                }
            }

            if !check.lookAlikes.isEmpty {
                Section {
                    ForEach(check.lookAlikes.prefix(Self.lookAlikesShown)) { pair in
                        lookAlikeRow(pair)
                    }
                    if check.lookAlikes.count > Self.lookAlikesShown {
                        Text("and \(ImportText.count(check.lookAlikes.count - Self.lookAlikesShown)) more")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Look-alike pairs")
                } footer: {
                    Text("The same amount, merchant and day from two files, or typed and imported. Open one and remove it "
                         + "if it is a double.")
                }
            }
        }
        .navigationTitle("Check my move")
        .navigationBarTitleDisplayMode(.inline)
        .importFlow(isPicking: $isPicking, model: importFlow) { resultLine = $0 }
        .sheet(item: $editing) { target in
            if let record = transactionRecords.first(where: { $0.id == target.id }) {
                TransactionEntryView(editing: record)
            }
        }
    }

    private func lookAlikeRow(_ pair: MoveCheck.LookAlike) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(pair.merchant) · \(money(pair.amount)) · \(pair.day.formatted(date: .abbreviated, time: .omitted))")
                .font(.subheadline.weight(.semibold))
            Text("\(ImportText.plural(pair.transactionIds.count, "transaction")) look the same · "
                 + pair.accountNames.joined(separator: ", "))
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                ForEach(Array(pair.transactionIds.enumerated()), id: \.offset) { index, id in
                    Button("Open \(index + 1)") { editing = MoveEditTarget(id: id) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("move.check.open")
                }
            }
        }
        .accessibilityIdentifier("move.check.lookAlike")
    }
}

struct MoveEditTarget: Identifiable {
    let id: UUID
}
