# Finance Tracker — Architecture & Decisions

Source spec: `personal_finance_tracker_spec_v0_1.pdf` (tenets: privacy first, offline first,
user owns data, free, local by default, low friction, everything in repo). UX reference: Monarch
(dashboard, single transaction list, recurring calendar, budgets, reports) — UX only. Bank sync,
sign-in accounts, collaboration, backend are OUT.

## Hard rules (every contributor)
- Zero third-party dependencies. Apple frameworks + the local `FinanceCore` package only.
- No internet, no cloud: no network calls anywhere, no analytics, no SDKs. Vision OCR on device only.
  **One exception (user decision 2026-11-08, PRODUCT.md, GUARDRAILS.md GR-21):** `App/Sources/Desktop/`
  ("Open on Desktop", DESKTOP1) may LISTEN — `NWListener`, TLS 1.2+ with the install's Keychain identity,
  `requiredInterfaceType = .wifi` and bound to the Wi-Fi IPv4 address, random high port — only while its
  screen is open and the app active, for ONE paired browser (8-digit code, 2 min, single use, 5 tries;
  session cookie + CSRF header; exact `Host`). It never connects out, never advertises (no Bonjour), never
  runs in the background, and writes only one new transaction through `TransactionEditing.addNew`. The
  HTTP parser, pairing, router policy, lifecycle, DER certificate encoder and JSON live in
  `FinanceCore/Desktop` (pure, Linux-tested). Every other folder stays network-free (verify.sh).
- iOS 17.0 minimum, iPhone only, Swift 5 language mode (not Swift 6 strict concurrency).
- Use only mature, well-documented iOS 17 APIs. No beta/iOS 18+ APIs.
- All logic lives in `FinanceCore` (Foundation only, must compile + test on Linux). The app layer is
  a thin shell: views, SwiftData storage, Vision/camera/LocalAuthentication glue. No business math
  in views.
- Money is `Decimal`, never `Double`. Amounts stored POSITIVE; `type` gives direction.
- Data safety rules and their enforcement: `GUARDRAILS.md` (never lose or silently overwrite data).

## Repo layout
```
project.yml                     XcodeGen spec (sources are globbed dirs -> no pbxproj conflicts)
Packages/FinanceCore/           SwiftPM, Foundation-only, Linux-testable
  Sources/FinanceCore/{Domain,Balances,Budgets,Recurrence,Search,Reports,ImportExport(+Import/),
                       Receipts,Suggestions,Detection,Duplicates,Comparisons,Dashboard,SampleData,
                       Support,Theme,Widget,Desktop}/
  Tests/FinanceCoreTests/
App/
  Sources/App/                  FinanceTrackerApp.swift, RootView (tabs), LaunchOptions (DEBUG hooks)
  Sources/Persistence/          SwiftData @Model classes + mapping to FinanceCore value types,
                                PersistenceController, DefaultDataSeeder
  Sources/Features/<Feature>/   Dashboard, Transactions, Entry, Accounts, Categories, Recurring,
                                Budgets, Reports, Search, Receipts, Settings, ImportExport,
                                Onboarding, Review, Intents
  Sources/Services/             ReceiptStore, OCRService, AppLock, BackupService, RecurringProcessor,
                                SampleDataService, TransactionEditing, AccountEditing,
                                ValuationService, PositionsImportService, ValuesImportService,
                                ImportService, ImportInbox
  Sources/Shared/               formatters, Theme, Household, RenderCache, small reusable views
  Sources/Desktop/              (DESKTOP1) Open on Desktop: DesktopServer (NWListener, TLS), DesktopIdentity
                                (Keychain key + self-signed cert), DesktopNetwork (Wi-Fi address), DesktopModel
                                (start / auto-stop), DesktopDataProvider (+ DesktopAddService, the one write),
                                DesktopView, Web/ (desktop.html / .css / .js, bundled). The ONLY networking folder.
  SharedWithWidget/             (WIDGET1) compiled into the app AND the widget extension:
                                WidgetSnapshotFile (App Group location), ThemeColors (hex → colour)
  Widget/Sources/               (WIDGET1) the WidgetKit extension (reads the snapshot file only)
  Resources/                    Assets (AppIcon drawn by scripts/make-app-icon.swift)
  MigrationFixtures/            real old stores for the Guardrails gate (+ schema.txt)
  TestFixtures/                 receipt photos, import / positions / values files
  Tests/, UITests/              app unit tests and UI tests (Mac only)
docs/                           SESSION_HANDOFF, AGENT_GUIDE, PRODUCT, GUARDRAILS, ARCHITECTURE,
                                DATA_FORMAT, PRIVACY, HANDOFF, requirements/
scripts/                        verify.sh (the gate), ui-test.sh, contact-sheet.swift,
                                make-receipt-fixtures.swift, make-app-icon.swift, verify-linux.sh
```
Build on a Mac: `brew install xcodegen && xcodegen generate && open FinanceTracker.xcodeproj`.
Bundle id `com.codizard.financetracker` (never change it: the phone keeps the data under it), display
name "Finance Tracker".

## Domain contract (FinanceCore value types, all `Codable, Hashable, Identifiable, Sendable`, id = UUID)
- `TransactionType`: expense, income, transfer.
- `AccountType`: checking, savings, creditCard, cash, investment, other; (A3) loan, property.
- `Account`: id, name, `typeRaw` (stored raw type, VERBATIM — `type` reads an unknown one as
  `.other`, and its setter writes only on a real change, ACC-GR-10), openingBalance: Decimal,
  isArchived, sortOrder, createdAt, owner: `AccountOwner` (me | partner | joint, 0.3), (A3)
  `institution` (the bank / brokerage, free text, "" = none). `investmentKindRaw` holds the sub-kind
  of an investment (`InvestmentKind`), a loan (`LoanKind`: mortgage, auto, student, heloc, personal,
  other) or a property (`PropertyKind`: home, vehicle, other), verbatim.
- `Category`: id, name, parentId: UUID?, symbolName (SF Symbol), colorHex, isArchived, sortOrder.
  Exactly two levels (parent → child). Transactions may use parent or child.
- `ReceiptAttachment`: id, fileName (relative to app's Receipts dir), createdAt, ocrText: String?.
- `Transaction`: id, date, amount (>0), type, categoryId: UUID? (nil for transfers), merchant,
  accountId, toAccountId: UUID? (required iff transfer), notes, receipt: ReceiptAttachment?,
  tags: [String], recurringRuleId: UUID?, createdAt, updatedAt.
- Balance: account balance = openingBalance + income − expense − transfersOut + transfersIn.
  Credit cards: same formula; a negative balance = amount owed. Net worth = Σ non-archived balances.
  Over time (A1): month ends count each account from its start and an archived one until the month
  of its last activity; the last point is now = the headline (as-built note "Accounts & net worth A1").
- Investments (portfolio P1, `docs/requirements/PORTFOLIO.md`): `Account.investmentKindRaw`
  (`InvestmentKind`, kept verbatim) and `Valuation` (accountId, as-of day at noon, value ≥ 0 in
  cents, note, sourceRaw). A value-tracked account (`type == .investment`) with a value on or before
  a day: balance = that value + transactions dated AFTER its day (same-day ones are in the value);
  without one, the formula above. `Balances.*` and `Reports.*OverTime` take `valuations:` and
  `calendar:` as required parameters, so no caller can forget them. Rules (anchor, history split,
  one value per day) are `ValueHistory`.
- Balance updates (A2, `docs/requirements/ACCOUNTS_NET_WORTH.md` §5.2): the same `Valuation` with
  `sourceRaw` starting with `balance` (`ValuationFamily.balance`; every other source, also unknown,
  is `.value`). Every account anchors on the points of ITS family only (`Account.valuationFamily`:
  investment → values, every other type → balance updates); the other family's points are kept and
  never used, compared, replaced or counted. One point per account per day per family:
  `ValueHistory.anchor/existing` take a required `family:`, `upsert` uses its `source`'s family.
  A balance update is the balance (any sign; a card's or loan's "What you owe" is stored −owe
  exactly, `BalanceUpdate.storedBalance`; a property's estimate ≥ 0); it is never a transaction and
  never changes an opening balance.
- Loans and property (A3, §5.4): balance family like checking (their balance follows balance
  updates); a loan's balance is negative (owed). Net worth splits into `NetWorthSection`s (Cash &
  credit, Investments, Property, Loans — an unknown type counts as Other) and `assets` (Σ positive
  balances) + `debts` (Σ negative) = total. Monthly loan payments stay expenses (D-2); no interest
  is computed (D-3).
- Transfers never count as income or expense in dashboard/reports/budgets.

## Recurrence
- `RecurringRule`: id, name, amount, type, categoryId, accountId, toAccountId, merchant,
  frequency, startDate, endDate?, mode (.autoCreate | .remind), lastProcessedDate?, isActive.
- `Frequency`: weekly, biweekly, monthly, quarterly, yearly, custom(every: Int, unit: day|week|month),
  semiMonthly(firstDay:secondDay:) (0.3; 31 = last day).
- Monthly/quarterly/yearly anchor on startDate's day; clamp to month end (Jan 31 → Feb 28/29),
  re-anchor to original day next month. Use a fixed Gregorian calendar passed in (testable).
- Engine API: `occurrences(of:in: DateInterval)`, `dueItems(rules, asOf:)`,
  `transactionsToGenerate(rules, existing, asOf:)` — idempotent (never double-creates; dedupe by
  ruleId + occurrence date). The engine never mutates rules: the app (`RecurringProcessor`) sets
  `lastProcessedDate` after saving what it generated. App runs it on launch/foreground.

## Budgets
- Monthly per category; a parent's budget includes its children's spending. Expenses only.
- Status: under (<80%), approaching (80–100%), over (>100%). Remaining may go negative.

## Search grammar (AND across tokens, case-insensitive)
- free text → merchant, notes, category name, account name, tags
- `>100` `<50` `>=` `<=` `=24.82` `20..80` → amount
- `#tag`, `account:chase`, `category:food`, `type:income`
- dates: `2026-10` (month), `2026-10-04` (day), `after:2026-09-01`, `before:2026-10-01`
- quoted phrases `"whole foods"`. Unknown syntax falls back to free text. Never throws.

## Import / export / backup
- CSV export (RFC 4180, UTF-8, header row): `date,type,amount,merchant,category,account,to_account,notes,tags`
  date = `yyyy-MM-dd`, category = `Parent > Child`, tags `;`-separated; amounts plain numbers.
- Import: one "Import a file…" flow; the file says what it is (this app, Monarch, Mint, a mapped
  layout, positions, values); a preview that writes nothing; one save; Undo. See "Import" below and
  `DATA_FORMAT.md`.
- Backup = a folder `FinanceTrackerBackup-yyyy-MM-dd/` containing `backup.json` (schemaVersion 5:
  accounts — with `institution` and `type` verbatim — categories, transactions, recurringRules,
  budgets, valuations, holdings, settings) +
  `receipts/`. Exported via SwiftUI `fileExporter` with a directory `FileWrapper`; restored via
  `fileImporter` picking the folder. Restore = replace-all after confirmation. No zip, no deps.
- Restore is streaming (AB1, B3): the read hashes receipt files without holding them
  (`BackupPackage.receiptSources`), staging copies them file to file; a folder an automatic backup
  wrote is refused while incomplete (`BackupService.checkComplete`, B11).
- Automatic backup (AB1, `docs/requirements/AUTO_BACKUP.md`): `Services/AutoBackupService.swift`
  (one run: bookmark → lineage → snapshot on a never-saved background context → space floor →
  temp folder `.FinanceTrackerBackup-inprogress-<runId>` with the claim first and the manifest last →
  streaming verify → coordinated rename → status → cleanup of own finished temp folders → upload
  state), `Services/DataOperationGate.swift` (one gate for restore / erase / import apply / undo /
  clear sample data; the store-save counter), `Features/Settings/AutoBackupModel.swift` (triggers
  from the Scene's scene-phase handler: `.background` inside a background task when the estimate
  fits, `.active` after the recurring processor; Back up now) and `AutoBackupSection.swift`.
  Rules, formats and copy are FinanceCore `AutoBackup/` (Linux-tested). UserDefaults keys
  `autoBackupEnabled`, `autoBackupFolderBookmark`, `autoBackupStatus`; Keychain
  `com.codizard.financetracker.autobackup` / `installId.<n>` (add-only). No BGTaskScheduler, no
  network, no entitlement.

## Receipts / OCR
- Images saved as JPEG in `Application Support/Receipts/`, file protection `.complete`.
- `OCRService` (app) → `VNRecognizeTextRequest`, `.accurate`, on device → lines of text.
- `ReceiptParser` (core, pure) → `ReceiptGuess {merchant?, amount?, date?, confidence}`:
  amount = TOTAL/AMOUNT DUE line, else largest money value; merchant = first plausible top line;
  date = first parseable date. Category + account suggested from that merchant's history.
- Killer flow: Capture → Confirm (prefilled entry form, one tap Save) → Done.
- Balance screenshots (A4): the same `OCRService` (`minimumConfidence: 0.5`) via
  `BalanceScreenshotService.read` → `BalanceScreenReader` (core, pure). Nothing is stored (no file,
  no `ReceiptStore`, no OCR text) — see the A4 as-built note.

## UX (Monarch-inspired, low friction)
Tabs: Dashboard · Transactions · (+) Add · Budgets · More (Accounts, Recurring, Reports,
Categories, Import/Export, Settings). Entry: large amount field focused first, then merchant
(autocomplete from history), category, account (default = last used), date (default today), notes,
receipt. Remember last choices; merchant selection pre-fills its last category/account.
Dashboard: month income/expense/net, upcoming bills (14 days), top categories, account summary
(cards the user can show, hide and reorder). Default categories seeded on first launch per spec §5.
Optional Face ID/Touch ID lock in Settings.

## As-built notes (the current shape of the code)

History of each part: `PRODUCT.md` decisions log and `git log`. Pitfalls: `SESSION_HANDOFF.md` §5.

**App shell and navigation**
- `RootView` owns each tab's `NavigationStack` (tab screens never add one; sheets do). Screens are
  pushed by value (`MoreRoute`, `AccountRoute` with `.accountDestinations()` on the More and
  Dashboard stacks). The Add tab never becomes the selection: the selection binding opens the entry
  sheet. Restore and erase post `.financeDataReplaced`; `RootView` rebuilds the Dashboard,
  Transactions and Budgets stacks (More is kept so its result alert can show).
- Deleted-model safety: `PersistentModel.isGone` guards detail/editor screens; ids are captured
  before a delete; delete confirmations use `confirmationDialog(…, presenting:)`.
- **App lock** is hosted in its own `UIWindow` above all presentations (`AppLockWindow`), so it also
  covers open sheets; driven by `Scene.onChange(of: scenePhase, initial: true)`. An app-switcher
  privacy cover is shown whenever the scene is inactive, lock or not. Restore re-enables the lock
  only if the device can authenticate.
- **Actor isolation:** views that build other main-actor views from helpers are `@MainActor`;
  services are deliberately not actor-isolated, because on the iOS 17 SDK View helper methods are
  nonisolated and could not call a main-actor service (convention and error text: `AGENT_GUIDE.md`).

**Bank alerts → To review (ALERT1)**
- iOS has no API to read other apps' notifications; alerts arrive through the user's Shortcuts
  automations: `AddBankAlertIntent` (text, sender) and `AddWalletTransactionIntent` (merchant, amount,
  card, name), both `openAppWhenRun = false`, in `Features/Intents/BankAlertIntents.swift`, and the
  paste sheet `Features/Review/BankAlertPasteView.swift` (preview, then add).
- Parsing is pure FinanceCore (`BankAlerts/BankAlertParser.swift`: `parse`, `wallet`, `fingerprint`,
  `walletFingerprint`; `DuplicateFinder.alertMatches` ±2 days). `Services/BankAlertService.swift` (main
  actor) is the only writer: opt-in (`bankAlertsEnabled`) → `DataOperationGate` not held → store open
  (GR-13) → `preview` (parse, log hash check, account by last 4 / remembered map / card name / default,
  `CategorySuggester`, duplicate) → `commit` (ONE `TransactionRecord`, `needsReview: true`, tag
  `from-bank-text` / `from-wallet` / `from-bank-alert`; saves; on failure deletes only its row). Pinned by
  verify.sh (one insert, no other writer) and the guardrail tests `BankAlertServiceTests`.
- UserDefaults, no stored-schema change: `bankAlertLog` (JSON `[LogEntry]`: hash, record id, source key,
  last 4, account, flags; ≤ 500 / 60 days), `bankAlertAccounts` (`[key: account uuid]`, learned in
  `ReviewQueueView.finishEditing` via `learnAccount`). In-memory UI runs reset them
  (`LaunchOptions.prepareDefaults`); Erase all data clears them. DEBUG `-UITestBankAlertText <text>`
  prefills the paste sheet.
- Review card: source line from the tag, notes from the log entry + a live `alertMatches` check
  against every other transaction, Delete reads Discard. Settings → Bank alerts: `BankAlertsView`
  (`MoreRoute.bankAlerts`).

**Persistence**
- **One container:** `PersistenceController.shared` is the single on-disk `ModelContainer`, shared by
  the scene and `LogExpenseIntent` (lock-guarded; only a successful open is cached, so a failure is
  retried). The intent writes through `shared.mainContext` on the main actor, so a running app's
  `@Query` views show a shortcut-logged expense immediately; on a failed save it deletes only its
  own row rather than rolling back the shared context. `PersistenceController.configuration(inMemory:storeURL:)`
  is the only store-configuration builder (app, previews, tests); `storeName` is pinned; new
  `@Model` types are added only through `PersistenceController.modelTypes`; only
  `PersistenceController` opens a store (verify.sh).
- **Store generation (GR-13):** `PersistenceController.storeGeneration` (5 = P2a schema) names the
  stored schema; UserDefaults key `storeGeneration` (pinned) holds the highest generation that opened
  the on-disk store. `shared` → `openSharedStore` → `openOnDiskStore` checks it BEFORE SwiftData sees
  the file: a higher value throws `StoreOpenError.writtenByNewerVersion(found:supported:)` and the
  file is untouched; after a successful open the marker is raised to max(recorded, current).
  In-memory stores and `openUncheckedForTests(storeURL:)` (migration tests) skip the check. On that
  error `FinanceTrackerApp.container` is nil and the scene shows only `NewerStoreView` (no store, no
  RootView, no recurring run, no lock; no action at all); every other open error is still
  `fatalError`. `LogExpenseIntent` goes through `QuickExpenseLogger.log(amount:merchant:opening:)`,
  which returns `newerStoreMessage` and writes nothing. The number is tied to the schema by the
  `# storeGeneration:` header of `App/MigrationFixtures/schema.txt` (`SchemaTripwireTests`). DEBUG
  `-UITestNewerStore` runs the real check on a throwaway suite ("generation 99") and a temp path.
- **Storage:** records link by UUID (no `@Relationship`); `RecurringRuleRecord` stores `Frequency`
  as a JSON string; the receipt is four flat columns on `TransactionRecord`. Every property has a
  default and nothing is `.unique` (kept CloudKit-compatible; CloudKit itself is off). No
  `#Predicate` is used; filtering and Decimal sorting happen in memory. `AppSettingsRecord` holds the
  seeded flag, currency, app lock, partner name and the last-used account/category.
- **One write path for transactions (IMP-GR-15).** `TransactionRecord` lives alone in
  `Persistence/TransactionRecord.swift`; every stored property is `private(set)`; after `init` the
  only writer is `TransactionRecord.apply(now:_:)`, which edits a `Fields` copy and ALWAYS sets
  `updatedAt = now`; `setValue(forKey:)` is banned (verify.sh). The user's edits go through
  `Services/TransactionEditing` (entry form save incl. receipt attach/remove, Mark reviewed one/all,
  the list's review swipe); inserts (shortcut, Mark paid, auto-create, import, restore, sample data)
  pass every field to `init` (`needsReview:`/`isSample:` parameters). verify.sh checks the
  `private(set)`s and that `apply` is the only writer function; the compiler rejects a direct
  `record.x = …` anywhere else.
- Accounts and categories are **archive-only** (never deleted) because records reference them by id;
  so there are no category/account delete-reassignment paths.
- **Restore is staged** (`BackupService`): build records → stage photos in `Receipts-restore-<uuid>`
  → replace records in one save → swap folders (`Receipts-previous-<uuid>` moved aside, then
  deleted). See `DATA_FORMAT.md`. Budget `createdAt` is not in backups (accepted in v0.2).
- **Data safety gate** (`GUARDRAILS.md`): `MigrationGuardrailTests` (real old stores in
  `App/MigrationFixtures`), `SchemaTripwireTests`, `PinnedLocationsTests`, FinanceCore
  `WireFormatGoldenTests`, and the per-feature guardrail tests listed there.

**Seeding, sample data, onboarding**
- Default categories add an **Income** parent (Salary, Other Income) to the spec §5 list, so income
  has somewhere to go, and **Other > Childcare** (new installs only; `hasSeededDefaults` guards
  existing stores). A "Cash" account is also seeded.
- **Sample data:** `FinanceCore.SampleData.generate` is deterministic (seeded, no clock or system
  randomness); `SampleDataService` inserts it with `isSample = true` on accounts, transactions,
  rules and budgets, reusing an existing non-sample account of the same name and type instead of
  duplicating it. Clear removes sample records and transactions created by sample rules; a sample
  account that the user's own data references is kept and un-flagged. `BackupService` applies the
  same scope (a sample account the user's data uses is backed up as a normal account), so backups
  contain no sample records. Sample data also adds Brokerage + 401(k) values (a second seeded
  generator) and 5 holdings on the sample Brokerage's latest value.
- **Onboarding** is gated by `@AppStorage` `hasCompletedOnboarding`, set automatically when the
  store already has user data (`OnboardingGate.hasUserData`: non-sample transactions, or an own
  account besides the seeded Cash). Welcome → Currency → "How do you want to start?" → Bring my data
  (its own `ImportFlowModel` + `fileImporter`) / Start empty (first-account step) / sample data. The
  first-account step and Add Account share one form (`AccountFormSections`) and one save path
  (`AccountEditing.create`).

**Entry form, receipts, suggestions**
- Save is the only commit button (the keyboard bar has only a hide-keyboard icon, plus "Next" on the
  amount pad). One "Scan Receipt" row under the amount. `ReceiptCaptureView(onCaptured:onClose:)`
  only captures/reads and hands back an `EntryPrefill`; `TransactionEntryView` fills itself through
  `FinanceCore.ReceiptAutofill`, never overwriting fields the user edited, and only via "Use Receipt
  Values" when editing a saved transaction. The capture is shown INSIDE the entry sheet
  (`isCapturingReceipt` swaps the sheet's content), never as a second sheet; the entry view blocks a
  swipe-down while it shows. Dashboard "Scan Receipt" = `TransactionEntryView(startsWithScan: true)`;
  `TransactionEntryView()` (no arguments) is a new transaction with defaults.
- **Receipt files (GR-7)**: `FinanceCore.ReceiptFileOwnership` decides what the entry form may
  delete (Cancel: its own captures; after Save: captures and the replaced original, minus the kept
  one). Every delete in the app goes through `ReceiptStore.deleteUnreferenced(_:in:)`, called after
  the save, which keeps any image a saved transaction still references.
- **Category suggestions**: `FinanceCore.CategorySuggester` (merchant history, else for expenses a
  `CategoryGuesser` keyword guess, for new incomes `incomeDefault`) is used by
  `ReceiptCaptureView.makePrefill` and by `TransactionEntryView.suggestCategory` (called from the
  merchant field's user binding and from `onChange(of: type)`; `categoryIsSuggestion` keeps a
  suggestion replaceable and a user's pick final). Rule category names must exist in
  `DefaultDataSeeder` (`CategoryRulesSeedTests`). Picker scoping by type: `FinanceCore.CategoryScope`.
- **Income default**: `CategorySuggester.incomeDefault` = the most-used active income category, else
  Income > Salary. Never when editing (`allowsIncomeDefault: false`) and never for a payer with only
  expense history (a refund). `RecurringEditorView` fills it for new income rules only, tracked by
  `suggestedCategoryId` (footer "Suggested for income"); the picker's binding marks a pick as the
  user's. The entry form re-scrolls the merchant section on `keyboardDidShowNotification` so the
  suggestion line is above the keyboard.
- **Duplicate warning**: `FinanceCore.DuplicateFinder` (same type, amount at 4 places, normalized
  merchant, calendar day; never transfers or empty merchants). `TransactionEntryView` shows it for
  new entries only, under the merchant (`entry.duplicateWarning`, with the account), plus a short
  note in the keyboard bar while another field is focused (`entry.duplicateBarNote`) and one
  VoiceOver announcement when it appears; it never blocks Save.

**Review, recurring**
- **Review flag:** `Transaction.needsReview` (FinanceCore + `TransactionRecord`, optional in
  `backup.json` so v0.1 backups still load). Set to true by exactly three sources: recurring
  auto-create (`RecurringProcessor.run`), an import (`ImportService.apply`: every row of a best known
  layout or a guessed mapping, "Add anyway" rows — IMP-29) and the Log Expense shortcut
  (`QuickExpenseLogger`). Cleared by Looks Good / Mark All Reviewed in the review queue, Mark
  Reviewed in the detail, the list's leading swipe, and any save of the entry form. Mark paid on a
  remind rule and receipt scans go through the entry form, so they are never flagged.
- New recurring rules default to **Remind me**, not auto-create. Remind items resolve oldest
  first; pausing then resuming a rule restarts it from today (no back-fill). Due reminders also show
  on the Dashboard's Upcoming card with Mark paid (`RecurringProcessor.markPaid`).
- **Recurring suggestions:** `FinanceCore.RecurringDetector` (merchant + type groups, median
  interval, confidence); accepting one builds a rule starting at the next expected date (no
  back-fill). Dismissed suggestion ids are kept in `@AppStorage` as JSON, not in the store.
  Semi-monthly schedules: `Frequency.semiMonthly` (the engine computes the dates itself, not via
  `step`).

**Household**
- `Account.owner` (`AccountRecord.ownerRaw`, default "me") and `FinanceCore.PersonFilter`; the
  app-wide choice is `@AppStorage(Household.filterKey)`. Screens apply it once at their input
  (`accounts.ids(for:)`, `transactions.inView(_:)` in `Shared/Household.swift`) and FinanceCore math
  is unchanged. `DataSignature.accounts` includes the owner. Partner name:
  `AppSettingsRecord.partnerName`.

**Dashboard, accounts, reports**
- **Dashboard layout:** `FinanceCore.DashboardLayout` / `DashboardCard` own the rules (DASH-11):
  decode (unknown ids ignored, missing known cards inserted at their default place shown, duplicates
  first-wins, `review` first and shown, undecodable → default), and writing keeps unknown entries,
  unknown fields and unreadable array elements in place (`JSONValue`). The app stores it in
  `@AppStorage(DashboardLayoutStore.key)` (`dashboardLayout`, pinned). `DashboardView` only reads it
  and renders `visibleCards` through `card(_:snapshot:context:)`, where each card keeps its own
  condition. Everything the cards read from the store is computed once in `body` (`CardContext`):
  reading a `@Query` inside the `ForEach` child crashed SwiftUI (SESSION_HANDOFF §5);
  `DashboardEditView` (sheet, List in edit mode, `accessibilityActions` Move up / Move down) is the
  only writer, on a user action. `LaunchOptions.prepareDefaults()` removes the key on in-memory
  launches unless `-UITestKeepPreferences`.
- Top spending comes from `Reports.spendingByCategory` (no category / dangling ids →
  "Uncategorized"). Accounts are shown by balance (`Balances.orderedByBalance`, display order only;
  `sortOrder` untouched) with "Last transaction <date>" (F1: "Updated <date>", renamed in A2 polish) from `Balances.latestTransactionDates`. Name + amount
  rows stack at accessibility sizes (`Shared/NameAmountLayout.swift`).
- **RenderCache:** `Shared/RenderCache.swift` is a reference-type memo held in `@State`, keyed by
  content hashes of the records (`DataSignature`) plus the current day for time-relative views, so
  Dashboard, Transactions, Reports and Budgets don't re-map every record on unrelated state changes.

**Themes**
- `FinanceCore.ThemePalette` (hex per Light/Dark/IC), `Contrast` (WCAG),
  `CategoryColorContrast` (render-only variant). `Shared/Theme.swift` maps to dynamic colours and
  applies the appearance + accent to every window (`overrideUserInterfaceStyle`, `tintColor`),
  including the lock cover's; SwiftUI `.tint` + `\.accentChoice` at the scene root. Keys
  `appearance` / `accentColor` (UserDefaults, pinned). Fills under white glyphs use the Light value.
  The hex → dynamic `UIColor` mapping (`UIColor(financeHex:)`, `.theme`, `.themeFill`) lives in
  `App/SharedWithWidget/ThemeColors.swift` so the widget extension uses the same palette (WIDGET1).

**Widgets (WIDGET1)** — Home Screen + Lock Screen, read-only, no stored-schema change, the store
does not move
- Target `FinanceTrackerWidget` (`project.yml`, type app-extension, `com.codizard.financetracker.widget`,
  embedded in the app's PlugIns; sources `App/Widget/Sources` + `App/SharedWithWidget`; links
  FinanceCore, WidgetKit, SwiftUI). Widgets: "This month" (small: spent so far vs last month; medium:
  + top 3 budgets), "To review" (small: count; medium: + next bill and net worth; link
  `financetracker://review`), "Spent this month" (accessory circular / rectangular). One static
  timeline entry; `.after(snapshot.validUntil)` so a new month shows "New month — open Finance
  Tracker to update" instead of last month's numbers.
- The extension does NOT share the SwiftData store (lead PM decision): both targets have the App
  Group `group.com.codizard.financetracker` (entitlements generated by XcodeGen,
  `App/FinanceTracker.entitlements`, `App/Widget/FinanceTrackerWidget.entitlements`), and the only
  file in it is `widget-snapshot.json` (`WidgetSnapshotFile`; group id + file name pinned in
  `PinnedLocationsTests.testWidgetSnapshotLocationIsPinned`).
- The content is FinanceCore `WidgetSnapshot` (Codable, `version` 1; a newer or damaged file decodes
  to nil → "Open Finance Tracker…") built by the pure `WidgetSnapshotBuilder` from domain values with
  the Dashboard's own math: `MonthComparison` (this month to date vs the same day-range last month),
  `BudgetCalculator` (active categories' budgets, highest spent/limit first, 3), `Balances.summary`
  (net worth, whole household — no person filter), `needsReview` count, next bill (an unpaid due
  "Remind me" expense occurrence, else the next active expense occurrence within 45 days). Display
  strings come from a `format` closure (`Money.format`, the user's currency). App Lock on → a locked
  snapshot with no amounts, counts or names (`holdsAmounts == false`). Sample data present
  (`SampleDataService.hasSampleData`) → `isSample` ("Sample" tag).
- `Services/WidgetSnapshotService` is the ONE writer: `write(container:to:…)` fetches through a
  fresh, never-saved `ModelContext` and replaces the file with one `Data.write(options: [.atomic,
  .completeFileProtectionUntilFirstUserAuthentication])` (the G5 allow-list names exactly that line;
  a verify.sh seatbelt allows no other write, move, delete, save, insert or UserDefaults in the
  file, and nothing in `App/Widget/Sources` / `App/SharedWithWidget` may import SwiftData, use
  UserDefaults or write a file). Triggers: scene `.active` (start + debounced refresh),
  `ModelContext.didSave` of the app's own container (debounced 2 s; other containers ignored),
  `.background` (immediately), `.financeDataReplaced` (restore / erase), and explicit
  `refreshNow()` after Clear sample data, Erase all data and the App Lock toggle (SettingsView).
  After each write `WidgetCenter.shared.reloadAllTimelines()`. No container (GR-13 refusal) or no
  App Group → nothing is written.
- Deep link: `CFBundleURLTypes` scheme `financetracker`; `RootView.onOpenURL` passes a
  `WidgetLink.parse(url)` hit to `openWidgetLink` (review → Dashboard tab, path
  `[WidgetLink.review]` → `ReviewQueueView` via `.navigationDestination(for: WidgetLink.self)`);
  every other URL (files from "Open in…") goes to `IncomingImport` exactly as before.
- verify.sh: the tenet, G5 and Theme checks also scan `App/Widget/Sources` and `App/SharedWithWidget`
  (`ThemeColors.swift`'s one component initialiser allow-listed); the Release step also requires the
  embedded `FinanceTrackerWidget.appex` without test hooks. Guardrail names:
  `WidgetSnapshotServiceTests` (4) + `PinnedLocationsTests.testWidgetSnapshotLocationIsPinned`, core
  `WidgetSnapshotTests` (6 by name).

**Investments**
- **Values (P1)**: `ValuationRecord` (no relationship; `accountId`) and `AccountRecord.investmentKindRaw`.
  `ValuationService` is the one writer (`record` = batch upsert, one per account per day, one save;
  `edit`; `delete(id:)`); verify.sh G5 allows record deletes only there, in `BackupService` and in
  `SampleDataService` for files naming `ValuationRecord`. `AccountDetailView` looks the account up by
  id. Update Values (`ValueUpdateSheet`) is the only way to record values; no adjustment
  transactions.
- **Holdings from positions files (P2a)**: `FinanceCore.Holding` (`valuationId`, `accountId`,
  symbol/name, quantity/price/cost basis as exact canonical TEXT via `DecimalText` — never `Double`,
  never rounded on store; `value` in cents; `kindRaw` verbatim) and `Account.positionsImportKey`
  (`"<preset>:<last 4>"`). Stored as `HoldingRecord` (13 properties, no relationship) in
  `PersistenceController.modelTypes`. `PositionsCSV.parse` (pure, never throws) →
  `PositionsImportPlan.make` (exact inserts/updates/deletes; pre-selection `suggestedTargets`) →
  `Services/PositionsImportService.apply` (checks the store still matches, values through
  `ValuationService.stageImported`, then holdings and accounts, ONE save, rollback on failure). It is
  the only writer of holdings besides `BackupService` (restore/erase) and `SampleDataService`;
  `ValuationService.delete` deletes a value's holdings in the same save. verify.sh G5 extends the
  delete allow-list to files naming `HoldingRecord` (ValuationService, PositionsImportService,
  BackupService, SampleDataService). Orphan holdings are kept, not shown. Views:
  `PositionsImportFlow`, `PositionsImportPreviewView` (recomputes the plan from `@Query` on every
  change, writes nothing, closes on `.financeDataReplaced`), reached through the one import flow.
  Account detail shows "Holdings as of …" (`ValueHistory.holdingsAsOf` / `displayOrder`, 25 rows,
  then `AccountRoute.holdings` → `HoldingsListView`); holdings are read-only.
  `DataSignature.holdings` keys the detail's `RenderCache`. Preview facts and warnings come from
  FinanceCore as values (`PositionsImportPlan.Fact`, `PositionsWarning`) and are formatted in the
  app's currency. `DecimalText.cell` is the positions cell cleaner; `TransactionCSV`'s amount parser
  is deliberately NOT built on it — its rules differ (amounts are made positive and typed by
  column/sign, `(x)` handling and currency words differ) and sharing would change released import
  behaviour for no user gain.
- **Values CSV (P2b)**: `FinanceCore.ValuesCSV` (export of values and holdings, parser with presets
  `ValuesPreset.native` / `.monarchBalances`) and `ValuesImportPlan` (pure: additions, already-there
  count, differences, new accounts, skipped lines; `changes(useFileFor:skippedNewAccounts:)` turns
  the user's choices into exact inserts/updates — default none, Keep yours). App:
  `Services/ValuesImportService` (read once with the 5 MB cap, exports scoped like backups — no
  sample records, `apply` checks the store first: no update of a value that has holdings, accounts
  still investment, then `ValuationService.stageImported` + new accounts, ONE save, rollback) and
  `Features/ImportExport/ValuesImportView.swift` (`ValuesImportFlow`, `ValuesImportPreviewView`;
  closes on `.financeDataReplaced`).

**Import** (`docs/requirements/IMPORT.md`; formats in `DATA_FORMAT.md`; no stored-schema change, IMP-GR-13)
- FinanceCore `ImportExport/Import/`:
  - `ImportReader` (limits 20 MB / 200,000 lines before parsing; UTF-8/BOM, UTF-16 BOM,
    Windows-1252; refusals with IMPORT.md §6.3 text; `delimiter(of:)`: `,` `;` tab →
    `ImportTable.delimiter`, `CSVCodec.records(_:delimiter:)`).
  - `ImportDetector` (`ImportFormat` ids `native`/`monarch`/`mint` = the released `CSVPreset` raw
    values, plus `.custom` with format id `layout` for a mapped file; `ImportKind` routes positions/values files; `PositionsCSV.detect`
    for brokerage markers; `ImportKind.howToGet`, IMP-39).
  - `ImportParser` (`ImportedRow`, exact `Decimal`, dates, transfer markers;
    `parse(_:layout:singleAccountName:…)` with pending rows and `balanceAfter`; `balances` for a
    Monarch balances file, IMP-38). `ImportDates` (`ImportDateOrder`, `decide` over a whole column →
    `.decided` / `.ask(example:)` / `.notNeeded`; `ImportParser.day(…, order:)` — nil order = the
    known formats' rule). `ImportNumbers` (`ImportDecimalMark` by evidence, `amount(_:mark:)`,
    `valueCell` for sheets).
  - `ImportLayout` (the mapping: kind, field → column, sign, date order, mark, guessed fields, values
    label column / skipped names; `signature(of:)`, `shortId` FNV-1a, `suggest(for:)` from header
    synonyms — every one a guess), `ImportLayoutStore` (`importLayouts`, ≤ 50) and `ImportAccountMap`
    (`importAccountMap`, source keys, last 4 from the file name, `preselect` = remembered-and-active
    or the unique last-4 match) with `ImportStoredRead` (absent / readable / unreadable / newer —
    `mayReplace` false only for a newer build's).
  - `ImportPlan.make(files:balances:…)` — the ONE source of preview numbers and of what is written:
    one or several `ImportPlanFile`s (IMP-45; rows carry `file`, identity `ImportRef` = file ×
    1,000,000 + line; overlapping files keep, per duplicate key, the rows of the file with the most of
    them — `inOtherFile`), accounts, `TransferMatcher` pairing (across files), exact duplicates as
    multisets (a row is never added twice, IMP-24/25), `LookAlikeMatcher`, categories via `CategoryMapper` (IMP-18: folded unique matches,
    per-source synonym tables tested against the seeded categories, Create for migration sources
    `ImportFormat.isMigrationSource`, bank guesses that never create; `ImportFileCategory` rows +
    `ImportChoices.categoryTargets`, IMP-19; `CategoryCreator` gives a created child its parent's
    look), IMP-10 opening balances (incl. running-balance starting balances, IMP-10a), IMP-15 Keep
    today's balance, IMP-38 starting balances of created non-investment accounts (`UnusedBalances`
    for the rest), `pending`, `balanceChecks` (IMP-11, information only), review flags (per file
    format; `ImportPlanFile.flagsEveryRow` = the layout has guesses), summary.
  - `WideSheet` (IMP-46: `detect` by shape, `series`, `isTotal`, `values` → a `ValuesFile` for the
    unchanged `ValuesImportPlan`).
  - `ImportUndo` (`ImportUndoRecord` JSON, `ImportUndoPlan` IMP-30 a–d; the app prunes the account map, IMP-30e).
  - `TransactionCSV` keeps the export and the small helpers the importer uses (`guessAccount`,
    `splitTags`); every import goes through `ImportPlan`.
- App `Services/ImportService`: read once in place, coordinated; `existing(context:)` snapshot;
  `prepare(_ files:kinds:…, remembered:)` off the main actor (several files: transactions files + at
  most one balances file, anything else refused naming the file; a header asked about before uses
  its remembered layout; a wide sheet → `.mapping`; `.layout(l)` kinds re-check the file's own
  date/decimal evidence; single-account layouts get one `AccountQuestion` per source key, rows target
  `.skip` until answered, `Session.answering(_:)`); `Session.planned(_:)` → `PlannedImport` (the only
  maker, tied to its session by `sessionId`; the preview re-plans off the main actor and Import
  applies that plan). `apply`: fingerprint stale check → unique import time (+1 ms) → clear
  `importUndo` → insert the plan + kept opening balances → ONE save (rollback; the previous undo put
  back) → write the undo record → `rememberLayouts` / `rememberAccounts` (only after the save; the
  values flow calls `rememberLayouts` after its own save); the "N bills repeat" count runs off the
  main actor after the save (`RecurringCheck`). `undo`: `ImportUndoPlan` → delete/restore → ONE save
  → clear → prune the account map (`pruneAccountMap`) → `.financeDataReplaced`.
  `BackupService.restore`/`eraseAllData` and `SampleDataService.clear` call
  `ImportService.clearUndo()` first. verify.sh: in import code only `ImportService.undo` deletes
  (G5); only `ImportService` (and the in-memory reset in `LaunchOptions`) names the remembered keys;
  the mapping view deletes nothing (IMP-GR-5 list).
- `Services/ImportInbox` (IMP-3 / IMP-GR-8; the only file-deleting import code, G5 allow-listed):
  `deleteCopy` of a regular direct child of the standardised `Documents/Inbox`, called by `readFile`
  after every read; `cleanLeftovers` at launch.
- "Open in…": `Info.plist` document types (CSV, TSV, plain text, viewer,
  `LSSupportsOpeningDocumentsInPlace`), `RootView.onOpenURL` → `Features/ImportExport/IncomingImport`
  (`IncomingImport.shared`: batches URLs arriving within 0.4 s, waits while locked
  (`FinanceTrackerApp` sets `isLocked`), until the launch cleanup ran (RootView `.task`, after 1 s)
  and while anything is presented — `presentedDepth()` over the key window's root; then publishes
  `ready` for RootView (its own `ImportFlowModel`, presentations and result card with Undo) or, while
  onboarding shows (depth 1), for `OnboardingView`; while waiting, `IncomingBannerWindow` (level
  normal + 1, no touches, above the keyboard) shows the banner).
- Views: `Features/ImportExport/ImportFlow.swift` (`ImportFlowModel`: picker or `-UITestImportFile`,
  reading with a "Reading N rows…" line + Cancel after 0.5 s, routing to the transactions preview,
  the positions/values previews via their `prepare(data:…)`, the "Which brokerage?" / "Which app or
  bank…?" dialogs, §6.3 errors; `mapping`, `accountQuestion`, `paste`, `map`, `remap`, and
  `afterDismiss` — the next sheet is presented from the closing sheet's `onDismiss`),
  `ImportPreviewView.swift` (preview, accounts/look-alike/unpaired/unreadable lists; re-plans off the
  main actor on every choice; closes on `.financeDataReplaced`) and `ImportMappingView.swift`
  (`ImportMappingView`: kind, first rows as a grid / stacked text at AX sizes, field menus with guess
  notes, sign with the file's example rows, day-first question, live sample, values-sheet account
  switches; `ImportAccountQuestionView`). `PasteButton` in Import / Export, the format list and the
  mapping screen. Import / Export keeps a single `fileImporter` (modes file/backup); the Update
  Values sheet uses `.importFlow(isPicking:model:onImported:)`. The picker allows several files
  everywhere except Restore. DEBUG hooks: `AGENT_GUIDE.md` (`-UITestImportFile a+b`,
  `-UITestOpenURL`, `-UITestOpenURLOnReturn`: `LaunchOptions.deliverAsOpenIn` copies into
  Documents/Inbox, then `IncomingImport.receive`).
- **Accounts & net worth A1 "See the trend" (ACC-1…8, 8a; no stored-schema change, generation 5).**
  FinanceCore `Reports.accountBalancesOverTime(…, in:, now:, calendar:)` / `netWorthOverTime(…, in:,
  now:, calendar:)` are the ONE derivation behind every chart (ACC-GR-18): Reports (Net worth,
  Account balances), the Accounts page chart, the Dashboard sparkline and the account detail's
  "Balance over time" (app bridge `TrendSeries` in `Features/Accounts/BalanceTrendViews.swift`).
  Points = the end of every COMPLETED month of the interval (`end <= now`) + a last point `isNow`
  when `now` is inside the interval; the current month has no month-end point. The now point is
  `Balances` with no `asOf` (net worth: `Balances.summary(…).total`), i.e. exactly the headline and
  the row balances — future-dated rows included, as there. Derivation rules (`Reports.activity` →
  `AccountActivity`): an account counts from the start of the day of its earliest transaction
  (either side), recorded value or `createdAt` (ACC-4); an archived account counts up to and
  including the month of its last activity (transaction either side or value; none → its start
  month) and never in the now point (ACC-5). Net worth's month ends start at the month of the
  earliest account start. `BalancePoint` gains `isNow` and `isRecorded` (a value recorded in that
  point's month: drawn filled, ACC-8). `Reports.trendInterval(monthEnds: 12, now:)` = the charts'
  window (12 month ends + now). `BalanceTrend` (FinanceCore) makes the words: "Up $X since Oct 2025"
  (ACC-2), the VoiceOver summary ("Net worth, up $X over 6 months, from $A at the end of April 2026
  to $B now.") and the fewer-than-two-points line (ACC-3); money and month formatting are passed in /
  fixed (`en_US_POSIX`, the calendar's zone). App: `AccountBalanceSnapshot.netWorthPoints` (Accounts
  page, household-wide) and `DashboardSnapshot.netWorthPoints` (accounts in view;
  `DashboardSnapshot.inView(_:…)` applies the person filter once, used by `DashboardView` and the
  tests); views `BalanceTrendChart` (points marked, `chartYScale` without zero, `CompactYAxis` /
  `MonthXAxis` from `ReportCharts.swift`, now internal; ONE accessibility element with the spoken
  summary — per-mark elements made XCTest's snapshots flood the log and crash the runner; axis
  labels capped at xLarge so months don't run together at AX sizes), `NetWorthSparkline`
  (no axes, `accessibilityHidden`: the change text carries it), `TrendCaption`. The Accounts page
  chart links to `AccountRoute.netWorthReport` → `ReportsView(kind: .netWorth, period:
  .last12Months)`. Reports → Net worth: the chart only with ≥ 2 points, "Now" as the last row, the
  footer "Archived accounts count until their last transaction, value or balance update." (A2 wording), and the one-time caption
  `NetWorthNotice` (UserDefaults `netWorthPastTotalsNoticeSeen`, device-only, pinned, reset by
  `LaunchOptions.prepareDefaults`; written only when shown and only if absent). Colours: the accent
  via `Theme.accent`, hollow points filled with `Theme.chartPointFill` (the grouped row colour).
  Charts write nothing (ACC-GR-1, `NetWorthTrendAppTests.testChartsWriteNothing`).
- **Accounts & net worth A2 "Correct any balance" (ACC-9…18, ACC-37; generation 6, no property
  change).** Family rule in FinanceCore (`Valuation.family(ofSource:)`, `Account.valuationFamily`,
  `ValueHistory.anchor/existing(…family:)`, `upsert` by source family); `Balances`, `Reports`
  (month ends, `isRecorded`, now point), `ValueHistory.entries(account:)` (a balance account's FIRST
  update carries `appBalance` = opening + every transaction on or before its day, so its
  "Not in your transactions" is `value − appBalance`), `holdingsAsOf` (values only),
  `PositionsImportPlan` / `ValuesImportPlan` / `ValuesCSV.export` / `exportHoldings` (values only;
  `ValuesCSV.balanceUpdatesLeftOut` for the result line) all go through it. `BalanceUpdate`
  (sign rule) and `UpdateRowFacts` (the sheet's "In the app" for the END of the chosen day, last
  point, the point a Save replaces, the difference) are pure. `ImportExisting.valuations` (read
  only; in the stale fingerprint): an account with any balance-family point is anchored —
  `ImportPlan` makes no `BalanceLine` / `OpeningBalanceChange` for it (Keep today's balance neither
  offered nor applied) and lists it in `anchoredLines` ("follows your update on …"); the I2
  balance check starts from the latest update on or before its day. `ImportPlan`'s card
  "What you owe today" is `-typed` (was `-abs`). App: `ValuationService.record` reads each entry's
  account and writes its family's source (`manual` / `balance`), refuses a negative only for a value,
  one save (injectable `save:` for tests), all or nothing; `edit` keeps the point's family and
  clashes only within it; `stageImported` refuses any balance-family insert or update (imports write
  values only). `ValueUpdateSheet` is ONE component with two titles (Update Value(s) / Update
  Balance(s)); ids `values.*` unchanged, `balances.*` new; a ± button for overdrafts / credits; the
  per-row facts are cached (`RenderCache`). Update buttons: `UpdateSectionHeader` (icon + the word)
  on the Accounts page's Cash & credit (`accounts.updateBalances`) and Investments
  (`accounts.updateValues`, moved from the in-list row) headers and the Dashboard Accounts
  (`dashboard.updateBalances`) / Investments (`dashboard.updateValues`, moved) card headers; the
  account detail's `accountDetail.updateBalance`, header "Updated Oct 22 · incl. ±$X logged since",
  "Balance updates" list (`accountDetail.balanceUpdate`, edit by tap in `ValueEditSheet`, delete by
  swipe + one confirmation through `ValuationService.delete`). Rows of updated accounts say
  "as of <update day>" (`AccountRow.asOfText`). Editor footer counts the other family
  (`AccountEditing.keptButUnusedText`). Values export result line (`importExport.valuesExportResult`).
  Reports footer adds the balance-updates rule. Charts: ONE y-domain rule
  `BalanceTrend.chartDomain` (near the data, ±10 %, 1/2/2.5/5 steps, 0 only when the data reaches
  it) for Reports → Net worth (its area fills from the domain's bottom, not $0), the Accounts page,
  the sparkline and the detail. `schema.txt` lists `Enum …` raw-value lines (every stored enum +
  `Valuation.knownSources`, built by `SchemaTripwireTests.storedRawValues`); released fixtures'
  enum values may only grow. Static check (verify.sh, ACC-GR-4): the Update sheet, `ValuationService`
  and the account detail never construct a `TransactionRecord`, call a transaction writer or assign
  `openingBalance`.
- **Accounts & net worth A3 "Name it like the bank; debts and the house" (ACC-19…28, ACC-38;
  generation 7, backup v5).** First step ACC-GR-10: domain `Account.typeRaw` verbatim (`type`
  computed; its setter and `AccountRecord.accountType`'s write only when the value changes),
  `toDomain` / `AccountRecord(_:)` / `update(from:)` pass the raw type through, `AccountEditing`
  writes the type only when the picker changed it (`Form.typeChanged`), the kind only when picked for
  a type that has kinds (`pickedKindRaw`, `AccountEditing.kinds(of:)`), the institution only when its
  field was edited (`Form.institution`, trimmed). Stored: `AccountRecord.institution: String = ""`,
  `AccountType.loan/.property`, `LoanKind`, `PropertyKind` (enum lines in `schema.txt`), generation 7.
  Backup v5 (`BackupCodec.WireAccount`: `type` as a String verbatim; `institution` always written, a
  v5 account without it refused; v1–v4 only the six old types; writing a v<5 document with A3 data
  throws `cannotWriteOlderVersion`; `BackupDocument.accountsOfUnknownType` / `unknownTypeNote` for
  the restore summary). Undo: `ImportAccountSnapshot.institution` (decoded missing as "") and
  `AccountRecord.importSnapshot` include it, so a created account whose bank name was set is
  "changed" and kept. FinanceCore `Institutions` (built-in list, household's own first,
  `suggestions`, `isHalfTyped`, `chip`, `suggestedName` — property from its kind only — and
  `nameClashes` folded like imports), `PositionsPreset.matching(institution:)` / `ordered` (the
  "Which brokerage?" dialog lists the preset of the accounts' institution first; never applied
  without a tap; `ImportFlowModel.preferredAccountIds` from the Update Values sheet's rows),
  `OpeningBalanceEntry` (the editor's "What you owed at the start", positive for a card / loan, stored
  −value; an untouched field keeps the stored number exactly), `BalanceUpdate.fieldTitle /
  allowsNegative / otherChangeLabel / historyFooter / loanChangeText` (a loan: "Not in your
  transactions", "Paid down $X since …" in the trend line, history rows and VoiceOver —
  `BalanceTrend.text/summary(loan:)`), `NetWorthSection`, `NetWorthSummary.property/loans/assets/
  debts`. `TransactionCSV.guessAccount` guesses loans from whole words only (returns a `loanKind`;
  `ImportFileAccount.guessedLoanKind`); ACC-38: `ImportPlan` never pairs a marked row on a loan or
  property account (`UnpairedGroup.aboutALoanOrProperty` + `loanPaymentLine`, Leave out as every
  group). App: `AccountFormSections` (Type → Bank / brokerage with suggestions + "Chase?" chip → Kind
  → Name with the grey suggested name; no bank row for Cash or Property; at accessibility sizes the
  Type row is a full-width wrapping `Menu`), `AccountEditorView` / onboarding share the name rules
  (Save uses the suggestion; a clash shows the hint and disables Save), `AccountListView` sections by
  `NetWorthSection` (ids `accounts.updateProperty` / `updateLoans`, `accounts.propertyTotal` /
  `loansTotal`), `AssetsDebtsCaption` on the Accounts page and the Dashboard, `AccountRecord.subtitle`
  ("Chase · Checking · Sam"), `AccountKindUI` (kind labels / symbols), the Dashboard's Update Balances
  ordered Cash & credit → Property → Loans, `ValueUpdateSheet` ("Estimated value" with no ±, "Last:"
  line for a property), the import preview's D-2 line (`importUnpaired.loanLine.N`), the restore
  summary's unknown-type line (`restore.unknownTypes`). Sample data adds Rocket Mortgage (monthly
  statements, −$710 each) and Home (two estimates), with their own PRNG.
- **Accounts & net worth A4 "From a screenshot" (ACC-29…35, ACC-GR-12; generation 8).** Stored:
  `Valuation.balanceScreenshotSource` / `valueScreenshotSource` in `knownSources` (`schema.txt` enum
  line, generation 8; `Valuation.isScreenshotSource`). FinanceCore `BalanceScreenReader`
  (`Balances/`): `read(lines:now:calendar:)` → `Reading` (candidates: label, signed amount, masked
  `accountTitle`, `lastFour`; `asOf`) — label phrases matched on folded words (longest match;
  excluded phrases own their amount; a label right after a one-word exclusion is excluded too),
  amounts need `$` or two decimals (no `+`, `%`, `/`, €/£/¥; minus / parentheses / `CR` negative),
  pairing same row → label row next to an amount row → account-list rows with a last-4; titles
  masked (5+ digits → "…" + last 4); `labels(for:)` tiers per type, `oneAccount` (`.fill` / `.chips` /
  `.nothing`), `batch` (`fills` / `others`), `fieldValue`, `isEligible`, `bannerText`. App:
  `BalanceScreenshotService` (UIImage / `Data` → `Reading`, nothing kept), `ScreenshotRead.swift`
  (`ScreenshotReadRow` — PhotosPicker or the DEBUG fixture button, "Reading…"; `ScreenshotFill`
  state — banner, message, chips, others, filled texts; `ScreenshotFillRows`; `ScreenshotSparkle`),
  `ValueUpdateSheet` (read row on top; typed rows tracked by a changed-value binding;
  `ValuationService.Entry.fromScreenshot` when the filled text is unchanged), `AccountFormSections`
  (`screenshotRows`, `fieldFromScreenshot`), `AccountEditorView` (new accounts only;
  `AccountEditing.Form.currentValueFromScreenshot`), `AccountDetailView` ("From a screenshot").
  Static check (verify.sh, ACC-GR-12): the screenshot-flow files never write files, touch
  `ReceiptStore`, the pasteboard, UserDefaults, export/share APIs or `ocrText`, nor hold an image,
  its bytes or text lines in `@State`.
- **Open on Desktop (DESKTOP1, as built 2026-11-08).** Settings → Open on Desktop (`MoreRoute.desktop`,
  `DesktopView`) → Start: `DesktopModel.start` finds the Wi-Fi IPv4 (`DesktopNetwork`: `NWPathMonitor(.wifi)`
  once, then `getifaddrs` for that interface), loads the identity (`DesktopIdentity`: Keychain P-256 key
  `com.codizard.financetracker.desktop.key`, certificate label `…desktop.certificate`, SAN = the address,
  replaced when the address changes or < 30 days remain) and starts `DesktopServer` (`NWListener`, TLS
  1.2–1.3, ALPN http/1.1, `requiredInterfaceType = .wifi`, `requiredLocalEndpoint` = address + random
  port 49152–65535, no peer-to-peer, ≤ 4 connections — an idle keep-alive one is closed to make room — 10 s
  per request, 20 s keep-alive, 200 requests per connection; an `NWPathMonitor` stops it when the address
  goes). Each connection parses with `HTTPRequestParser` on the server queue and hands the request to the
  MAIN queue, where `DesktopRouter` (FinanceCore) checks rate → Host → method → POST origin / JSON →
  page files / `POST /api/pair` → session cookie → CSRF, then calls `DesktopDataProvider` (reads: a fresh
  `ModelContext`, autosave off, never saved; `DesktopAddService.add`: lock / gate → account, category,
  `Validation`, `DuplicateFinder` → `TransactionEditing.addNew` in its own context → one save). Pairing
  state is `DesktopAuth` (FinanceCore; `SecRandomCopyBytes` and the clock injected). Stops:
  `FinanceTrackerApp` forwards every scene phase (`scenePhaseChanged`) and App Lock change
  (`appLockChanged`, from `syncLockWindow`); the model observes `protectedDataWillBecomeUnavailable`;
  `DesktopView.onDisappear` → `screenClosed`; a 5 s timer checks the 10-minute idle limit
  (`DesktopLifecycle`). The page (`App/Sources/Desktop/Web/`, copied into the bundle as resources) builds
  its DOM with `textContent` only; its CSS starts with `DesktopTheme.cssVariables` (ThemePalette, the
  user's accent, Light / Dark / Increased Contrast). `DesktopInterface.desktopLoopbackForTestsOnly` and
  `DesktopIdentity.Names.tests` exist only in DEBUG (the app unit test's TLS round trip on 127.0.0.1);
  verify.sh checks both are absent from the Release binary. The entry form's new-transaction insert is
  `TransactionEditing.addNew` too (one insert path; its validation words are `TransactionEditing.message`).

- **Send a file to the phone (DESKTOP2, as built 2026-11-19).** The desktop page's "Send a file" control POSTs ONE
  file to `/api/import` as one `application/octet-stream` body, with the session cookie + `X-CSRF-Token` and a
  `?format=<allowlist>&name=<label>` query. The parser's body limit is now decided per request by an injected pure
  resolver (`HTTPRequestParser(bodyLimit:)`, `DesktopUpload.bodyLimit`): 5 MB only for `/api/import` when the request
  carries the current session (checked off-main against `DesktopSessionSnapshot`, which `DesktopModel` keeps in step
  with `DesktopAuth` on the main actor), else the 32 KB `HTTPLimits.desktop` default — so an unauthenticated or
  over-size upload is refused (401 / 413) before a big body is buffered. `DesktopRouter` carves `/api/import` out of
  the JSON-only POST gate (octet-stream checked in `upload(...)`, after the session + CSRF gates), decodes the
  allowlisted `DesktopUpload.Request` (filename sanitised to a label), and calls `DesktopDataSource.importUpload` →
  `DesktopDataProvider` (App Lock → `.locked`/423, gate held → `.busy`/503, else the injected `importSink`). The
  Desktop folder writes nothing: the sink, wired in `RootView` to the root `ImportFlowModel`, calls
  `receiveDesktopUpload` — an import already open → `.alreadyOpen`/409, else it builds an `ImportService.PickedFile`
  from the bytes (the paste path, no temp file) and drives the existing preview; the POST answers 200 "Sent — check
  your phone" at once. Only the user's confirm in the preview writes, through the one `ImportService.apply` path; a
  renamed backup is refused there (`ImportReader.looksLikeBackup`, by content). No stored-schema change.
