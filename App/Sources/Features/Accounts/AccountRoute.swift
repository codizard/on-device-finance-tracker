import SwiftUI

/// Value-based routes to the account screens. Registered on the More stack (`MoreView`) and the
/// Dashboard stack (`DashboardView`) with `.accountDestinations()`, so both push the same screens.
/// Carries ids, never records: More's stack survives a restore (`RootView`), so screens look the
/// account up.
enum AccountRoute: Hashable {
    case list
    case detail(UUID)
    case transactions(UUID)
    /// Every holding of the account's latest imported value ("Show all N", portfolio P2).
    case holdings(UUID)
}

extension View {
    func accountDestinations() -> some View {
        navigationDestination(for: AccountRoute.self) { route in
            switch route {
            case .list: AccountListView()
            case .detail(let id): AccountDetailView(accountId: id)
            case .transactions(let id): AccountTransactionsView(accountId: id)
            case .holdings(let id): HoldingsListView(accountId: id)
            }
        }
    }
}
