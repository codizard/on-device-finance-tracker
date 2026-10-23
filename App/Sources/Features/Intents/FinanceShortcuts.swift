import AppIntents

/// Zero-setup Siri / Shortcuts / Spotlight phrases. Every phrase must contain `\(.applicationName)`.
/// Phrases cannot interpolate the Double amount (only AppEntity / AppEnum parameters may appear in
/// a phrase), so Siri asks for it via the parameter's request dialog.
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
    }
}
