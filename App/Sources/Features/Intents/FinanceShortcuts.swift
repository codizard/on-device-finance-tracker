import AppIntents

/// Zero-setup Siri / Shortcuts / Spotlight phrases. Every phrase must contain `\(.applicationName)`.
/// Phrases cannot interpolate the Double amount (only AppEntity / AppEnum parameters may appear in
/// a phrase), so Siri asks for it via the parameter's request dialog.
///
/// Apple allows at most 10 app shortcuts: 3 + ASK1's 6 = 9 (one left). ASK1's category / account
/// phrases list the user's names (`FinanceTrackerApp` calls `updateAppShortcutParameters()`).
struct FinanceShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogExpenseIntent(),
            phrases: [
                "Log an expense in \(.applicationName)",
                "Add expense to \(.applicationName)",
                "Add an expense in \(.applicationName)",
                "Log spending in \(.applicationName)",
            ],
            shortTitle: "Log Expense",
            systemImageName: "plus.circle"
        )
        // ALERT1: used by the user's own automations (Messages from the bank, Wallet transactions).
        AppShortcut(
            intent: AddBankAlertIntent(),
            phrases: [
                "Add a bank alert to \(.applicationName)",
                "Add bank alert to review in \(.applicationName)",
            ],
            shortTitle: "Add Bank Alert",
            systemImageName: "text.bubble"
        )
        AppShortcut(
            intent: AddWalletTransactionIntent(),
            phrases: [
                "Add a Wallet transaction to \(.applicationName)",
                "Add Wallet transaction to review in \(.applicationName)",
            ],
            shortTitle: "Add Wallet Transaction",
            systemImageName: "wallet.pass"
        )
        // ASK1 "Ask My Private Tally" (read-only answers; need an unlocked iPhone).
        AppShortcut(
            intent: AskSpentThisMonthIntent(),
            phrases: [
                "How much have I spent this month in \(.applicationName)",
                "How much have I spent in \(.applicationName)",
                "What have I spent this month in \(.applicationName)",
                "How much have I spent on \(\.$category) in \(.applicationName)",
            ],
            shortTitle: "Spent This Month",
            systemImageName: "chart.bar"
        )
        AppShortcut(
            intent: AskBudgetLeftIntent(),
            phrases: [
                "How much is left in my \(\.$category) budget in \(.applicationName)",
                "What's left in my \(\.$category) budget in \(.applicationName)",
                "How much is left in my budget in \(.applicationName)",
            ],
            shortTitle: "Budget Left",
            systemImageName: "chart.pie"
        )
        AppShortcut(
            intent: AskNetWorthIntent(),
            phrases: [
                "What's my net worth in \(.applicationName)",
                "What is my net worth in \(.applicationName)",
            ],
            shortTitle: "Net Worth",
            systemImageName: "banknote"
        )
        AppShortcut(
            intent: AskAccountBalanceIntent(),
            phrases: [
                "What's my balance in \(\.$account) in \(.applicationName)",
                "What's my \(\.$account) balance in \(.applicationName)",
                "What's my balance in \(.applicationName)",
            ],
            shortTitle: "Account Balance",
            systemImageName: "building.columns"
        )
        AppShortcut(
            intent: AskBillsThisWeekIntent(),
            phrases: [
                "What bills are due this week in \(.applicationName)",
                "Which bills are due in \(.applicationName)",
            ],
            shortTitle: "Bills This Week",
            systemImageName: "calendar"
        )
        AppShortcut(
            intent: AskToReviewIntent(),
            phrases: [
                "How many transactions are to review in \(.applicationName)",
                "What's to review in \(.applicationName)",
            ],
            shortTitle: "To Review",
            systemImageName: "tray"
        )
    }
}
