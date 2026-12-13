# App Store launch prep

## Release identity

- **App Store name and iPhone display name:** My Private Tally
- **Bundle identifier:** `com.codizard.financetracker`
- **Widget bundle identifier:** `com.codizard.financetracker.widget`
- **App Group:** `group.com.codizard.financetracker` (must be enabled for the developer team)
- **Subtitle:** Private money, on your terms
- Keep the internal Xcode target and data-format names (`FinanceTracker`) stable.

The bundle ID and related App Group, Keychain, and reminder identifiers have been aligned with the
launch identity. Do not upload a build until the Apple Developer account confirms that this App ID
and App Group are available to the intended team. A bundle ID cannot be changed after the first
build is uploaded to App Store Connect.

## Current readiness

- The 1024 × 1024 App Store icon is present in the asset catalog.
- Six draft screenshots are in `design/AppStoreScreenshots/` at 1320 × 2868 pixels. They show the
  older release candidate and need to be reviewed or recaptured from the final build.
- `project.yml` is the current project specification and includes the app and widget targets. The
  generated `FinanceTracker.xcodeproj` is ignored by Git; regenerate it with `xcodegen generate`
  before building or archiving.
- A Release iOS Simulator build succeeded for the app and embedded widget. No tests, signed Release
  archive, or physical-device checks have been run in this release pass.
- Developer Program enrollment and App Store Connect access must be confirmed in the account.

## Store listing draft

- **Name:** My Private Tally
- **Subtitle:** Private money, on your terms
- **Promotional text:** Private money tracking, kept on your iPhone. Pair a browser on your Wi-Fi only when you choose.
- **Category:** Finance (confirm in App Store Connect).
- **Description:**

  Keep track of everyday spending, income, bills, budgets, accounts, investments, and household
  finances in one place. Add transactions, scan receipts on your iPhone, or import supported files
  from banks and other finance apps. Preview imports and review possible duplicates before saving.

  Set budgets, track recurring bills and subscriptions, and use reports and insights to understand
  spending and net worth. Clean up merchant names, sort uncategorized transactions, or edit many
  transactions together.

  **Private by default**

  - No sign-in, bank connection, advertising, analytics, or developer cloud service.
  - Your records stay on your iPhone unless you choose to export or back them up to a folder.
  - Optional Open on Desktop pairs one browser on your Wi-Fi while the feature is open. The
    connection is encrypted and does not use the internet. The paired browser can also send one
    file to the iPhone to preview an import, which you confirm on the iPhone before anything is saved.
  - Widgets, reminders, Siri, and Shortcuts use your data on your devices. App Lock hides sensitive
    amounts from widgets and reminders.
  - Export transactions as CSV or create a full backup when you choose.

  My Private Tally is a personal tracking tool. It does not connect to financial institutions or
  provide financial, investment, tax, or lending services.

- **Keywords:** Draft after the final title/subtitle are entered; avoid repeating words already in
  those fields.
- **Support URL and review contact:** Not set. Choose a public support page with a working contact
  channel and provide the App Review contact details in App Store Connect.
- **Privacy policy URL:** `https://codizard.github.io/finance-tracker-privacy/`. The source at
  `privacy-site/index.html` was updated for the current feature set; verify that this URL serves the
  current text before submitting.
- **Privacy answers:** Review the App Privacy questionnaire against the final build and policy.
  The app has no analytics or developer-hosted data service, but optional user-chosen backups can
  use iCloud Drive or another Files provider, and Open on Desktop shares data with the paired browser
  on the local network.
- **Export compliance:** `ITSAppUsesNonExemptEncryption` is set to `false` (Info.plist / `project.yml`),
  which is correct: the app uses only standard, Apple-provided encryption — HTTPS/TLS for the Open on
  Desktop connection (a self-signed certificate and ECDSA signing via Apple's Security and CryptoKit
  frameworks) and Apple's authentication for App Lock. It implements no proprietary or non-standard
  cryptography, so it qualifies for the export-compliance exemption.

## Remaining before submission

1. Confirm the Apple Developer Program membership, App Store Connect access, the `com.codizard`
   App ID, and the `group.com.codizard.financetracker` capability for the same team.
2. Choose and publish the support contact page, including an email or another working contact
   channel. Confirm the privacy-policy URL is publicly accessible and add its link in App Store
   Connect.
3. Regenerate `FinanceTracker.xcodeproj` from `project.yml`; confirm signing, capabilities, version
   and build number, and the embedded widget extension.
4. Run the full verification gate, then test a Release build on a physical iPhone. Include checks for
   import, restore/backup, App Lock, widgets, reminders, bank alerts, and local-network desktop
   pairing. Export a backup before testing migrations on any device with data.
5. Capture and review screenshots from that final build. Upload at least one valid iPhone screenshot;
   the current 1320 × 2868 drafts are valid large-display dimensions, but their content is from the
   older build. This app targets iPhone only, so no iPad screenshots are planned.
6. Create the App Store Connect record, fill in age rating, category, pricing/availability, privacy
   answers, export compliance, review notes, and the required review contact. Describe the app as a
   local personal tracker; it does not offer bank, lending, or investment services.
7. Archive and inspect the signed build, upload it, choose the uploaded build in the version record,
   and complete the required metadata. Add for Review does not send it to Apple; the final Submit for
   Review action is a separate step.

The repository contains no App Store Connect integration, so metadata, screenshots, compliance
answers, and the final review submission must be handled in App Store Connect.
