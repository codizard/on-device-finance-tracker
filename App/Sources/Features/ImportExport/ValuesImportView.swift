import SwiftUI
import SwiftData
import FinanceCore

// Values CSV import (docs/requirements/PORTFOLIO.md §14.7.4): More → Import / Export → "Import values
// (CSV)…" → preset (This app / Monarch balances) → file → preview (writes nothing) → Import, one save
// (`ValuesImportService`). A value you have is never changed unless you switch that row to the file's.

struct PendingValuesImport: Identifiable {
    let id = UUID()
    let read: ValuesImportService.ReadResult
    /// I2 (IMP-46): the wide-sheet layout the values were read with — remembered after the import
    /// (IMP-34), shown in the preview with Change. nil for a long values file.
    var layout: ImportLayout? = nil
    /// The layout was remembered from an earlier import (not chosen just now).
    var layoutRemembered = false
    /// The bytes read (Change re-reads them with another layout).
    var file: ImportService.PickedFile? = nil
}

enum ValuesImportFlow {
    static let presets: [ValuesPreset] = [.native, .monarchBalances]
    static var calendar: Calendar { DashboardSnapshot.calendar }
    static let dialogTitle = "Which values file?"
    static let dialogMessage = "A file of dated account values: this app's values export, or Monarch's account balances "
        + "download (best known layout). Nothing is changed before you confirm."

    /// The rows whose FILE value the preview starts with: none — every value you have is kept until
    /// you switch its row (P2-GR-14; `ValuesImportServiceTests` fails if this changes).
    static func defaultUseFile() -> Set<Int> { [] }

    static func presetName(_ preset: ValuesPreset) -> String {
        preset == .monarchBalances ? "Monarch balances (best known layout)" : preset.displayName
    }

    /// "Values sheet (each column is an account)".
    static func layoutName(_ layout: ImportLayout) -> String {
        layout.kind == .valuesByDate ? "Values sheet (each column is a date)" : "Values sheet (each column is an account)"
    }

    /// "Your layout from Oct 16 · each column is an account · dates day first · 1 left out: Total".
    static func layoutDetail(_ layout: ImportLayout, remembered: Bool) -> String {
        var parts = [remembered ? "Your layout from \(layout.savedDate.formatted(.dateTime.month(.abbreviated).day()))" : "Your layout"]
        parts.append(layout.kind == .valuesByDate ? "each column is a date" : "each column is an account")
        if let order = layout.dateOrder { parts.append(order == .dayFirst ? "dates day first" : "dates month first") }
        if layout.decimalMark == .comma { parts.append("decimal comma") }
        if !layout.skipped.isEmpty { parts.append("left out: \(layout.skipped.joined(separator: ", "))") }
        return parts.joined(separator: " · ")
    }

    /// Reads the file (once, in place) for the preview. Writes nothing.
    static func prepare(url: URL, preset: ValuesPreset, context: ModelContext) throws -> PendingValuesImport {
        PendingValuesImport(read: try ValuesImportService.read(url: url, preset: preset, calendar: calendar))
    }

    /// The same from bytes the import flow already read ("Import a file…", IMP-37). Writes nothing.
    static func prepare(data: Data, fileName: String, preset: ValuesPreset) -> PendingValuesImport {
        PendingValuesImport(read: ValuesImportService.readContents(data: data, fileName: fileName, preset: preset, calendar: calendar))
    }
}

/// Import preview. Differing rows default to Keep yours; "Use the file's value for all K" and a
/// per-row switch are the only ways a value you have changes. Cancel, a swipe and a restore/erase
/// close it without writing.
@MainActor
struct ValuesImportPreviewView: View {
    let pending: PendingValuesImport
    let onImported: (String) -> Void
    /// I2: read the sheet's columns differently (the mapping screen, prefilled with this layout).
    var onChangeLayout: (() -> Void)? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [AccountRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var holdings: [HoldingRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    /// Lines whose file value the user chose (default: none — keep yours).
    @State private var useFile: Set<Int>
    /// New accounts the user switched off (by `NewAccount.id`).
    /// nil = the defaults: new accounts that look like bank or loan accounts start off (I2 review).
    @State private var chosenSkippedNew: Set<String>?
    @State private var showSkipped = false
    @State private var showAdditions = false
    @State private var importError: String?

    init(pending: PendingValuesImport, onImported: @escaping (String) -> Void, onChangeLayout: (() -> Void)? = nil) {
        self.pending = pending
        self.onImported = onImported
        self.onChangeLayout = onChangeLayout
        _useFile = State(initialValue: ValuesImportFlow.defaultUseFile())
    }

    private var file: ValuesFile { pending.read.file }
    private var calendar: Calendar { ValuesImportFlow.calendar }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    var body: some View {
        let domainAccounts = accounts.filter { !$0.isGone }.toDomain()
        let plan = ValuesImportPlan.make(file: file, accounts: domainAccounts,
                                         valuations: valuations.filter { !$0.isGone }.toDomain(),
                                         holdings: holdings.filter { !$0.isGone }.toDomain(), calendar: calendar)
        let skippedNew = chosenSkippedNew ?? plan.defaultSkippedNewAccounts
        // A sample value isn't "yours" (backlog 7): the wording says "sample data", and one the file has
        // too becomes yours on Import.
        let sampleIds = Set(valuations.filter { $0.isSample && !$0.isGone }.map(\.id))
        let changes = plan.changes(useFileFor: useFile, skippedNewAccounts: skippedNew, sampleIds: sampleIds,
                                   accounts: domainAccounts, calendar: calendar, now: Date())
        let groups = plan.additionGroups(skippedNewAccounts: skippedNew)
        let archived = Set(domainAccounts.filter(\.isArchived).map(\.id))
        NavigationStack {
            Form {
                Section {
                    if file.rows.isEmpty {
                        Text(file.failure ?? "No values found in this file.")
                            .accessibilityIdentifier("valuesImport.failure")
                        ForEach(Array(file.skipped.prefix(3).enumerated()), id: \.offset) { _, row in
                            Text("Line \(row.row): \(row.reason)").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(plan.summary(skippedNewAccounts: skippedNew, sampleIds: sampleIds))
                            .accessibilityIdentifier("valuesImport.summary")
                        if !plan.skipped.isEmpty {
                            Text("\(plan.skipped.count) line\(plan.skipped.count == 1 ? "" : "s") skipped")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("\(pending.layout.map(ValuesImportFlow.layoutName) ?? ValuesImportFlow.presetName(file.preset)) · "
                         + pending.read.fileName).textCase(nil)
                } footer: {
                    if file.rows.isEmpty { Text("Nothing was imported.") }
                }

                if let layout = pending.layout {
                    Section {
                        Text(ValuesImportFlow.layoutDetail(layout, remembered: pending.layoutRemembered))
                            .font(.footnote)
                            .accessibilityIdentifier("valuesImport.layout")
                        if let onChangeLayout {
                            Button("Read the sheet differently…") { onChangeLayout() }
                                .accessibilityIdentifier("valuesImport.changeLayout")
                        }
                    }
                }

                if let importError {
                    Section {
                        Text(importError).foregroundStyle(Theme.negative)
                            .accessibilityIdentifier("valuesImport.error")
                    }
                }

                if !groups.isEmpty { additionsSection(groups, archived: archived) }
                if !plan.newAccounts.isEmpty { newAccountsSection(plan, skippedNew: skippedNew) }
                if !plan.differences.isEmpty { differencesSection(plan, sampleIds: sampleIds) }
                if !plan.skipped.isEmpty { skippedSection(plan) }
                if !file.rows.isEmpty && changes.isEmpty,
                   let hint = plan.nothingToChangeHint(useFileFor: useFile, skippedNewAccounts: skippedNew, sampleIds: sampleIds) {
                    // Import is off: say why (by cause) instead of a silent grey button.
                    Section {
                    } footer: {
                        Text(hint)
                            .accessibilityIdentifier("valuesImport.nothingHint")
                    }
                }
            }
            .navigationTitle("Import Values")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("valuesImport.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { runImport(changes) }
                        .disabled(changes.isEmpty)
                        .accessibilityIdentifier("valuesImport.import")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in dismiss() }
    }

    /// "To add (N)", collapsed: one line per account (switched-off new accounts left out) —
    /// "Brokerage · 12 values, Oct 2025 – Sep 2026"; "(new)" for a new account, "(archived)" for an
    /// archived target.
    private func additionsSection(_ groups: [ValuesImportPlan.AdditionGroup], archived: Set<UUID>) -> some View {
        func month(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).year()) }
        let total = groups.reduce(0) { $0 + $1.count }
        return Section {
            DisclosureGroup("To add (\(total))", isExpanded: $showAdditions) {
                ForEach(groups) { g in
                    let range = month(g.firstDay) == month(g.lastDay) ? month(g.firstDay) : "\(month(g.firstDay)) – \(month(g.lastDay))"
                    let mark = g.isNew ? " (new)" : g.accountId.map { archived.contains($0) } == true ? " (archived)" : ""
                    Text("\(g.name)\(mark) · \(g.count) value\(g.count == 1 ? "" : "s"), \(range)")
                        .font(.footnote)
                }
            }
            .accessibilityIdentifier("valuesImport.additions")
        }
    }

    private func newAccountsSection(_ plan: ValuesImportPlan, skippedNew: Set<String>) -> some View {
        Section {
            ForEach(Array(plan.newAccounts.enumerated()), id: \.element.id) { index, account in
                Toggle(isOn: Binding(get: { !skippedNew.contains(account.id) },
                                     set: { on in
                                         var next = skippedNew
                                         if on { next.remove(account.id) } else { next.insert(account.id) }
                                         chosenSkippedNew = next
                                     })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.showsGuessedKind(included: !skippedNew.contains(account.id))
                             ? "“\(account.name)” (\(account.kind.uiLabel))" : "“\(account.name)”")
                        Text("\(account.valueCount) value\(account.valueCount == 1 ? "" : "s") · owner Me")
                            .font(.footnote).foregroundStyle(.secondary)
                        if account.looksLikeBankOrLoan {
                            Text("Looks like a bank or loan account: values here are for investments")
                                .font(.footnote).foregroundStyle(.secondary)
                                .accessibilityIdentifier("valuesImport.bankNote.\(index)")
                        }
                    }
                }
                .accessibilityIdentifier("valuesImport.newAccount.\(index)")
            }
        } header: {
            Text("New investment accounts")
        } footer: {
            Text("Switch one off to skip its values.")
        }
    }

    private func differencesSection(_ plan: ValuesImportPlan, sampleIds: Set<UUID>) -> some View {
        func isSample(_ v: Valuation) -> Bool { sampleIds.contains(v.id) }
        let all = Set(plan.differences.map(\.line))
        let count = plan.differences.count
        return Section {
            Button(useFile == all ? plan.keepAllTitle(sampleIds: sampleIds) : "Use the file's value for all \(count)") {
                useFile = useFile == all ? [] : all
            }
            .accessibilityIdentifier("valuesImport.useAll")
            ForEach(Array(plan.differences.enumerated()), id: \.element.id) { index, d in
                Toggle(isOn: Binding(get: { useFile.contains(d.line) },
                                     set: { if $0 { useFile.insert(d.line) } else { useFile.remove(d.line) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(d.accountName) · \(ValueDates.short(d.existing.date))")
                        // A sample value isn't "yours": say what it is.
                        Text("\(isSample(d.existing) ? "Sample" : "Yours"): \(money(d.existing.value)) · File: \(money(d.fileValue))")
                            .font(.footnote).monospacedDigit()
                        Text(useFile.contains(d.line) ? "Uses the file's value" : isSample(d.existing) ? "Keeps the sample value" : "Keeps yours")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("valuesImport.difference.\(index)")
            }
        } header: {
            Text(plan.differencesHeader(sampleIds: sampleIds))
        } footer: {
            Text(plan.differencesFooter(sampleIds: sampleIds))
        }
    }

    private func skippedSection(_ plan: ValuesImportPlan) -> some View {
        Section {
            DisclosureGroup("Skipped lines (\(plan.skipped.count))", isExpanded: $showSkipped) {
                ForEach(Array(plan.skipped.enumerated()), id: \.offset) { _, row in
                    Text("Line \(row.row): \(row.reason)").font(.footnote)
                }
            }
            .accessibilityIdentifier("valuesImport.skipped")
        } footer: {
            Text("Skipped lines are not imported.")
        }
    }

    private func runImport(_ changes: ValuesImportPlan.Changes) {
        do {
            let summary = try ValuesImportService.apply(changes, context: modelContext, calendar: calendar)
            // IMP-34: a sheet layout is remembered only after its values were saved.
            if let layout = pending.layout { ImportService.rememberLayouts([layout], at: Date()) }
            onImported(summary.resultLine)
            dismiss()
        } catch {
            importError = "Nothing was imported. \(error.localizedDescription)"
        }
    }
}
