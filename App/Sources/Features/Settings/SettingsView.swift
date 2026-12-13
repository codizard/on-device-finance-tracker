import SwiftUI
import SwiftData
import FinanceCore

// Shown inside a NavigationStack owned by RootView — do not add another NavigationStack here.
struct SettingsView: View {
    /// From the Dashboard's backup line: open scrolled to Automatic Backup (S-N9).
    var scrollToAutoBackup = false
    @Environment(\.modelContext) private var context
    // The three settings fields read @State, loaded in refresh(), and write the record only on a user
    // edit. Reading a @Query from these bindings crashed (AttributeGraph precondition in
    // `settingsRows.getter`) when a keystroke's save updated the query during the graph update.
    @State private var currencyCode = Money.defaultCurrencyCode
    @State private var partnerName = ""
    @State private var appLockOn = false

    @State private var counts = BackupService.RecordCounts()
    @State private var lockAvailable = AppLock.isAvailable
    @State private var isAuthenticating = false
    @State private var showEraseStep1 = false
    @State private var showEraseStep2 = false
    @State private var alert: AlertMessage?
    @State private var hasSampleData = false
    @State private var showClearSample = false
    @AppStorage(Theme.appearanceKey) private var appearanceRaw: String?
    @AppStorage(Theme.accentKey) private var accentRaw: String?
    @ObservedObject private var autoBackup = AutoBackupModel.shared
    @StateObject private var autoBackupUI = AutoBackupPresentation()
    /// AB2 (B8): the pinned before-erase backup, its progress and "Erase anyway?".
    @StateObject private var eraseFlow = BeforeChangeFlow()

    /// Common ISO 4217 codes; the locale's and the current selection are added if missing.
    /// Shared with onboarding's currency step.
    static let commonCurrencies = [
        "USD", "EUR", "GBP", "CAD", "AUD", "NZD", "JPY", "CNY", "INR", "CHF",
        "SEK", "NOK", "DKK", "MXN", "BRL", "SGD", "HKD", "KRW", "ZAR", "AED",
    ]

    private var currencyOptions: [String] { Self.currencyOptions(including: currencyCode) }

    static func currencyOptions(including current: String) -> [String] {
        var codes = commonCurrencies
        for extra in [Money.localeCurrencyCode, current] where !codes.contains(extra) {
            codes.insert(extra, at: 0)
        }
        return codes
    }

    /// Settings → Appearance (THEME-1, THEME-4): System / Light / Dark and the accent colour.
    @ViewBuilder
    private var appearanceSection: some View {
        Section {
            TintedMenuPicker(title: "Appearance",
                             selection: Binding(get: { AppearanceChoice.stored(appearanceRaw) },
                                                set: { appearanceRaw = $0.storedValue }),
                             options: AppearanceChoice.allCases, label: \.displayName,
                             identifier: "settings.appearance")
        } header: {
            Text("Appearance")
        } footer: {
            Text("System follows your iPhone's Light or Dark setting.")
        }
        Section {
            ForEach(AccentChoice.allCases, id: \.self) { choice in
                let selected = AccentChoice.stored(accentRaw) == choice
                Button {
                    accentRaw = choice.storedValue
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Theme.accent(choice))
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        Text(choice.displayName)
                            .foregroundStyle(Color.primary)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.accent(choice))
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(choice.displayName)
                .accessibilityHint("Sets the app's accent color.")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("settings.accent.\(choice.rawValue)")
            }
        } header: {
            Text("Accent Color")
        } footer: {
            Text("Used for buttons and highlights.")
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            Section {
                // The plain "code — name": "(device default)" made the value wrap to two lines here.
                TintedMenuPicker(title: "Currency", selection: currencyBinding, options: currencyOptions,
                                 label: Self.currencyName)
            } header: {
                Text("General")
            } footer: {
                Text("Used to display amounts. Changing it does not convert existing amounts.")
            }

            appearanceSection

            Section {
                TextField("Partner's name", text: partnerNameBinding)
                    .textInputAutocapitalization(.words)
                    .accessibilityIdentifier("settings.partnerName")
            } header: {
                Text("Household")
            } footer: {
                Text("Track a partner's spending on this iPhone: set an account to belong to them "
                     + "(Accounts → edit → Belongs to). The name appears in the Dashboard filter.")
            }

            if lockAvailable {
                Section {
                    Toggle(isOn: appLockBinding) {
                        Label("Require \(AppLock.methodName)", systemImage: "lock")
                    }
                    .disabled(isAuthenticating)
                } header: {
                    Text("App Lock")
                } footer: {
                    Text("Locks the app when you leave it and hides its contents in the app switcher.")
                }
            }

            // NOTIFY1: local reminders (bills due, budget heads-up, To review). Off until turned on.
            Section {
                NavigationLink(value: MoreRoute.reminders) {
                    Label("Reminders", systemImage: "bell")
                }
                .accessibilityIdentifier("settings.reminders")
            } footer: {
                Text("Notifications on this iPhone for bills due and budgets running out. Off until you turn them on.")
            }

            // ALERT1: the automations' opt-in and setup guide.
            Section {
                NavigationLink(value: MoreRoute.bankAlerts) {
                    Label("Bank Alerts", systemImage: "text.bubble")
                }
                .accessibilityIdentifier("settings.bankAlerts")
            } footer: {
                Text("Add transactions from your bank's texts, Apple Pay and pasted alerts to To review.")
            }

            // DESKTOP1: a paired browser on the same Wi-Fi, only while that screen is open.
            Section {
                NavigationLink(value: MoreRoute.desktop) {
                    Label("Open on Desktop", systemImage: "desktopcomputer")
                }
                .accessibilityIdentifier("settings.desktop")
            } footer: {
                Text("View your data and add transactions in a browser on your computer, over your Wi-Fi. Off until you start it.")
            }

            // Automatic backup (AB-1): above "Your data".
            AutoBackupSection(ui: autoBackupUI)

            Section("Your data") {
                LabeledContent("Transactions", value: "\(counts.transactions)")
                LabeledContent("Accounts", value: "\(counts.accounts)")
                LabeledContent("Categories", value: "\(counts.categories)")
                LabeledContent("Recurring rules", value: "\(counts.recurringRules)")
                LabeledContent("Budgets", value: "\(counts.budgets)")
                if counts.valuations > 0 {
                    LabeledContent("Account values", value: "\(counts.valuations)")
                }
                if counts.holdings > 0 {
                    LabeledContent("Holdings", value: "\(counts.holdings)")
                }
                // Value-based like More (`MoreRoute`): the Accounts list pushes its rows by value, and
                // a closure-pushed list in a path-based stack put the detail under the list.
                NavigationLink(value: MoreRoute.accounts) {
                    Label("Accounts", systemImage: "building.columns")
                }
                NavigationLink(value: MoreRoute.categories) {
                    Label("Categories", systemImage: "square.grid.2x2")
                }
                NavigationLink(value: MoreRoute.importExport) {
                    Label("Import / Export / Backup", systemImage: "square.and.arrow.up.on.square")
                }
            }

            Section {
                Button("Load sample data") { loadSampleData() }
                    .disabled(hasSampleData)
                Button("Clear sample data", role: .destructive) { showClearSample = true }
                    .disabled(!hasSampleData)
            } header: {
                Text("Sample data")
            } footer: {
                Text("Six months of example accounts, transactions, recurring bills and budgets to explore the app. "
                     + "Clearing removes only the sample items; anything you added stays.")
            }

            Section("Privacy") {
                privacyRow("No account", "You never sign up or sign in.", "person.crop.circle.badge.xmark")
                // DESKTOP1: the one local-network exception, in the same row.
                privacyRow("No internet", AutoBackupText.privacyNetworkDetail(enabled: autoBackup.enabled, location: autoBackup.location)
                           + " Open on Desktop uses only your Wi-Fi, only while its screen is open.",
                           "wifi.slash")
                privacyRow("No analytics", "No tracking, ads or usage data of any kind.", "chart.bar.xaxis")
                privacyRow("Stays on this iPhone", AutoBackupText.privacyStaysDetail(enabled: autoBackup.enabled), "iphone")
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.privacyStays")
                privacyRow("Export anytime", "Take a CSV or a full backup whenever you like.",
                           "square.and.arrow.up")
            }

            Section("About") {
                LabeledContent("Version", value: Self.versionString)
                Link(destination: URL(string: "https://codizard.github.io/finance-tracker-privacy/")!) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("settings.privacyPolicy")
            }

            Section {
                Button("Erase all data", role: .destructive) { showEraseStep1 = true }
            } footer: {
                Text("Deletes every transaction, account, category, budget, recurring rule and receipt photo, "
                     + "then restores the default categories. Make a backup first if you might want it back. "
                     + "Backups in your backup folder are not deleted.")
            }
        }
        .onAppear {
            guard scrollToAutoBackup else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { proxy.scrollTo(AutoBackupSection.anchor, anchor: .top) }
        }
        .beforeChangeBackup(eraseFlow, erase: true)
        }
        .navigationTitle("Settings")
        .navigationDestination(for: AutoBackupListRoute.self) { _ in AutoBackupListView() }
        .autoBackupPresentations(autoBackupUI)
        .onReceive(autoBackupUI.$alert.compactMap { $0 }) { message in
            autoBackupUI.alert = nil
            alert = message
        }
        .onAppear { refresh() }
        .confirmationDialog("Erase all data?", isPresented: $showEraseStep1, titleVisibility: .visible) {
            Button("Erase all data", role: .destructive) { showEraseStep2 = true }
            if !autoBackup.protectsChanges {
                // N7: automatic backup off → the manual save sheet first, then this question again.
                Button(AutoBackupText.backUpFirstButton) {
                    eraseFlow.exportManual(context: context) { showEraseStep1 = true }
                }
                .accessibilityIdentifier("settings.eraseBackUpFirst")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(autoBackup.protectsChanges
                 ? "This permanently deletes everything in My Private Tally on this iPhone. A backup of it is saved to your backup folder first."
                 : "This permanently deletes everything in My Private Tally on this iPhone.")
        }
        .alert("Are you absolutely sure?", isPresented: $showEraseStep2) {
            Button("Erase everything", role: .destructive) {
                // AB2 (B8): a pinned backup of the current data first, then the erase.
                eraseFlow.run(.beforeErase, container: context.container) { hold in eraseAll(hold: hold) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(counts.transactions) transactions and all receipts will be deleted. This can't be undone.")
        }
        .confirmationDialog("Clear sample data?", isPresented: $showClearSample, titleVisibility: .visible) {
            Button("Clear sample data", role: .destructive) { clearSampleData() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes every sample account, transaction, recurring bill and budget. Your own data is kept.")
        }
        .alert(item: $alert) { message in
            Alert(title: Text(message.title), message: Text(message.message), dismissButton: .default(Text("OK")))
        }
    }

    // MARK: - Bindings

    private var currencyBinding: Binding<String> {
        Binding(
            get: { currencyCode },
            set: { code in
                currencyCode = code
                let settings = AppSettingsRecord.fetchOrCreate(in: context)
                settings.currencyCode = code
                save()
                Money.setPreferredCurrencyCode(code)
            }
        )
    }

    private var partnerNameBinding: Binding<String> {
        Binding(
            get: { partnerName },
            set: { name in
                partnerName = name
                AppSettingsRecord.fetchOrCreate(in: context).partnerName = name
                save()
            }
        )
    }

    private var appLockBinding: Binding<Bool> {
        Binding(
            get: { appLockOn },
            set: { enabled in
                if enabled {
                    // Turning the lock on must prove the user can unlock, or they could lock themselves out.
                    isAuthenticating = true
                    Task { @MainActor in
                        let ok = await AppLock.authenticate(reason: "Turn on App Lock for My Private Tally")
                        isAuthenticating = false
                        if ok {
                            appLockOn = true
                            AppSettingsRecord.fetchOrCreate(in: context).appLockEnabled = true
                            save()
                            // WIDGET1: the widgets drop every amount at once, not after the debounce.
                            WidgetSnapshotService.shared.refreshNow()
                            // NOTIFY1: pending reminders switch to the generic text at once.
                            ReminderService.shared.rebuildNow()
                        }
                    }
                } else {
                    appLockOn = false
                    AppSettingsRecord.fetchOrCreate(in: context).appLockEnabled = false
                    save()
                    WidgetSnapshotService.shared.refreshNow()
                    ReminderService.shared.rebuildNow()
                }
            }
        )
    }

    // MARK: - Actions

    private func refresh() {
        counts = BackupService.recordCounts(context: context)
        lockAvailable = AppLock.isAvailable
        hasSampleData = SampleDataService.hasSampleData(context: context)
        // Read only (never creates the settings row). Keep the display-currency mirror in step.
        var descriptor = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\.createdAt)])
        descriptor.fetchLimit = 1
        let settings = (try? context.fetch(descriptor))?.first
        currencyCode = settings?.currencyCode ?? Money.defaultCurrencyCode
        partnerName = settings?.partnerName ?? ""
        appLockOn = settings?.appLockEnabled ?? false
        if let code = settings?.currencyCode {
            Money.setPreferredCurrencyCode(code)
        }
    }

    private func save() {
        do {
            try context.save()
        } catch {
            context.rollback()
            refresh()  // the fields show the stored values again
            alert = AlertMessage(title: "Couldn't save setting", message: error.localizedDescription)
        }
    }

    private func loadSampleData() {
        do {
            try SampleDataService.load(context: context)
            refresh()
            alert = AlertMessage(title: "Sample data loaded",
                                 message: "Explore the Dashboard, Recurring and Budgets. Clear it here any time.")
        } catch {
            refresh()
            alert = AlertMessage(title: "Couldn't load sample data", message: error.localizedDescription)
        }
    }

    private func clearSampleData() {
        do {
            try SampleDataService.clear(context: context)
            WidgetSnapshotService.shared.refreshNow() // WIDGET1: no sample numbers left on the widget
            refresh()
            alert = AlertMessage(title: "Sample data cleared", message: "Only your own data is left.")
        } catch {
            refresh()
            alert = AlertMessage(title: "Couldn't clear sample data", message: error.localizedDescription)
        }
    }

    private func eraseAll(hold: DataOperationGate.Hold?) {
        do {
            try BackupService.eraseAllData(context: context, hold: hold)
            // ALERT1: the alert log and learned accounts name records and accounts that are gone.
            BankAlertService.forgetAll()
            WidgetSnapshotService.shared.refreshNow() // WIDGET1: the widget forgets the erased numbers
            refresh()
            alert = AlertMessage(title: "All data erased", message: "My Private Tally is back to a fresh start.")
        } catch {
            refresh()
            alert = AlertMessage(title: "Erase failed", message: error.localizedDescription)
        }
    }

    // MARK: - Helpers

    static func currencyName(_ code: String) -> String {
        "\(code) — \(Locale.current.localizedString(forCurrencyCode: code) ?? code)"
    }

    static func currencyLabel(_ code: String) -> String {
        let name = Locale.current.localizedString(forCurrencyCode: code) ?? code
        return code == Money.localeCurrencyCode ? "\(code) — \(name) (device default)" : "\(code) — \(name)"
    }

    private func privacyRow(_ title: String, _ detail: String, _ symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}

#Preview {
    NavigationStack { SettingsView() }
        .modelContainer(PersistenceController.preview)
}
