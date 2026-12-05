import Foundation
import SwiftData

/// Whether the first-run onboarding should be shown. Kept out of the view so RootView's change is
/// one line of logic. Not actor-isolated (called from RootView's `.task`).
enum OnboardingGate {
    /// `@AppStorage` key. Set once onboarding finishes, or immediately for an existing user.
    static let completedKey = "hasCompletedOnboarding"

    /// An install that already has the user's own transactions (an upgrade from v0.1, or a restored
    /// backup) skips onboarding. So does one with an own account besides the seeded "Cash": onboarding
    /// saved the first account and the app was killed before it was marked complete (F1) — offering
    /// the first-account step again would add it twice.
    static func hasUserData(context: ModelContext) -> Bool {
        let transactions = (try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []
        if transactions.contains(where: { !$0.isSample }) { return true }
        let accounts = (try? context.fetch(FetchDescriptor<AccountRecord>())) ?? []
        return accounts.contains { !$0.isSample && !isSeededCash($0) }
    }

    /// The account `DefaultDataSeeder` creates on every install.
    private static func isSeededCash(_ account: AccountRecord) -> Bool {
        account.name == "Cash" && account.typeRaw == "cash"
    }
}
