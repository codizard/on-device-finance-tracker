# Privacy

Short version: the app has no account, no server, no analytics and no network code. Everything you
enter stays in the app's sandbox on your iPhone until you export it yourself.

## What data exists

- Accounts (name, type, opening balance), categories, transactions (date, amount, type, merchant,
  category, account, notes, tags, and a "needs review" flag), recurring rules and budgets, and the
  values you record for investment accounts (date, amount, optional note). The app never fetches
  prices or connects to a broker: values come only from what you enter or from a positions file you import. Records
  created by "Explore with sample data" also carry a sample marker.
- Holdings read from a positions file you import (symbol, name, shares, price, value, and the
  cost basis when the file has it). The file is read **once**, where it is (Files / iCloud Drive),
  and is **never copied** into the app. Of a brokerage account number only the **last 4
  characters** are kept (`"fidelity:5678"`, to recognise the account next time); the preview shows
  only "…5678". Files over 5 MB are refused before they are read.
- Transactions, accounts and categories you import from a file ("Import a file…", "Open in…" from
  Mail, Files or AirDrop, or onboarding's "Bring my data": an export from Monarch, Mint or this app,
  one or several files, optionally with a Monarch balances file for starting balances). A file from
  Files is read **once**, where it is, and **never copied** into the app. When iOS hands the app a
  file from Mail, AirDrop or Messages it puts a copy in the app's own `Documents/Inbox` folder; the
  app deletes that copy right after reading it (also when it can't be read), and deletes any copy
  left there by an interrupted run the next time it starts (never a file that is about to be
  imported). Only the rows you import are stored, as ordinary transactions. Files over 20 MB are
  refused before they are read. Category names are matched to yours on the device with a fixed
  table; nothing is looked up anywhere. For "Undo last import" the app keeps one small note in `UserDefaults`
  (`importUndo`): the import's time, the file name, the number of rows, the ids of the accounts it
  touched, and the accounts and categories it created with their fields — never the file's rows,
  descriptions, notes or account numbers. It is replaced by the next import and removed by Undo,
  restore, erase and Clear sample data. (`importAccountMap` / `importLayouts` are reserved names
  for later iterations; nothing is written under them yet.)
- Receipt photos you attach, and the text read from them.
- Settings: display currency, whether the app lock is on, and the last-used account and category
  (to pre-fill the entry form).
- Two small app preferences: whether onboarding has been completed, and the ids of recurring
  suggestions you dismissed (merchant name plus type, e.g. `netflix|expense`).

Nothing else is collected: no device identifiers, no usage data, no crash reports, no logs.

## Where it lives

| Data | Location | Protection |
|------|----------|------------|
| All records | SwiftData store named `FinanceTracker`, SwiftData's default location in the app's `Library/Application Support` | iOS default data protection for app files (encrypted at rest; class not overridden by the app) |
| Receipt photos | `Library/Application Support/Receipts/<uuid>.jpg` | `NSFileProtectionComplete`: unreadable while the device is locked |
| Display currency (copy) | `UserDefaults` key mirroring the stored setting | iOS default |
| Onboarding done, dismissed suggestions | `UserDefaults` (`hasCompletedOnboarding`, `dismissedRecurringSuggestionIds`) | iOS default |
| Person filter, appearance, accent colour and Dashboard layout | `UserDefaults` (`personFilter`, `appearance`, `accentColor`, `dashboardLayout` — which cards show, in which order); display preferences only, not in backups | iOS default |
| The last import's undo note | `UserDefaults` (`importUndo`): ids, counts, file names, created accounts/categories; no file rows; not in backups | iOS default |
| A file iOS handed over (Mail, AirDrop) | `Documents/Inbox/` copy, deleted right after it is read (or at the next launch) | iOS default |

The SwiftData store is configured with `cloudKitDatabase: .none`, so nothing syncs to iCloud.

The app does not exclude its files from the system's own device backup. If you have iCloud Backup
or Finder/iTunes backups turned on, iOS includes this app's data in those backups, as it does for
any app; that is Apple's backup, not something the app sends.

`App/Resources/PrivacyInfo.xcprivacy` declares the app-only `UserDefaults` use and file metadata
access needed for its private import inbox and files the user selects. It declares no collected
data and no tracking, matching the app's on-device-only behavior.

## Nothing is transmitted

There is no networking code. This was checked (again for 0.2.0) by searching every Swift file in
`App/` and `Packages/` (sources and tests), plus `project.yml` and `Package.swift`, for
`URLSession`, `URLRequest`, `NWConnection`/`NWPathMonitor`, `import Network`, `CFNetwork`,
`WKWebView`, `SFSafariViewController`, `openURL`, `http://`/`https://`, sockets,
`MultipeerConnectivity` and CloudKit APIs. There are no matches; the only related text is a code
comment about a possible future CloudKit option. The complete set of imported frameworks is
Foundation, SwiftUI, SwiftData, UIKit, Charts, Combine, Vision, ImageIO, LocalAuthentication,
PhotosUI, UniformTypeIdentifiers and AppIntents (plus XCTest in tests), and the local
`FinanceCore` package. There are no third-party dependencies, no SDKs and no entitlements beyond
the defaults.

Every feature works in airplane mode.

## Siri and Shortcuts

The "Log Expense" shortcut (Siri, the Shortcuts app, the Action Button) is an App Intent inside the
app itself. It runs on the iPhone, in the app's own process, and writes the expense into the same
local store as everything else; nothing is sent anywhere by the app. What it receives is only what
you give it: an amount and an optional merchant name. Its reply repeats those two values and never
reads out balances or other transactions. If you speak to Siri, the speech recognition is Apple's
and follows Apple's Siri privacy settings, not this app's. The shortcut does not ask for Face ID
even when the app lock is on: it can add an expense, but cannot show you any existing data.

## Sample data

"Explore with sample data" (onboarding, or Settings) generates six months of made-up accounts,
transactions, bills and budgets on the device from a fixed seed; it contains no real person's data
and nothing is downloaded. Sample records are marked so that "Clear sample data" removes only
them, and they are never included in a backup.

## Permissions the app asks for

- Camera: only when you choose "Take Photo" to scan a receipt.
- Photo library: the Photos picker (`PhotosPicker`) runs outside the app and hands over only the
  photo you pick; the usage string is declared in case iOS asks.
- Face ID: only if you turn on the app lock.

## Receipt text recognition

Receipt text is read with Apple's Vision framework (`VNRecognizeTextRequest`, accurate level), which
runs on the device. The app then guesses amount, merchant and date locally (`FinanceCore`
`ReceiptParser`) and suggests a category and account from your own history. The image is
downscaled to at most 2000 px, saved as described above, and the recognised text is stored with
the transaction.

## App lock

Settings > App Lock turns on "Require Face ID" (or Touch ID / passcode, depending on the device).
It uses `LocalAuthentication` with the device-owner policy, so a failed or unavailable biometric
falls back to the device passcode. The app locks when it goes to the background and asks again on
return. Biometric data is handled entirely by iOS; the app only receives success or failure. The
lock cannot be enabled, and is never enforced, on a device that cannot authenticate at all, and
turning it on requires one successful authentication first, so you cannot lock yourself out.

Independently of the lock, the app covers its content whenever it is inactive, so balances are not
visible in the app switcher.

The lock is a convenience against someone holding your unlocked phone; it does not add encryption
beyond iOS data protection.

## Getting your data out, and erasing it

"Export values (CSV)" and "Export holdings (CSV)" (More → Import / Export) write plain
spreadsheets of every investment value you recorded (date, account, value, note) and every holding
you imported (date, account, symbol, name, kind, shares, price, value, cost basis). Like every
export they go only where you save them (the Files sheet) and leave sample data out. A values file
you import is read once, where it is, and never copied into the app.

- More > Import / Export > Export transactions (CSV): a spreadsheet of every transaction.
- More > Import / Export > Back up everything…: a folder with all records and receipt photos
  (format in `DATA_FORMAT.md`). You choose where it goes (On My iPhone, iCloud Drive, a USB drive,
  another app). The backup is **not encrypted**; store it somewhere you trust.
- More > Settings > Erase all data (confirmed twice): deletes every record and every receipt photo,
  then restores the default categories and Cash account as on a fresh install. The onboarding flag
  and dismissed-suggestion list in `UserDefaults` are kept until the app is deleted (a flag and
  merchant names, no amounts).
- Deleting the app removes everything it stored on the device.
