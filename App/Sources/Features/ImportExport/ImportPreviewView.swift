import SwiftUI
import SwiftData
import FinanceCore

/// The transactions import preview (docs/requirements/IMPORT.md §6.2, IMP-27): one screen that says
/// exactly what will be added, what won't and why, and that nothing else changes. It writes
/// nothing: every choice re-plans in FinanceCore (off the main actor) and Import hands the same
/// choices to `ImportService.apply`, which writes that plan in one save. Cancel, a swipe and a
/// restore / erase (`.financeDataReplaced`) close it without writing.
@MainActor
struct ImportPreviewView: View {
    let session: ImportService.Session
    let onImported: (ImportService.ApplyResult) -> Void
    /// "Change" for file `index`: re-read with the chosen format.
    let onChangeFormat: (Int, ImportKind) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categoryRecords: [CategoryRecord]
    @AppStorage(RecurringSuggestions.dismissedKey) private var dismissedJSON = "[]"

    @State private var choices: ImportChoices
    /// The plan for `choices` (re-planned off the main actor on every change); Import writes exactly it.
    @State private var planned: ImportService.PlannedImport
    private var plan: ImportPlan { planned.plan }
    @State private var generation = 0
    @State private var isPlanning = false
    @State private var isImporting = false
    /// The file whose format "Change" is choosing.
    @State private var changingFile: ChangingFile?
    @State private var importError: String?
    @State private var closeAfterError = false
    private let lastUndo: ImportUndoRecord?

    struct ChangingFile: Identifiable { let id: Int }

    init(session: ImportService.Session, onImported: @escaping (ImportService.ApplyResult) -> Void,
         onChangeFormat: @escaping (Int, ImportKind) -> Void) {
        self.session = session
        self.onImported = onImported
        self.onChangeFormat = onChangeFormat
        _choices = State(initialValue: session.initialChoices)
        _planned = State(initialValue: session.initialPlanned)
        lastUndo = ImportService.lastUndo()
    }

    private var title: String {
        let names = ImportText.unique(session.formats.map(\.displayName))
        return names.count == 1 ? "Import from \(names[0])" : "Import \(session.files.count) files"
    }

    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }
    private var partnerName: String? { settingsRows.first?.partnerName }

    var body: some View {
        NavigationStack {
            List {
                fileSection
                changesSection
                if plan.notAddedCount > 0 { notAddedSection }
                if !plan.balanceLines.isEmpty { balancesSection }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("importPreview.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import \(ImportText.count(plan.transactions.count))") { runImport() }
                        .disabled(!plan.canImport || isPlanning || isImporting)
                        .accessibilityIdentifier("importPreview.import")
                }
            }
            .navigationDestination(for: PreviewRoute.self) { route in
                destination(route)
            }
            .sheet(item: $changingFile) { file in
                ImportFormatListView(message: "Choose the format of \(session.files[file.id].fileName). The file is read again "
                                     + "with it; nothing is added until you tap Import.",
                                     kinds: ImportKind.choosable) { kind in
                    changingFile = nil
                    onChangeFormat(file.id, kind)
                }
            }
            .alert("Nothing was imported", isPresented: Binding(get: { importError != nil },
                                                               set: { if !$0 { importError = nil; if closeAfterError { dismiss() } } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
            .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in dismiss() }
        }
        .disabled(isImporting)
        .overlay {
            if isImporting {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Importing…")
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("importPreview.importing")
            }
        }
        .interactiveDismissDisabled(isImporting)
    }

    // MARK: - Sections

    private var fileSection: some View {
        Section {
            ForEach(Array(session.files.enumerated()), id: \.offset) { index, file in
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.fileName)
                        .font(.headline)
                        .accessibilityIdentifier(index == 0 ? "importPreview.file" : "importPreview.file.\(index)")
                    HStack {
                        Text("Format: \(ImportFlowModel.kindName(.transactions(session.formats[index])))")
                        Spacer()
                        Button("Change") { changingFile = ChangingFile(id: index) }
                            .accessibilityIdentifier(index == 0 ? "importPreview.changeFormat" : "importPreview.changeFormat.\(index)")
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            if let balances = session.balancesFile {
                VStack(alignment: .leading, spacing: 4) {
                    Text(balances.fileName).font(.headline)
                    Text("Monarch balances (best known layout): starting balances of the accounts this import creates")
                        .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("importPreview.balancesFile")
            }
        }
    }

    private var countLine: (text: String, spoken: String) {
        let n = ImportText.plural(plan.transactions.count, "transaction")
        guard let first = plan.summary.firstDay, let last = plan.summary.lastDay else { return ("\(n) to add", "\(n) to add") }
        let short = { (d: Date) in d.formatted(.dateTime.month(.abbreviated).year()) }
        let long = { (d: Date) in d.formatted(.dateTime.month(.wide).year()) }
        if short(first) == short(last) { return ("\(n) to add · \(short(first))", "\(n) to add, \(long(first))") }
        return ("\(n) to add · \(short(first)) – \(short(last))", "\(n) to add, \(long(first)) to \(long(last))")
    }

    private var changesSection: some View {
        Section {
            let count = countLine
            Text(count.text)
                .font(.body.weight(.semibold))
                .accessibilityLabel(count.spoken)
                .accessibilityIdentifier("importPreview.count")
            if plan.canImport {
                Text("Spending \(money(plan.summary.spending)) · income \(money(plan.summary.income)) · "
                     + ImportText.plural(plan.summary.transferCount, "transfer"))
                    .font(.subheadline)
                    .accessibilityIdentifier("importPreview.totals")
            } else {
                Text(plan.alreadyThere.isEmpty ? "Nothing in this file can be added." : ImportService.Failure.nothingToImport.localizedDescription)
                    .font(.subheadline)
                    .accessibilityIdentifier("importPreview.nothingToImport")
            }
            NavigationLink(value: PreviewRoute.accounts) {
                Text(accountsLine)
            }
            .accessibilityIdentifier("importPreview.accounts")
            if !plan.fileCategories.isEmpty {
                NavigationLink(value: PreviewRoute.categories) {
                    Text(categoriesLine)
                }
                .accessibilityIdentifier("importPreview.categories")
            }
            ForEach(plan.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }
            if plan.flagsEveryRow && plan.canImport {
                let unverified = ImportText.unique(session.formats.filter { !$0.isVerified }.map(\.displayName))
                Text("Every added row \(session.files.count > 1 ? "from \(unverified.joined(separator: " and ")) " : "")goes to the "
                     + "review queue: \(unverified.joined(separator: " and "))'s layout is a best known layout, not yet checked "
                     + "against a real file.")
                    .font(.footnote)
                    .accessibilityIdentifier("importPreview.reviewNote")
            } else if plan.suggestedCategoryRows > 0 && plan.canImport {
                Text("\(ImportText.plural(plan.suggestedCategoryRows, "row")) with a suggested category go to the review queue.")
                    .font(.footnote)
                    .accessibilityIdentifier("importPreview.reviewNote")
            }
            Text("Nothing else in the app changes.")
                .font(.footnote)
                .accessibilityIdentifier("importPreview.nothingElse")
            if let lastUndo, plan.canImport {
                Text("Undo will no longer be available for \(lastUndo.fileNames.joined(separator: ", ")).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("importPreview.undoWarning")
            }
        } header: {
            Text("What changes")
        }
    }

    private var categoriesLine: String {
        let suggested = plan.fileCategories.filter { $0.suggested && choices.categoryTargets[$0.id] == nil }.count
        var text = "\(ImportText.plural(plan.newCategories.count, "new category", "new categories")) · "
            + "\(ImportText.count(plan.matchedCategoryCount)) matched to yours"
        if suggested > 0 { text += " · \(ImportText.count(suggested)) suggested" }
        return text
    }

    private var accountsLine: String {
        let new = plan.newAccounts.count
        let files = plan.fileAccounts.count
        if new > 0 { return "\(ImportText.plural(new, "new account")) · \(ImportText.plural(files, "account")) in the file" }
        return "\(ImportText.plural(files, "account")) in the file"
    }

    private var notAddedSection: some View {
        Section {
            if !plan.alreadyThere.isEmpty {
                NavigationLink(value: PreviewRoute.alreadyThere) {
                    Text("\(ImportText.count(plan.alreadyThere.count)) already in the app")
                }
                .accessibilityIdentifier("importPreview.alreadyThere")
            }
            let lookAlikes = plan.lookAlikes.filter { !$0.added }.count
            if !plan.lookAlikes.isEmpty {
                NavigationLink(value: PreviewRoute.lookAlikes) {
                    Text(lookAlikes == 1 ? "1 looks like one you entered" : "\(ImportText.count(lookAlikes)) look like ones you entered")
                }
                .accessibilityIdentifier("importPreview.lookAlikes")
            }
            let unpaired = plan.unpairedGroups.reduce(0) { $0 + $1.leftOutCount }
            if !plan.unpairedGroups.isEmpty {
                NavigationLink(value: PreviewRoute.unpaired) {
                    Text("\(ImportText.plural(unpaired, "transfer")) with no other side in this file")
                }
                .accessibilityIdentifier("importPreview.unpaired")
            }
            if !plan.unreadable.isEmpty {
                NavigationLink(value: PreviewRoute.unreadable) {
                    Text(plan.unreadable.count == 1 ? "1 row can't be read" : "\(ImportText.count(plan.unreadable.count)) rows can't be read")
                }
                .accessibilityIdentifier("importPreview.unreadable")
            }
            if !plan.skippedAccountRows.isEmpty {
                Text("\(ImportText.plural(plan.skippedAccountRows.count, "row")) of accounts you skipped")
                    .accessibilityIdentifier("importPreview.skippedRows")
            }
            if !plan.inOtherFile.isEmpty {
                Text(plan.inOtherFile.count == 1 ? "1 row is also in another of these files"
                     : "\(ImportText.count(plan.inOtherFile.count)) rows are also in another of these files")
                    .accessibilityIdentifier("importPreview.inOtherFile")
            }
            if plan.unusedBalances.total > 0 {
                Text(unusedBalancesLine)
                    .accessibilityIdentifier("importPreview.unusedBalances")
            }
            if !plan.balanceAdjustments.isEmpty {
                Text("\(ImportText.plural(plan.balanceAdjustments.count, "Monarch balance adjustment")) (Monarch's own corrections)")
                    .accessibilityIdentifier("importPreview.balanceAdjustments")
            }
        } header: {
            Text("Not added")
        }
    }

    private var unusedBalancesLine: String {
        var parts: [String] = []
        let u = plan.unusedBalances
        let valuesHint = "import the balances file on its own to add investment values"
        if u.investment > 0 {
            parts.append("\(ImportText.count(u.investment)) for investment accounts (\(valuesHint))")
        }
        if u.existing > 0 {
            parts.append("\(ImportText.count(u.existing)) for \(u.existing == 1 ? "an account you already have (its" : "accounts you already have (their") "
                         + "balance isn't changed)")
        }
        if u.other > 0 {
            var text = "\(ImportText.count(u.other)) for \(u.other == 1 ? "an account that isn't" : "accounts that aren't") in the transactions file"
            if u.otherLooksLikeInvestment > 0 { text += " (\(u.otherLooksLikeInvestment == u.other && u.other == 1 ? "it looks like an investment account: " : "investment accounts: ")\(valuesHint))" }
            parts.append(text)
        }
        return "\(ImportText.plural(u.total, "balance row")) not used: " + parts.joined(separator: "; ")
    }

    private var balancesSection: some View {
        Section {
            ForEach(Array(plan.balanceLines.enumerated()), id: \.element.id) { index, line in
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.accountName).font(.body.weight(.semibold))
                    Text(line.keep && line.before == line.after
                         ? "\(money(line.before)) → stays \(money(line.after))"
                         : "\(money(line.before)) → \(money(line.after))")
                        .monospacedDigit()
                    Toggle("Keep today's balance", isOn: Binding(
                        get: { choices.keepTodaysBalance[line.accountId] ?? true },
                        set: { choices.keepTodaysBalance[line.accountId] = $0; replan() }))
                        .accessibilityIdentifier("importPreview.keepBalance.\(index)")
                    Text(line.keep
                         ? "\(ImportText.plural(line.earlierRowCount, "row")) from before you started: the starting balance changes from "
                           + "\(money(line.openingBefore)) to \(money(line.openingAfter)), so today's balance doesn't move."
                         : "Off: the starting balance stays \(money(line.openingBefore)); today's balance becomes \(money(line.afterWithoutKeep)).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .contain)
            }
        } header: {
            Text("Balances")
        } footer: {
            Text("This is the only change to something you already have, and Undo puts it back.")
        }
    }

    // MARK: - Lists

    enum PreviewRoute: Hashable { case accounts, categories, alreadyThere, lookAlikes, unpaired, unreadable }

    private func fileName(_ file: Int) -> String {
        session.files.indices.contains(file) ? session.files[file].fileName : ""
    }

    @ViewBuilder
    private func destination(_ route: PreviewRoute) -> some View {
        switch route {
        case .accounts:
            ImportAccountsView(plan: plan, choices: $choices, accounts: accounts.filter { !$0.isArchived },
                               household: session.existing.isHousehold, partnerName: partnerName, currencyCode: currencyCode,
                               onChange: replan)
        case .categories:
            ImportCategoriesView(plan: plan, choices: $choices, categories: categoryRecords.map { $0.toDomain() },
                                 canCreate: session.formats.allSatisfy(\.isMigrationSource), onChange: replan)
        case .alreadyThere:
            List(plan.alreadyThere, id: \.ref) { row in skippedRow(row) }
                .navigationTitle("Already in the app")
        case .lookAlikes:
            List {
                Section {
                    ForEach(Array(plan.lookAlikes.enumerated()), id: \.element.id) { index, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("You: \(item.saved.merchant.isEmpty ? "(no description)" : item.saved.merchant) · "
                                 + "\(money(item.saved.amount)) · \(day(item.saved.date))")
                            Text("File: \(item.file.description) · \(money(item.file.amount)) · \(day(item.file.date))")
                                .foregroundStyle(.secondary)
                            Toggle("Add anyway", isOn: Binding(
                                get: { choices.addAnyway.contains(item.line) },
                                set: { if $0 { choices.addAnyway.insert(item.line) } else { choices.addAnyway.remove(item.line) }; replan() }))
                                .accessibilityIdentifier("importLookAlike.add.\(index)")
                        }
                        .accessibilityElement(children: .contain)
                    }
                } footer: {
                    Text("Same account and amount, at most 3 days apart. They're not added unless you choose Add anyway "
                         + "(then they're marked for review). What you entered is never changed.")
                }
            }
            .navigationTitle("Look like yours")
        case .unpaired:
            List {
                Section {
                    ForEach(Array(plan.unpairedGroups.enumerated()), id: \.element.id) { index, group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.description.isEmpty ? "(no description)" : group.description).font(.body.weight(.semibold))
                            Text(ImportText.plural(group.rows.count, "row")).font(.footnote).foregroundStyle(.secondary)
                            Picker("Transfer to or from", selection: Binding(
                                get: { choices.unpairedAccounts[group.id] },
                                set: { choices.unpairedAccounts[group.id] = $0; replan() })) {
                                Text("Leave out").tag(UUID?.none)
                                ForEach(accounts.filter { !$0.isArchived && !group.targetAccountIds.contains($0.id) }) { a in
                                    Text(a.name).tag(UUID?.some(a.id))
                                }
                            }
                            .accessibilityIdentifier("importUnpaired.account.\(index)")
                        }
                        .accessibilityElement(children: .contain)
                    }
                } footer: {
                    Text("Left out, nothing counts twice. Choose the account on the other side to add them as transfers; "
                         + "you can also import the file again later — rows already added won't be added twice.")
                }
            }
            .navigationTitle("No other side")
        case .unreadable:
            List(plan.unreadable, id: \.self) { e in
                Text(session.files.count > 1 ? "\(fileName(e.file)) · \(e.text)" : e.text)
            }
            .navigationTitle("Can't be read")
        }
    }

    private func skippedRow(_ row: ImportPlan.Skipped) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(row.description.isEmpty ? "(no description)" : row.description) · \(money(row.amount))")
            Text("\(day(row.date)) · \(row.accountName) · \(session.files.count > 1 ? "\(fileName(row.file)) " : "")row \(row.line)")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func day(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).day().year()) }

    // MARK: - Planning and import

    private func replan() {
        generation += 1
        let mine = generation
        let current = choices
        let session = session
        isPlanning = true
        Task {
            let next = await Task.detached(priority: .userInitiated) { session.planned(current) }.value
            guard mine == generation else { return }
            planned = next
            isPlanning = false
        }
    }

    /// Import writes the plan already made for these choices (off the main actor); on the main actor
    /// run only the stale check, the inserts and the ONE save. First show "Importing…" and disable the
    /// sheet, give SwiftUI one frame to draw it, then apply; the "N bills repeat" count runs off the
    /// main actor after the save.
    private func runImport() {
        guard !isImporting, !isPlanning else { return }
        isImporting = true
        let planned = planned
        Task {
            try? await Task.sleep(nanoseconds: 50_000_000)
            do {
                let (applied, check) = try ImportService.apply(session, planned: planned, context: modelContext,
                                                               dismissedSuggestions: RecurringSuggestions.decodeDismissed(dismissedJSON))
                var result = applied
                result.newRecurringSuggestions = await Task.detached(priority: .userInitiated) {
                    ImportService.newRecurringSuggestions(check)
                }.value
                isImporting = false
                dismiss()
                onImported(result)
            } catch let failure as ImportService.Failure {
                isImporting = false
                closeAfterError = failure == .stale
                importError = failure.localizedDescription
            } catch {
                isImporting = false
                importError = ImportService.Failure.saveFailed(error.localizedDescription).localizedDescription
            }
        }
    }
}

/// One row per file account: where its rows go (IMP-7), a new account's name, type, owner (household
/// only, IMP-8) and today's balance (IMP-10).
@MainActor
struct ImportAccountsView: View {
    let plan: ImportPlan
    @Binding var choices: ImportChoices
    let accounts: [AccountRecord]
    let household: Bool
    let partnerName: String?
    let currencyCode: String
    let onChange: () -> Void

    @State private var balanceTexts: [String: String] = [:]

    var body: some View {
        List {
            ForEach(Array(plan.fileAccounts.enumerated()), id: \.element.id) { index, fa in
                section(fa, index: index)
            }
        }
        .keyboardHideBar()
        .navigationTitle("Accounts")
    }

    private func target(_ fa: ImportFileAccount) -> ImportAccountTarget { choices.targets[fa.id] ?? .new }

    @ViewBuilder
    private func section(_ fa: ImportFileAccount, index: Int) -> some View {
        Section {
            Picker("Goes into", selection: Binding(get: { target(fa) }, set: { choices.targets[fa.id] = $0; onChange() })) {
                Text("New account").tag(ImportAccountTarget.new)
                Text("Skip this account").tag(ImportAccountTarget.skip)
                ForEach(accounts) { a in
                    Text(household ? "\(a.name) · \(Household.label(for: a.owner, partnerName: partnerName))" : a.name)
                        .tag(ImportAccountTarget.existing(a.id))
                }
            }
            .accessibilityIdentifier("importAccounts.target.\(index)")
            if let note = fa.note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if target(fa) == .new { newAccountFields(fa, index: index) }
        } header: {
            Text("“\(fa.name)” · \(ImportText.plural(fa.rowCount, "row"))")
        }
    }

    @ViewBuilder
    private func newAccountFields(_ fa: ImportFileAccount, index: Int) -> some View {
        let details = choices.newAccounts[fa.id] ?? ImportNewAccount(name: fa.name, type: fa.guessedType, owner: fa.guessedOwner)
        TextField("Name", text: Binding(get: { details.name }, set: { value in edit(fa) { $0.name = value } }))
            .accessibilityIdentifier("importAccounts.name.\(index)")
        Picker("Type", selection: Binding(get: { details.type }, set: { value in edit(fa) { $0.type = value } })) {
            ForEach(AccountType.uiOrder, id: \.self) { Text($0.uiLabel).tag($0) }
        }
        .accessibilityIdentifier("importAccounts.type.\(index)")
        if household {
            Picker("Belongs to", selection: Binding(get: { details.owner }, set: { value in edit(fa) { $0.owner = value } })) {
                ForEach(AccountOwner.allCases, id: \.self) { Text(Household.label(for: $0, partnerName: partnerName)).tag($0) }
            }
            .accessibilityIdentifier("importAccounts.owner.\(index)")
        }
        if let line = plan.newAccounts.first(where: { $0.fileAccountId == fa.id }), let fromFile = line.balanceFromFile {
            // IMP-38: the balances file gave it (IMP-10a); no field to type.
            Text("Starting balance \(Money.format(line.account.openingBalance, currencyCode: currencyCode)) (from the balances "
                 + "file: \(Money.format(fromFile.balance, currencyCode: currencyCode)) on "
                 + "\(fromFile.date.formatted(.dateTime.month(.abbreviated).day().year())))")
                .font(.footnote)
                .accessibilityIdentifier("importAccounts.balanceNote.\(index)")
        } else if details.type != .investment {
            let card = details.type == .creditCard
            let label = card ? "What you owe today" : "Balance today"
            // The label stays visible after typing (and is what VoiceOver reads), the field says "Optional".
            LabeledContent(label) {
                TextField("Optional", text: Binding(
                get: { balanceTexts[fa.id] ?? details.balanceToday.map { Money.editingText(for: $0) } ?? "" },
                set: { text in
                    balanceTexts[fa.id] = text
                    var d = choices.newAccounts[fa.id] ?? details
                    d.balanceToday = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Money.parse(text)
                    choices.newAccounts[fa.id] = d
                    onChange()
                }))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier("importAccounts.balance.\(index)")
            }
            if let line = plan.newAccounts.first(where: { $0.fileAccountId == fa.id }) {
                Text(line.balanceToday == nil
                     ? "Balance not set — you can set it later in the account."
                     : "Starting balance \(Money.format(line.account.openingBalance, currencyCode: currencyCode)): today's balance minus the imported rows.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("importAccounts.balanceNote.\(index)")
            }
        }
    }

    private func edit(_ fa: ImportFileAccount, _ change: (inout ImportNewAccount) -> Void) {
        var d = choices.newAccounts[fa.id] ?? ImportNewAccount(name: fa.name, type: fa.guessedType, owner: fa.guessedOwner)
        change(&d)
        choices.newAccounts[fa.id] = d
        onChange()
    }
}

/// IMP-19: one row per file category with its row count and where its rows go — the user's
/// categories, Create "<name>" (apps' exports only) or Leave uncategorised. Changing a row changes
/// all its transactions (re-planned). Suggestions from the synonym table say "Suggested" in words.
@MainActor
struct ImportCategoriesView: View {
    let plan: ImportPlan
    @Binding var choices: ImportChoices
    let categories: [FinanceCore.Category]
    let canCreate: Bool
    let onChange: () -> Void

    private func path(_ c: FinanceCore.Category) -> String {
        guard let parentId = c.parentId, let parent = categories.first(where: { $0.id == parentId }) else { return c.name }
        return "\(parent.name) > \(c.name)"
    }

    /// Active categories, parents each followed by their children.
    private var menu: [FinanceCore.Category] {
        let active = categories.filter { !$0.isArchived }
        var result: [FinanceCore.Category] = []
        let ids = Set(active.map(\.id))
        for parent in active.filter({ c in c.parentId.map { !ids.contains($0) } ?? true }) {
            result.append(parent)
            result += active.filter { $0.parentId == parent.id }
        }
        return result
    }

    var body: some View {
        List {
            Section {
                ForEach(Array(plan.fileCategories.enumerated()), id: \.element.id) { index, fc in
                    row(fc, index: index)
                }
            } footer: {
                Text("Matched by name to your categories; obvious pairs are suggested and their rows go to the review queue. "
                     + (canCreate ? "The rest are created, as in the app you used before." : "The rest stay uncategorised."))
            }
        }
        .navigationTitle("Categories")
    }

    private func target(_ fc: ImportFileCategory) -> ImportCategoryTarget { choices.categoryTargets[fc.id] ?? fc.defaultTarget }

    /// What the menu shows: the category's path ("(archived)" for an archived one), Create, or Leave.
    private func targetLabel(_ fc: ImportFileCategory) -> String {
        switch target(fc) {
        case let .existing(id):
            guard let c = categories.first(where: { $0.id == id }) else { return "Leave uncategorised" }
            return c.isArchived ? "\(path(c)) (archived)" : path(c)
        case .create: return "Create “\(fc.name)”"
        case .none: return "Leave uncategorised"
        }
    }

    @ViewBuilder
    private func row(_ fc: ImportFileCategory, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(fc.name)” · \(ImportText.plural(fc.rowCount, "row"))\(fc.mostlyIncome ? " · income" : "")")
                .font(.body.weight(.semibold))
            Text("Goes into").font(.footnote).foregroundStyle(.secondary)
            // A menu on its own full-width line whose label wraps (a Picker row truncated at AX sizes).
            Menu {
                Picker("Goes into", selection: Binding(get: { target(fc) }, set: { choices.categoryTargets[fc.id] = $0; onChange() })) {
                    // Create and Leave uncategorised first: the list of categories can be long.
                    if canCreate { Text("Create “\(fc.name)”").tag(ImportCategoryTarget.create) }
                    Text("Leave uncategorised").tag(ImportCategoryTarget.none)
                    if case let .existing(id) = target(fc), let archived = categories.first(where: { $0.id == id && $0.isArchived }) {
                        Text("\(path(archived)) (archived)").tag(ImportCategoryTarget.existing(id))
                    }
                    ForEach(menu, id: \.id) { c in Text(path(c)).tag(ImportCategoryTarget.existing(c.id)) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(targetLabel(fc))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Goes into, \(targetLabel(fc))")
            .accessibilityIdentifier("importCategories.target.\(index)")
            if fc.suggested, choices.categoryTargets[fc.id] == nil {
                Label("Suggested — check it", systemImage: "sparkles")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Suggested category, check it")
                    .accessibilityIdentifier("importCategories.suggested.\(index)")
            }
            if let note = fc.note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
