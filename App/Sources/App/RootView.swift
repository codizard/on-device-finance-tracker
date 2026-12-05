import SwiftUI
import SwiftData
import FinanceCore
import Combine

/// Tabs: Dashboard · Transactions · (+) Add · Budgets · More.
///
/// Navigation convention (binding for feature workers): RootView wraps every tab root in its own
/// `NavigationStack`. Feature screens shown in a tab (DashboardView, TransactionListView,
/// BudgetsView, and everything pushed from MoreView) must NOT create their own NavigationStack —
/// use `.navigationTitle`, `.toolbar`, `NavigationLink`, `.navigationDestination` directly.
/// Screens presented as sheets (TransactionEntryView, editors) own their own NavigationStack.
struct RootView: View {
    enum RootTab: Hashable {
        case dashboard, transactions, add, budgets, more
    }

    @Environment(\.modelContext) private var modelContext
    @State private var selection: RootTab = .dashboard
    @State private var isPresentingEntry = false
    /// Bumped when a restore / erase replaces all data: rebuilds the Dashboard, Transactions and
    /// Budgets stacks so no pushed screen keeps a reference to a deleted record. The More stack is
    /// kept so Settings / Import-Export can show their result alert.
    @State private var dataGeneration = 0
    /// Per-tab paths, cleared together with `dataGeneration`. The stacks themselves keep their
    /// identity: re-identifying a `NavigationStack` that is a direct `TabView` child crashes UIKit
    /// ("top item belongs to a different navigation bar"), so only the root screen inside is rebuilt.
    @State private var dashboardPath = NavigationPath()
    @State private var transactionsPath = NavigationPath()
    @State private var budgetsPath = NavigationPath()
    /// More's pushed screens (value-based, `MoreRoute`). Kept across restore/erase so Settings and
    /// Import / Export can show their result.
    @State private var morePath = NavigationPath()
    @AppStorage(OnboardingGate.completedKey) private var hasCompletedOnboarding = false
    /// Menus and pickers keep the tint they were built with, so the tab roots are rebuilt (inside
    /// their stacks, like `dataGeneration`) when the accent changes — only then; it resets their
    /// scroll position and the Transactions search, which is acceptable for a rare settings change.
    @AppStorage(Theme.accentKey) private var accentRaw: String?
    private var rootIdentity: String { "\(dataGeneration)-\(accentRaw ?? "")" }
    @State private var isPresentingOnboarding = false

    // "Open in…" / share sheet / AirDrop / Mail (IMP-2): the file waits until nothing is presented
    // (`IncomingImport`), then the import flow starts over the current tab; its result line shows here.
    @StateObject private var importFlow = ImportFlowModel()
    @ObservedObject private var incoming = IncomingImport.shared
    @State private var openInResult: ImportService.ApplyResult?
    @State private var openInMessage: String?
    @State private var isConfirmingOpenInUndo = false
    /// SORT1: the "Open in…" import's rows without a category, sorted in a sheet.
    @State private var sortingImport: SortRequest?

    struct SortRequest: Identifiable {
        let id = UUID()
        let ids: Set<UUID>
    }

    var body: some View {
        // The Add tab never becomes the selection: choosing it presents the entry sheet and the
        // current tab stays selected. (Selecting Add and bouncing back to the previous tab left
        // More's pushed stack unable to push again after Back.)
        TabView(selection: Binding(get: { selection }, set: { newValue in
            if newValue == .add {
                isPresentingEntry = true
            } else {
                selection = newValue
            }
        })) {
            NavigationStack(path: $dashboardPath) {
                DashboardView().id(rootIdentity)
                    // WIDGET1: the To review widget's `financetracker://review` link.
                    .navigationDestination(for: WidgetLink.self) { _ in ReviewQueueView() }
            }
                .tabItem { Label("Dashboard", systemImage: "chart.pie.fill") }
                .tag(RootTab.dashboard)

            NavigationStack(path: $transactionsPath) { TransactionListView().id(rootIdentity) }
                .tabItem { Label("Transactions", systemImage: "list.bullet.rectangle") }
                .tag(RootTab.transactions)

            // The Add tab never shows content: choosing it presents the entry sheet (the
            // selection binding above keeps the current tab).
            Color.clear
                .tabItem { Label("Add", systemImage: "plus.circle.fill") }
                .tag(RootTab.add)

            NavigationStack(path: $budgetsPath) { BudgetsView().id(rootIdentity) }
                .tabItem { Label("Budgets", systemImage: "chart.bar.fill") }
                .tag(RootTab.budgets)

            NavigationStack(path: $morePath) { MoreView() }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .tag(RootTab.more)
        }
        .tint(Theme.accent(AccentChoice.stored(accentRaw)))
        .environment(\.accentChoice, AccentChoice.stored(accentRaw))
        .sheet(isPresented: $isPresentingEntry) {
            TransactionEntryView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataReplaced)) { _ in
            dashboardPath = NavigationPath()
            transactionsPath = NavigationPath()
            budgetsPath = NavigationPath()
            dataGeneration += 1
        }
        // A widget's own link (`financetracker://…`, WIDGET1) navigates; every other URL is a file from
        // "Open in…" and goes to the import flow exactly as before.
        .onOpenURL { url in
            if let link = WidgetLink.parse(url) { openWidgetLink(link) } else { incoming.receive(url) }
        }
        // NOTIFY1: a tapped reminder (bill → Recurring "Due now", budget → Budgets, review → To review).
        .onReceive(NotificationCenter.default.publisher(for: .reminderLinkOpened)) { _ in
            if let link = ReminderService.shared.takePendingLink() { openWidgetLink(link) }
        }
        .onChange(of: incoming.ready) { _, batch in
            guard let batch, batch.destination == .root else { return }
            incoming.ready = nil
            openInResult = nil
            openInMessage = nil
            importFlow.open(batch.urls, context: modelContext)
        }
        .importFlowPresentations(importFlow, onTransactionsImported: { result in
            openInMessage = nil
            openInResult = result
            UIAccessibility.post(notification: .announcement,
                                 argument: result.resultLine + (result.recurringLine.map { " " + $0 } ?? ""))
        }, onPositionsImported: { showOpenInMessage($0) }, onValuesImported: { showOpenInMessage($0) })
        .overlay(alignment: .bottom) { openInResultCard }
        .sheet(item: $sortingImport) { request in
            NavigationStack {
                SortUncategorizedView(only: request.ids)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { sortingImport = nil }
                                .accessibilityIdentifier("sort.done")
                        }
                    }
            }
        }
        .confirmationDialog("Undo the last import?", isPresented: $isConfirmingOpenInUndo, titleVisibility: .visible) {
            Button("Undo import", role: .destructive) { undoOpenInImport() }
                .accessibilityIdentifier("openIn.confirmUndo")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the transactions it added, and the accounts and categories it created if nothing else uses them. "
                 + "Rows you changed or marked reviewed since are kept.")
        }
        .fullScreenCover(isPresented: $isPresentingOnboarding) {
            OnboardingView {
                hasCompletedOnboarding = true
                isPresentingOnboarding = false
            }
        }
        .task {
            // DESKTOP2 "Send a file to the phone": the desktop server hands an upload to the root's
            // import flow (the preview appears over the current tab; nothing is saved until confirm).
            DesktopModel.shared.importSink = { [importFlow] request in
                MainActor.assumeIsolated { importFlow.receiveDesktopUpload(request, context: modelContext) }
            }
            // First-launch defaults (spec §5 categories + Cash account). Idempotent.
            DefaultDataSeeder.seedIfNeeded(in: modelContext)
            LaunchOptions.applyAfterSeeding(context: modelContext)
            // NOTIFY1: a reminder tapped while the app wasn't running.
            if let link = ReminderService.shared.takePendingLink() { openWidgetLink(link) }
            // First run shows onboarding; an existing user (own transactions already) skips it.
            if !hasCompletedOnboarding {
                if OnboardingGate.hasUserData(context: modelContext) {
                    hasCompletedOnboarding = true
                } else {
                    isPresentingOnboarding = true
                }
            }
            // IMP-3: leftover Inbox copies of a killed run go before any import flow starts (a file
            // handed over with this launch arrives within this second and is kept).
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            incoming.runLaunchCleanup()
            LaunchOptions.deliverAsOpenIn(LaunchOptions.openURLAtLaunch)
        }
    }

    /// WIDGET1: To review opens the review queue on the Dashboard tab; any other link just opens the app.
    /// NOTIFY1: a bill reminder opens Recurring (its "Due now" section is at the top), a budget heads-up
    /// the Budgets tab. Behind App Lock the cover stays until the user unlocks (the screen is underneath).
    private func openWidgetLink(_ link: WidgetLink) {
        switch link {
        case .review:
            selection = .dashboard
            dashboardPath = NavigationPath([WidgetLink.review])
        case .due:
            selection = .more
            morePath = NavigationPath([MoreRoute.recurring])
        case .budgets:
            selection = .budgets
            budgetsPath = NavigationPath()
        case .open:
            break
        }
    }

    private func showOpenInMessage(_ text: String) {
        openInResult = nil
        openInMessage = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// The result of an import that came in through "Open in…", where the user was (§6.2): one line,
    /// Undo, Done. Import / Export keeps "Undo last import" too.
    @ViewBuilder
    private var openInResultCard: some View {
        if openInResult != nil || openInMessage != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let result = openInResult {
                    Text(result.resultLine)
                        .accessibilityIdentifier("openIn.result")
                    if let line = result.recurringLine {
                        Text(line).font(.footnote).accessibilityIdentifier("openIn.recurringHint")
                    }
                    if let line = result.sortLine {
                        Button(line) {
                            sortingImport = SortRequest(ids: Set(result.uncategorizedIds))
                        }
                        .font(.footnote)
                        .accessibilityIdentifier("openIn.sortUncategorized")
                    }
                    if let line = result.namesLine {
                        Text(line).font(.footnote).accessibilityIdentifier("openIn.namesHint")
                    }
                } else if let openInMessage {
                    Text(openInMessage).accessibilityIdentifier("openIn.result")
                }
                HStack {
                    if let result = openInResult, result.undoAvailable, ImportService.lastUndo() != nil {
                        Button("Undo") { isConfirmingOpenInUndo = true }
                            .accessibilityIdentifier("openIn.undo")
                    }
                    Spacer()
                    Button("Done") {
                        openInResult = nil
                        openInMessage = nil
                    }
                    .accessibilityIdentifier("openIn.done")
                }
            }
            .font(.subheadline)
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
            .padding(.bottom, 60)
            .accessibilityElement(children: .contain)
        }
    }

    private func undoOpenInImport() {
        let message: String
        do { message = try ImportService.undo(context: modelContext) } catch { message = error.localizedDescription }
        openInResult = nil
        openInMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

#Preview {
    RootView()
        .modelContainer(PersistenceController.preview)
}
