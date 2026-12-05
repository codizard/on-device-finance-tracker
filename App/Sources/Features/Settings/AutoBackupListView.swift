import SwiftUI
import SwiftData
import FinanceCore

/// Settings → Automatic Backup → "Show backups (N)" (AUTO_BACKUP.md §5.6, AB-25, AB-26): the chosen
/// folder's backups, newest first, each with what it is ("Automatic", "Before restore", "Kept until
/// Jan 2 (before a big change)", "Saved by you", "From another iPhone or an earlier setup",
/// "Incomplete"), its counts, size and upload state. Tap → the existing Restore preview. The list
/// writes nothing (`AutoBackupListing` reads only; verify.sh checks this file changes no file).
@MainActor
struct AutoBackupListView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var model = AutoBackupModel.shared
    @State private var pendingRestore: PendingRestore?
    @State private var restoreAccess: (() -> Void)?
    /// On the model: a restore replaces the data and the screens are rebuilt, so a view's own state
    /// would lose the result before it is shown.
    private var alert: Binding<AlertMessage?> { $model.listAlert }

    var body: some View {
        List {
            Section {
                if let backups = model.backups {
                    if backups.isEmpty {
                        Text(AutoBackupText.backupsEmpty)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(backups, id: \.folderName) { entry in
                        Button { open(entry) } label: { row(entry) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("backups.row.\(entry.folderName)")
                    }
                } else {
                    ProgressView()
                }
            } footer: {
                Text(AutoBackupText.backupsFooter)
                    .accessibilityIdentifier("backups.footer")
            }
        }
        .navigationTitle(AutoBackupText.backupsTitle)
        .onAppear { model.refreshBackups() }
        .sheet(item: $pendingRestore, onDismiss: {
            restoreAccess?()
            restoreAccess = nil
            // One presentation after another: the result alert once the preview has gone.
            if let message = model.listAlertAfterSheet {
                model.listAlertAfterSheet = nil
                model.listAlert = message
            }
        }) { pending in
            RestorePreviewView(pending: pending) { hold in restore(pending, hold: hold) }
        }
        .alert(item: alert) { message in
            Alert(title: Text(message.title), message: Text(message.message), dismissButton: .default(Text("OK")))
        }
    }

    private func row(_ entry: AutoBackupListEntry) -> some View {
        let text = model.text
        return VStack(alignment: .leading, spacing: 2) {
            Text(text.listTitle(entry))
                .foregroundStyle(Color.primary)
            Text(text.label(entry.kind))
                .font(.subheadline)
                .foregroundStyle(entry.kind == .incomplete ? Theme.warning : Color.secondary)
            if let detail = AutoBackupText.listDetail(entry) {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The existing Restore preview for this folder (B11: an incomplete one is refused with its message).
    private func open(_ entry: AutoBackupListEntry) {
        guard let folder = AutoBackupListing.folder(named: entry.folderName, env: model.env) else {
            model.listAlert = AlertMessage(title: "Can't restore this backup", message: "Can't reach the backup folder.")
            return
        }
        do {
            let package = try BackupService.readBackup(at: folder.url)
            restoreAccess = folder.stop
            pendingRestore = PendingRestore(folderName: entry.folderName, package: package)
        } catch {
            folder.stop()
            model.listAlert = AlertMessage(title: "Can't restore this backup", message: error.localizedDescription)
        }
    }

    private func restore(_ pending: PendingRestore, hold: DataOperationGate.Hold?) {
        do {
            try BackupService.restore(pending.package, context: context, hold: hold)
            pendingRestore = nil
            model.listAlertAfterSheet = AlertMessage(title: "Restore complete",
                                 message: "Your data was replaced with the backup from \(pending.folderName).")
        } catch let error as BackupService.RestoreError {
            pendingRestore = nil
            model.listAlertAfterSheet = AlertMessage(title: error.isPartial ? "Restore incomplete" : "Restore failed", message: error.localizedDescription)
        } catch {
            pendingRestore = nil
            model.listAlertAfterSheet = AlertMessage(title: "Restore failed", message: error.localizedDescription)
        }
        model.refreshBackups()
    }
}
