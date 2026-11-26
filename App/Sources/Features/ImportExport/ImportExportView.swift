import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import FinanceCore

// Shown inside a NavigationStack owned by RootView — do not add another NavigationStack here.
// All parsing/encoding is FinanceCore (Import*, TransactionCSV export, BackupCodec, PositionsCSV, ValuesCSV);
// backup build/restore lives in BackupService, every import write in ImportService / PositionsImportService /
// ValuesImportService ("Import a file…" routes by what the file is, IMP-1). This view only drives pickers,
// previews and confirmations.
struct ImportExportView: View {
    @Environment(\.modelContext) private var context

    // One exporter + one importer for the whole screen (multiple on one hierarchy are unreliable).
    @State private var exportPayload: ExportPayload?
    @State private var exportFilename = ""
    @State private var isExporting = false

    private enum ImportMode { case file, backup }
    @State private var importMode: ImportMode = .file
    @State private var isImporting = false

    @State private var pendingRestore: PendingRestore?

    // "Import a file…" (IMP-1): one flow for transactions, positions and values files.
    @StateObject private var importFlow = ImportFlowModel()
    @State private var importResult: ImportService.ApplyResult?
    @State private var undoRecord: ImportUndoRecord?
    @State private var undoResult: String?
    @State private var isConfirmingUndo = false
    @State private var positionsResult: String?
    @State private var valuesResult: String?

    @State private var alert: AlertMessage?
    @State private var isWorking = false

    var body: some View {
        Form {
            Section {
                Button {
                    importFlow.pick(present: {
                        importMode = .file
                        isImporting = true
                    }, context: context)
                } label: {
                    Label("Import a file…", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("importExport.importFile")
                if let importResult {
                    Text(importResult.resultLine)
                        .font(.footnote)
                        .accessibilityIdentifier("importExport.importResult")
                    if importResult.undoAvailable, undoRecord != nil {
                        Button("Undo") { isConfirmingUndo = true }
                            .accessibilityIdentifier("importExport.undo")
                    }
                    if let line = importResult.recurringLine {
                        NavigationLink(value: MoreRoute.recurring) {
                            Text(line).font(.footnote)
                        }
                        .accessibilityIdentifier("importExport.recurringHint")
                    }
                } else if let undoRecord {
                    Button(ImportService.undoLine(undoRecord)) { isConfirmingUndo = true }
                        .font(.footnote)
                        .accessibilityIdentifier("importExport.undoLast")
                }
                if let undoResult {
                    Text(undoResult)
                        .font(.footnote)
                        .accessibilityIdentifier("importExport.undoResult")
                }
                if let positionsResult {
                    Text(positionsResult)
                        .font(.footnote)
                        .accessibilityIdentifier("importExport.positionsResult")
                }
                if let valuesResult {
                    Text(valuesResult)
                        .font(.footnote)
                        .accessibilityIdentifier("importExport.valuesResult")
                }
            } header: {
                Text("Import")
            } footer: {
                Text("Bank, card and app exports (Monarch, Mint, …), brokerage positions files and spreadsheets saved as CSV. "
                     + "You can pick several files at once, or open a file in My Private Tally from Mail, Files or AirDrop. "
                     + "You'll see exactly what changes before anything is added.")
            }

            Section {
                Button {
                    exportCSV()
                } label: {
                    Label("Export transactions (CSV)", systemImage: "tablecells")
                }
            } header: {
                Text("Export")
            } footer: {
                Text("A spreadsheet of every transaction. Opens in Numbers, Excel or Google Sheets.")
            }

            Section {
                Button {
                    exportValues()
                } label: {
                    Label("Export values (CSV)", systemImage: "tablecells")
                }
                .accessibilityIdentifier("importExport.exportValues")
                Button {
                    exportHoldings()
                } label: {
                    Label("Export holdings (CSV)", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("importExport.exportHoldings")
            } header: {
                Text("Investments")
            } footer: {
                Text("Spreadsheets of every account value and holding. To bring in a positions file from your brokerage "
                     + "or a file of dated values, use Import a file… above.")
            }

            Section {
                Button {
                    exportBackup()
                } label: {
                    Label("Back up everything…", systemImage: "externaldrive.badge.checkmark")
                }
                Button {
                    importMode = .backup
                    isImporting = true
                } label: {
                    Label("Restore from backup…", systemImage: "clock.arrow.circlepath")
                }
            } header: {
                Text("Backup")
            } footer: {
                Text("A backup is a folder with all your data and receipt photos. Save it to Files or iCloud Drive. "
                     + "Restoring replaces everything currently in the app.")
            }
        }
        .navigationTitle("Import / Export")
        .disabled(isWorking)
        .overlay {
            if isWorking { ProgressView() }
        }
        .onAppear { undoRecord = ImportService.lastUndo() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in
            undoRecord = ImportService.lastUndo()
            if undoRecord == nil, importResult != nil { importResult = nil }
        }
        .fileExporter(
            isPresented: $isExporting,
            document: exportPayload,
            contentType: exportPayload?.contentType ?? .commaSeparatedText,
            defaultFilename: exportFilename
        ) { result in
            exportPayload = nil
            if case let .failure(error) = result, !Self.isUserCancel(error) {
                alert = AlertMessage(title: "Export failed", message: error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: importMode == .backup ? [.folder] : ImportFlowModel.contentTypes,
            // Several files at once make one import (IMP-45); a backup is one folder.
            allowsMultipleSelection: importMode == .file
        ) { result in
            switch result {
            case let .success(urls):
                switch importMode {
                case .file: importFlow.open(urls, context: context)
                case .backup: if let url = urls.first { prepareRestore(from: url) }
                }
            case let .failure(error):
                if !Self.isUserCancel(error) {
                    alert = AlertMessage(title: "Couldn't open file", message: ImportService.Failure.unreadableFile.localizedDescription)
                }
            }
        }
        .importFlowPresentations(importFlow, onTransactionsImported: { result in
            undoResult = nil
            importResult = result
            undoRecord = ImportService.lastUndo()
            announce(result.resultLine + (result.recurringLine.map { " " + $0 } ?? ""))
        }, onPositionsImported: { positionsResult = $0 }, onValuesImported: { valuesResult = $0 })
        .sheet(item: $pendingRestore) { pending in
            RestorePreviewView(pending: pending) {
                restore(pending)
            }
        }
        .confirmationDialog("Undo the last import?", isPresented: $isConfirmingUndo, titleVisibility: .visible,
                            presenting: undoRecord) { record in
            Button("Undo import", role: .destructive) { undoLastImport() }
                .accessibilityIdentifier("importExport.confirmUndo")
            Button("Cancel", role: .cancel) {}
        } message: { record in
            Text("Removes the \(ImportText.plural(record.insertedCount, "transaction")) it added from "
                 + "\(record.fileNames.joined(separator: ", ")), and the accounts and categories it created if nothing "
                 + "else uses them. Rows you changed or marked reviewed since are kept.")
        }
        .alert(item: $alert) { message in
            Alert(title: Text(message.title), message: Text(message.message), dismissButton: .default(Text("OK")))
        }
    }

    private func announce(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func undoLastImport() {
        do {
            let message = try ImportService.undo(context: context)
            importResult = nil
            undoResult = message
            announce(message)
        } catch {
            importResult = nil
            undoResult = error.localizedDescription
            announce(error.localizedDescription)
        }
        undoRecord = ImportService.lastUndo()
    }

    // MARK: - Export

    private func exportCSV() {
        do {
            let transactions = try context.fetch(
                FetchDescriptor<TransactionRecord>(sortBy: [SortDescriptor(\TransactionRecord.date)])
            )
            let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
            let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
            let csv = TransactionCSV.export(
                transactions: transactions.toDomain(),
                accounts: accounts.toDomain(),
                categories: categories.toDomain(),
                calendar: Self.calendar
            )
            exportPayload = .csv(CSVFileDocument(text: csv))
            exportFilename = "finance-transactions-\(BackupService.dayStamp()).csv"
            isExporting = true
        } catch {
            alert = AlertMessage(title: "Export failed", message: error.localizedDescription)
        }
    }

    private func exportBackup() {
        do {
            exportPayload = .backup(try BackupService.makeBackupContents(context: context))
            exportFilename = BackupService.backupFolderName()
            isExporting = true
        } catch {
            alert = AlertMessage(title: "Backup failed", message: error.localizedDescription)
        }
    }

    // MARK: - Values / holdings exports (P2b)

    private func exportValues() {
        do {
            exportPayload = .csv(CSVFileDocument(text: try ValuesImportService.valuesCSV(context: context, calendar: Self.calendar)))
            exportFilename = ValuesImportService.valuesFileName()
            isExporting = true
        } catch {
            alert = AlertMessage(title: "Export failed", message: error.localizedDescription)
        }
    }

    private func exportHoldings() {
        do {
            exportPayload = .csv(CSVFileDocument(text: try ValuesImportService.holdingsCSV(context: context, calendar: Self.calendar)))
            exportFilename = ValuesImportService.holdingsFileName()
            isExporting = true
        } catch {
            alert = AlertMessage(title: "Export failed", message: error.localizedDescription)
        }
    }

    // MARK: - Restore

    private func prepareRestore(from url: URL) {
        isWorking = true
        defer { isWorking = false }
        do {
            let package = try BackupService.readBackup(at: url)
            pendingRestore = PendingRestore(folderName: url.lastPathComponent, package: package)
        } catch {
            alert = AlertMessage(title: "Can't restore this backup", message: error.localizedDescription)
        }
    }

    private func restore(_ pending: PendingRestore) {
        isWorking = true
        defer { isWorking = false }
        do {
            try BackupService.restore(pending.package, context: context)
            pendingRestore = nil
            alert = AlertMessage(title: "Restore complete",
                                 message: "Your data was replaced with the backup from \(pending.folderName).")
        } catch let error as BackupService.RestoreError {
            // RestoreError's text states exactly what state the data is in (kept vs. partly restored).
            pendingRestore = nil
            alert = AlertMessage(title: error.isPartial ? "Restore incomplete" : "Restore failed",
                                 message: error.localizedDescription)
        } catch {
            pendingRestore = nil
            alert = AlertMessage(title: "Restore failed", message: error.localizedDescription)
        }
    }

    // MARK: - Helpers

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar
    }

    static func isUserCancel(_ error: Error) -> Bool {
        (error as? CocoaError)?.code == .userCancelled
    }
}

// MARK: - Supporting types

struct AlertMessage: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct PendingRestore: Identifiable {
    let id = UUID()
    let folderName: String
    let package: BackupService.BackupPackage
}

// MARK: - Restore preview

struct RestorePreviewView: View {
    let pending: PendingRestore
    let onRestore: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirming = false

    private var document: BackupDocument { pending.package.document }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Backup", value: pending.folderName)
                    LabeledContent("Created", value: document.exportedAt.formatted(date: .abbreviated, time: .shortened))
                }
                Section("Contains") {
                    LabeledContent("Transactions", value: "\(document.transactions.count)")
                    LabeledContent("Accounts", value: "\(document.accounts.count)")
                    LabeledContent("Categories", value: "\(document.categories.count)")
                    LabeledContent("Recurring rules", value: "\(document.recurringRules.count)")
                    LabeledContent("Budgets", value: "\(document.budgets.count)")
                    if !document.valuations.isEmpty {
                        LabeledContent("Account values", value: "\(document.valuations.count)")
                    }
                    if !document.holdings.isEmpty {
                        LabeledContent("Holdings", value: "\(document.holdings.count)")
                    }
                    LabeledContent("Receipt photos", value: "\(pending.package.receipts.count)")
                }
                if !pending.package.missingReceipts.isEmpty {
                    Section {
                        Text("\(pending.package.missingReceipts.count) receipt photo(s) referenced by the backup are missing "
                             + "from its receipts folder. Those transactions will restore without a photo.")
                            .font(.footnote)
                    }
                }
                Section {
                    Button("Replace all data", role: .destructive) { isConfirming = true }
                } footer: {
                    Text("Everything currently in the app — transactions, accounts, categories, budgets, recurring "
                         + "rules, account values and holdings, receipts and settings — will be deleted and replaced by this backup. This can't be undone.")
                }
            }
            .navigationTitle("Restore backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .confirmationDialog("Replace all data with this backup?", isPresented: $isConfirming,
                                titleVisibility: .visible) {
                Button("Replace all data", role: .destructive) { onRestore() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your current data will be permanently deleted.")
            }
        }
    }
}

#Preview {
    NavigationStack { ImportExportView() }
        .modelContainer(PersistenceController.preview)
}
