# My Private Tally

A personal finance tracker for iPhone that keeps everything on the device. You record expenses,
income and transfers by hand (or by photographing a receipt), and the app gives you balances,
budgets, recurring bills, search and reports. There is no account, no bank sync, no server and no
network code: your data lives in the app's sandbox, and you get it out whenever you like as a CSV
or a full backup folder. UX is modelled on Monarch (dashboard, one transaction list, recurring,
budgets, reports); none of Monarch's cloud features are copied.

Tenets (from `docs/personal_finance_tracker_spec_v0_1.pdf`):

- Privacy first: no analytics, no SDKs, no network calls. OCR runs on device.
- Offline first: every feature works in airplane mode.
- The user owns the data: CSV export and a complete, human-readable backup at any time.
- Free, with zero third-party dependencies.
- Local by default: nothing is synced (SwiftData store has CloudKit explicitly off).
- Low friction: an expense takes three taps plus typing the amount.
- Everything needed to build it is in this repo.

## Status

Builds and runs on a Mac (verified with Xcode 27 on the iOS 18.2 simulator): FinanceCore, app unit
tests and UI tests are all green via `scripts/verify.sh`. Development is agent-driven: start with
`docs/SESSION_HANDOFF.md` (state, pending tasks, learnings — start of every session),
`docs/AGENT_GUIDE.md` (the loop, commands, test hooks, sign-off) and `docs/PRODUCT.md` (principles,
decisions, backlog). `docs/HANDOFF.md` keeps the device-only smoke test (camera, Face ID, Siri).

## What's new in 0.2.0

- First-run onboarding: pick a currency, add your main account with its opening balance, then
  start empty or explore with six months of sample data.
- Sample data you can load and clear from Settings at any time; clearing removes only the sample
  items, and sample data is never written to a backup.
- Recurring suggestions: the app spots likely bills, subscriptions and paychecks in your history
  and offers to add them as a reminder or auto-create rule, or to dismiss them.
- Bill calendar: a month grid of upcoming recurring items in Recurring (List | Calendar).
- Review queue: transactions you didn't enter yourself (auto-created by a rule, imported from CSV,
  or logged by the shortcut) are flagged for a quick check, one card at a time.
- "Spending vs last month" on the Dashboard: this month so far against the same days of last month.
- "Log Expense" shortcut for Siri, the Shortcuts app and the Action Button. It runs on the device
  without opening the app, and if the app is open the new row appears right away.
- Accessibility pass: VoiceOver labels and values (including chart marks), Dynamic Type, and
  status shown with text or symbols, not colour alone.

## Features (as built)

- First run: onboarding (currency, first account, start empty or with sample data). Skipped
  automatically when the store already holds your own transactions (an upgrade or a restore).
- Accounts: checking, savings, credit card, cash, investment, other; opening balance (credit cards
  go negative for money owed); archive instead of delete. A "Cash" account is created on first launch.
  Each account belongs to Me, your partner or Joint (set the partner's name in Settings); once a
  household has a partner or joint account, Dashboard, Transactions and Reports get an
  Everyone · Me · Partner filter.
- Categories: two levels (parent > child) with SF Symbol and colour; seeded with the spec's defaults
  plus an Income group; archive instead of delete.
- Transactions: expense, income, transfer between accounts; merchant, notes, `#tags`, receipt photo.
  Entry form focuses the amount first, suggests merchants from history, and picking a merchant
  pre-fills its last category and account. A first-time merchant gets a suggested category from
  on-device keyword rules (e.g. "Shell" → Gas), marked as a suggestion until you pick one. Last-used account/category are remembered.
- Dashboard: this month's income / expense / net, "N transactions to review" (when any are
  flagged), spending vs the same days of last month, upcoming recurring items (14 days), top
  spending categories, budgets, net worth and account balances, and a "Scan Receipt" button.
- Recurring: weekly, biweekly, twice a month (e.g. the 15th and the last day), monthly, quarterly, yearly or custom (every N days/weeks/months),
  optional end date. "Auto-create" records transactions when due (on launch and whenever the app
  becomes active); "Remind me" (the default) lists due items to mark paid or skip, oldest first.
  Rules can be paused. A "Suggested" section lists likely recurring items found in your history
  (add as reminder, add as auto-create, or dismiss; dismissed ones stay hidden). A List | Calendar
  toggle shows a month grid of bills; tap a day to see what is due.
- Review: recurring auto-created, CSV-imported and shortcut-logged transactions are flagged
  "needs review". The review queue (from the Dashboard card) steps through them oldest first:
  Looks Good, Edit, or Delete, plus Mark All Reviewed. The Transactions list has an
  All | Needs Review filter and a leading swipe to flag or clear a row; saving a transaction in the
  entry form clears its flag.
- Log Expense shortcut (App Intents): "Log an expense in My Private Tally" asks for an amount and an
  optional merchant, uses that merchant's last category and account (else your last-used account),
  saves it on the device and flags it for review.
- Budgets: monthly limit per category; a parent's budget includes its children. Under / approaching
  (80%+) / over states, browsable month by month.
- Search in the Transactions list: free text plus `>100`, `<50`, `20..80`, `=24.82`, `#tag`,
  `account:`, `category:`, `type:`, `2026-10`, `after:`/`before:`, quoted phrases. A "Search Tips"
  screen documents the syntax.
- Reports (Swift Charts): spending by category (with drill-down), spending over time, income vs
  expense, account balances, net worth; periods from this month to the last 12 months.
- Receipts: "Scan Receipt" (Dashboard, or the row under the amount in the entry form) → camera or
  Photos pick → on-device text recognition (Vision) → every field you haven't typed is filled
  (amount, merchant, date; category and account from that merchant's history) and the form says what
  was filled → Save. Editing a saved transaction offers "Use Receipt Values" instead of overwriting.
  Images stored as JPEG with complete file protection.
- Import / export: CSV export of all transactions; CSV import (this app's format, Monarch, Mint)
  with a preview, auto-created accounts/categories and a list of skipped rows.
- Backup / restore: a folder with `backup.json` and the receipt photos, saved anywhere in Files;
  restore replaces all data after confirmation. Everything is read and staged before any record is
  deleted, and the old receipt photos are swapped out only at the end. Sample data is left out of
  backups.
- Settings: display currency, optional Face ID / Touch ID / passcode lock, load / clear sample
  data, record counts, a privacy summary, and "Erase all data" (two confirmations).
- App lock and app-switcher privacy cover drawn in their own window above everything, including
  an open sheet.
- Accessibility: VoiceOver labels and values on rows, cards and chart marks; Dynamic Type
  (large amounts and icons scale with `@ScaledMetric`); budget and review states use text or
  symbols as well as colour.

Formats are specified in `docs/DATA_FORMAT.md`; data handling in `docs/PRIVACY.md`.

## Repository layout

```
project.yml                 XcodeGen spec (sources are globbed directories; no checked-in .xcodeproj)
Packages/FinanceCore/       SwiftPM package, Foundation only, builds and tests on Linux and macOS
  Sources/FinanceCore/      Domain, Balances, Budgets, Recurrence, Search, Reports, ImportExport,
                            Receipts (parser), Suggestions (merchant history), Detection
                            (recurring suggestions), Comparisons (vs last month), SampleData, Support
  Tests/FinanceCoreTests/   XCTest suite
App/
  Sources/App/              @main app, tab root, More menu, app-lock wiring
  Sources/Persistence/      SwiftData @Model records, mapping to FinanceCore types, default seeding,
                            the shared ModelContainer
  Sources/Features/         one folder per screen group (incl. Onboarding, Review, Intents)
  Sources/Services/         RecurringProcessor, BackupService, CSVImportService, SampleDataService,
                            ReceiptStore, OCRService, AppLock
  Sources/Shared/           money formatting, amount field, small reusable views
  Resources/                asset catalog (AppIcon has no artwork yet)
  Tests/                    app unit tests (Mac only)
  UITests/                  UI tests with screenshot export (Mac only)
  TestFixtures/             receipt photos used by unit and UI tests (real OCR)
docs/                       AGENT_GUIDE, PRODUCT, ARCHITECTURE, DATA_FORMAT, PRIVACY, HANDOFF, PM_PLAN, spec PDF
scripts/verify.sh           Mac gate: tenet check, core tests, app tests, UI tests
scripts/ui-test.sh          UI tests + screenshots to .build/ui-snaps/latest
scripts/verify-linux.sh     FinanceCore tests + `swiftc -parse` of every app file
```

All business logic is in `FinanceCore`; the app layer maps SwiftData records to FinanceCore value
types and renders them. `docs/ARCHITECTURE.md` is the design contract.

## Build and run on a Mac

Requirements: macOS with Xcode 15 or later (iOS 17 SDK), an iOS 17+ simulator or iPhone, and
Homebrew.

```sh
brew install xcodegen
xcodegen generate
open FinanceTracker.xcodeproj
```

Pick the `FinanceTracker` scheme and an iPhone simulator, then Run. To run on a device, set your
signing team on the `FinanceTracker` target (bundle id `com.codizard.financetracker`). Re-run
`xcodegen generate` after adding or removing files; the generated project is git-ignored.

App unit tests (`App/Tests`) run with Product > Test in Xcode.

## Run the core tests (Linux or Mac)

```sh
scripts/verify-linux.sh          # FinanceCore `swift test` + syntax check of all app files
# or just the tests:
cd Packages/FinanceCore && swift test
```

`verify-linux.sh` reads the toolchain path from `~/tools/swift/BIN_PATH.txt` (or `$SWIFT_BIN`) and
puts temporary files under `.build/tmp`. On a Mac with Xcode, `swift test` works as is.
