import SwiftUI
import SwiftData

/// More's destinations. Value-based (`NavigationLink(value:)` + `.navigationDestination(for:)`), so
/// the More stack's path is plain data in `RootView` and new screens can be pushed by value.
enum MoreRoute: Hashable {
    case accounts, categories, recurring, reports, importExport, settings, bankAlerts, desktop, reminders
}

/// "More" tab: secondary destinations. Pushed inside the More tab's NavigationStack (RootView).
struct MoreView: View {
    var body: some View {
        List {
            Section("Money") {
                NavigationLink(value: MoreRoute.accounts) {
                    Label("Accounts", systemImage: "building.columns")
                }
                NavigationLink(value: MoreRoute.categories) {
                    Label("Categories", systemImage: "square.grid.2x2")
                }
                NavigationLink(value: MoreRoute.recurring) {
                    Label("Recurring", systemImage: "repeat")
                }
                NavigationLink(value: MoreRoute.reports) {
                    Label("Reports", systemImage: "chart.xyaxis.line")
                }
            }
            Section("Data") {
                NavigationLink(value: MoreRoute.importExport) {
                    Label("Import / Export", systemImage: "square.and.arrow.up.on.square")
                }
                NavigationLink(value: MoreRoute.settings) {
                    Label("Settings", systemImage: "gearshape")
                }
            }
            Section {
                Label("Your data stays on this iPhone.", systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("More")
        .navigationDestination(for: MoreRoute.self) { route in
            switch route {
            case .accounts: AccountListView()
            case .categories: CategoryListView()
            case .recurring: RecurringListView()
            case .reports: ReportsView()
            case .importExport: ImportExportView()
            case .settings: SettingsView()
            case .bankAlerts: BankAlertsView()
            case .desktop: DesktopView()
            case .reminders: RemindersSettingsView()
            }
        }
        // Account screens pushed from Accounts (and Settings → Accounts) by value.
        .accountDestinations()
        // MOVE1: Import / Export's "Move from another app" checklist and its "Check my move".
        .moveDestinations()
    }
}

#Preview {
    NavigationStack { MoreView() }
        .modelContainer(PersistenceController.preview)
}
