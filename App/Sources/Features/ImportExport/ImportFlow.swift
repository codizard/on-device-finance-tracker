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

/// An `.xlsx` with several sheets that have data, waiting for "Which sheet?" (IMP-36).
struct ImportSheetQuestion: Identifiable {
    let id = UUID()
    let file: ImportService.PickedFile
    let names: [String]
}

/// A picked file waiting for an answer ("Which brokerage?" / "Which format?").
struct ImportQuestion: Identifiable {
    let id = UUID()
    let file: ImportService.PickedFile
    let candidates: [ImportCandidate]
    /// "My Private Tally doesn't know this file's layout yet…" with the first line, or a missing-columns message.
    let message: String
    /// MOVE1: the kinds the checklist step expects, listed right after the candidates (only an order).
    var preferred: [ImportKind] = []

    /// Candidates first, then the expected kinds, then the rest of the list.
    var kinds: [ImportKind] {
        var first = candidates.map(\.kind)
        first += preferred.filter { !first.contains($0) }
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
    /// I2: "Which column is which?" (IMP-33, IMP-46).
    @Published var mapping: ImportMappingRequest?
    /// I3: "Which sheet?" for a workbook with several sheets that have data (IMP-36).
    @Published var sheetQuestion: ImportSheetQuestion?
    /// I2: "Which account?" before the preview (IMP-9).
    @Published var accountQuestion: ImportService.Session?
    /// BUDIMP1: the budget preview (a YNAB plan, a Monarch budget or a category + amount sheet).
    @Published var budgets: BudgetImportService.Session?
    @Published var errorMessage: String?
    /// "Reading the file…" / "Reading 12,345 rows…", shown after 0.5 s.
    @Published var progress: String?
    /// Reading or planning (a file, or a "Change" re-read).
    @Published private(set) var isBusy = false
    /// ACC-27: the accounts the flow was opened for (the Update Values sheet's rows): "Which
    /// brokerage?" lists the preset of their institution first. Empty = every investment account's.
    /// Only an order — the user still taps one.
    var preferredAccountIds: [UUID] = []
    /// I4 part 2a: the flow was opened for investment values (Update Values): an OFX with both bank and
    /// investment statements goes to the positions preview instead of the transactions import.
    var prefersPositions = false
    /// BUDIMP1: the flow was opened from Budgets → Import budgets…: every file is read as budgets (a
    /// sheet the detector doesn't know opens with its columns to choose).
    var prefersBudgets = false
    /// MOVE1: the checklist step's kinds ("Import transactions" of Monarch → Monarch): if the file doesn't
    /// say what it is, "Which app or bank is this file from?" lists them first. The file is still detected.
    var expectedKinds: [ImportKind] = []

    private var task: Task<Void, Never>?
    private var readingText = "Reading the file…"
    /// Runs once the sheet on screen has gone (a new sheet can't be presented while one is dismissing).
    private var afterDismiss: (() -> Void)?

    /// Every flow sheet calls this when it has gone.
    func sheetDismissed() {
        let next = afterDismiss
        afterDismiss = nil
        next?()
    }

    private func whenDismissed(_ next: @escaping () -> Void) { afterDismiss = next }

    static let pastedFileName = "Pasted rows"

    /// DESKTOP2: true while any import preview or question is on screen (or a read is in flight). A
    /// second upload from the browser is refused (409) rather than queued.
    var hasActiveImport: Bool {
        session != nil || positions != nil || values != nil || brokerageQuestion != nil || formatQuestion != nil
            || mapping != nil || sheetQuestion != nil || accountQuestion != nil || budgets != nil || isBusy
    }

    /// DESKTOP2 "Send a file to the phone": a file sent from the desktop browser. Builds a
    /// `PickedFile` from the bytes (the paste path — no temp file) and drives the normal detect →
    /// preview. The phone's detector decides the kind and refuses a backup; nothing is written until
    /// the user confirms in the preview. Decided now: if an import is already open the browser is
    /// told (409) and nothing changes here. Called on the main actor from the desktop server.
    func receiveDesktopUpload(_ request: DesktopUpload.Request, context: ModelContext) -> DesktopImportOutcome {
        guard !hasActiveImport else { return .alreadyOpen }
        // A plain detect of these exact bytes, like a picked file — no entry point's preferences.
        prefersBudgets = false
        prefersPositions = false
        expectedKinds = []
        preferredAccountIds = []
        let file = ImportService.PickedFile(fileName: request.fileName, data: Data(request.data))
        start(context: context) { .success([file]) }
        return .sent(message: "Sent — check your phone.")
    }

    /// IMP-35: text pasted with the system paste control (never read without it) is treated exactly
    /// like a file named "Pasted rows".
    func paste(_ text: String, context: ModelContext) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "There is nothing to paste. Copy the cells in your spreadsheet first, then paste."
            return
        }
        let file = ImportService.PickedFile(fileName: Self.pastedFileName, data: Data(text.utf8))
        start(context: context) { .success([file]) }
    }

    /// The paste control lives inside a sheet that is closing: paste once it has gone.
    func pasteAfterDismiss(_ text: String, context: ModelContext) {
        whenDismissed { [weak self] in self?.paste(text, context: context) }
    }

    /// "None of these — tell the app which column is which" (IMP-33): the mapping screen, prefilled
    /// from the header (marked guesses) or with `layout` (Change). Reads only.
    func map(_ file: ImportService.PickedFile, layout: ImportLayout? = nil, fileIndex: Int? = nil,
             of session: ImportService.Session? = nil) {
        isBusy = true
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(ImportTable, ImportLayout), ImportRefusal> in
                ImportReader.read(file.data, fileName: file.fileName, sheet: file.sheet).map { table in
                    if let layout { return (table, layout) }
                    if let shape = WideSheet.detect(table, calendar: ImportService.calendar, now: Date()) {
                        return (table, ImportService.wideSuggestion(table, shape: shape))
                    }
                    return (table, ImportLayout.suggest(for: table, calendar: ImportService.calendar, now: Date()))
                }
            }.value
            guard let self else { return }
            self.isBusy = false
            switch result {
            case let .success((table, start)):
                self.mapping = ImportMappingRequest(file: file, table: table, layout: start, fileIndex: fileIndex, session: session)
            case let .failure(refusal):
                self.errorMessage = refusal.message
            }
        }
    }

    /// After a closing sheet: the mapping screen.
    func mapAfterDismiss(_ file: ImportService.PickedFile, layout: ImportLayout? = nil, fileIndex: Int? = nil,
                         of session: ImportService.Session? = nil) {
        whenDismissed { [weak self] in self?.map(file, layout: layout, fileIndex: fileIndex, of: session) }
    }

    /// The mapping screen's Continue for transactions: read the file with it (→ Which account? → preview).
    func mapped(_ layout: ImportLayout, request: ImportMappingRequest, context: ModelContext) {
        whenDismissed { [weak self] in
            guard let self else { return }
            if let session = request.session, let index = request.fileIndex {
                self.choose(.layout(layout), fileAt: index, of: session, context: context)
            } else {
                self.choose(.layout(layout), for: request.file, context: context)
            }
        }
    }

    /// The mapping screen's Continue for a wide values sheet: the values preview (its rules unchanged, GR-14).
    func mappedValues(_ layout: ImportLayout, request: ImportMappingRequest) {
        let file = WideSheet.values(request.table, layout: layout, calendar: ValuesImportFlow.calendar, now: Date())
        whenDismissed { [weak self] in
            self?.values = PendingValuesImport(read: ValuesImportService.ReadResult(fileName: request.file.fileName, file: file),
                                               layout: layout, layoutRemembered: false, file: request.file)
        }
    }

    /// BUDIMP1: the format list's "Budgets": the same bytes read as a budget sheet. Reads only.
    func readBudgets(_ file: ImportService.PickedFile, context: ModelContext) {
        let existing: BudgetImportService.Existing
        do { existing = try BudgetImportService.existing(context: context) } catch {
            errorMessage = ImportService.Failure.unreadableFile.localizedDescription; return
        }
        switch BudgetImportService.prepare(file, existing: existing) {
        case let .success(session): budgets = session
        case let .failure(refusal): errorMessage = refusal == .empty ? Self.noBudgetRowsMessage : refusal.message
        }
    }

    func readBudgetsAfterDismiss(_ file: ImportService.PickedFile, context: ModelContext) {
        whenDismissed { [weak self] in self?.readBudgets(file, context: context) }
    }

    static let noBudgetRowsMessage = "There are no budget rows in this file. It needs a category column and a monthly amount column."

    /// "Which account?" answered: the preview starts from those answers (planned off the main actor).
    func answer(_ session: ImportService.Session, choices: ImportChoices) {
        whenDismissed { [weak self] in
            Task { [weak self] in
                let answered = await Task.detached(priority: .userInitiated) { session.answering(choices) }.value
                self?.session = answered
            }
        }
    }

    /// "Change" for a file read with a layout: the mapping screen with that layout.
    func remap(fileAt index: Int, of session: ImportService.Session) {
        guard session.files.indices.contains(index) else { return }
        let layout = session.layouts.indices.contains(index) ? session.layouts[index] : nil
        self.session = nil
        mapAfterDismiss(session.files[index], layout: layout, fileIndex: index, of: session)
    }

    /// "Change" in the values preview of a sheet: the mapping screen with its layout.
    func remapValues(_ pending: PendingValuesImport) {
        guard let file = pending.file else { return }
        values = nil
        mapAfterDismiss(file, layout: pending.layout)
    }

    static let contentTypes: [UTType] = {
        // CSV / text, plus the kinds we explain instead of greying them out (§6.3).
        var types: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText, .pdf, .json, .spreadsheet]
        if let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
        if let numbers = UTType(filenameExtension: "numbers") { types.append(numbers) }
        // I4: bank downloads (the app's imported types; by extension when another app's declaration wins).
        for ext in ["ofx", "qfx", "qif"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        for id in ["com.intuit.ofx", "com.intuit.qfx", "com.intuit.qif"] {
            if let type = UTType(id), !types.contains(type) { types.append(type) }
        }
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
        var kinds: [ImportKind?] = session.kinds
        if kinds.indices.contains(index) { kinds[index] = kind }
        var files = session.files
        if let balances = session.balancesFile {
            files.append(balances)
            kinds.append(.values(.monarchBalances))
        }
        start(context: context, kinds: kinds) { .success(files) }
    }

    /// "Which sheet?" answered: the same bytes, that sheet (nothing is read twice from disk).
    func chooseSheet(_ name: String, of question: ImportSheetQuestion, context: ModelContext) {
        var file = question.file
        file.sheet = name
        start(context: context) { .success([file]) }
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
            // BUDIMP1: Budgets → Import budgets…: one file, read as budgets.
            if self.prefersBudgets {
                self.progress = nil
                self.isBusy = false
                guard files.count == 1 else { self.errorMessage = "Pick one budget file at a time."; return }
                self.readBudgets(files[0], context: context)
                return
            }
            let lines = files.reduce(0) { total, file in total + file.data.reduce(into: 0) { n, byte in if byte == 0x0A { n += 1 } } }
            if lines > 1 {
                self.readingText = "Reading \(ImportText.count(lines)) rows…"
                if self.progress != nil { self.progress = self.readingText }
            }
            let existing: ImportExisting
            do { existing = try ImportService.existing(context: context) } catch {
                self.finish(error: ImportService.Failure.unreadableFile.localizedDescription); return
            }
            // Remembered layouts and accounts (I2), read once here; `prepare` only uses them.
            let remembered = ImportService.rememberedChoices()
            if LaunchOptions.slowImport { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            guard !Task.isCancelled else { return }
            let positionsFirst = self.prefersPositions
            let prepared = await Task.detached(priority: .userInitiated) {
                ImportService.prepare(files, kinds: kinds, existing: existing, remembered: remembered, positionsFirst: positionsFirst)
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
        case let .transactions(session):
            // IMP-9: a single-account file asks "Which account?" first.
            if session.accountQuestions.isEmpty { self.session = session } else { accountQuestion = session }
        case let .mapping(file, table, layout):
            mapping = ImportMappingRequest(file: file, table: table, layout: layout)
        case let .wideValues(file, layout, valuesFile):
            values = PendingValuesImport(read: ValuesImportService.ReadResult(fileName: file.fileName, file: valuesFile),
                                         layout: layout, layoutRemembered: true, file: file)
        case let .refused(refusal): errorMessage = refusal.message
        case let .failed(message): errorMessage = message
        case let .chooseSheet(file, names): sheetQuestion = ImportSheetQuestion(file: file, names: names)
        case let .budgets(file, table, layout):
            do {
                budgets = BudgetImportService.prepare(fileName: file.fileName, table: table, layout: layout,
                                                      existing: try BudgetImportService.existing(context: context))
            } catch {
                errorMessage = ImportService.Failure.unreadableFile.localizedDescription
            }
        case let .ask(file, candidates, firstLine):
            let message = candidates.isEmpty
                ? Self.unknownLayoutMessage + (firstLine.isEmpty ? "" : "\n\nFirst line: \(firstLine)")
                : candidates.count == 1 ? "This file may be from \(candidates[0].kind.displayName). Is it?"
                : "This file could be more than one of these. Which one is it?"
            formatQuestion = ImportQuestion(file: file, candidates: candidates, message: message, preferred: expectedKinds)
        case let .missingColumns(file, message):
            formatQuestion = ImportQuestion(file: file, candidates: [], message: message, preferred: expectedKinds)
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
        case let .layout(l):
            let name = l.kind == .transactions ? "Your layout" : ValuesImportFlow.layoutName(l)
            return l.savedAt > 0 ? "\(name) from \(l.savedDate.formatted(.dateTime.month(.abbreviated).day()))" : name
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
    /// BUDIMP1: a budget import's result line (nil: `onValuesImported` gets it).
    var onBudgetsImported: ((String) -> Void)?

    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder)]) private var accountRecords: [AccountRecord]

    /// "Which brokerage?" order (ACC-27): the preset of the account's own brokerage first.
    private var presets: [PositionsPreset] {
        let preferred = model.preferredAccountIds.compactMap { id in accountRecords.first { $0.id == id } }
        let source = preferred.isEmpty ? accountRecords.filter { $0.accountType == .investment && !$0.isArchived } : preferred
        return PositionsPreset.ordered(PositionsImportFlow.presets, institutions: Institutions.used(by: source.toDomain()))
    }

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
            .sheet(item: $model.session, onDismiss: { onPreviewClosed?(); model.sheetDismissed() }) { session in
                ImportPreviewView(session: session, onImported: onTransactionsImported, onChangeFormat: { index, kind in
                    model.session = nil
                    model.choose(kind, fileAt: index, of: session, context: context)
                }, onRemap: { index in
                    model.remap(fileAt: index, of: session)
                })
            }
            .sheet(item: $model.positions) { pending in
                PositionsImportPreviewView(pending: pending, onImported: onPositionsImported)
            }
            .sheet(item: $model.values, onDismiss: { model.sheetDismissed() }) { pending in
                ValuesImportPreviewView(pending: pending, onImported: onValuesImported,
                                        onChangeLayout: pending.layout == nil ? nil : { model.remapValues(pending) })
            }
            .sheet(item: $model.mapping, onDismiss: { model.sheetDismissed() }) { request in
                ImportMappingView(request: request, onTransactions: { model.mapped($0, request: request, context: context) },
                                  onValues: { model.mappedValues($0, request: request) },
                                  onPaste: { model.pasteAfterDismiss($0, context: context) })
            }
            .sheet(item: $model.budgets, onDismiss: { model.sheetDismissed() }) { session in
                BudgetImportPreviewView(session: session, onImported: onBudgetsImported ?? onValuesImported)
            }
            .sheet(item: $model.accountQuestion, onDismiss: { model.sheetDismissed() }) { session in
                ImportAccountQuestionView(session: session) { model.answer(session, choices: $0) }
            }
            .confirmationDialog(PositionsImportFlow.dialogTitle, isPresented: Binding(
                get: { model.brokerageQuestion != nil }, set: { if !$0 { model.brokerageQuestion = nil } }),
                titleVisibility: .visible, presenting: model.brokerageQuestion) { file in
                ForEach(presets, id: \.self) { option in
                    Button(option.displayName) { model.openPositions(file, preset: option, context: context) }
                        .accessibilityIdentifier("importFlow.brokerage.\(option.rawValue)")
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This looks like a positions (holdings) file. Choose the brokerage it's from.")
            }
            .confirmationDialog("Which sheet?", isPresented: Binding(
                get: { model.sheetQuestion != nil }, set: { if !$0 { model.sheetQuestion = nil } }),
                titleVisibility: .visible, presenting: model.sheetQuestion) { question in
                ForEach(Array(question.names.enumerated()), id: \.offset) { index, name in
                    Button(name) { model.chooseSheet(name, of: question, context: context) }
                        .accessibilityIdentifier("importFlow.sheet.\(index)")
                }
                Button("Cancel", role: .cancel) {}
            } message: { question in
                Text("This workbook has \(question.names.count) sheets with data. Choose the one to import; nothing is added "
                     + "until you tap Import.")
            }
            .sheet(item: $model.formatQuestion, onDismiss: { model.sheetDismissed() }) { question in
                ImportFormatListView(message: question.message, kinds: question.kinds, onChoose: { kind in
                    model.formatQuestion = nil
                    model.choose(kind, for: question.file, context: context)
                }, onMap: {
                    model.mapAfterDismiss(question.file)
                    model.formatQuestion = nil
                }, onPaste: { text in
                    model.pasteAfterDismiss(text, context: context)
                    model.formatQuestion = nil
                }, onBudgets: {
                    model.readBudgetsAfterDismiss(question.file, context: context)
                    model.formatQuestion = nil
                })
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
                                 onPreviewClosed: (() -> Void)? = nil,
                                 onBudgetsImported: ((String) -> Void)? = nil) -> some View {
        modifier(ImportFlowPresentations(model: model, onTransactionsImported: onTransactionsImported,
                                         onPositionsImported: onPositionsImported, onValuesImported: onValuesImported,
                                         onPreviewClosed: onPreviewClosed, onBudgetsImported: onBudgetsImported))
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
    /// I2: "None of these — tell the app which column is which" (IMP-33).
    var onMap: (() -> Void)? = nil
    /// I2: paste cells from a spreadsheet instead (IMP-35).
    var onPaste: ((String) -> Void)? = nil
    /// BUDIMP1: "Budgets — a category and a monthly amount per row".
    var onBudgets: (() -> Void)? = nil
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
                }
                if let onMap {
                    Section {
                        Button("None of these — tell the app which column is which") { onMap() }
                            .accessibilityIdentifier("importFormats.map")
                    } footer: {
                        Text(ImportKind.mappingHint)
                    }
                }
                if let onBudgets {
                    Section {
                        Button("Budgets — a category and a monthly amount per row") { onBudgets() }
                            .accessibilityIdentifier("importFormats.budgets")
                    } footer: {
                        Text("A YNAB plan, a Monarch budget or your own budget sheet: you choose the category and amount "
                             + "columns and see every budget before anything changes.")
                    }
                }
                if let onPaste {
                    Section {
                        PasteButton(payloadType: String.self) { strings in
                            let text = strings.joined(separator: "\n")
                            Task { @MainActor in onPaste(text) }
                        }
                        .accessibilityIdentifier("importFormats.paste")
                    } footer: {
                        Text(ImportKind.pasteHint)
                    }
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
