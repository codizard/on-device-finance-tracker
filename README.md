# Finance Tracker

A finance tracker that lets you track your net worth, expenses, budgets without any API
integrations. It runs fully local on device. You don't need to worry about your data being sent
anywhere outside the device.

## Features

- Expenses, income and transfers in a few taps; merchant and category suggestions from your own
  history; scan a receipt (on-device text recognition) to fill the form.
- Accounts (checking, savings, credit card, cash, investment) with balances and net worth; accounts
  can belong to you, a partner or both, with an Everyone / Me / Partner filter.
- Investments: dated values per account, and holdings read from a brokerage positions file.
- Budgets per category, recurring bills and income (reminders or auto-create), a bill calendar,
  suggestions for likely recurring items.
- A Dashboard you can arrange, reports (Swift Charts), search with filters (`>100`, `#tag`,
  `account:`, dates), a review queue for entries you didn't type yourself.
- Import from other apps, banks and spreadsheets (CSV, "Open in…", paste), with a preview, no
  doubles and Undo; CSV export and a complete backup folder you can restore.
- Light / Dark appearance and accent colours, Face ID lock, a "Log Expense" Siri shortcut,
  VoiceOver and Dynamic Type support.
- No account, no developer-hosted server, no analytics, no third-party code. The optional Open on
  Desktop feature serves your data only to a paired browser on the same Wi-Fi while its screen is
  open; it does not use the internet. Every other feature works in airplane mode.

## Build and run

Requirements: a Mac with Xcode 15 or later (iOS 17 SDK), an iOS 17+ simulator or iPhone, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate            # writes FinanceTracker.xcodeproj (git-ignored)
open FinanceTracker.xcodeproj
```

Pick the `FinanceTracker` scheme and an iPhone simulator, then Run. To run on a device, set your
signing team on the `FinanceTracker` target (and your own bundle id). Re-run `xcodegen generate`
after adding or removing files.

Tests: `scripts/verify.sh` runs the full gate (tenet checks, core tests, data-safety tests, app and
UI tests) on a Mac; `cd Packages/FinanceCore && swift test` runs the core tests (also on Linux).

## Docs

- `docs/PRIVACY.md` — what data exists, where it lives, what is never sent.
- `docs/DATA_FORMAT.md` — CSV, import formats and the backup folder.
- `docs/ARCHITECTURE.md` — design contract and how the code is built.
- `docs/PRODUCT.md` — principles, decisions and backlog.
- `docs/GUARDRAILS.md` — the data-safety rules and the tests that enforce them.
- `docs/HANDOFF.md` — manual checks on a device.
- Development is agent-driven: start with `docs/SESSION_HANDOFF.md` and `docs/AGENT_GUIDE.md`.
