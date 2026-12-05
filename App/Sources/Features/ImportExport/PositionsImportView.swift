import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import FinanceCore

// Positions import (docs/requirements/PORTFOLIO.md §14.7): reached through "Import a file…"
// (`ImportFlow.swift`, IMP-37) from Import / Export and from the Update Values sheet's first row.
// The file says which brokerage it is from (else "Which brokerage?") → preview (writes nothing) →
// Import applies the plan in one save (`PositionsImportService`) and the screen the flow started
// from shows the result line. Parsing and planning are FinanceCore.

/// A file read and ready to preview.
struct PendingPositionsImport: Identifiable {
    let id = UUID()
    let read: PositionsImportService.ReadResult
    /// Pre-selection (`PositionsImportPlan.suggestedTargets`), made when the file was read.
    let initialTargets: [String: PositionsImportTarget]
}

enum PositionsImportFlow {
    static let contentTypes: [UTType] = [.commaSeparatedText, .plainText]
    /// The household's brokers first (user, 2026-10-15), then the other built layouts, then Other
    /// for any other broker or plan.
    static let presets: [PositionsPreset] = [.fidelity, .wellsFargo, .chase, .schwab, .vanguard, .generic]
    static var calendar: Calendar { DashboardSnapshot.calendar }

    static let dialogTitle = "Which positions file?"
    static let dialogMessage = "Download the positions (holdings) file from your brokerage's website, then choose it. It is read once and not kept."

    /// Reads `url` and builds the preview's starting point. Reads the store, writes nothing.
    static func prepare(url: URL, preset: PositionsPreset, context: ModelContext) throws -> PendingPositionsImport {
        let read = try PositionsImportService.read(url: url, preset: preset, calendar: calendar)
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>()).toDomain()
        return PendingPositionsImport(read: read,
                                      initialTargets: PositionsImportPlan.suggestedTargets(for: read.file, accounts: accounts))
    }

    /// The same from bytes the import flow already read ("Import a file…", IMP-37). Writes nothing.
    static func prepare(data: Data, fileName: String, preset: PositionsPreset, context: ModelContext) throws -> PendingPositionsImport {
        let read = PositionsImportService.readContents(data: data, fileName: fileName, preset: preset, calendar: calendar)
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>()).toDomain()
        return PendingPositionsImport(read: read,
                                      initialTargets: PositionsImportPlan.suggestedTargets(for: read.file, accounts: accounts))
    }
}

/// Import preview (§14.7.2). Writes nothing until Import; Cancel, a swipe and a restore/erase
/// (`.financeDataReplaced`: the plan referred to the old records) close it without writing.
@MainActor
struct PositionsImportPreviewView: View {
    let pending: PendingPositionsImport
    let onImported: (String) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query private var valuations: [ValuationRecord]
    @Query private var holdings: [HoldingRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    @State private var day: Date
    @State private var targets: [String: PositionsImportTarget]
    @State private var showSkipped = false
    @State private var importError: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(pending: PendingPositionsImport, onImported: @escaping (String) -> Void) {
        self.pending = pending
        self.onImported = onImported
        let today = Date()
        // ≤ today: a file dated in the future starts at today (the date line says so).
        _day = State(initialValue: min(pending.read.suggestedDay ?? today, today))
        _targets = State(initialValue: pending.initialTargets)
    }

    private var file: PositionsFile { pending.read.file }
    private var calendar: Calendar { PositionsImportFlow.calendar }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ value: Decimal) -> String { Money.format(value, currencyCode: currencyCode) }

    var body: some View {
        let domainAccounts = accounts.filter { !$0.isGone }.toDomain()
        let plan = PositionsImportPlan.make(file: file, targets: targets, day: day, accounts: domainAccounts,
                                            valuations: valuations.filter { !$0.isGone }.toDomain(),
                                            holdings: holdings.filter { !$0.isGone }.toDomain(),
                                            calendar: calendar, now: Date())
        NavigationStack {
            Form {
                if file.accounts.isEmpty {
                    emptyState
                } else {
                    dateSection
                    if !plan.blockingIssues.isEmpty || importError != nil {
                        Section {
                            ForEach(plan.blockingIssues, id: \.self) { issue in
                                Text(issue).foregroundStyle(Theme.negative)
                            }
                            if let importError {
                                Text(importError)
                                    .foregroundStyle(Theme.negative)
                                    .accessibilityIdentifier("positions.error")
                            }
                        }
                    }
                    ForEach(Array(file.accounts.enumerated()), id: \.element.id) { index, fileAccount in
                        accountSection(fileAccount, index: index, entry: plan.entries.first { $0.fileAccountKey == fileAccount.id },
                                       accounts: domainAccounts)
                    }
                    if plan.blockingIssues.isEmpty && !plan.entries.contains(where: { $0.accountId != nil }) {
                        // Import is off until something has a target: say why, instead of a silent grey button.
                        Section {
                        } footer: {
                            Text("Choose where each account goes to import.")
                                .accessibilityIdentifier("positions.chooseHint")
                        }
                    }
                    if file.preset.usesGenericRules && !file.columnMapping.isEmpty {
                        mappingSection
                    }
                    skippedAndWarnings
                }
                if !file.footnotes.isEmpty {
                    // I4 part 2a (OFX): investment transactions not imported, no cost basis, a mixed file's bank part.
                    Section {
                        ForEach(file.footnotes, id: \.self) { note in
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("positions.footnotes")
                }
            }
            .navigationTitle("Import Positions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("positions.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { runImport(plan) }
                        .disabled(!plan.canImport)
                        .accessibilityIdentifier("positions.import")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in dismiss() }
    }

    // MARK: - Sections

    private var emptyState: some View {
        Section {
            Text(file.failure ?? "No positions found in this file.")
                .accessibilityIdentifier("positions.failure")
            ForEach(Array(file.skipped.prefix(3).enumerated()), id: \.offset) { _, row in
                Text("Line \(row.row): \(row.reason)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(pending.read.fileName).textCase(nil)
        } footer: {
            Text("Nothing was imported.")
        }
    }

    private var dateSection: some View {
        Section {
            AsOfDatePicker(day: $day)
                .accessibilityIdentifier("positions.date")
        } header: {
            Text("\(file.preset.displayName) · \(pending.read.fileName)").textCase(nil)
        } footer: {
            Text(dateSourceText)
                .accessibilityIdentifier("positions.dateSource")
        }
    }

    private var dateSourceText: String {
        if let suggested = pending.read.suggestedDay, calendar.startOfDay(for: suggested) > calendar.startOfDay(for: Date()) {
            return "The file's date (\(ValueDates.short(suggested))) is after today; today is used. Check the date."
        }
        switch pending.read.daySource {
        case .content: return "From the file."
        case .fileName: return "From the file name. Check it: a renamed file can carry a wrong date."
        case .none: return "The file has no date. Choose the day these positions are from."
        }
    }

    @ViewBuilder
    private func accountSection(_ fileAccount: PositionsFileAccount, index: Int, entry: PositionsImportPlan.Entry?,
                                accounts: [Account]) -> some View {
        let count = fileAccount.rows.count
        Section {
            targetPicker(fileAccount, index: index, accounts: accounts)
            Text(countLine(fileAccount, count: count))
                .monospacedDigit()
                .accessibilityIdentifier("positions.count.\(index)")
            if let entry {
                // Amounts in the app's currency, days as everywhere else (FinanceCore gives the values).
                ForEach(entry.factItems.map { $0.text(money: money, day: { ValueDates.short($0) }) }, id: \.self) { fact in
                    Text(fact)
                        .font(.footnote)
                        .accessibilityIdentifier("positions.fact.\(index)")
                }
                if let refusal = entry.refusal {
                    Text(refusal)
                        .font(.footnote)
                        .foregroundStyle(Theme.negative)
                        .accessibilityIdentifier("positions.refusal.\(index)")
                } else if entry.accountId == nil, let blocked = fileAccount.blockedReason {
                    Text(blocked).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(accountTitle(fileAccount)).textCase(nil)
        }
    }

    /// "Import into ▾". At accessibility sizes the label sits above the menu (side by side the
    /// account name hyphenated: "Broker-age · Me"), like `AsOfDatePicker`.
    @ViewBuilder
    private func targetPicker(_ fileAccount: PositionsFileAccount, index: Int, accounts: [Account]) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import into")
                targetMenu(fileAccount, index: index, accounts: accounts)
                    .labelsHidden()
            }
        } else {
            targetMenu(fileAccount, index: index, accounts: accounts)
        }
    }

    private func targetMenu(_ fileAccount: PositionsFileAccount, index: Int, accounts: [Account]) -> some View {
            Picker("Import into", selection: Binding(get: { targets[fileAccount.id] ?? .skip },
                                                     set: { targets[fileAccount.id] = $0 })) {
                Text("Skip").tag(PositionsImportTarget.skip)
                ForEach(accounts.filter { !$0.isArchived && $0.type == .investment }) { account in
                    Text(targetLabel(account)).tag(PositionsImportTarget.existing(accountId: account.id))
                }
                let newName = PositionsImportPlan.defaultAccountName(fileAccount, preset: file.preset)
                Text("New investment account “\(newName)” (\(PositionsImportPlan.guessedKind(forNewAccountNamed: newName).uiLabel))")
                    .tag(PositionsImportTarget.newAccount(name: newName))
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("positions.target.\(index)")
    }

    private var mappingSection: some View {
        Section {
            ForEach(file.columnMapping, id: \.self) { match in
                Text("\(match.field) ← \(match.header)")
                    .accessibilityIdentifier("positions.mapping")
            }
        } header: {
            Text("Columns used")
        } footer: {
            Text("If a column is matched wrongly (e.g. a Balance that is a number of coins), rename it in the file and import again.")
        }
    }

    @ViewBuilder
    private var skippedAndWarnings: some View {
        if !file.skipped.isEmpty || file.emptyRowCount > 0 {
            Section {
                if !file.skipped.isEmpty {
                    DisclosureGroup("Skipped lines (\(file.skipped.count))", isExpanded: $showSkipped) {
                        ForEach(Array(file.skipped.enumerated()), id: \.offset) { _, row in
                            Text("Line \(row.row): \(row.reason)").font(.footnote)
                        }
                    }
                    .accessibilityIdentifier("positions.skipped")
                }
                if file.emptyRowCount > 0 {
                    Text(file.emptyRowCount == 1 ? "1 empty position (zero shares and value) left out."
                         : "\(file.emptyRowCount) empty positions (zero shares and value) left out.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Skipped lines are not imported.")
            }
        }
        if !file.warningItems.isEmpty {
            Section {
                ForEach(file.warningItems.map { $0.text(money: money) }, id: \.self) { warning in
                    Text(warning).font(.footnote)
                }
            } header: {
                Text("Warnings (\(file.warningItems.count))")
            }
        }
    }

    // MARK: - Text

    /// "Fidelity …5678 · Individual" (only the last 4 characters of an account number are shown).
    private func accountTitle(_ fileAccount: PositionsFileAccount) -> String {
        let broker = file.preset == .generic || file.preset == .ofx ? "Account" : file.preset.displayName
        let name = fileAccount.fileAccountName
        // OFX (I4 part 2a): the reader names it "<FI ORG> …5678" already.
        if file.preset == .ofx, !name.isEmpty { return name }
        // A Generic file whose account column is a name ("401k Plan") has no number to mask.
        if !name.isEmpty && fileAccount.fileAccountId == name { return name }
        let id = [broker, fileAccount.maskedId].filter { !$0.isEmpty }.joined(separator: " ")
        // Vanguard files have no account name: the parser names it "Vanguard …5678" — shown once.
        return name.isEmpty || name == id ? id : "\(id) · \(name)"
    }

    /// "5 holdings · $77,327.22 (file total $77,327.22)".
    private func countLine(_ fileAccount: PositionsFileAccount, count: Int) -> String {
        var line = "\(count) holding\(count == 1 ? "" : "s") · \(money(fileAccount.total))"
        if let fileTotal = fileAccount.fileTotal { line += " (file total \(money(fileTotal)))" }
        return line
    }

    /// Every target says whose account it is (household-wide flow, PORT-P2-25).
    private func targetLabel(_ account: Account) -> String {
        "\(account.name) · \(Household.label(for: account.owner, partnerName: settingsRows.first?.partnerName))"
    }

    // MARK: - Import

    private func runImport(_ plan: PositionsImportPlan) {
        do {
            try PositionsImportService.apply(plan, context: modelContext, calendar: calendar)
            onImported(plan.resultLine(calendar: calendar, day: day))
            dismiss()
        } catch {
            importError = "Nothing was imported. \(error.localizedDescription)"
        }
    }
}
