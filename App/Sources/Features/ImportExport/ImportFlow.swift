import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import FinanceCore

// "Import a file…" (docs/requirements/IMPORT.md §6, iterations I1a + I1b): ONE flow with four entry
// points — Import / Export's first row, the Update Values sheet's "Import Positions File…", "Open in…"
// from another app (RootView, IMP-2) and onboarding's "Bring my data" (IMP-32). Pick one or several
// files (IMP-45) →
// read + detect off the main actor (a "Reading…" line with Cancel after 0.5 s) → the transactions
// preview, or the existing positions / values previews (IMP-37), or "Which app or bank is this file
// from?" when the file doesn't say, or a plain error (§6.3). Writing is `ImportService` only.

/// A picked file waiting for an answer ("Which brokerage?" / "Which format?").
struct ImportQuestion: Identifiable {
    let id = UUID()
    let file: ImportService.PickedFile
    let candidates: [ImportCandidate]
    /// "My Private Tally doesn't know this file's layout yet…" with the first line, or a missing-columns message.
    let message: String

    /// Candidates first, then the rest of the list.
    var kinds: [ImportKind] {
        let first = candidates.map(\.kind)
        return first + ImportKind.choosable.filter { !first.contains($0) }
    }
}

@MainActor
final class ImportFlowModel: ObservableObject {
    @Published var session: ImportService.Session?
    @Published var positions: PendingPositionsImport?
    @Published var values: PendingValuesImport?
    @Published var brokerageQuestion: ImportService.PickedFile?
    @Published var formatQuestion: ImportQuestion?
    @Published var errorMessage: String?
    /// "Reading the file…" / "Reading 12,345 rows…", shown after 0.5 s.
    @Published var progress: String?
    /// Reading or planning (a file, or a "Change" re-read).
    @Published private(set) var isBusy = false

    private var task: Task<Void, Never>?
    private var readingText = "Reading the file…"

    static let contentTypes: [UTType] = {
        // CSV / text, plus the kinds we explain instead of greying them out (§6.3).
        var types: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText, .pdf, .json, .spreadsheet]
        if let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
        if let numbers = UTType(filenameExtension: "numbers") { types.append(numbers) }
        return types
    }()

    static let unknownLayoutMessage = "My Private Tally doesn't know this file's layout yet. It needs at least a date, "
        + "an amount and a description column."

    /// The file picker, or — in a DEBUG test run with `-UITestImportFile` — that file.
    func pick(present: () -> Void, context: ModelContext) {
        if let urls = LaunchOptions.nextImportFileURLs() { open(urls, context: context) } else { present() }
    }

    func open(_ url: URL, context: ModelContext) { open([url], context: context) }

    /// Reads every file once (an Inbox copy is deleted right after, IMP-3), then plans them as ONE
    /// import (IMP-45). A file that can't be read stops the import, naming it.
    func open(_ urls: [URL], context: ModelContext) {
        guard !urls.isEmpty else { return }
        start(context: context) {
            await Task.detached(priority: .userInitiated) { () -> Result<[ImportService.PickedFile], ImportService.ImportRefusalOrFailure> in
                var files: [ImportService.PickedFile] = []
                // Every file is read (and an Inbox copy deleted) even when an earlier one failed.
                var failure: ImportService.ImportRefusalOrFailure?
                for url in urls {
                    switch ImportService.readFile(url) {
                    case let .success(f): files.append(f)
                    case let .failure(e): if failure == nil { failure = urls.count > 1 ? .named(url.lastPathComponent, e) : e }
                    }
                }
                if let failure { return .failure(failure) }
                return .success(files)
            }.value
        }
    }

    /// Re-reads the same bytes as `kind` ("Change" / the format list).
    func choose(_ kind: ImportKind, for file: ImportService.PickedFile, context: ModelContext) {
        start(context: context, kinds: [kind]) { .success([file]) }
    }

    /// "Change" for file `index` of a several-files preview: the same bytes, that file read as `kind`.
    func choose(_ kind: ImportKind, fileAt index: Int, of session: ImportService.Session, context: ModelContext) {
        var kinds: [ImportKind?] = session.formats.map { .transactions($0) }
        if kinds.indices.contains(index) { kinds[index] = kind }
        var files = session.files
        if let balances = session.balancesFile {
            files.append(balances)
            kinds.append(.values(.monarchBalances))
        }
        start(context: context, kinds: kinds) { .success(files) }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isBusy = false
        progress = nil
        readingText = "Reading the file…"
    }

    private func start(context: ModelContext, kinds: [ImportKind?] = [],
                       read: @escaping () async -> Result<[ImportService.PickedFile], ImportService.ImportRefusalOrFailure>) {
        cancel()
        isBusy = true
        let progressTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.progress = self.readingText
        }
        task = Task { [weak self] in
            defer { progressTask.cancel() }
            let files: [ImportService.PickedFile]
            switch await read() {
            case let .success(f): files = f
            case let .failure(e): self?.finish(error: e.message); return
            }
            guard !Task.isCancelled, let self else { return }
            let lines = files.reduce(0) { total, file in total + file.data.reduce(into: 0) { n, byte in if byte == 0x0A { n += 1 } } }
            if lines > 1 {
                self.readingText = "Reading \(ImportText.count(lines)) rows…"
                if self.progress != nil { self.progress = self.readingText }
            }
            let existing: ImportExisting
            do { existing = try ImportService.existing(context: context) } catch {
                self.finish(error: ImportService.Failure.unreadableFile.localizedDescription); return
            }
            if LaunchOptions.slowImport { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            guard !Task.isCancelled else { return }
            let prepared = await Task.detached(priority: .userInitiated) {
                ImportService.prepare(files, kinds: kinds, existing: existing)
            }.value
            guard !Task.isCancelled else { return }
            self.progress = nil
            self.isBusy = false
            self.route(prepared, context: context)
        }
    }

    private func finish(error: String) {
        progress = nil
        isBusy = false
        errorMessage = error
    }

    private func route(_ prepared: ImportService.Prepared, context: ModelContext) {
        switch prepared {
        case let .transactions(session): self.session = session
        case let .refused(refusal): errorMessage = refusal.message
        case let .failed(message): errorMessage = message
        case let .ask(file, candidates, firstLine):
            let message = candidates.isEmpty
                ? Self.unknownLayoutMessage + (firstLine.isEmpty ? "" : "\n\nFirst line: \(firstLine)")
                : "This file could be more than one of these. Which one is it?"
            formatQuestion = ImportQuestion(file: file, candidates: candidates, message: message)
        case let .missingColumns(file, message):
            formatQuestion = ImportQuestion(file: file, candidates: [], message: message)
        case let .positions(file, preset):
            if let preset { openPositions(file, preset: preset, context: context) } else { brokerageQuestion = file }
        case let .values(file, preset):
            values = ValuesImportFlow.prepare(data: file.data, fileName: file.fileName, preset: preset)
        }
    }

    func openPositions(_ file: ImportService.PickedFile, preset: PositionsPreset, context: ModelContext) {
        do {
            positions = try PositionsImportFlow.prepare(data: file.data, fileName: file.fileName, preset: preset, context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static func kindName(_ kind: ImportKind) -> String {
        switch kind {
        case let .transactions(format): return format.isVerified ? format.displayName : "\(format.displayName) (best known layout)"
        case .positions: return "Positions file from a brokerage"
        case .values(.native): return "Values file from this app"
        case .values(.monarchBalances): return "Monarch balances (best known layout)"
        }
    }
}

/// Everything the flow presents, attached once per screen that starts it.
struct ImportFlowPresentations: ViewModifier {
    @ObservedObject var model: ImportFlowModel
    let onTransactionsImported: (ImportService.ApplyResult) -> Void
    let onPositionsImported: (String) -> Void
    let onValuesImported: (String) -> Void
    /// The transactions preview closed (imported, cancelled or re-reading for "Change").
    var onPreviewClosed: (() -> Void)?

    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let progress = model.progress {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(progress)
                        Spacer()
                        Button("Cancel") { model.cancel() }
                            .accessibilityIdentifier("importFlow.cancelReading")
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("importFlow.progress")
                }
            }
            .sheet(item: $model.session, onDismiss: { onPreviewClosed?() }) { session in
                ImportPreviewView(session: session, onImported: onTransactionsImported) { index, kind in
                    model.session = nil
                    model.choose(kind, fileAt: index, of: session, context: context)
                }
            }
            .sheet(item: $model.positions) { pending in
                PositionsImportPreviewView(pending: pending, onImported: onPositionsImported)
            }
            .sheet(item: $model.values) { pending in
                ValuesImportPreviewView(pending: pending, onImported: onValuesImported)
            }
            .confirmationDialog(PositionsImportFlow.dialogTitle, isPresented: Binding(
                get: { model.brokerageQuestion != nil }, set: { if !$0 { model.brokerageQuestion = nil } }),
                titleVisibility: .visible, presenting: model.brokerageQuestion) { file in
                ForEach(PositionsImportFlow.presets, id: \.self) { option in
                    Button(option.displayName) { model.openPositions(file, preset: option, context: context) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This looks like a positions (holdings) file. Choose the brokerage it's from.")
            }
            .sheet(item: $model.formatQuestion) { question in
                ImportFormatListView(message: question.message, kinds: question.kinds) { kind in
                    model.formatQuestion = nil
                    model.choose(kind, for: question.file, context: context)
                }
            }
            .alert("Can't import this file", isPresented: Binding(
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
    }
}

extension View {
    func importFlowPresentations(_ model: ImportFlowModel, onTransactionsImported: @escaping (ImportService.ApplyResult) -> Void,
                                 onPositionsImported: @escaping (String) -> Void,
                                 onValuesImported: @escaping (String) -> Void,
                                 onPreviewClosed: (() -> Void)? = nil) -> some View {
        modifier(ImportFlowPresentations(model: model, onTransactionsImported: onTransactionsImported,
                                         onPositionsImported: onPositionsImported, onValuesImported: onValuesImported,
                                         onPreviewClosed: onPreviewClosed))
    }

    /// For a screen without its own file importer (the Update Values sheet): picker + presentations.
    /// Every result line goes to `onImported`.
    func importFlow(isPicking: Binding<Bool>, model: ImportFlowModel, onImported: @escaping (String) -> Void) -> some View {
        modifier(ImportFlowPicker(isPicking: isPicking, model: model))
            .importFlowPresentations(model, onTransactionsImported: { onImported($0.resultLine) },
                                     onPositionsImported: onImported, onValuesImported: onImported)
    }
}

private struct ImportFlowPicker: ViewModifier {
    @Binding var isPicking: Bool
    @ObservedObject var model: ImportFlowModel
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPicking, allowedContentTypes: ImportFlowModel.contentTypes,
                             allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls): model.open(urls, context: context)
            case let .failure(error):
                if !ImportExportView.isUserCancel(error) { model.errorMessage = error.localizedDescription }
            }
        }
    }
}

/// "Which app or bank is this file from?" (IMP-4, IMP-39): every format the app reads, candidates
/// first, each with its one-line "how to get this file". A sheet (not a dialog) so the hints wrap at
/// every text size. Choosing re-reads the same bytes; Cancel writes nothing.
@MainActor
struct ImportFormatListView: View {
    let message: String
    let kinds: [ImportKind]
    let onChoose: (ImportKind) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(message)
                        .font(.subheadline)
                        .accessibilityIdentifier("importFormats.message")
                }
                Section {
                    ForEach(kinds, id: \.self) { kind in
                        VStack(alignment: .leading, spacing: 4) {
                            Button(ImportFlowModel.kindName(kind)) { onChoose(kind) }
                            Text(kind.howToGet)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Bank and card downloads, other apps and spreadsheets in other layouts are coming in a later version. "
                         + "A spreadsheet can be saved as CSV with the columns of this app's own export.")
                }
            }
            .navigationTitle("Which app or bank is this file from?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
