# App Store launch prep

## Final name and messaging

- **App name:** My Private Tally
- **App Store subtitle:** Private money, on your terms (28 characters; within Apple's 30-character limit)
- **Tagline / promotional text:** Your data never leaves your device.
- **Bundle identifier:** `com.codizard.financetracker` (keep stable after release)
- **Internal Xcode target and data-format names:** `FinanceTracker` (kept stable for project and backup compatibility)

The app's display name and user-facing welcome/lock screens now use **My Private Tally**. The tagline
remains exactly as chosen. App Store Connect limits the separate Subtitle field to 30 characters, so
the tagline belongs in Promotional Text while the shorter subtitle appears under the name. Apple's
[App Store Connect reference](https://developer.apple.com/help/app-store-connect/reference/app-information/app-and-compliance-information)
documents the 30-character name and subtitle limits.

## Current status

- The iOS Simulator build previously succeeded with Xcode 27.1. This is a compile/build check only;
  it does not replace a device smoke test, the test suite, or a signed distribution archive.
- The App Store icon is present at 1024 × 1024 and included in the asset catalog.
- Apple Developer Program enrollment was previously reported as under review. Confirm its current
  status before creating the App Store Connect record.

## Store listing draft

- **Name:** My Private Tally
- **Subtitle:** Private money, on your terms
- **Promotional text:** Your data never leaves your device.
- **Description:**

  Track everyday spending, income, bills, budgets, accounts and investments in one place. Add
  transactions yourself, scan receipts on your device, or import a file from another finance app.
  Review spending with clear reports, search and recurring reminders.

  Your records stay in the app on your device. My Private Tally has no account, bank connection,
  analytics or app server. Export a CSV or a full backup when you choose. Device backups may include
  app data, depending on your iPhone backup settings.

  **Features**

  - Record expenses, income and transfers
  - Organize accounts, categories and monthly budgets
  - Track recurring bills and reminders
  - Scan receipts with on-device text recognition
  - Import transactions from supported files
  - Search transactions and review spending reports
  - Export transactions or back up and restore your records
  - Protect the app with Face ID, Touch ID or device passcode

- **Keywords:** Draft after the listing is entered; avoid repeating words already in the title or subtitle.
- **Category:** Finance (confirm in App Store Connect).

## Still needed before submission

1. Confirm name availability in App Store Connect and complete any desired trademark screening.
2. The privacy policy is published at
   <https://codizard.github.io/finance-tracker-privacy/>. Its source page is `privacy-site/index.html`
   and the longer technical policy remains in `docs/PRIVACY.md`. Add a support contact after one is
   chosen.
3. After enrollment approval, finish App Store Connect details: app record, privacy questionnaire,
   age rating, support contact and URL, review notes, availability and pricing.
4. **Draft screenshots captured:** `design/AppStoreScreenshots/` contains six 1320 × 2868 simulator
   captures using in-memory sample data. Review or refresh them against the final release build before
   uploading to the listing.
5. Complete a final smoke test on the physical iPhone and run the full test suite, then create and
   inspect the signed distribution archive before uploading it.
