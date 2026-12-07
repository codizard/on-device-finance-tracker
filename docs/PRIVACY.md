# Privacy

Short version: the app has no account, no cloud server, no analytics and never connects to the
internet. Everything you enter stays in the app's sandbox on your iPhone until you export it yourself.
The one exception you can turn on (it is off until you tap Start): **Open on Desktop** lets ONE browser
you pair, on the same Wi-Fi, read your data and add transactions while that screen is open on the
iPhone — see "Open on Desktop" below. It talks only to your own computer; nothing goes to the internet.

## What data exists

- Accounts (name, type, opening balance, and — if you type it — the bank, card issuer or brokerage
  that holds it, e.g. "Chase"; loans and property such as a mortgage or your home are accounts too),
  categories, transactions (date, amount, type, merchant,
  category, account, notes, tags, and a "needs review" flag), recurring rules and budgets, and the
  values you record for investment accounts and the balance updates you enter for other accounts
  (date, amount, optional note) — for a loan what you owe, for a property your own estimate. The
  app never fetches prices, balances or home values, never connects to a bank or broker and shows
  no logos: bank names are suggested from a short list built into the app and from the names you
  already typed, on the device. Everything comes only from what you enter or from a file you import. Records
  created by "Explore with sample data" also carry a sample marker.
- Holdings read from a positions file you import (symbol, name, shares, price, value, and the
  cost basis when the file has it). The file is read **once**, where it is (Files / iCloud Drive),
  and is **never copied** into the app. Of a brokerage account number only the **last 4
  characters** are kept (`"fidelity:5678"`, to recognise the account next time); the preview shows
  only "…5678". Files over 5 MB are refused before they are read.
- Transactions, accounts and categories you import from a file ("Import a file…", "Open in…" from
  Mail, Files or AirDrop, or onboarding's "Bring my data": an export from Monarch, Mint or this app,
  a bank or card download or a spreadsheet whose columns you map, one or several files, optionally
  with a Monarch balances file for starting balances). A file from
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
  restore, erase and Clear sample data. After an import that used them, the app also remembers
  (`importLayouts`) which column of a file layout you didn't know before is which — the header
  names, the column numbers, how purchases are signed, the date order — and (`importAccountMap`)
  which account a one-account file went into, by a layout id plus at most the last 4 digits from the
  file's name. Never rows, amounts, descriptions or full account numbers. Pasted cells are read only
  when you tap the system Paste control, and are treated like a file (not kept).
- Receipt photos you attach, and the text read from them.
- Balance screenshots are **not** kept (see "Balance screenshots" below): only the numbers you save
  from one are stored, as balance updates or values marked "From a screenshot".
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
| Remembered import layouts and accounts | `UserDefaults` (`importLayouts`: header names, column numbers, sign, date order, account names switched off in a values sheet; `importAccountMap`: layout id + last 4 → account id); written only after an import; no file rows; not in backups | iOS default |
| Automatic backup settings | `UserDefaults` (`autoBackupEnabled`, `autoBackupFolderBookmark` — a bookmark of the folder you chose, only usable on this iPhone, `autoBackupStatus` — time, result, folder name and counts of the last backup; no amounts or names); not in backups | iOS default |
| Automatic backup install id | Keychain, service `com.codizard.financetracker.autobackup`, `installId.<n>`: a random UUID, this device only, never synchronised, only ever added; written into each automatic backup's `backup-info.json` | Keychain, available after first unlock |
| A file iOS handed over (Mail, AirDrop) | `Documents/Inbox/` copy, deleted right after it is read (or at the next launch) | iOS default |
| Reminder settings and "sent this month" markers (NOTIFY1) | `UserDefaults` (`remindersEnabled`, `remindersBills`, `remindersTimeMinutes`, `remindersDayBefore`, `remindersIncludeAutomatic`, `remindersBudgets`, `remindersReview`; `remindersBudgetHeadsUpSent` — the month and, per budget id, 80 or 100 — no amounts or names); device-only, not in backups. The pending notifications themselves are held by iOS and rebuilt from your data by the app | iOS default |
| Widget snapshot (WIDGET1) | ONE file `widget-snapshot.json` in the App Group container `group.com.codizard.financetracker` (shared only with the app's own widget extension), replaced atomically: this month's spending so far and last month's to the same day, up to three budgets (category name, amount left), net worth, the number of transactions to review, the next bill (its name, amount, date) — display text and numbers only, no merchants, notes, account names or transactions; with App Lock on it holds **no amounts at all**; not in backups | `NSFileProtectionCompleteUntilFirstUserAuthentication`: readable after the first unlock since a restart, so the Lock Screen widget can show it while the iPhone is locked |

The SwiftData store is configured with `cloudKitDatabase: .none`, so nothing syncs to iCloud.

The app does not exclude its files from the system's own device backup. If you have iCloud Backup
or Finder/iTunes backups turned on, iOS includes this app's data in those backups, as it does for
any app; that is Apple's backup, not something the app sends.

## Automatic backup

Off until you choose a folder. Once a day, when you leave the app, Finance Tracker writes a backup
folder (the same as Back up everything…), spreadsheets of your transactions, values, balance
updates and holdings, and one Excel workbook with all of them plus your accounts, budgets and
categories into that folder, and checks that it can be read back. If the folder is in iCloud Drive or another
cloud service, iOS and that service upload it, as with any file you save there; Finance Tracker
itself never connects to the internet, and it says a backup has been uploaded only when iOS reports
it. Backups are not encrypted by the app (iCloud Drive is encrypted by Apple; with Advanced Data
Protection end to end). The app keeps the last 7 days and 4 weeks of backups, and
backups made before a restore or an erase (it makes one each time, before your data is replaced);
after a big change (many records gone) it also keeps the previous backup for 60 days. It removes at
most 5 old backups a day, never the newest one, never fewer than 7, and stops removing any when the
iPhone's date looks wrong. It deletes only backup folders it wrote itself on this iPhone and that are
exactly as it wrote them (where the folder's service has a trash, they go there), plus its own
unfinished temporary folders — never a backup you saved yourself, one from another iPhone, one you
renamed or added a file to, or anything else in that folder. Settings → Show backups lists what is
in the folder and only reads it. To keep a backup forever, rename it or move it to another folder. The app remembers the
folder (a bookmark that only works on this iPhone), the time and result of the last backup, and a
random id stored in this iPhone's keychain that tells its own backups apart from others; the id
never leaves this iPhone except inside the backup's info file. The copies in that folder have the
folder's own file protection, not the app's: in a folder On My iPhone they are readable once the
iPhone has been unlocked after a restart (the app's receipt photos are unreadable while it is
locked), and App Lock doesn't protect them — anyone who can open the Files app can open them. For a
folder in another cloud service the app says "Uploaded" only when iOS reports it, in the same
words; the service, not Apple, then holds the copy.

## Nothing goes to the internet

Nothing is ever sent to the internet or a cloud service by the app. The only networking code is
Open on Desktop (next section), which answers a browser on your own Wi-Fi and never connects out.
Until 2026-11-08 there was no networking code at all; this paragraph records what was checked then: This was checked (again for 0.2.0) by searching every Swift file in
`App/` and `Packages/` (sources and tests), plus `project.yml` and `Package.swift`, for
`URLSession`, `URLRequest`, `NWConnection`/`NWPathMonitor`, `import Network`, `CFNetwork`,
`WKWebView`, `SFSafariViewController`, `openURL`, `http://`/`https://`, sockets,
`MultipeerConnectivity` and CloudKit APIs. There are no matches; the only related text is a code
comment about a possible future CloudKit option. The complete set of imported frameworks is
Foundation, SwiftUI, SwiftData, UIKit, Charts, Combine, Vision, ImageIO, LocalAuthentication,
PhotosUI, UniformTypeIdentifiers, AppIntents, CryptoKit (backup file hashes), Security (the
backup install id in the Keychain), WidgetKit (the widgets, WIDGET1) and UserNotifications (local
reminders only, NOTIFY1) (plus XCTest in tests), and
the local `FinanceCore` package. DESKTOP1 adds, only in `App/Sources/Desktop/`: Network (the listener),
Security (the server key, certificate and random codes), CryptoKit (the fingerprint), CoreImage (the QR
code) and Darwin (`getifaddrs`, the Wi-Fi address); `scripts/verify.sh` fails if any networking API
appears in any other folder. There are no third-party dependencies and no SDKs. The only
entitlement beyond the defaults is the App Group `group.com.codizard.financetracker` (app and widget
extension), which holds nothing but the widget snapshot below. The widget extension's sources
(`App/Widget/Sources`) and the folder it shares with the app (`App/SharedWithWidget`) are in the
same automated no-network check (`scripts/verify.sh`).

Every feature works in airplane mode (Open on Desktop needs Wi-Fi turned on; it never uses the internet).

## Open on Desktop (DESKTOP1, your decision of 2026-11-08)

Settings → Open on Desktop → Start runs a small HTTPS server **inside the app, on this iPhone**, so a
browser on a computer on the **same Wi-Fi** can show your Dashboard, transactions, accounts and budgets
and add new expenses or incomes. Exactly what that means:

- **Who can reach it.** Only devices on the same Wi-Fi network, at the address the phone shows, while
  it runs — and they see nothing but a "pair this browser" page until they type the 8-digit code shown
  on your iPhone. Anyone on that Wi-Fi (also on a café or hotel network) can see that the port is open
  and can try codes: a code works once, for 2 minutes, and **5 wrong codes stop the server** (the
  phone says so). Only one browser can be paired at a time; the phone shows which ("Connected: Safari
  on Mac") and Disconnect signs it out at once. Prefer your home network.
- **When it runs.** Off by default and never in the background. It stops when you tap Stop, leave the
  screen or the app, lock the iPhone (also its own auto-lock), when App Lock engages, after 10 minutes
  without use, or when the iPhone leaves the Wi-Fi. Nothing about the browser is remembered after it
  stops; next time you pair again.
- **What it can do.** Read your data (no receipt photos) and add one transaction at a time, checked
  like the phone's own form. It cannot change, delete, export, back up or restore anything, and it
  refuses to add while App Lock is engaged or a restore / import is running.
- **Encryption.** The connection is TLS (1.2 or 1.3) with a key made by the iPhone's Keychain for this
  install; it never leaves the phone (not in backups, unusable while the phone is locked). The
  certificate is made by the app itself, so the browser warns once ("not private"); compare the
  fingerprint the phone shows with the certificate's SHA-256 fingerprint in the browser before you
  continue. The session cookie is HttpOnly, Secure and SameSite=Strict; pages are never cached
  (`no-store`) and can't be framed or loaded by another site.
- **What the computer keeps.** The browser shows your data on screen and keeps the certificate
  exception and, until it is closed or signed out, a cookie that stops working when the server stops.
  Your data stays on the iPhone; what you see on the computer is visible to anyone at that computer.
- **Local Network permission.** iOS asks once ("Finance Tracker would like to find and connect to
  devices on your local network"); that is this feature. If you decline, Open on Desktop says how to
  allow it in Settings; nothing else in the app uses the network.

## Siri and Shortcuts

The "Log Expense" shortcut (Siri, the Shortcuts app, the Action Button) is an App Intent inside the
app itself. It runs on the iPhone, in the app's own process, and writes the expense into the same
local store as everything else; nothing is sent anywhere by the app. What it receives is only what
you give it: an amount and an optional merchant name. Its reply repeats those two values and never
reads out balances or other transactions. If you speak to Siri, the speech recognition is Apple's
and follows Apple's Siri privacy settings, not this app's. The shortcut does not ask for Face ID
even when the app lock is on: it can add an expense, but cannot show you any existing data.

### Asking Finance Tracker (ASK1)

Six read-only questions — "How much have I spent this month", "How much is left in my <category>
budget", "What's my net worth", "What's my balance in <account>", "What bills are due this week",
"How many transactions are to review" — are App Intents inside the app. They are answered on the
iPhone, in the app's own process, from the local store; nothing is sent anywhere by the app, and
they write nothing (the store is read through a context that is never saved). **They need an
unlocked iPhone**: on a locked phone iOS asks you to unlock before the app is even asked. **With the
app lock on, every answer is "Open Finance Tracker to see that."** — no amounts, counts or names —
and the Shortcuts app is offered no category or account names. Siri shows or speaks the answer
sentence (amounts and the names you asked about); Apple's Siri handles the speech and follows
Apple's Siri privacy settings, not this app's. Sample data is counted like on the Dashboard and the
answer says "This includes sample data."

## Bank alerts (Shortcuts automations and paste)

Finance Tracker cannot read your notifications or messages — iOS gives no app that ability. If you
turn on Settings > Bank alerts, **your own** Shortcuts automations (a text from your bank, an Apple
Pay / Wallet transaction) pass that one message's text to the app, or you paste an alert yourself.
The text is read **on this iPhone** (no network) and only the transaction found in it — amount,
merchant, date, a suggested account and category — is saved, waiting in To review.

**The alert text itself is not stored** (decision: no "source note" either — the tag `from-bank-text`
/ `from-wallet` / `from-bank-alert` on the transaction already says where it came from, and a quoted
alert can hold account numbers or balances). What is kept besides the transaction, in the app's
preferences on this iPhone (not in backups): a one-way hash of each added alert (so a repeated delivery
adds nothing; up to 500, for 60 days), the card's last 4 digits and the chosen account per added
alert, and the account you chose for a card / sender (only after you change one in To review;
Settings > Bank alerts > Forget Remembered Accounts removes them; Erase all data removes all of it).
Codes, balance, declined, statement and sign-in alerts are read and dropped. The automations' reply
says only what was added ("Added $12.50 at Blue Bottle to To review.") or why nothing was, so it shows
no other data even with the app lock on. Turn the toggle off and the automations add nothing.

## Sample data

"Explore with sample data" (onboarding, or Settings) generates six months of made-up accounts,
transactions, bills and budgets on the device from a fixed seed; it contains no real person's data
and nothing is downloaded. Sample records are marked so that "Clear sample data" removes only
them, and they are never included in a backup.

## Permissions the app asks for

- Camera: only when you choose "Take Photo" to scan a receipt.
- Photo library: the Photos picker (`PhotosPicker`) runs outside the app and hands over only the
  photo you pick (a receipt, or a balance screenshot); the usage string is declared in case iOS asks.
- Face ID: only if you turn on the app lock.
- Local Network: only when you tap Start in Open on Desktop (DESKTOP1).
- Notifications: only when you turn on Settings → Reminders (NOTIFY1). Local notifications only — no push.

## Receipt text recognition

Receipt text is read with Apple's Vision framework (`VNRecognizeTextRequest`, accurate level), which
runs on the device. The app then guesses amount, merchant and date locally (`FinanceCore`
`ReceiptParser`) and suggests a category and account from your own history. The image is
downscaled to at most 2000 px, saved as described above, and the recognised text is stored with
the transaction.

## Balance screenshots

"Read from a screenshot" (Update Balances / Update Values, and a new account's balance) reads a
screenshot of your bank, card, brokerage, loan or home-value app **on this iPhone**: the Photos picker
hands over only the image you pick, Apple's Vision framework reads its text on the device (no
network), and the app looks for balances next to labels such as "Available balance" or "Account
value". The numbers it finds are filled in as guesses; nothing is saved until you tap Save.

The screenshot is never kept or passed on: the image and the text read from it stay in memory only
for the read and are then released — no file is written (not in the app's Documents, temporary or
cache folders, not with the receipts), nothing goes to the clipboard, nothing is shared or exported,
and no account number is stored (an account title shown on screen keeps at most its last 4 digits,
and only until the sheet closes). Only the numbers you save are stored, with the source "From a
screenshot" (`balanceScreenshot` / `valueScreenshot`) — like any balance update or value, they are in
your backups. Holdings (positions) are never read from screenshots.

## Home Screen and Lock Screen widgets (WIDGET1)

The widgets ("This month", "To review", and "Spent this month" on the Lock Screen) show a small
summary the app writes for them: this month's spending so far and last month's to the same day, up
to three budgets (category name and what is left), net worth, how many transactions wait for review,
and the next bill (its name, amount and date). The app writes it after launch, a moment after any
change is saved, when you leave the app, and right after Erase all data, Clear sample data or a
restore. The widget extension only reads that one file: it never opens your data store, writes
nothing, has no network code and logs nothing. Sample data is labelled "Sample" on the widgets.

**Anything on a widget is visible to whoever holds your iPhone**, also while it is locked (Lock
Screen widgets; Home Screen widgets once someone gets past the Lock Screen). So **with App Lock on,
the snapshot holds no amounts, counts or names at all** and every widget shows "Locked — open
Finance Tracker". Turning App Lock on rewrites the file at once (right after the setting is saved) and
again when you leave the app. Tapping a widget opens the app (behind
the lock, if it is on); "To review" opens the review queue.

Removing the widgets from your Home Screen does not delete the file; Erase all data rewrites it with
empty numbers, and deleting the app deletes it with the App Group container.

## Reminders on this iPhone (NOTIFY1)

Settings → Reminders is **off until you turn it on**; turning it on asks iOS for permission to show
notifications. The reminders are **local notifications**: the app itself schedules them with iOS
(`UNUserNotificationCenter`) from your own data. There is no push, no server, no Apple Push
Notification service entitlement, and nothing leaves the iPhone. Only one file of the app talks to the
notification center (`ReminderService`, checked by `scripts/verify.sh`), and it removes or replaces only
requests whose identifier starts with `com.codizard.financetracker.reminder.`.

What they say: a bill on its due day ("Rent is due today · $1,800", optionally the day before), a
budget heads-up once at 80 % and once when used up in a month ("Groceries is close to its budget · $412
of $500"), and — off by default — at most once a day "3 items are waiting in To review".

**A notification can be read by whoever holds your iPhone, also on the Lock Screen.** So **with App Lock
on, no reminder shows a name, a merchant, a count or an amount**: "A bill is due today — open Finance
Tracker", "A budget is close to its limit — open Finance Tracker". Turning App Lock on replaces the
pending reminders at once. Sample data never produces a reminder. The settings and the budget markers
(which month, which budget id reached 80 / 100 — no amounts) stay in this iPhone's UserDefaults and are
not in backups. Tapping a reminder opens the app (behind App Lock, if it is on): a bill opens Recurring,
a heads-up opens Budgets, the review reminder opens To review. Turning Reminders off removes every
pending one; iOS keeps the ones already delivered in Notification Center until you clear them. If iOS
notifications are off for the app, the Reminders screen offers "Open iOS Settings", which opens only the
iOS Settings app (`UIApplication.openSettingsURLString`) — no web address.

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
export they go only where you save them (the Files sheet) and leave sample data out. Balance
updates are not in the values file; "Export balances (CSV)" writes them (date, account, balance,
source, note), and backups carry them too. A values file
you import is read once, where it is, and never copied into the app.

- More > Import / Export > Export transactions (CSV): a spreadsheet of every transaction you entered
  (sample data left out, like every export).
- More > Import / Export > Export everything (Excel workbook): one `.xlsx` file with a sheet each for
  transactions, accounts (with their balances), balance updates, investment values, holdings, budgets
  and categories (sample data left out). Not encrypted; it goes only where you save it. Receipt photos
  are not in it (they are in backups).
- Settings > Automatic Backup: a backup folder, the four spreadsheets (transactions, values, balance
  updates, holdings) and the Excel workbook, once a day, in a folder
  you choose (see "Automatic backup").
- More > Import / Export > Back up everything…: a folder with all records and receipt photos
  (format in `DATA_FORMAT.md`). You choose where it goes (On My iPhone, iCloud Drive, a USB drive,
  another app). The backup is **not encrypted**; store it somewhere you trust.
- More > Settings > Erase all data (confirmed twice): deletes every record and every receipt photo,
  then restores the default categories and Cash account as on a fresh install. The onboarding flag
  and dismissed-suggestion list in `UserDefaults` are kept until the app is deleted (a flag and
  merchant names, no amounts).
- Deleting the app removes everything it stored on the device.
