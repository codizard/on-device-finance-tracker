import Foundation
import SwiftData

/// Whether the first-run onboarding should be shown. Kept out of the view so RootView's change is
/// one line of logic. Not actor-isolated (called from RootView's `.task`).
enum OnboardingGate {
    /// `@AppStorage` key. Set once onboarding finishes, or immediately for an existing user.
    static let completedKey = "hasCompletedOnboarding"

    /// An install that already has the user's own transactions (an upgrade from v0.1, or a restored
    /// backup) skips onboarding.
    static func hasUserData(context: ModelContext) -> Bool {
        let transactions = (try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []
        return transactions.contains { !$0.isSample }
    }
}
