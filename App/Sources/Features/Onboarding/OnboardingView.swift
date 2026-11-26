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
    @State private var openingBalance: Decimal? = 0
    /// false = "Skip, I'll add later".
    @State private var addsAccount = true
    @State private var isFinishing = false
    @State private var errorMessage: String?

    // "Bring my data" (IMP-32): the same import flow as Import / Export.
    @StateObject private var importFlow = ImportFlowModel()
    @ObservedObject private var incoming = IncomingImport.shared
    @State private var isPicking = false
    @State private var importResultLine: String?
    @State private var importRecurringLine: String?

    private var trimmedAccountName: String {
        accountName.trimmingCharacters(in: .whitespacesAndNewlines)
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
            })
        }
        .interactiveDismissDisabled()
        .onAppear {
            if let stored = settingsRows.first?.currencyCode { currencyCode = stored }
            takeIncoming(incoming.ready)
        }
        .onChange(of: incoming.ready) { _, batch in takeIncoming(batch) }
        .alert("Something went wrong",
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("Continue") {
                errorMessage = nil
                onFinish()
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
                    promise("wifi.slash", "Nothing leaves your iPhone",
                            "The app never connects to the internet. No analytics, no ads.")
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
            Section {
                Button("Continue") { go(to: .start) }
            }
        }
        .navigationTitle("Currency")
    }

    // MARK: First account

    private var account: some View {
        Form {
            Section {
                TextField("Name (e.g. Chase Checking)", text: $accountName)
                    .textInputAutocapitalization(.words)
                Picker("Type", selection: $accountType) {
                    // No Investment here: the first account is where you spend; investments are added
                    // from Accounts with their current value (PORTFOLIO.md R17).
                    ForEach(AccountType.uiOrder.filter { $0 != .investment }, id: \.self) { type in
                        Label(type.uiLabel, systemImage: type.uiSymbolName).tag(type)
                    }
                }
            } header: {
                Text("Your first account")
            } footer: {
                Text("A \"Cash\" account is already set up. Add the account you spend from most.")
            }
            Section {
                AmountField(title: "Opening balance", amount: $openingBalance,
                            currencyCode: currencyCode, allowsNegative: true)
            } header: {
                Text("Opening balance")
            } footer: {
                Text(accountType == .creditCard
                     ? "For a credit card, enter what you owe as a negative number."
                     : "What's in the account today.")
            }
            Section {
                Button("Add Account") {
                    addsAccount = true
                    finish(loadSample: false)
                }
                .disabled(trimmedAccountName.isEmpty || isFinishing)
                Button("Skip, I'll add later") {
                    addsAccount = false
                    finish(loadSample: false)
                }
                .disabled(isFinishing)
            }
        }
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
                VStack(alignment: .leading, spacing: 12) {
                    Text("How to get the file").font(.headline)
                    ForEach(ImportKind.choosable, id: \.self) { kind in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ImportFlowModel.kindName(kind)).font(.subheadline.weight(.semibold))
                            Text(kind.howToGet).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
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

        if addsAccount, !trimmedAccountName.isEmpty {
            let existing = (try? modelContext.fetch(FetchDescriptor<AccountRecord>())) ?? []
            let record = AccountRecord(
                name: trimmedAccountName,
                typeRaw: accountType.rawValue,
                openingBalance: openingBalance ?? 0,
                sortOrder: (existing.map(\.sortOrder).max() ?? -1) + 1
            )
            modelContext.insert(record)
            settings.lastUsedAccountId = record.id
        }

        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            isFinishing = false
            errorMessage = "Couldn't save your settings: \(error.localizedDescription)"
            return
        }
        Money.setPreferredCurrencyCode(currencyCode)

        if loadSample {
            do {
                try SampleDataService.load(context: modelContext)
            } catch {
                isFinishing = false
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
