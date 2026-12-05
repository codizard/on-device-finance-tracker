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
    /// I2: "Change" for a file read with a column mapping, or "None of these" in the format list:
    /// the mapping screen for file `index`.
    var onRemap: ((Int) -> Void)? = nil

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
         onChangeFormat: @escaping (Int, ImportKind) -> Void, onRemap: ((Int) -> Void)? = nil) {
        self.session = session
        self.onImported = onImported
        self.onChangeFormat = onChangeFormat
        self.onRemap = onRemap
        _choices = State(initialValue: session.initialChoices)
        _planned = State(initialValue: session.initialPlanned)
        lastUndo = ImportService.lastUndo()
    }

    private var title: String {
        // A file read with the user's own column mapping (I2).
        if session.formats.allSatisfy({ $0 == .custom }) { return session.files.count == 1 ? "Import your file" : "Import \(session.files.count) files" }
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
                if !plan.cleanedNames.isEmpty { namesSection }
                if plan.notAddedCount > 0 { notAddedSection }
                if !plan.balanceLines.isEmpty { balancesSection }
                if !plan.anchoredLines.isEmpty { anchoredSection }
                if !plan.balanceChecks.isEmpty { balanceCheckSection }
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
                                     kinds: ImportKind.choosable, onChoose: { kind in
                    changingFile = nil
                    onChangeFormat(file.id, kind)
                }, onMap: onRemap.map { remap in { changingFile = nil; remap(file.id) } })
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
                    let layout = session.layouts.indices.contains(index) ? session.layouts[index] : nil
                    HStack {
                        Text("Format: \(ImportFlowModel.kindName(layout.map(ImportKind.layout) ?? .transactions(session.formats[index])))")
                        Spacer()
                        // I4: an OFX / QFX / QIF download says what it is — no other format reads it.
                        if !session.formats[index].isBankFile {
                            Button("Change") {
                                if layout != nil, let onRemap { onRemap(index) } else { changingFile = ChangingFile(id: index) }
                            }
                            .accessibilityIdentifier(index == 0 ? "importPreview.changeFormat" : "importPreview.changeFormat.\(index)")
                        }
                    }
                    .accessibilityElement(children: .contain)
                    if layout == nil { formatChecks(index) }
                    // I4 part 2a: a mixed OFX's investment positions go through Update Values, not here.
                    if session.positionsLeftOut.contains(index) {
                        Text(ImportService.investmentPositionsLeftOut)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier(index == 0 ? "importPreview.positionsLeftOut" : "importPreview.positionsLeftOut.\(index)")
                    }
                    // IMP-34: a remembered mapping still shows its sign and date order (Change above).
                    if let layout {
                        Text(Self.layoutDetail(layout))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier(index == 0 ? "importPreview.layoutDetail" : "importPreview.layoutDetail.\(index)")
                    }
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

    /// I3: the one-line sign check of a format whose sign rule is unverified (IMP-12), prefilled with the
    /// best known rule, and the date question of a YNAB file whose dates read both ways (IMP-13). An
    /// answer reads the same bytes again (like Change); nothing is added until Import.
    @ViewBuilder
    private func formatChecks(_ index: Int) -> some View {
        let format = session.formats[index]
        if format.showsSignCheck, case let .signed(purchases)? = format.signRule {
            Picker("Purchases are", selection: Binding(get: { purchases }, set: { new in
                if new != purchases { onChangeFormat(index, .transactions(format.with(purchases: new))) }
            })) {
                Text("Negative (−4.50)").tag(ImportPurchaseSign.negative)
                Text("Positive (4.50)").tag(ImportPurchaseSign.positive)
            }
            .accessibilityIdentifier(index == 0 ? "importPreview.sign" : "importPreview.sign.\(index)")
            Text(signExample(index, purchases: purchases))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(index == 0 ? "importPreview.signExample" : "importPreview.signExample.\(index)")
        }
        if session.parsed.indices.contains(index), let example = session.parsed[index].dateQuestion,
           let readings = ImportDates.readings(of: example, calendar: ImportService.calendar, now: session.now) {
            let order = format.dateOrder ?? ImportPresets.prefilledDateOrder(example: example)
            Picker("Is \(example)", selection: Binding(get: { order }, set: { new in
                if new != order { onChangeFormat(index, .transactions(format.with(dateOrder: new))) }
            })) {
                Text(readings.monthFirst).tag(ImportDateOrder.monthFirst)
                Text(readings.dayFirst).tag(ImportDateOrder.dayFirst)
            }
            .accessibilityIdentifier(index == 0 ? "importPreview.dateOrder" : "importPreview.dateOrder.\(index)")
        }
    }

    /// "Check with a row you know: “SAFEWAY 1234” 45.10 in the file is read as spending."
    private func signExample(_ index: Int, purchases: ImportPurchaseSign) -> String {
        let text = "\(session.formats[index].displayName)'s sign isn't checked against a real file yet."
        guard session.parsed.indices.contains(index),
              let row = session.parsed[index].rows.first(where: { $0.marker == nil && $0.type == .expense })
                ?? session.parsed[index].rows.first(where: { $0.marker == nil }) else { return text }
        let asWritten = (row.type == .expense) == (purchases == .negative) ? -row.amount : row.amount
        let number = asWritten.formatted(.number.precision(.fractionLength(2)))
        return text + " Check with a row you know: “\(row.description)” \(number) in the file is read as "
            + (row.type == .expense ? "spending." : "money in.")
    }

    /// "Purchases are negative · dates are day first · decimal comma · 2 columns guessed".
    static func layoutDetail(_ layout: ImportLayout) -> String {
        var parts: [String] = []
        switch layout.purchases {
        case .negative?: parts.append("Purchases are negative (−4.50)")
        case .positive?: parts.append("Purchases are positive (4.50)")
        case nil: parts.append("Money out and money in columns")
        }
        if let order = layout.dateOrder { parts.append(order == .dayFirst ? "dates are day first" : "dates are month first") }
        if layout.decimalMark == .comma { parts.append("decimal comma") }
        if layout.hasGuesses { parts.append(layout.guessed.count == 1 ? "1 column guessed" : "\(layout.guessed.count) columns guessed") }
        return parts.joined(separator: " · ")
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
            if plan.flagsEveryRow && plan.canImport && session.layouts.contains(where: { $0?.hasGuesses == true })
                && session.formats.allSatisfy(\.isVerified) {
                Text("Every added row goes to the review queue: some columns are still the app's guesses. Choose them under "
                     + "Change to import without review.")
                    .font(.footnote)
                    .accessibilityIdentifier("importPreview.reviewNote")
            } else if plan.flagsEveryRow && plan.canImport {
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
            if !plan.pending.isEmpty {
                Text("\(ImportText.count(plan.pending.count)) pending — \(plan.pending.count == 1 ? "it'll be" : "they'll be") added when "
                     + "you import after \(plan.pending.count == 1 ? "it posts" : "they post").")
                    .accessibilityIdentifier("importPreview.pending")
            }
            let excludedCount = plan.excluded.count + plan.excludedAdded.count
            if excludedCount > 0 {
                NavigationLink(value: PreviewRoute.excluded) {
                    Text("\(ImportText.count(plan.excluded.count)) you had excluded in \(excludedSourceName)")
                }
                .accessibilityIdentifier("importPreview.excluded")
            }
            if !plan.balanceAdjustments.isEmpty {
                Text("\(ImportText.plural(plan.balanceAdjustments.count, "Monarch balance adjustment")) (Monarch's own corrections)")
                    .accessibilityIdentifier("importPreview.balanceAdjustments")
            }
        } header: {
            Text("Not added")
        }
    }

    private var excludedSourceName: String {
        let names = ImportText.unique(session.formats.filter { ["copilot", "rocketMoney"].contains($0.id) }.map(\.displayName))
        return names.isEmpty ? "the other app" : names.joined(separator: " or ")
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

    /// ACC-17: accounts with a balance update follow it — rows on or before it don't change today's
    /// balance. Information only (Keep today's balance isn't offered for them).
    private var anchoredSection: some View {
        Section {
            ForEach(Array(plan.anchoredLines.enumerated()), id: \.element.id) { index, line in
                Text(Self.anchoredWords(line, day: day))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("importPreview.anchored.\(index)")
            }
        } header: {
            Text("Balance updates")
        }
    }

    /// "Chase Checking follows your update on Oct 22; 140 rows before it don't change today's balance."
    static func anchoredWords(_ line: ImportPlan.AnchoredLine, day: (Date) -> String) -> String {
        var text = "\(line.accountName) follows your update on \(day(line.updateDate))"
        if line.rowsBefore > 0 {
            text += "; \(ImportText.plural(line.rowsBefore, "row")) before it \(line.rowsBefore == 1 ? "doesn't" : "don't") "
                + "change today's balance"
        }
        if line.rowsAfter > 0 {
            text += line.rowsBefore > 0 ? ", " : "; "
            text += "\(ImportText.plural(line.rowsAfter, "row")) after it \(line.rowsAfter == 1 ? "is" : "are") added to it"
        }
        return text + "."
    }

    /// IMP-11: the app's balance after the import next to the file's own — information only.
    private var balanceCheckSection: some View {
        Section {
            ForEach(Array(plan.balanceChecks.enumerated()), id: \.element.id) { index, check in
                VStack(alignment: .leading, spacing: 4) {
                    Text(check.accountName).font(.body.weight(.semibold))
                    Text("After import: \(money(check.appBalance)) · the file's balance: \(money(check.fileBalance)) "
                         + "(end of \(day(check.date)))")
                        .monospacedDigit()
                    Text(Self.differenceWords(check.difference, money: money))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("importPreview.balanceCheck.\(index)")
            }
        } header: {
            Text("Balance check")
        } footer: {
            Text("Only a check: nothing is changed because of it. A difference often means rows from before this file, "
                 + "or a starting balance to fix in the account.")
        }
    }

    static func differenceWords(_ difference: Decimal, money: (Decimal) -> String) -> String {
        if difference == 0 { return "They match." }
        return difference > 0 ? "The app will show \(money(difference)) more than the file."
                              : "The app will show \(money(-difference)) less than the file."
    }

    // MARK: - Lists

    enum PreviewRoute: Hashable { case accounts, categories, alreadyThere, lookAlikes, unpaired, unreadable, excluded, names }

    /// MERCH1: "Clean up names" — on by default for bank and card downloads; the list shows each name
    /// as it will be imported, the file's text on tap.
    private var namesSection: some View {
        Section {
            Toggle("Clean up names", isOn: Binding(get: { plan.cleansNames },
                                                  set: { choices.cleanNames = $0; replan() }))
                .accessibilityIdentifier("importPreview.cleanNames")
            NavigationLink(value: PreviewRoute.names) {
                Text(plan.cleansNames ? "\(ImportText.plural(plan.cleanedNames.count, "name")) cleaned up"
                     : "\(ImportText.plural(plan.cleanedNames.count, "name")) as the file writes them")
            }
            .accessibilityIdentifier("importPreview.names")
        } header: {
            Text("Names")
        } footer: {
            Text(plan.cleansNames
                 ? "Bank text like “AMZN Mktp US*2K3AB1” is imported as “Amazon”. Rows already in the app are still found."
                 : "Names are imported exactly as the file writes them.")
        }
    }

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
                                 canCreate: session.formats.allSatisfy(\.offersCreate),
                                 createsByDefault: session.formats.allSatisfy(\.isMigrationSource), onChange: replan)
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
                            if group.aboutALoanOrProperty {
                                // ACC-38 (N8, D-2): left out by default; the user may choose otherwise.
                                Text(ImportPlan.UnpairedGroup.loanPaymentLine)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("importUnpaired.loanLine.\(index)")
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                } footer: {
                    Text("Left out, nothing counts twice. Choose the account on the other side to add them as transfers; "
                         + "you can also import the file again later — rows already added won't be added twice.")
                }
            }
            .navigationTitle("No other side")
        case .excluded:
            List {
                Section {
                    ForEach(Array((plan.excluded + plan.excludedAdded).sorted { $0.ref < $1.ref }.enumerated()), id: \.element.ref) { index, row in
                        VStack(alignment: .leading, spacing: 4) {
                            skippedRow(row)
                            Toggle("Add anyway", isOn: Binding(
                                get: { choices.addAnyway.contains(row.ref) },
                                set: { if $0 { choices.addAnyway.insert(row.ref) } else { choices.addAnyway.remove(row.ref) }; replan() }))
                                .accessibilityIdentifier("importExcluded.add.\(index)")
                        }
                        .accessibilityElement(children: .contain)
                    }
                } footer: {
                    Text("You had excluded these in \(excludedSourceName), so they're left out. Choose Add anyway to add one "
                         + "(it's marked for review).")
                }
            }
            .navigationTitle("Excluded")
        case .names:
            ImportNamesView(names: plan.cleanedNames, cleans: plan.cleansNames)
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
            Text("Starting balance \(Money.format(line.account.openingBalance, currencyCode: currencyCode)) (from the "
                 + "\(fromFile.fromBalanceColumn ? "file's balance column" : "balances file"): "
                 + "\(Money.format(fromFile.balance, currencyCode: currencyCode)) on "
                 + "\(fromFile.date.formatted(.dateTime.month(.abbreviated).day().year())))")
                .font(.footnote)
                .accessibilityIdentifier("importAccounts.balanceNote.\(index)")
        } else if details.type != .investment {
            // A card or a loan asks what is owed (stored −owe exactly, ImportPlan; A3 Guardrails review:
            // a new loan said "Balance today" while the plan stored −typed).
            let owes = BalanceUpdate.asksWhatYouOwe(details.type)
            let label = owes ? "What you owe today" : "Balance today"
            // The label stays visible after typing (and is what VoiceOver reads), the field says "Optional".
            LabeledContent(label) {
                HStack(spacing: 8) {
                    if BalanceUpdate.allowsNegative(details.type) {
                        // The decimal pad has no minus key: a card's or loan's credit, or an overdraft
                        // (same control as Update Balances; the plan still stores −owe exactly).
                        Button {
                            let shown = balanceText(fa, details).trimmingCharacters(in: .whitespaces)
                            setBalanceText(shown.hasPrefix("-") ? String(shown.dropFirst()) : "-" + shown, fa, details)
                        } label: {
                            Image(systemName: "plusminus")
                                .frame(minWidth: 32, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Toggle negative")
                        .accessibilityHint(owes ? "A negative amount owed is a credit" : "A negative balance is an overdraft")
                        .accessibilityIdentifier("importAccounts.sign.\(index)")
                    }
                    TextField("Optional", text: Binding(get: { balanceText(fa, details) },
                                                        set: { setBalanceText($0, fa, details) }))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("importAccounts.balance.\(index)")
                }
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

    private func balanceText(_ fa: ImportFileAccount, _ details: ImportNewAccount) -> String {
        balanceTexts[fa.id] ?? details.balanceToday.map { Money.editingText(for: $0) } ?? ""
    }

    /// "Balance today" / "What you owe today" as typed; a lone "-" (± on an empty field) is no amount yet.
    private func setBalanceText(_ text: String, _ fa: ImportFileAccount, _ details: ImportNewAccount) {
        balanceTexts[fa.id] = text
        var d = choices.newAccounts[fa.id] ?? details
        d.balanceToday = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Money.parse(text)
        choices.newAccounts[fa.id] = d
        onChange()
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
    /// An app's export: unmatched categories are created unless changed. A mapped layout: only on choice.
    var createsByDefault = true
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
            // A mapped file never creates by default (its categories may be a bank's): one action does it on request.
            let creatable = plan.fileCategories.filter { target($0) == .none && $0.note == nil }
            if canCreate && !createsByDefault && !creatable.isEmpty {
                Section {
                    Button("Create all \(creatable.count) as new categories") {
                        for fc in creatable { choices.categoryTargets[fc.id] = .create }
                        onChange()
                    }
                    .accessibilityIdentifier("importCategories.createAll")
                } footer: {
                    Text("Only the ones not matched to yours. You can still change each one below.")
                }
            }
            Section {
                ForEach(Array(plan.fileCategories.enumerated()), id: \.element.id) { index, fc in
                    row(fc, index: index)
                }
            } footer: {
                Text("Matched by name to your categories; obvious pairs are suggested and their rows go to the review queue. "
                     + (canCreate && createsByDefault ? "The rest are created, as in the app you used before."
                        : canCreate ? "The rest stay uncategorised unless you choose Create." : "The rest stay uncategorised."))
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

/// MERCH1: the names "Clean up names" changes, as they will be imported; tap one for the file's text.
struct ImportNamesView: View {
    let names: [ImportPlan.CleanedName]
    let cleans: Bool
    @State private var shown: Set<String> = []

    var body: some View {
        List {
            Section {
                ForEach(Array(names.enumerated()), id: \.element.id) { index, name in
                    Button {
                        if shown.contains(name.id) { shown.remove(name.id) } else { shown.insert(name.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(cleans ? name.cleaned : name.original)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(ImportText.plural(name.rowCount, "row"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            if shown.contains(name.id) {
                                Text(cleans ? "From your file: \(name.original)" : "Cleaned up: \(name.cleaned)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("importNames.original.\(index)")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("importNames.row.\(index)")
                }
            } footer: {
                Text(cleans ? "Tap a name to see the file's text. Turn Clean up names off to import the file's text."
                     : "Tap a name to see how it would be cleaned up.")
            }
        }
        .navigationTitle("Names")
    }
}
