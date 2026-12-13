# Changelog

All notable changes to Finance Tracker are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project aims to follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

Private, on-device money tracking for iPhone (iOS 17+): SwiftUI and SwiftData,
no accounts, no analytics, no network calls except the user's own paired,
Wi-Fi-only "Open on Desktop" server. The data stays on the user's devices.

### Changed

- **Clearer charts.** Account balances split into Cash & cards, Investments,
  and Property & loans, each on its own scale. This month is marked "so far".
  Charts start at your first month of data. A "Leave out Housing" switch
  appears when one category is most of your spending. Year at a glance has an
  income vs spending chart, Month in review shows a bar per category, and
  Net worth help is one line with the rest behind an info button. Trend uses
  the same Period menu as the other reports.
- **Pre-launch polish.** A smaller floating Add button; Scan Receipt and the
  spending-vs-last-month numbers no longer break at the largest text sizes; a
  filled Scan Receipt button in dark mode. Onboarding keeps Continue in view on
  the currency list and returns to the step that failed instead of finishing.
  Save is off with a clear message when there is no account. Reports: a
  balance list for a single month, Net Worth opens on the last 12 months,
  "Cash" fits the picker, distinct colours for up to 10 accounts, no "month in
  review" for an empty month. Removing a budget and archiving a parent
  category ask first; restoring a parent brings back its subcategories. One
  name, "Mark Reviewed", for the review action. Clearer Recurring
  suggestions, matching Settings titles, a one-line Currency value, and a calm
  read-only screen instead of a crash when the data can't be opened.

### Added

- **Interactive reports.** Tap any Reports chart to see that month
  or category. Spending over time is stacked by your largest categories, and
  a picked month or slice links straight to its transactions. The "By month"
  rows pick the same month, so it also works with VoiceOver.
- **Fast expense entry.** Log an expense in three taps plus the amount; scan a
  paper receipt to fill the merchant, amount, and date for the user to confirm.
- **Accounts for a household.** Record spending and income for Me, Partner, or
  Joint on one phone, and view totals together or per person.
- **Import from a bank or another app.** Read CSV, OFX, QFX, QIF, and Excel
  files, plus budget, balance, and holdings files, with a preview before
  anything is saved. Duplicate bank rows are detected and flagged, never
  dropped silently.
- **Clean up merchant names.** Turn raw statement text into readable names in
  the import preview, or in bulk from the transactions list.
- **Sort uncategorized transactions.** Group leftover transactions by merchant
  and suggest a category from the user's history or the name, biggest pile
  first, with one tap to file a whole group.
- **Bulk edit.** Change the category, account, or merchant of many
  transactions at once, with undo.
- **Budgets.** Set monthly budgets, import them from a file, or suggest them
  from the last three months of spending.
- **Reports and insights.** Monthly spending, comparisons to last month,
  net worth, subscriptions, cash-ahead, and plain-language insights.
- **Recurring bills and income.** Track repeats, see what is due, and mark bills
  paid or skipped.
- **Home Screen and Lock Screen widgets.** Spending this month, budgets,
  transactions to review, and the next bill, read from a snapshot the app
  writes (the widget never opens the store or the network).
- **Reminders on this iPhone.** Opt-in local reminders for bills due, budgets
  running low, and items to review. Names and amounts are hidden while App Lock
  is on.
- **Ask Finance Tracker.** Read-only Siri, Shortcuts, and Spotlight answers for
  spending this month, budget left, net worth, an account balance, bills this
  week, and the count to review. A locked phone asks to unlock first.
- **Open on Desktop.** Pair a desktop browser over Wi-Fi to read the data and
  reports on the big screen. The server is foreground-only, TLS-secured, paired
  by an 8-digit code, and makes no outgoing or background connections.
- **Send a file from the desktop browser to the phone.** Pick one file in the
  paired browser and send it to the phone's import preview; nothing is saved
  until the user confirms on the phone.
- **Backups and restore.** Manual and automatic backups to a user-chosen folder,
  with integrity checks on restore and retention that never deletes backups the
  user placed in the folder themselves.
- **App Lock.** Face ID / passcode lock, with sensitive details hidden from
  widgets, reminders, and Siri answers while locked.
- **Privacy manifest.** `PrivacyInfo.xcprivacy` declares no tracking, no data
  collected, and the required-reason APIs the app uses (file timestamps, disk
  space, user defaults), all for the app's own files and settings.

[Unreleased]: https://keepachangelog.com/en/1.1.0/
