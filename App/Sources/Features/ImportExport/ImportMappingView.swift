import SwiftUI
import SwiftData
import FinanceCore

// Import I2 "Any file" (docs/requirements/IMPORT.md §7.9): "Tell the app which column is which"
// (IMP-33) for transactions and for wide values sheets (IMP-46), the day-first question (IMP-13) and
// "Which account?" for a single-account file (IMP-9). These screens write nothing: Continue hands a
// layout (or the answers) back to `ImportFlowModel`, which reads the file with it and opens the usual
// preview. The layout and the answers are remembered only after the import saved (ImportService).

/// A file waiting for its column mapping.
struct ImportMappingRequest: Identifiable {
    let id = UUID()
    let file: ImportService.PickedFile
    let table: ImportTable
    /// The starting point: the app's suggestion (guesses marked) or the layout being changed.
    let layout: ImportLayout
    /// Re-mapping file `fileIndex` of an open several-files session ("Change" in the preview).
    var fileIndex: Int?
    var session: ImportService.Session?
}

@MainActor
struct ImportMappingView: View {
    let request: ImportMappingRequest
    let onTransactions: (ImportLayout) -> Void
    let onValues: (ImportLayout) -> Void
    let onPaste: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var settingsRows: [AppSettingsRecord]
    @State private var layout: ImportLayout
    /// Two-column amounts (Money out + Money in) instead of one signed amount column.
    @State private var twoColumns: Bool
    /// The answer to "Is 1.234 … or …?" (an ambiguous `;` file); a layout being changed already has one.
    @State private var markChoice: ImportDecimalMark?

    init(request: ImportMappingRequest, onTransactions: @escaping (ImportLayout) -> Void,
         onValues: @escaping (ImportLayout) -> Void, onPaste: @escaping (String) -> Void) {
        self.request = request
        self.onTransactions = onTransactions
        self.onValues = onValues
        self.onPaste = onPaste
        _layout = State(initialValue: request.layout)
        _twoColumns = State(initialValue: request.layout.column(.amount) == nil
                            && (request.layout.column(.moneyOut) != nil || request.layout.column(.moneyIn) != nil))
        _markChoice = State(initialValue: request.layout.savedAt > 0 || request.fileIndex != nil ? request.layout.decimalMark : nil)
    }

    private var needsMonthDay: Bool { ImportLayout.needsMonthDay(table, layout: layout) }

    /// The `;` file's numbers all read two ways: "Is 1.234 … or …?" (nil = no question).
    private var markQuestion: String? {
        if case let .ask(example) = ImportLayout.markDecision(table, layout: effective) { return example }
        return nil
    }

    /// The dates can be shown: their order (and for months, the day) is known.
    private var datesKnown: Bool {
        (!needsOrder || layout.dateOrder != nil) && (!needsMonthDay || layout.monthDay != nil)
    }

    private var table: ImportTable { request.table }
    private var header: [String] { table.rows.first?.fields ?? [] }
    private var width: Int { max(header.count, table.rows.prefix(50).map(\.fields.count).max() ?? 0) }
    private var calendar: Calendar { ImportService.calendar }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private var isValues: Bool { layout.kind != .transactions }
    private var dateDecision: ImportDateOrderDecision { ImportLayout.dateDecision(table, layout: layout) }

    private func columnName(_ i: Int) -> String {
        let name = header.indices.contains(i) ? header[i].trimmingCharacters(in: .whitespaces) : ""
        return name.isEmpty ? "Column \(i + 1)" : "\(name) (column \(i + 1))"
    }

    private var needsOrder: Bool {
        if case .notNeeded = dateDecision { return false }
        return true
    }

    /// The layout as Continue hands it on: one amount column or the two, never both.
    private var effective: ImportLayout {
        var l = layout
        if twoColumns { l.columns[ImportField.amount.rawValue] = nil; l.purchases = nil } else {
            l.columns[ImportField.moneyOut.rawValue] = nil
            l.columns[ImportField.moneyIn.rawValue] = nil
        }
        return l
    }

    private var canContinue: Bool {
        guard effective.isComplete else { return false }
        if needsOrder && layout.dateOrder == nil { return false }
        if needsMonthDay && layout.monthDay == nil { return false }
        if markQuestion != nil && markChoice == nil { return false }
        if isValues { return !WideSheet.series(table, layout: layout).isEmpty }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                kindSection
                firstRowsSection
                if isValues {
                    valuesColumnsSection
                    if needsOrder { dateOrderSection }
                    if needsMonthDay { monthDaySection }
                    if markQuestion != nil { markSection }
                    seriesSection
                    valuesSampleSection
                } else {
                    columnsSection
                    if markQuestion != nil { markSection }
                    if !twoColumns && layout.column(.amount) != nil { signSection }
                    if needsOrder { dateOrderSection }
                    if needsMonthDay { monthDaySection }
                    sampleSection
                }
                Section {
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.joined(separator: "\n")
                        Task { @MainActor in
                            dismiss()
                            onPaste(text)
                        }
                    }
                    .accessibilityIdentifier("importMapping.paste")
                } footer: {
                    Text("Copied cells from Numbers, Excel or Google Sheets? Paste them instead of this file.")
                }
            }
            .navigationTitle("Which column is which?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("importMapping.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { finish() }
                        .disabled(!canContinue)
                        .accessibilityIdentifier("importMapping.continue")
                }
            }
        }
    }

    private func finish() {
        var l = effective
        if !needsOrder { l.dateOrder = nil }
        if !needsMonthDay { l.monthDay = nil }
        if markQuestion != nil, let markChoice { l.decimalMark = markChoice }
        l.guessed = l.guessed.filter { $0 != "kind" && (l.columns[$0] != nil) }
        dismiss()
        if l.kind == .transactions { onTransactions(l) } else { onValues(l) }
    }

    // MARK: - What the file is (IMP-46)

    private var kindSection: some View {
        Section {
            Picker("This file has", selection: Binding(get: { layout.kind }, set: { setKind($0) })) {
                Text("Transactions").tag(ImportLayoutKind.transactions)
                Text("Account values: each column is an account").tag(ImportLayoutKind.valuesByAccount)
                Text("Account values: each column is a date").tag(ImportLayoutKind.valuesByDate)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .accessibilityIdentifier("importMapping.kind")
            if layout.guessed.contains("kind") {
                guessNote("From the file's shape — check it", id: "importMapping.kindGuess")
            }
        } header: {
            Text("What's in \(request.file.fileName)?")
        } footer: {
            Text(isValues ? "Each filled cell becomes one account value; empty cells are skipped. You'll see every value before anything is added."
                          : "You'll see exactly what will be added before anything changes.")
        }
    }

    private func setKind(_ kind: ImportLayoutKind) {
        guard kind != layout.kind else {
            layout.guessed.removeAll { $0 == "kind" }
            return
        }
        var l: ImportLayout
        switch kind {
        case .transactions:
            l = ImportLayout.suggest(for: table, calendar: calendar, now: Date())
        case .valuesByAccount, .valuesByDate:
            let shape = WideSheet.detect(table, calendar: calendar, now: Date())
            l = ImportLayout(signature: ImportLayout.signature(of: table, kind: kind, calendar: calendar, now: Date()), kind: kind,
                             labelColumn: shape?.kind == kind ? shape?.labelColumn : 0)
            l.skipped = WideSheet.defaultSkipped(table, layout: l)
            l.dateOrder = ImportLayout.decidedOrder(table, layout: l)
            l.decimalMark = ImportLayout.decidedMark(table, layout: l)
        }
        l.guessed.removeAll { $0 == "kind" }
        layout = l
        twoColumns = l.column(.amount) == nil && (l.column(.moneyOut) != nil || l.column(.moneyIn) != nil)
    }

    // MARK: - The first rows, as a table

    private var firstRowsSection: some View {
        let rows = Array(table.rows.prefix(6))
        return Section {
            if typeSize.isAccessibilitySize {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    Text("\(index == 0 ? "Header" : "Row \(row.line)"): \(row.fields.joined(separator: " · "))")
                        .font(index == 0 ? .footnote.weight(.semibold) : .footnote)
                }
            } else {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            GridRow {
                                ForEach(0..<width, id: \.self) { i in
                                    Text(row.fields.indices.contains(i) ? row.fields[i] : "")
                                        .font(index == 0 ? .caption.weight(.semibold) : .caption)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("First rows")
        }
        .accessibilityIdentifier("importMapping.firstRows")
    }

    // MARK: - Transactions columns (IMP-33)

    private func columnBinding(_ field: ImportField) -> Binding<Int?> {
        Binding(get: { layout.column(field) }, set: { value in
            layout.columns[field.rawValue] = value
            // The user picked it: no longer the app's guess.
            layout.guessed.removeAll { $0 == field.rawValue }
            if field == .date || field == .amount || field == .moneyOut || field == .moneyIn || field == .balance {
                layout.decimalMark = ImportLayout.decidedMark(table, layout: layout)
            }
            if field == .date { layout.dateOrder = ImportLayout.decidedOrder(table, layout: layout) }
        })
    }

    @ViewBuilder
    private func columnMenu(_ field: ImportField, required: Bool, index: Int) -> some View {
        let current = layout.column(field)
        let label = current.map(columnName) ?? (required ? "Choose a column" : "Not in this file")
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label + (required ? "" : " (optional)")).font(.footnote).foregroundStyle(.secondary)
            // A menu on its own full-width line whose label wraps (a Picker row truncates at AX sizes).
            Menu {
                Picker(field.label, selection: columnBinding(field)) {
                    Text(required ? "Choose a column" : "Not in this file").tag(Int?.none)
                    ForEach(0..<width, id: \.self) { i in Text(columnName(i)).tag(Int?.some(i)) }
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(label)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(field.label), \(label)")
            .accessibilityIdentifier("importMapping.field.\(field.rawValue)")
            if layout.guessed.contains(field.rawValue), current != nil {
                guessNote("Guessed from the column name — check it", id: "importMapping.guess.\(field.rawValue)")
            }
        }
    }

    private func guessNote(_ text: String, id: String) -> some View {
        Label(text, systemImage: "sparkles")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Guess: \(text)")
            .accessibilityIdentifier(id)
    }

    private var columnsSection: some View {
        Section {
            columnMenu(.date, required: true, index: 0)
            WrappingPicker(title: "Amounts", selection: $twoColumns,
                           valueLabel: twoColumns ? "Money out and money in" : "One amount column", id: "importMapping.amountMode") {
                Text("One amount column").tag(false)
                Text("Money out and money in").tag(true)
            }
            if twoColumns {
                columnMenu(.moneyOut, required: true, index: 1)
                columnMenu(.moneyIn, required: true, index: 2)
            } else {
                columnMenu(.amount, required: true, index: 1)
            }
            columnMenu(.description, required: true, index: 3)
            columnMenu(.category, required: false, index: 4)
            columnMenu(.account, required: false, index: 5)
            columnMenu(.notes, required: false, index: 6)
            columnMenu(.tags, required: false, index: 7)
            columnMenu(.balance, required: false, index: 8)
            columnMenu(.status, required: false, index: 9)
            if layout.hasGuesses {
                Button("The guessed columns are right") { layout.guessed = [] }
                    .accessibilityIdentifier("importMapping.confirmGuesses")
            }
        } header: {
            Text("Columns")
        } footer: {
            Text(layout.hasGuesses
                 ? "While a column is still a guess, every imported row goes to the review queue. Without an Account column, you choose the account next."
                 : "Without an Account column, you choose the account next.")
        }
    }

    // MARK: - Sign (one amount column)

    /// The file's own first purchase-like and income-like rows: "Row 3: STARBUCKS #12 · -4.50".
    private var signExamples: (negative: String?, positive: String?) {
        guard let a = layout.column(.amount) else { return (nil, nil) }
        let d = layout.column(.description)
        var negative: String?, positive: String?
        for row in table.rows.dropFirst().prefix(200) {
            guard row.fields.indices.contains(a) else { continue }
            let text = row.fields[a].trimmingCharacters(in: .whitespaces)
            guard let value = ImportNumbers.amount(text, mark: layout.decimalMark), value != 0 else { continue }
            let what = d.flatMap { row.fields.indices.contains($0) ? row.fields[$0] : nil } ?? ""
            let line = "Row \(row.line): \(what.split(whereSeparator: \.isWhitespace).joined(separator: " ")) · \(text)"
            if value < 0, negative == nil { negative = line }
            if value > 0, positive == nil { positive = line }
            if negative != nil && positive != nil { break }
        }
        return (negative, positive)
    }

    private var signSection: some View {
        let examples = signExamples
        return Section {
            WrappingPicker(title: "Purchases are", selection: Binding(get: { layout.purchases }, set: { layout.purchases = $0 }),
                           valueLabel: layout.purchases.map { $0 == .negative ? "Negative (−4.50)" : "Positive (4.50)" } ?? "Choose",
                           id: "importMapping.sign") {
                Text("Choose").tag(ImportPurchaseSign?.none)
                Text("Negative (−4.50)").tag(ImportPurchaseSign?.some(.negative))
                Text("Positive (4.50)").tag(ImportPurchaseSign?.some(.positive))
            }
            if let n = examples.negative {
                Text("In this file: \(n)").font(.footnote).accessibilityIdentifier("importMapping.signExample.negative")
            }
            if let p = examples.positive {
                Text("In this file: \(p)").font(.footnote).accessibilityIdentifier("importMapping.signExample.positive")
            }
        } header: {
            Text("Purchases")
        } footer: {
            Text("Banks disagree: some write a purchase as −4.50, others as 4.50. Look at the rows above and choose.")
        }
    }

    // MARK: - Day-first question (IMP-13)

    private var dateOrderSection: some View {
        let example: String = {
            if case let .ask(e) = dateDecision { return e }
            return ""
        }()
        let readings = example.isEmpty ? nil : ImportDates.readings(of: example, calendar: calendar, now: Date())
        return Section {
            if let readings {
                Text("Is \(example) \(readings.monthFirst) or \(readings.dayFirst)?")
                    .font(.body.weight(.semibold))
                    .accessibilityIdentifier("importMapping.dateQuestion")
            } else {
                Text(layout.dateOrder == .dayFirst ? "The dates in this file are day first (the file shows it)."
                                                   : "The dates in this file are month first (the file shows it).")
                    .font(.footnote)
                    .accessibilityIdentifier("importMapping.dateQuestion")
            }
            let month = readings.map { "Month first (\($0.monthFirst))" } ?? "Month first"
            let dayText = readings.map { "Day first (\($0.dayFirst))" } ?? "Day first"
            WrappingPicker(title: "Dates are", selection: Binding(get: { layout.dateOrder }, set: { layout.dateOrder = $0 }),
                           valueLabel: layout.dateOrder.map { $0 == .monthFirst ? month : dayText } ?? "Choose",
                           id: "importMapping.dateOrder") {
                Text("Choose").tag(ImportDateOrder?.none)
                Text(month).tag(ImportDateOrder?.some(.monthFirst))
                Text(dayText).tag(ImportDateOrder?.some(.dayFirst))
            }
        } header: {
            Text("Dates")
        }
    }

    // MARK: - Months only, an ambiguous decimal mark (I2 review)

    private var monthDaySection: some View {
        Section {
            Text("These are months. Use each month's last day or first day?")
                .font(.body.weight(.semibold))
                .accessibilityIdentifier("importMapping.monthQuestion")
            WrappingPicker(title: "Each month's", selection: Binding(get: { layout.monthDay }, set: { layout.monthDay = $0 }),
                           valueLabel: layout.monthDay.map { $0 == .lastDay ? "Last day" : "First day" } ?? "Choose",
                           id: "importMapping.monthDay") {
                Text("Choose").tag(ImportMonthDay?.none)
                Text("Last day").tag(ImportMonthDay?.some(.lastDay))
                Text("First day").tag(ImportMonthDay?.some(.firstDay))
            }
        } header: {
            Text("Dates")
        }
    }

    private static func spelled(_ text: String) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .spellOut
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")).flatMap { f.string(from: $0 as NSDecimalNumber) } ?? text
    }

    private var markSection: some View {
        let example = markQuestion ?? ""
        let digits = example.filter { $0.isNumber || $0 == "." || $0 == "," }
        let asGrouping = Self.spelled(digits.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ""))
        let asDecimal = Self.spelled(digits.replacingOccurrences(of: ",", with: "."))
        return Section {
            Text("Is \(example) \(asGrouping) or \(asDecimal)?")
                .font(.body.weight(.semibold))
                .accessibilityIdentifier("importMapping.markQuestion")
            WrappingPicker(title: "Numbers in this file", selection: Binding(get: { markChoice }, set: { markChoice = $0 }),
                           valueLabel: markChoice.map { $0 == .comma ? "\(example) is \(asGrouping)" : "\(example) is \(asDecimal)" } ?? "Choose",
                           id: "importMapping.mark") {
                Text("Choose").tag(ImportDecimalMark?.none)
                Text("\(example) is \(asGrouping)").tag(ImportDecimalMark?.some(.comma))
                Text("\(example) is \(asDecimal)").tag(ImportDecimalMark?.some(.point))
            }
        } header: {
            Text("Numbers")
        } footer: {
            Text("A semicolon-separated file often writes 1.234,56 for one thousand two hundred thirty-four and 56 cents.")
        }
    }

    // MARK: - Live sample

    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    private var sampleSection: some View {
        Section {
            if !twoColumns && layout.column(.amount) != nil && layout.purchases == nil {
                Text("Choose how purchases are written to see how the rows read.")
                    .font(.footnote)
            } else {
                let sample = sampleLines
                ForEach(Array(sample.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.footnote)
                }
                .accessibilityIdentifier("importMapping.sample")
                if sample.isEmpty {
                    Text("Choose the date, amount and description columns.").font(.footnote)
                }
            }
        } header: {
            Text("How the first rows read")
        }
    }

    private var sampleLines: [String] {
        var l = effective
        if l.dateOrder == nil { l.dateOrder = .monthFirst }
        if l.monthDay == nil { l.monthDay = .lastDay }
        if markQuestion != nil { l.decimalMark = markChoice ?? .point }
        guard l.isComplete else { return [] }
        let known = datesKnown
        let dateColumn = l.column(.date)
        let prefix = ImportTable(rows: Array(table.rows.prefix(6)), text: "", encoding: table.encoding, delimiter: table.delimiter)
        let parsed = ImportParser.parse(prefix, layout: l, singleAccountName: "", calendar: calendar, now: Date())
        var byLine: [Int: String] = [:]
        for r in parsed.rows {
            let signed = r.type == .expense ? -r.amount : r.amount
            // Until the date order (or the month's day) is chosen, the date as the file writes it.
            let raw = table.rows.first(where: { $0.line == r.line }).flatMap { row in
                dateColumn.flatMap { row.fields.indices.contains($0) ? row.fields[$0] : nil } } ?? ""
            let dateText = known ? r.date.formatted(.dateTime.month(.abbreviated).day().year()) : raw
            var text = "\(dateText) · "
                + "\(r.description.isEmpty ? "(no description)" : r.description) · \(money(signed)) → \(r.type == .expense ? "expense" : "income")"
            if r.pending { text += " (pending: left out)" }
            byLine[r.line] = text
        }
        for e in parsed.errors { byLine[e.line] = e.text }
        return byLine.keys.sorted().map { byLine[$0]! }
    }

    // MARK: - Values sheets (IMP-46)

    private var valuesColumnsSection: some View {
        Section {
            let label = layout.kind == .valuesByAccount ? "Dates are in" : "Account names are in"
            WrappingPicker(title: label, selection: Binding(get: { layout.labelColumn ?? 0 }, set: { value in
                layout.labelColumn = value
                layout.skipped = WideSheet.defaultSkipped(table, layout: layout)
                layout.dateOrder = ImportLayout.decidedOrder(table, layout: layout)
                layout.decimalMark = ImportLayout.decidedMark(table, layout: layout)
            }), valueLabel: columnName(layout.labelColumn ?? 0), id: "importMapping.labelColumn") {
                ForEach(0..<width, id: \.self) { i in Text(columnName(i)).tag(i) }
            }
        } header: {
            Text("Columns")
        }
    }

    private var seriesSection: some View {
        let series = WideSheet.series(table, layout: layout)
        let off = Set(layout.skipped.map { $0.lowercased() })
        return Section {
            ForEach(Array(series.enumerated()), id: \.offset) { index, s in
                Toggle(isOn: Binding(get: { !off.contains(s.name.lowercased()) }, set: { on in
                    if on { layout.skipped.removeAll { $0.lowercased() == s.name.lowercased() } } else { layout.skipped.append(s.name) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name.isEmpty ? "(no name)" : s.name)
                        Text(s.isTotal ? "\(ImportText.plural(s.valueCount, "value")) · looks like a total, off by default"
                                       : ImportText.plural(s.valueCount, "value"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(s.name.isEmpty)
                .accessibilityIdentifier("importMapping.series.\(index)")
            }
        } header: {
            Text("Accounts in this sheet")
        } footer: {
            Text("Switch off a row or column that isn't an account. Accounts you don't have yet become new investment accounts; you can still switch them off in the next step.")
        }
    }

    private var sampleValues: ValuesFile {
        var l = layout
        if l.dateOrder == nil { l.dateOrder = .monthFirst }
        if l.monthDay == nil { l.monthDay = .lastDay }
        if markQuestion != nil { l.decimalMark = markChoice ?? .point }
        return WideSheet.values(table, layout: l, calendar: calendar, now: Date())
    }

    private var valuesSampleSection: some View {
        Section {
            let file = sampleValues
            if !datesKnown {
                Text("Choose the date order to see the dates.").font(.footnote).accessibilityIdentifier("importMapping.valuesSample")
            } else if let failure = file.failure {
                Text(failure).font(.footnote).accessibilityIdentifier("importMapping.valuesSample")
            } else {
                Text("\(ImportText.plural(file.rows.count, "value")) found\(file.skipped.isEmpty ? "" : " · \(ImportText.plural(file.skipped.count, "cell")) can't be read")")
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("importMapping.valuesSample")
                ForEach(Array(file.rows.prefix(3).enumerated()), id: \.offset) { _, row in
                    Text("\(row.day.formatted(.dateTime.month(.abbreviated).day().year())) · \(row.accountName) · \(money(row.value))")
                        .font(.footnote)
                }
            }
        } header: {
            Text("How the sheet reads")
        }
    }
}

/// IMP-9 "Which account?": for each single-account source, one menu — the user's accounts (owner
/// shown in a household) or "New account…" (name and type prefilled from the file). Preselected only
/// by the remembered answer or a unique last-4 match, and it says which. Writes nothing.
@MainActor
struct ImportAccountQuestionView: View {
    let session: ImportService.Session
    let onAnswer: (ImportChoices) -> Void

    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @State private var targets: [String: ImportAccountTarget]
    @State private var names: [String: String]
    @State private var types: [String: AccountType]

    init(session: ImportService.Session, onAnswer: @escaping (ImportChoices) -> Void) {
        self.session = session
        self.onAnswer = onAnswer
        var t: [String: ImportAccountTarget] = [:], n: [String: String] = [:], ty: [String: AccountType] = [:]
        for q in session.accountQuestions {
            if let id = q.preselected { t[q.sourceKey] = .existing(id) }
            n[q.sourceKey] = q.defaultName
            ty[q.sourceKey] = q.defaultType
        }
        _targets = State(initialValue: t)
        _names = State(initialValue: n)
        _types = State(initialValue: ty)
    }

    private var household: Bool { session.existing.isHousehold }
    private var partnerName: String? { settingsRows.first?.partnerName }
    private var answered: Bool { session.accountQuestions.allSatisfy { targets[$0.sourceKey] != nil } }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(Array(session.accountQuestions.enumerated()), id: \.element.id) { index, q in
                    section(q, index: index)
                }
            }
            .keyboardHideBar()
            .navigationTitle("Which account?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("importAccount.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { finish() }
                        .disabled(!answered)
                        .accessibilityIdentifier("importAccount.continue")
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ q: ImportService.AccountQuestion, index: Int) -> some View {
        let current = targets[q.sourceKey]
        Section {
            WrappingPicker(title: "Goes into", selection: Binding(get: { current }, set: { targets[q.sourceKey] = $0 }),
                           valueLabel: targetLabel(current), id: "importAccount.target.\(index)") {
                Text("Choose an account").tag(ImportAccountTarget?.none)
                ForEach(accounts.filter { !$0.isArchived }) { a in
                    Text(household ? "\(a.name) · \(Household.label(for: a.owner, partnerName: partnerName))" : a.name)
                        .tag(ImportAccountTarget?.some(.existing(a.id)))
                }
                Text("New account…").tag(ImportAccountTarget?.some(.new))
            }
            if case let .existing(id)? = current, id == q.preselected, let reason = q.preselection {
                Text(reason == .remembered ? "Last time this file went into this account."
                                           : "Its name has …\(q.lastFour ?? "") like this file.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("importAccount.reason.\(index)")
            }
            if current == .new {
                TextField("Name", text: Binding(get: { names[q.sourceKey] ?? q.defaultName }, set: { names[q.sourceKey] = $0 }))
                    .accessibilityIdentifier("importAccount.name.\(index)")
                let type = types[q.sourceKey] ?? q.defaultType
                WrappingPicker(title: "Type", selection: Binding(get: { type }, set: { types[q.sourceKey] = $0 }),
                               valueLabel: type.uiLabel, id: "importAccount.type.\(index)") {
                    ForEach(AccountType.uiOrder.filter { $0 != .investment }, id: \.self) { Text($0.uiLabel).tag($0) }
                }
            }
        } header: {
            Text("\(q.fileNames.joined(separator: ", ")) · \(ImportText.plural(q.rowCount, "row"))")
        } footer: {
            Text("The file doesn't say which account it is. My Private Tally remembers your answer for the next file like it.")
        }
    }

    private func targetLabel(_ target: ImportAccountTarget?) -> String {
        switch target {
        case nil: return "Choose an account"
        case .new?: return "New account…"
        case .skip?: return "Skip"
        case let .existing(id)?:
            guard let a = accounts.first(where: { $0.id == id }) else { return "Choose an account" }
            return household ? "\(a.name) · \(Household.label(for: a.owner, partnerName: partnerName))" : a.name
        }
    }

    private func finish() {
        var choices = session.initialChoices
        for q in session.accountQuestions {
            guard let target = targets[q.sourceKey] else { return }
            choices.targets[q.fileAccountId] = target
            let name = (names[q.sourceKey] ?? q.defaultName).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            choices.newAccounts[q.fileAccountId] = ImportNewAccount(name: name.isEmpty ? q.defaultName : name,
                                                                    type: types[q.sourceKey] ?? q.defaultType)
        }
        dismiss()
        onAnswer(choices)
    }
}

/// A picker whose title sits on its own line and whose value wraps (a Form Picker row truncates both
/// at accessibility sizes — "Ne…unt…").
struct WrappingPicker<Value: Hashable, Content: View>: View {
    let title: String
    let selection: Binding<Value>
    let valueLabel: String
    let id: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Menu {
                Picker(title, selection: selection) { content() }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(valueLabel)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(title), \(valueLabel)")
            .accessibilityIdentifier(id)
        }
    }
}
