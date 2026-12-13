import SwiftUI
import SwiftData
import FinanceCore

/// First-run flow, presented by RootView as a `fullScreenCover`:
/// Welcome (privacy promise) → Currency → "How do you want to start?":
/// - **Bring my data from another app or bank** (IMP-32): the file picker, the known sources with
///   "how to get the file" (IMP-39), "I'll do it later" (→ the Start empty path). The import's own
///   accounts step replaces the first-account step; after the import (its result line) onboarding
///   finishes; Cancel goes back to the choice. A file opened in the app before onboarding finished
///   ("Open in…", IMP-2) comes straight here.
/// - **Start empty** → First account (or skip) → done (as before).
/// - **Explore with sample data** → done.
/// Owns its NavigationStack (it is a cover, not a tab screen). Nothing but an import (its own one
/// save, with Undo) is written until the last step, so quitting halfway leaves the store as it was
/// and onboarding shows again next launch.
@MainActor
struct OnboardingView: View {
    /// Called once everything is saved; RootView marks onboarding complete and dismisses.
    let onFinish: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var heroIconSize: CGFloat = 56
    @Query(sort: \AppSettingsRecord.createdAt) private var settingsRows: [AppSettingsRecord]
    @Query private var accountRecords: [AccountRecord]

    enum Step: Int, CaseIterable {
        case welcome, currency, start, account, move, imported

        /// Where Back goes.
        var previous: Step {
            switch self {
            case .welcome, .currency: return .welcome
            case .start: return .currency
            case .account, .move, .imported: return .start
            }
        }
    }

    @State private var step: Step = .welcome
    @State private var currencyCode: String = Money.defaultCurrencyCode
    @State private var accountName = ""
    @State private var accountType: AccountType = .checking
    /// Empty (placeholder "0"), not a prefilled 0 the user has to delete (F1).
    /// "Opening balance" / "What you owed at the start" (positive for a card or loan; A3 review).
    @State private var opening = OpeningBalanceEntry(stored: nil)
    // The rest of Add Account's fields (F1: onboarding mirrors it).
    @State private var accountOwner: AccountOwner = .me
    /// The picked kind (raw); nil = the type's first one (Taxable brokerage, Mortgage, Home).
    @State private var kindRaw: String?
    @State private var institution = ""
    @State private var currentValue: Decimal?
    @State private var valueDay = Date()
    /// The first account once saved: a retry after a later failure never adds it twice.
    @State private var createdAccountId: UUID?
    /// false = "Skip, I'll add later".
    @State private var addsAccount = true
    @State private var isFinishing = false
    @State private var errorMessage: String?
    /// Whether dismissing the error alert finishes onboarding. A failed currency / account save stays
    /// on the step so the user can retry; a sample-data failure lands in the app (retry from Settings).
    @State private var errorFinishes = false

    // "Bring my data" (IMP-32): the same import flow as Import / Export.
    @StateObject private var importFlow = ImportFlowModel()
    @ObservedObject private var incoming = IncomingImport.shared
    @State private var isPicking = false
    @State private var importResultLine: String?
    @State private var importRecurringLine: String?
    /// MOVE1: the step-by-step checklist (a sheet) and the result lines of the imports made in it.
    @State private var isShowingMoveChecklist = false
    @State private var moveResultLines: [String] = []

    private var trimmedAccountName: String {
        accountName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // The same name rules as Add Account (ACC-21).
    private var shownKind: String? {
        let options = AccountKindUI.options(for: accountType).map(\.raw)
        return kindRaw.flatMap { options.contains($0) ? $0 : nil } ?? options.first
    }

    private var namingInstitution: String { AccountFormSections.showsInstitution(accountType) ? institution : "" }

    private var rawSuggestion: String? {
        Institutions.suggestedName(institution: namingInstitution, type: accountType, kindRaw: shownKind ?? "",
                                   used: Institutions.used(by: accountRecords.toDomain()))
    }

    private var suggestedName: String? {
        guard trimmedAccountName.isEmpty, let s = rawSuggestion,
              !Institutions.nameClashes(s, accounts: accountRecords.toDomain(), excluding: nil) else { return nil }
        return s
    }

    private var nameToSave: String { trimmedAccountName.isEmpty ? (suggestedName ?? "") : trimmedAccountName }

    private var nameHint: String? {
        let n = trimmedAccountName.isEmpty ? rawSuggestion : trimmedAccountName
        guard let n, Institutions.nameClashes(n, accounts: accountRecords.toDomain(), excluding: nil) else { return nil }
        return Institutions.clashHint(n, type: accountType)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .welcome: welcome
                case .currency: currency
                case .start: dataChoice
                case .account: account
                case .move: move
                case .imported: imported
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if step != .welcome && step != .imported {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back") { go(to: step.previous) }
                            .disabled(isFinishing)
                    }
                }
            }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: ImportFlowModel.contentTypes,
                          allowsMultipleSelection: true) { result in
                if case let .success(urls) = result { importFlow.open(urls, context: modelContext) }
            }
            .importFlowPresentations(importFlow, onTransactionsImported: { result in
                importResultLine = result.resultLine
                importRecurringLine = result.recurringLine
                go(to: .imported)
                UIAccessibility.post(notification: .announcement, argument: result.resultLine)
            }, onPositionsImported: { importedOther($0) }, onValuesImported: { importedOther($0) },
               onPreviewClosed: {
                // Cancel (nothing imported, nothing re-reading) → back to the choice.
                if importResultLine == nil, !importFlow.isBusy, step == .move { go(to: .start) }
            }, onBudgetsImported: { importedOther($0) })
        }
        .interactiveDismissDisabled()
        .onAppear {
            if let stored = settingsRows.first?.currencyCode { currencyCode = stored }
            takeIncoming(incoming.ready)
        }
        .onChange(of: incoming.ready) { _, batch in takeIncoming(batch) }
        .alert("Something went wrong",
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(errorFinishes ? "Continue" : "OK") {
                let finishes = errorFinishes
                errorMessage = nil
                errorFinishes = false
                // A save failure keeps the user on the step to try again; only finish on success
                // (or when the data is already saved and only the sample load failed).
                if finishes { onFinish() }
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func go(to newStep: Step) {
        // Reduce Motion: switch steps without the animated transition.
        if reduceMotion {
            step = newStep
        } else {
            withAnimation { step = newStep }
        }
    }

    // MARK: Welcome

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: heroIconSize))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Welcome to My Private Tally")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Track spending, bills and budgets — privately.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 16) {
                    promise("person.crop.circle.badge.xmark", "No account",
                            "No sign-up, no sign-in. Just start.")
                    promise("wifi.slash", "Private by default",
                            "Your records stay on this iPhone unless you choose a backup folder or open on Desktop over your Wi-Fi.")
                    promise("square.and.arrow.up", "Your data, your files",
                            "Export a CSV or a full backup whenever you like.")
                }
                Button {
                    go(to: .currency)
                } label: {
                    Text("Get Started").frame(maxWidth: .infinity)
                }
                .prominentButton()
                .controlSize(.large)
            }
            .padding(24)
        }
    }

    private func promise(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Currency

    private var currency: some View {
        Form {
            Section {
                Picker("Currency", selection: $currencyCode) {
                    ForEach(SettingsView.currencyOptions(including: currencyCode), id: \.self) { code in
                        Text(SettingsView.currencyLabel(code)).tag(code)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Choose your currency")
            } footer: {
                Text("Used to display amounts. You can change it later in Settings.")
            }
        }
        // The currency list is long; keep Continue pinned so it never scrolls out of reach.
        .safeAreaInset(edge: .bottom) {
            Button { go(to: .start) } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .prominentButton()
            .controlSize(.large)
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .navigationTitle("Currency")
    }

    // MARK: First account

    private var account: some View {
        Form {
            // The same fields as Add Account (types incl. Investment, Me / Partner / Joint).
            AccountFormSections(
                name: $accountName, type: $accountType,
                kindSelection: Binding(get: { shownKind }, set: { kindRaw = $0 }), institution: $institution,
                owner: $accountOwner,
                openingBalance: Binding(get: { opening.shown(for: accountType) }, set: { opening.set($0, for: accountType) }),
                currentValue: $currentValue, valueDay: $valueDay,
                partnerName: settingsRows.first?.partnerName, currencyCode: currencyCode, isNew: true,
                usedInstitutions: Institutions.used(by: accountRecords.toDomain()), suggestedName: suggestedName,
                nameHint: nameHint,
                header: "Your first account",
                footer: "A \"Cash\" account is already set up. Add the account you spend from most."
            )
            Section {
                // A clear, prominent button (it read as disabled/greyed before). Disabled only until
                // there is a usable name — a clash (nameHint) or an in-flight save still blocks it.
                Button {
                    addsAccount = true
                    finish(loadSample: false)
                } label: {
                    Text("Add Account").frame(maxWidth: .infinity)
                }
                .prominentButton()
                .disabled(nameToSave.isEmpty || nameHint != nil || isFinishing)
                Button("Skip, I'll add later") {
                    addsAccount = false
                    finish(loadSample: false)
                }
                .disabled(isFinishing)
            }
        }
        // A decimal pad has no return key: the same hide bar as Add Account.
        .keyboardHideBar()
        .navigationTitle("Account")
    }

    // MARK: Start empty / sample data

    private var dataChoice: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("How do you want to start?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                choiceButton(symbol: "square.and.arrow.down.on.square", title: "Bring my data from another app or bank",
                             detail: "Import an export from Monarch, Mint or this app. You'll see exactly what is added "
                                + "before anything is, and you can undo it.") {
                    go(to: .move)
                }
                .accessibilityIdentifier("onboarding.bringData")
                choiceButton(symbol: "square.dashed", title: "Start empty",
                             detail: "Add your first account, then your own transactions from day one.") {
                    go(to: .account)
                }
                .accessibilityIdentifier("onboarding.startEmpty")
                choiceButton(symbol: "sparkles", title: "Explore with sample data",
                             detail: "Six months of example spending, bills and budgets. "
                                + "Clear it any time in Settings — your own entries are kept.") {
                    finish(loadSample: true)
                }
                .accessibilityIdentifier("onboarding.sampleData")
                if isFinishing {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(24)
        }
        .navigationTitle("Get Started")
    }

    private func choiceButton(symbol: String, title: String, detail: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(Color.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding()
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFinishing)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    // MARK: Bring my data (IMP-32)

    private var move: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Bring my data")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Choose the file you exported from your old app. My Private Tally recognises it, shows what will be "
                     + "added — accounts, categories, transactions — and adds nothing until you tap Import.")
                    .foregroundStyle(.secondary)
                Button {
                    importFlow.pick(present: { isPicking = true }, context: modelContext)
                } label: {
                    Label("Choose a file…", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
                }
                .prominentButton()
                .controlSize(.large)
                .disabled(importFlow.isBusy)
                .accessibilityIdentifier("onboarding.chooseFile")
                Button {
                    moveResultLines = []
                    isShowingMoveChecklist = true
                } label: {
                    Label("Step by step from Monarch, Mint, YNAB or another app", systemImage: "list.number")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(importFlow.isBusy)
                .accessibilityIdentifier("onboarding.moveChecklist")
                VStack(alignment: .leading, spacing: 12) {
                    Text("How to get the file").font(.headline)
                    ForEach(ImportKind.choosable, id: \.self) { kind in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ImportFlowModel.kindName(kind)).font(.subheadline.weight(.semibold))
                            Text(kind.howToGet).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    // I4: bank downloads (QFX / OFX, QIF) — recognised by their content, never chosen from a list.
                    ForEach(ImportKind.bankFileHints, id: \.name) { hint in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hint.name).font(.subheadline.weight(.semibold))
                            Text(hint.text).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    // BUDIMP1: budgets (YNAB plan, Monarch budget, a sheet) — recognised by their columns.
                    ForEach(BudgetImport.hints, id: \.name) { hint in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hint.name).font(.subheadline.weight(.semibold))
                            Text(hint.text).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("onboarding.budgetHint")
                    }
                    Text("You can also open a file in My Private Tally from Mail, Files or AirDrop, and pick several files at once.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("I'll do it later") { go(to: .account) }
                    .accessibilityIdentifier("onboarding.later")
            }
            .padding(24)
        }
        .navigationTitle("Bring my data")
        .sheet(isPresented: $isShowingMoveChecklist, onDismiss: {
            // Something came in: the "Your data is in" step with what each import added.
            if !moveResultLines.isEmpty { importedOther(moveResultLines.joined(separator: "\n")) }
        }) {
            NavigationStack {
                MoveChecklistView(onImported: { moveResultLines.append($0) })
                    .accountDestinations()
                    .moveDestinations()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isShowingMoveChecklist = false }
                                .accessibilityIdentifier("move.done")
                        }
                    }
            }
        }
    }

    private var imported: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Your data is in")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let importResultLine {
                    Text(importResultLine).accessibilityIdentifier("onboarding.importResult")
                }
                if let importRecurringLine {
                    Text(importRecurringLine).foregroundStyle(.secondary)
                }
                Text("Undo last import stays in More → Import / Export until your next import.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    addsAccount = false
                    finish(loadSample: false)
                } label: {
                    Text("Continue").frame(maxWidth: .infinity)
                }
                .prominentButton()
                .controlSize(.large)
                .disabled(isFinishing)
                .accessibilityIdentifier("onboarding.finishImport")
            }
            .padding(24)
        }
        .navigationTitle("Get Started")
    }

    private func importedOther(_ line: String) {
        importResultLine = line
        importRecurringLine = nil
        go(to: .imported)
    }

    /// A file opened in the app ("Open in…") while onboarding shows: straight to Bring my data with it.
    private func takeIncoming(_ batch: IncomingImport.Batch?) {
        guard let batch, batch.destination == .onboarding else { return }
        incoming.ready = nil
        go(to: .move)
        importFlow.open(batch.urls, context: modelContext)
    }

    // MARK: Save

    private func finish(loadSample: Bool) {
        guard !isFinishing else { return }
        isFinishing = true

        let settings = AppSettingsRecord.fetchOrCreate(in: modelContext)
        settings.currencyCode = currencyCode

        if addsAccount, !nameToSave.isEmpty, createdAccountId == nil {
            // Add Account's own save path (an investment gets its first value, PORT-3).
            let existing = (try? modelContext.fetch(FetchDescriptor<AccountRecord>())) ?? []
            let form = AccountEditing.Form(
                name: nameToSave, type: accountType, openingBalance: opening.value(for: accountType), isArchived: false,
                owner: accountOwner, pickedKind: nil, currentValue: currentValue, valueDay: valueDay,
                institution: namingInstitution, pickedKindRaw: shownKind)
            do {
                let record = try AccountEditing.create(form, sortOrder: (existing.map(\.sortOrder).max() ?? -1) + 1,
                                                       context: modelContext, calendar: DashboardSnapshot.calendar)
                createdAccountId = record.id
                // The entry form starts on the account you spend from, never on an investment.
                if ![.investment, .loan, .property].contains(accountType) { settings.lastUsedAccountId = record.id }
            } catch {
                isFinishing = false
                errorFinishes = false
                errorMessage = "Couldn't save your account: \(error.localizedDescription)"
                return
            }
        }

        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            // The rollback undid the account insert above; let a retry re-create it.
            createdAccountId = nil
            isFinishing = false
            errorFinishes = false
            errorMessage = "Couldn't save your settings: \(error.localizedDescription)"
            return
        }
        Money.setPreferredCurrencyCode(currencyCode)

        if loadSample {
            do {
                try SampleDataService.load(context: modelContext)
            } catch {
                isFinishing = false
                // Settings and currency are already saved; finish and let the user retry from Settings.
                errorFinishes = true
                errorMessage = "Couldn't load sample data: \(error.localizedDescription) "
                    + "You can try again from Settings."
                return
            }
        }
        onFinish()
    }
}

#Preview {
    OnboardingView(onFinish: {})
        .modelContainer(PersistenceController.preview)
}
