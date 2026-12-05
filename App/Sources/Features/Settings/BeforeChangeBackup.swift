import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import FinanceCore

/// AB2 (AUTO_BACKUP.md §5.7, B8, N7, AB-24): before a Restore or an Erase replaces the data, a new
/// pinned backup of the current data — "Saving a backup of your current data first…" — then the
/// change, under one gate hold. If it fails: "Couldn't back up your current data first: <reason>.
/// Restore anyway?" with Cancel as the default. With automatic backup off, the confirmation offers
/// "Back up everything… first" (the manual save sheet) instead. Renders and asks only; the backup
/// itself is `AutoBackupModel.protect` → `AutoBackupService.run`; this file changes no file.
@MainActor
final class BeforeChangeFlow: ObservableObject {
    struct Failure: Identifiable {
        let id = UUID()
        let message: String
        let proceed: () -> Void
    }

    @Published var failure: Failure?
    @Published var isExporting = false
    @Published var exportDocument: BackupFolderDocument?
    @Published var exportError: String?
    /// After the manual save sheet saved: show the confirmation again.
    var afterManualSave: (() -> Void)?

    /// Runs `change` behind the pinned backup (or at once when automatic backup isn't set up).
    func run(_ reason: AutoBackupReason, container: ModelContainer, model: AutoBackupModel? = nil,
             change: @escaping (DataOperationGate.Hold?) -> Void) {
        let model = model ?? .shared
        Task { @MainActor in
            let outcome = await model.protect(reason, container: container, change: change)
            if case let .failed(why) = outcome {
                failure = Failure(message: AutoBackupText.beforeChangeFailed(why, erase: reason == .beforeErase),
                                  proceed: { change(nil) })
            }
        }
    }

    /// "Back up everything… first": the manual backup's save sheet (automatic backup off).
    func exportManual(context: ModelContext, then: @escaping () -> Void) {
        do {
            exportDocument = try BackupService.makeBackupContents(context: context)
            afterManualSave = then
            isExporting = true
        } catch {
            exportError = error.localizedDescription
        }
    }
}

/// The flow's progress line, failure question and manual save sheet, on the screen that confirms.
@MainActor
struct BeforeChangePresentations: ViewModifier {
    @ObservedObject var flow: BeforeChangeFlow
    @ObservedObject private var model = AutoBackupModel.shared
    let erase: Bool

    func body(content: Content) -> some View {
        content
            .disabled(model.savingBeforeChange)
            .overlay {
                if model.savingBeforeChange {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(AutoBackupText.savingFirst)
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("beforeChange.saving")
                }
            }
            .alert(erase ? "Erase anyway?" : "Restore anyway?", isPresented: Binding(
                get: { flow.failure != nil }, set: { if !$0 { flow.failure = nil } }), presenting: flow.failure) { failure in
                // Cancel is the default (the bold, preferred button); nothing has changed.
                Button("Cancel", role: .cancel) { flow.failure = nil }
                    .accessibilityIdentifier("beforeChange.cancel")
                Button(erase ? "Erase Anyway" : "Restore Anyway", role: .destructive) {
                    flow.failure = nil
                    failure.proceed()
                }
                .accessibilityIdentifier("beforeChange.anyway")
            } message: { failure in
                Text(failure.message)
            }
            .fileExporter(isPresented: $flow.isExporting, document: flow.exportDocument, contentType: .folder,
                          defaultFilename: BackupService.backupFolderName()) { result in
                flow.exportDocument = nil
                let then = flow.afterManualSave
                flow.afterManualSave = nil
                if case .success = result { then?() }
            }
    }
}

extension View {
    func beforeChangeBackup(_ flow: BeforeChangeFlow, erase: Bool) -> some View {
        modifier(BeforeChangePresentations(flow: flow, erase: erase))
    }
}
