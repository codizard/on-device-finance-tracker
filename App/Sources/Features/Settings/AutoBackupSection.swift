import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import FinanceCore

/// Settings → "Automatic Backup" (AUTO_BACKUP.md §5.6, AB-1): every state says what is safe first,
/// by text AND symbol. Only renders `AutoBackupModel` and `AutoBackupText`; never touches a file.
/// What the section presents. Presentations live on the Form (`autoBackupPresentations`), not on the
/// Section: a sheet attached to a Form section did not present.
@MainActor
final class AutoBackupPresentation: ObservableObject {
    @Published var showChooseSheet = false
    @Published var showPicker = false
    @Published var pickAfterSheet = false
    @Published var confirmReuse = false
    @Published var pendingRestore: PendingRestore?
    var restoreAccess: (() -> Void)?
    @Published var alert: AlertMessage?
    /// A restore's result, shown once the Restore preview has gone (an alert set while the sheet is
    /// dismissing is lost — AB2's list fix).
    var alertAfterSheet: AlertMessage?
}

@MainActor
struct AutoBackupSection: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var model = AutoBackupModel.shared
    @ObservedObject var ui: AutoBackupPresentation
    /// The scroll target of the section's first row.
    static let anchor = "settings.autoBackupSection"

    var body: some View {
        Section {
            if model.newerSettings {
                Label(AutoBackupText.newerSettings, systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("autoBackup.newerSettings")
                    .id(Self.anchor)
            } else {
                Toggle(isOn: toggleBinding) {
                    Label(AutoBackupText.toggleTitle, systemImage: "clock.arrow.2.circlepath")
                }
                .accessibilityIdentifier("autoBackup.toggle")
                .id(Self.anchor)
                if model.enabled { enabledRows }
            }
        } header: {
            Text(AutoBackupText.sectionTitle)
        } footer: {
            Text(footer)
                .accessibilityIdentifier("autoBackup.footer")
        }
        .onAppear { model.reload(); model.refreshUpload(); model.refreshBackups() }
        .onChange(of: model.running) { _, running in if !running { model.refreshBackups() } }
    }

    private var footer: String {
        guard model.enabled, !model.newerSettings else { return AutoBackupText.offFooter }
        let location = AutoBackupText.locationFooter(model.location).map { $0 + " " } ?? ""
        return location + AutoBackupText.keepForever
    }

    private var toggleBinding: Binding<Bool> {
        Binding(get: { model.enabled }, set: { on in
            if on {
                // On again with a remembered folder: one confirmation (AB-4); else the §5.5 sheet.
                if model.hasBookmark, model.status?.folder != nil { ui.confirmReuse = true } else { ui.showChooseSheet = true }
            } else {
                model.turnOff()
            }
        })
    }

    @ViewBuilder
    private var enabledRows: some View {
        let status = model.status
        let text = model.text
        if let folder = status?.folder {
            LabeledContent {
                Text(AutoBackupText.locationName(model.location) ?? "")
            } label: {
                Label(folder.displayName, systemImage: "folder")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("autoBackup.folder")
        }
        // One fix at a time: "Choose Folder Again…" replaces it when the folder can't be reached (S-N8).
        if status?.lastAttempt?.outcome != .folderUnreachable {
            Button("Change Folder…") { ui.showChooseSheet = true }
                .accessibilityIdentifier("autoBackup.changeFolder")
                .disabled(model.running)
        }

        if model.running {
            Label {
                Text(AutoBackupText.running(done: model.progress.done, total: model.progress.total))
            } icon: {
                ProgressView()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("autoBackup.running")
        } else if let status {
            lastBackupRow(status, text: text)
        } else {
            Label("No backup yet.", systemImage: "clock")
                .accessibilityIdentifier("autoBackup.lastBackup")
        }

        if let status, status.lastAttempt?.outcome == .folderUnreachable {
            Button("Choose Folder Again…") { ui.showChooseSheet = true }
                .accessibilityIdentifier("autoBackup.chooseAgain")
        }
        if let newer = status?.newerBackup {
            Label(text.newerBackupLine(newer), systemImage: "clock.badge.exclamationmark")
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("autoBackup.newerBackup")
            Button("Restore…") { AutoBackupPresentations.prepareNewerRestore(model: model, ui: ui) }
                .accessibilityIdentifier("autoBackup.restoreNewer")
        }
        if let line = text.unreadableLine(model.unreadableReceipts(context: context)) {
            Label(line, systemImage: "photo.badge.exclamationmark")
                .accessibilityIdentifier("autoBackup.unreadable")
        }
        Button("Back up now") { model.backUpNow(container: context.container) }
            .accessibilityIdentifier("autoBackup.backUpNow")
            .disabled(model.running || DataOperationGate.shared.isHeld)
        if let line = model.resultLine, !model.running {
            Text(line)
                .font(.footnote)
                .accessibilityIdentifier("autoBackup.result")
        }
        // AB2 (B9): pruning stopped because the newest backup is dated after the clock.
        if status?.retention?.suspended == true {
            Label(AutoBackupText.pruningSuspended, systemImage: "calendar.badge.exclamationmark")
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("autoBackup.pruningSuspended")
        }
        // AB2 (AB-25, AB-26): the list of backups in the folder; it writes nothing.
        if status?.folder != nil {
            NavigationLink(value: AutoBackupListRoute.backups) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AutoBackupText.showBackups(model.backups?.count ?? 0))
                        // Pinned backups (shrink guard, before restore / erase): one calm line, the list says which.
                        if let line = text.keptLongerLine(model.backups ?? []) {
                            Text(line)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("autoBackup.keptLonger")
                        }
                    }
                    .multilineTextAlignment(.leading)
                } icon: {
                    Image(systemName: "list.bullet.rectangle")
                }
            }
            .accessibilityIdentifier("autoBackup.showBackups")
        }
    }

    @ViewBuilder
    private func lastBackupRow(_ status: AutoBackupStatus, text: AutoBackupText) -> some View {
        let outcome = status.lastAttempt?.outcome
        let good = outcome?.isGood ?? (status.lastGood != nil)
        let upload = status.upload.flatMap { status.lastGood?.folderName == $0.folderName ? $0.state : nil }
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(text.lastBackupLine(status))
                if let line = text.lastGoodLine(status) {
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
                if good, let line = AutoBackupText.uploadLine(upload) {
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
                if AutoBackupRules.notUploaded(status: status, now: model.env.now(), days: AutoBackupRules.uploadWarningDays) {
                    Text(AutoBackupText.uploadWarning).font(.footnote)
                }
            }
            // AX XL: every line wraps from the leading edge (S-N11).
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        } icon: {
            Image(systemName: good ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(good ? Theme.positive : Theme.warning)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("autoBackup.lastBackup")
    }

}

/// The section's sheets, picker, dialog and alert, on the Form.
@MainActor
struct AutoBackupPresentations: ViewModifier {
    @Environment(\.modelContext) private var context
    @ObservedObject private var model = AutoBackupModel.shared
    @ObservedObject var ui: AutoBackupPresentation

    func body(content: Content) -> some View {
        content
        .sheet(isPresented: $ui.showChooseSheet, onDismiss: {
            // One presentation after another: the picker opens once the sheet has gone.
            if ui.pickAfterSheet {
                ui.pickAfterSheet = false
                pick()
            }
        }) {
            chooseSheet
        }
        .fileImporter(isPresented: $ui.showPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                model.choose(folder: url, container: context.container)
            }
        }
        .confirmationDialog("Back up to the same folder?", isPresented: $ui.confirmReuse, titleVisibility: .visible) {
            Button("Use \(model.status?.folder?.displayName ?? "This Folder")") { model.reuseFolder(container: context.container) }
                .accessibilityIdentifier("autoBackup.reuseFolder")
            Button("Choose Another Folder…") { ui.showChooseSheet = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Backups will go to \(model.status?.folder?.displayName ?? "the folder you chose before") again.")
        }
        .sheet(item: $ui.pendingRestore, onDismiss: {
            ui.restoreAccess?()
            ui.restoreAccess = nil
            // One presentation after another: the result alert once the preview has gone.
            if let message = ui.alertAfterSheet {
                ui.alertAfterSheet = nil
                ui.alert = message
            }
        }) { pending in
            RestorePreviewView(pending: pending) { hold in restore(pending, hold: hold) }
        }
        // The alert itself is Settings' own (`ui.alert` is handed to it): two `.alert` modifiers on one
        // screen show only one of them.
    }

    private var chooseSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(AutoBackupText.chooseTitle)
                        .font(.title2.bold())
                        .accessibilityIdentifier("autoBackup.chooseTitle")
                    Text(AutoBackupText.chooseBody)
                    Button(AutoBackupText.chooseButton) {
                        ui.pickAfterSheet = true
                        ui.showChooseSheet = false
                    }
                    .prominentButton()
                    .accessibilityIdentifier("autoBackup.chooseFolder")
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { ui.showChooseSheet = false }
                        .accessibilityIdentifier("autoBackup.chooseCancel")
                }
            }
        }
    }

    private func pick() {
        #if DEBUG
        // `-UITestAutoBackupFolder`: the picker is skipped (as `-UITestImportFile` does for imports).
        if let url = LaunchOptions.autoBackupFolder {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            model.choose(folder: url, container: context.container)
            return
        }
        #endif
        ui.showPicker = true
    }

    // MARK: Restore the newer backup (B6) — the existing Restore preview and flow

    static func prepareNewerRestore(model: AutoBackupModel, ui: AutoBackupPresentation) {
        guard let folder = model.newerBackupFolder() else {
            ui.alert = AlertMessage(title: "Can't restore this backup", message: "Can't reach the backup folder.")
            return
        }
        do {
            let package = try BackupService.readBackup(at: folder.url)
            ui.restoreAccess = folder.stop
            ui.pendingRestore = PendingRestore(folderName: folder.url.lastPathComponent, package: package)
        } catch {
            folder.stop()
            ui.alert = AlertMessage(title: "Can't restore this backup", message: error.localizedDescription)
        }
    }

    private func restore(_ pending: PendingRestore, hold: DataOperationGate.Hold?) {
        do {
            try BackupService.restore(pending.package, context: context, hold: hold)
            ui.alertAfterSheet = AlertMessage(title: "Restore complete",
                                              message: "Your data was replaced with the backup from \(pending.folderName).")
        } catch let error as BackupService.RestoreError {
            ui.alertAfterSheet = AlertMessage(title: error.isPartial ? "Restore incomplete" : "Restore failed", message: error.localizedDescription)
        } catch {
            ui.alertAfterSheet = AlertMessage(title: "Restore failed", message: error.localizedDescription)
        }
        // Set after the result: the sheet's onDismiss shows it.
        ui.pendingRestore = nil
    }
}

extension View {
    func autoBackupPresentations(_ ui: AutoBackupPresentation) -> some View { modifier(AutoBackupPresentations(ui: ui)) }
}
