# My Private Tally — Architecture & Decisions (v0.1)

Source spec: `personal_finance_tracker_spec_v0_1.pdf` (tenets: privacy first, offline first,
user owns data, free, local by default, low friction, everything in repo). UX reference: Monarch
(dashboard, single transaction list, recurring calendar, budgets, reports) — UX only. Bank sync,
accounts, collaboration, backend are OUT.

## Hard rules (every contributor)
- Zero third-party dependencies. Apple frameworks + the local `FinanceCore` package only.
- No network calls anywhere. No analytics, no SDKs. Vision OCR on device only.
- iOS 17.0 minimum, iPhone only, Swift 5 language mode (not Swift 6 strict concurrency).
- Use only mature, well-documented iOS 17 APIs. No beta/iOS 18+ APIs.
- All logic lives in `FinanceCore` (Foundation only, must compile + test on Linux). The app layer is
  a thin shell: views, SwiftData storage, Vision/camera/LocalAuthentication glue. No business math
  in views.
- Money is `Decimal`, never `Double`. Amounts stored POSITIVE; `type` gives direction.

## Repo layout
```
project.yml                     XcodeGen spec (sources are globbed dirs -> no pbxproj conflicts)
Packages/FinanceCore/           SwiftPM, Foundation-only, Linux-testable
  Sources/FinanceCore/{Domain,Balances,Budgets,Recurrence,Search,Reports,ImportExport,Receipts,
                       Suggestions,Detection,Duplicates,Comparisons,SampleData,Support,Theme}/
  Tests/FinanceCoreTests/
App/
  Sources/App/                  FinanceTrackerApp.swift, RootView (tabs)
  Sources/Persistence/          SwiftData @Model classes + mapping to FinanceCore value types
  Sources/Features/<Feature>/   Dashboard, Transactions, Entry, Accounts, Categories, Recurring,
                                Budgets, Reports, Search, Receipts, Settings, ImportExport,
                                Onboarding, Review, Intents
  Sources/Services/             ReceiptStore (files), OCRService (Vision), AppLock, BackupService,
                                RecurringProcessor, CSVImportService, SampleDataService
  Sources/Shared/               formatters, small reusable views
  Resources/                    Assets, Info.plist keys via project.yml
  Tests/                        app unit tests (run on Mac only)
docs/                           ARCHITECTURE, DATA_FORMAT, PRIVACY, HANDOFF
scripts/verify-linux.sh         swift test + swiftc -parse on every app file
```
Build on a Mac: `brew install xcodegen && xcodegen generate && open FinanceTracker.xcodeproj`.
Bundle id `com.codizard.financetracker`, display name "My Private Tally".

## Domain contract (FinanceCore value types, all `Codable, Hashable, Identifiable, Sendable`, id = UUID)
- `TransactionType`: expense, income, transfer.
- `AccountType`: checking, savings, creditCard, cash, investment, other.
- `Account`: id, name, type, openingBalance: Decimal, isArchived, sortOrder, createdAt,
  owner: `AccountOwner` (me | partner | joint, 0.3).
- `Category`: id, name, parentId: UUID?, symbolName (SF Symbol), colorHex, isArchived, sortOrder.
  Exactly two levels (parent → child). Transactions may use parent or child.
- `ReceiptAttachment`: id, fileName (relative to app's Receipts dir), createdAt, ocrText: String?.
- `Transaction`: id, date, amount (>0), type, categoryId: UUID? (nil for transfers), merchant,
  accountId, toAccountId: UUID? (required iff transfer), notes, receipt: ReceiptAttachment?,
  tags: [String], recurringRuleId: UUID?, createdAt, updatedAt.
- Balance: account balance = openingBalance + income − expense − transfersOut + transfersIn.
  Credit cards: same formula; a negative balance = amount owed. Net worth = Σ non-archived balances.
- Investments (portfolio P1, `docs/requirements/PORTFOLIO.md`): `Account.investmentKindRaw`
  (`InvestmentKind`, kept verbatim) and `Valuation` (accountId, as-of day at noon, value ≥ 0 in
  cents, note, sourceRaw). A value-tracked account (`type == .investment`) with a value on or before
  a day: balance = that value + transactions dated AFTER its day (same-day ones are in the value);
  without one, the formula above. `Balances.*` and `Reports.*OverTime` take `valuations:` and
  `calendar:` as required parameters, so no caller can forget them. Rules (anchor, history split,
  one value per day) are `ValueHistory`.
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
  ruleId + occurrence date). App runs it on launch/foreground.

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
- CSV (RFC 4180, UTF-8, header row): `date,type,amount,merchant,category,account,to_account,notes,tags`
  date = `yyyy-MM-dd`, category = `Parent > Child`, tags `;`-separated. Import: header mapping with
  presets (own format, Monarch, Mint), creates missing accounts/categories, reports skipped rows.
- Backup = a folder `FinanceTrackerBackup-yyyy-MM-dd/` containing `backup.json` (schemaVersion,
  exportedAt, accounts, categories, transactions, recurringRules, budgets, settings) + `receipts/`.
  Exported via SwiftUI `fileExporter` with a directory `FileWrapper`; restored via `fileImporter`
  picking the folder. Restore = replace-all after confirmation. No zip, no deps.

## Receipts / OCR
- Images saved as JPEG in `Application Support/Receipts/`, file protection `.complete`.
- `OCRService` (app) → `VNRecognizeTextRequest`, `.accurate`, on device → lines of text.
- `ReceiptParser` (core, pure) → `ReceiptGuess {merchant?, amount?, date?, confidence}`:
  amount = TOTAL/AMOUNT DUE line, else largest money value; merchant = first plausible top line;
  date = first parseable date. Category + account suggested from that merchant's history.
- Killer flow: Capture → Confirm (prefilled entry form, one tap Save) → Done.

## UX (Monarch-inspired, low friction)
Tabs: Dashboard · Transactions · (+) Add · Budgets · More (Accounts, Recurring, Reports,
Categories, Import/Export, Settings). Entry: large amount field focused first, then merchant
(autocomplete from history), category, account (default = last used), date (default today), notes,
receipt. Remember last choices; merchant selection pre-fills its last category/account.
Dashboard: month income/expense/net, upcoming bills (14 days), top categories, account summary.
Default categories seeded on first launch per spec §5. Optional Face ID/Touch ID lock in Settings.

## As-built notes (where the code diverged from the plan above)
- Default categories add an **Income** parent (Salary, Other Income) to the spec §5 list, so
  income has somewhere to go. A "Cash" account is also seeded.
- **Actor isolation:** views that build other main-actor views from helpers are `@MainActor`;
  services (`RecurringProcessor`, `BackupService`, `CSVImportService`, `SampleDataService`,
  `ReceiptStore`, `OCRService`, `AppLock`) are deliberately not actor-isolated, because on the
  iOS 17 SDK View helper methods are nonisolated and could not call a main-actor service. Details
  and expected error text: `HANDOFF.md` risk 1.
- **One container:** `PersistenceController.shared` is the single on-disk `ModelContainer`, shared by
  the scene and `LogExpenseIntent` (lock-guarded; only a successful open is cached, so a failure is
  retried). The intent writes through `shared.mainContext` on the main actor, so a running app's
  `@Query` views show a shortcut-logged expense immediately; on a failed save it deletes only its
  own row rather than rolling back the shared context.
- **Store generation (GR-13, 2026-10-15):** `PersistenceController.storeGeneration` (5 = P2a schema)
  names the stored schema; UserDefaults key `storeGeneration` (pinned) holds the highest generation
  that opened the on-disk store. `shared` → `openSharedStore` → `openOnDiskStore` checks it BEFORE
  SwiftData sees the file: a higher value throws `StoreOpenError.writtenByNewerVersion(found:supported:)`
  and the file is untouched; after a successful open the marker is raised to max(recorded, current).
  In-memory stores and `openUncheckedForTests(storeURL:)` (migration tests) skip the check. On that error
  `FinanceTrackerApp.container` is nil and the scene shows only `NewerStoreView` (no store, no
  RootView, no recurring run, no lock; no action at all); every other open error is still
  `fatalError`. `LogExpenseIntent` goes through `QuickExpenseLogger.log(amount:merchant:opening:)`,
  which returns `newerStoreMessage` and writes nothing. The number is tied to the schema by the
  `# storeGeneration:` header of `App/MigrationFixtures/schema.txt` (`SchemaTripwireTests`). DEBUG
  `-UITestNewerStore` runs the real check on a throwaway suite ("generation 99") and a temp path.
- **Dashboard layout (Iteration B, 2026-10-16):** `FinanceCore.DashboardLayout` /
  `DashboardCard` own the rules (DASH-11): decode (unknown ids ignored, missing known cards
  inserted at their default place shown, duplicates first-wins, `review` first and shown,
  undecodable → default), and writing keeps unknown entries, unknown fields and unreadable array
  elements in place (`JSONValue`). The app stores it in `@AppStorage(DashboardLayoutStore.key)`
  (`dashboardLayout`, pinned). `DashboardView` only reads it and renders `visibleCards` through
  `card(_:snapshot:context:)`, where each card keeps its own condition. Everything the cards read
  from the store is computed once in `body` (`CardContext`): reading a `@Query` inside the `ForEach`
  child crashed SwiftUI (SESSION_HANDOFF §5); `DashboardEditView` (sheet, List in
  edit mode, `accessibilityActions` Move up / Move down) is the only writer, on a user action.
  `LaunchOptions.prepareDefaults()` removes the key on in-memory launches unless
  `-UITestKeepPreferences`.
- **Review flag:** `Transaction.needsReview` (FinanceCore + `TransactionRecord`, optional in
  `backup.json` so v0.1 backups still load). Set to true by exactly three sources: recurring
  auto-create (`RecurringProcessor.run`), an import (`ImportService.apply`: every row of a best known
  layout, "Add anyway" rows — IMP-29) and the Log Expense shortcut (`QuickExpenseLogger`). Cleared
  by Looks Good / Mark All Reviewed in the review queue, Mark Reviewed in the detail, the list's
  leading swipe, and any save of the entry form. Mark paid on a remind rule and receipt scans go
  through the entry form, so they are never flagged.
- **Sample data:** `FinanceCore.SampleData.generate` is deterministic (seeded, no clock or system
  randomness); `SampleDataService` inserts it with `isSample = true` on accounts, transactions,
  rules and budgets, reusing an existing non-sample account of the same name and type instead of
  duplicating it. Clear removes sample records and transactions created by sample rules; a sample
  account that the user's own data references is kept and un-flagged. `BackupService` applies the
  same scope (a sample account the user's data uses is backed up as a normal account), so backups
  contain no sample records. Onboarding is gated by `@AppStorage`
  `hasCompletedOnboarding`, set automatically when the store already has non-sample transactions.
- **Recurring suggestions:** `FinanceCore.RecurringDetector` (merchant + type groups, median
  interval, confidence); accepting one builds a rule starting at the next expected date (no
  back-fill). Dismissed suggestion ids are kept in `@AppStorage` as JSON, not in the store.
- **RenderCache:** `Shared/RenderCache.swift` is a reference-type memo held in `@State`, keyed by
  content hashes of the records (`DataSignature`) plus the current day for time-relative views, so
  Dashboard, Transactions, Reports and Budgets don't re-map every record on unrelated state changes.
- **Transactions import** (I1a, I1b): see "Import" below. `CSVImportService` is gone, and since I1b
  FinanceCore's old `TransactionCSV.import` too (its tests now drive ImportParser → ImportPlan);
  `TransactionCSV` keeps the export and the small helpers the importer uses (`guessAccount`, `splitTags`).
- **Restore is staged** (`BackupService`): build records → stage photos in `Receipts-restore-<uuid>`
  → replace records in one save → swap folders (`Receipts-previous-<uuid>` moved aside, then
  deleted). See `DATA_FORMAT.md`.
- **App lock** is hosted in its own `UIWindow` above all presentations (`AppLockWindow`), so it also
  covers open sheets.
- **Storage:** records link by UUID (no `@Relationship`); `RecurringRuleRecord` stores `Frequency`
  as a JSON string; the receipt is four flat columns on `TransactionRecord`. Every property has a
  default and nothing is `.unique` (kept CloudKit-compatible; CloudKit itself is off). No
  `#Predicate` is used; filtering and Decimal sorting happen in memory.
- New recurring rules default to **Remind me**, not auto-create. Remind items resolve oldest
  first; pausing then resuming a rule restarts it from today (no back-fill).
- Accounts and categories are **archive-only** (never deleted) because records reference them by id.
- Deleted-model safety: `PersistentModel.isGone` guards detail/editor screens; restore and erase
  post `.financeDataReplaced`, and `RootView` rebuilds the Dashboard, Transactions and Budgets
  stacks (More is kept so its result alert can show).
- Restore re-enables the app lock only if the device can authenticate. An app-switcher privacy
  cover is shown whenever the scene is inactive, lock or not.
- Import never adds a row twice (IMP-24/25, `DATA_FORMAT.md`).
- Formats, privacy and Mac bring-up: `DATA_FORMAT.md`, `PRIVACY.md`, `HANDOFF.md`.
- **Entry form + receipts (iteration 1, see `PRODUCT.md`)**: Save is the only commit button (the
  keyboard bar has only a hide-keyboard icon). One "Scan Receipt" row under the amount. `ReceiptCaptureView` only captures/reads
  and hands back an `EntryPrefill`; `TransactionEntryView` fills itself through
  `FinanceCore.ReceiptAutofill`, never overwriting fields the user edited, and only via "Use Receipt
  Values" when editing a saved transaction. Dashboard "Scan Receipt" = `TransactionEntryView(startsWithScan: true)`.
  One window (2026-10-12 user feedback): the capture is shown INSIDE the entry sheet
  (`isCapturingReceipt` swaps the sheet's content; `ReceiptCaptureView(onCaptured:onClose:)`), never
  as a second sheet; the entry view blocks a swipe-down while it shows.
- **Test hooks** (`App/Sources/App/LaunchOptions.swift`, DEBUG only): in-memory store, sample data,
  fixture receipt photo. UI tests in `App/UITests`; workflow in `AGENT_GUIDE.md`.
- **Category suggestions (iteration 2)**: `FinanceCore.CategorySuggester` (merchant history, else for
  expenses a `CategoryGuesser` keyword guess, for new incomes `incomeDefault`) is used by
  `ReceiptCaptureView.makePrefill` and by `TransactionEntryView.suggestCategory` (called from the
  merchant field's user binding and from `onChange(of: type)`; `categoryIsSuggestion` keeps a
  suggestion replaceable and a user's pick final). Rule category names must exist in
  `DefaultDataSeeder` (`CategoryRulesSeedTests`).
- **Income default (backlog 1)**: `CategorySuggester.incomeDefault` = the most-used active income
  category, else Income > Salary. Never when editing (`allowsIncomeDefault: false`) and never for a
  payer with only expense history (a refund). `RecurringEditorView` fills it for new income rules
  only, tracked by `suggestedCategoryId` (footer "Suggested for income"); the picker's binding
  marks a pick as the user's. The entry form re-scrolls the merchant section on
  `keyboardDidShowNotification` so the suggestion line is above the keyboard.
- **Receipt files (GR-7)**: `FinanceCore.ReceiptFileOwnership` decides what the entry form may
  delete (Cancel: its own captures; after Save: captures and the replaced original, minus the kept
  one). Every delete in the app goes through `ReceiptStore.deleteUnreferenced(_:in:)`, called after
  the save, which keeps any image a saved transaction still references.
- **Themes**: `FinanceCore.ThemePalette` (hex per Light/Dark/IC), `Contrast` (WCAG),
  `CategoryColorContrast` (render-only variant). `Shared/Theme.swift` maps to dynamic colours and
  applies the appearance + accent to every window (`overrideUserInterfaceStyle`, `tintColor`),
  including the lock cover's; SwiftUI `.tint` + `\.accentChoice` at the scene root. Keys
  `appearance` / `accentColor` (UserDefaults, pinned). Fills under white glyphs use the Light value.
- **Duplicate warning**: `FinanceCore.DuplicateFinder` (same type, amount at 4 places, normalized
  merchant, calendar day; never transfers or empty merchants). `TransactionEntryView` shows it for
  new entries only, under the merchant (`entry.duplicateWarning`, with the account), plus a short
  note in the keyboard bar while another field is focused (`entry.duplicateBarNote`) and one
  VoiceOver announcement when it appears; it never blocks Save.
- **Household (iteration 3b)**: `Account.owner` (`AccountRecord.ownerRaw`, default "me") and
  `FinanceCore.PersonFilter`; the app-wide choice is `@AppStorage(Household.filterKey)`. Screens
  apply it once at their input (`accounts.ids(for:)`, `transactions.inView(_:)` in
  `Shared/Household.swift`) and FinanceCore math is unchanged. `DataSignature.accounts` includes
  the owner. Partner name: `AppSettingsRecord.partnerName`. Semi-monthly schedules:
  `Frequency.semiMonthly` (engine computes the dates itself, not via `step`).
- **Data safety (Guardrails, `GUARDRAILS.md`)**: `PersistenceController.configuration(inMemory:storeURL:)`
  is the only store-configuration builder (app, previews, tests); `storeName` is pinned. Gate tests:
  `MigrationGuardrailTests` (real old stores in `App/MigrationFixtures`), `SchemaTripwireTests`,
  `PinnedLocationsTests`, FinanceCore `WireFormatGoldenTests`. Category picker scoping is
  `FinanceCore.CategoryScope`.
- **Portfolio P1**: `ValuationRecord` (no relationship; `accountId`) and `AccountRecord.investmentKindRaw`.
  `ValuationService` is the one writer (`record` = batch upsert, one per account per day, one save;
  `edit`; `delete(id:)`); verify.sh G5 allows record deletes only there, in `BackupService` and in
  `SampleDataService` for files naming `ValuationRecord`. Account screens are pushed by value
  (`AccountRoute`, `.accountDestinations()` on the More and Dashboard stacks); `AccountDetailView`
  looks the account up by id. Update Values (`ValueUpdateSheet`) is the only way to record values;
  no adjustment transactions. Backup schemaVersion 3; sample data adds Brokerage + 401(k) from a
  second seeded generator (the rest of the sample set is unchanged).
- **Portfolio P2a (holdings from positions files)**: `FinanceCore.Holding` (`valuationId`,
  `accountId`, symbol/name, quantity/price/cost basis as exact canonical TEXT via `DecimalText` —
  never `Double`, never rounded on store; `value` in cents; `kindRaw` verbatim) and
  `Account.positionsImportKey` (`"<preset>:<last 4>"`). Stored as `HoldingRecord` (13 properties,
  no relationship) in `PersistenceController.modelTypes`. `PositionsCSV.parse` (pure, never
  throws) → `PositionsImportPlan.make` (exact inserts/updates/deletes; pre-selection
  `suggestedTargets`) → `Services/PositionsImportService.apply` (checks the store still matches,
  values through `ValuationService.stageImported`, then holdings and accounts, ONE save, rollback on
  failure). It is the only writer of holdings besides `BackupService` (restore/erase) and
  `SampleDataService`; `ValuationService.delete` deletes a value's holdings in the same save.
  verify.sh G5 extends the delete allow-list to files naming `HoldingRecord` (ValuationService,
  PositionsImportService, BackupService, SampleDataService). Orphan holdings are kept, not shown.
  One import flow, two entry points (`PositionsImportFlow`, `PositionsImportPreviewView`): the
  Update Values sheet's first row (own `fileImporter` via `.positionsImportFlow`) and Import / Export
  (its single `fileImporter`, mode `.positions`). The preview recomputes the plan from `@Query` on
  every change, writes nothing, and closes on `.financeDataReplaced`. Account detail shows
  "Holdings as of …" (`ValueHistory.holdingsAsOf` / `displayOrder`, 25 rows, then
  `AccountRoute.holdings` → `HoldingsListView`); holdings are read-only. Backup schemaVersion 4;
  sample data adds 5 holdings to the sample Brokerage's latest value. `DataSignature.holdings` keys
  the detail's "Holdings as of …" `RenderCache`. Preview facts and warnings come from FinanceCore as
  values (`PositionsImportPlan.Fact`, `PositionsWarning`) and are formatted in the app's currency.
  R2-1 as built: `DecimalText.cell` is the positions cell cleaner; `TransactionCSV`'s amount parser
  was NOT moved onto it — its rules differ (amounts are made positive and typed by column/sign,
  `(x)` handling and currency words differ) and its behaviour and tests stay byte-identical; sharing
  would have changed released import behaviour for no user gain.
- **Portfolio P2b (values CSV)**: `FinanceCore.ValuesCSV` (export of values and holdings, parser
  with presets `ValuesPreset.native` / `.monarchBalances`) and `ValuesImportPlan` (pure: additions,
  already-there count, differences, new accounts, skipped lines; `changes(useFileFor:skippedNewAccounts:)`
  turns the user's choices into exact inserts/updates — default none, Keep yours). App:
  `Services/ValuesImportService` (read once with the 5 MB cap, exports scoped like backups — no
  sample records, `apply` checks the store first: no update of a value that has holdings, accounts
  still investment, then `ValuationService.stageImported` + new accounts, ONE save, rollback) and
  `Features/ImportExport/ValuesImportView.swift` (`ValuesImportFlow`, `ValuesImportPreviewView`;
  closes on `.financeDataReplaced`). Import / Export keeps its single `fileImporter` (mode
  `.values`). No stored-schema change.
- **One write path for transactions (IMP-GR-15, import I1a).** `TransactionRecord` lives alone in
  `Persistence/TransactionRecord.swift`; every stored property is `private(set)`; after `init` the
  only writer is `TransactionRecord.apply(now:_:)`; `setValue(forKey:)` is banned (verify.sh), which edits a `Fields` copy and ALWAYS sets `updatedAt = now`. The user's edits
  go through `Services/TransactionEditing` (entry form save incl. receipt attach/remove, Mark
  reviewed one/all, the list's review swipe); inserts (shortcut, Mark paid, auto-create, import,
  restore, sample data) pass every field to `init` (`needsReview:`/`isSample:` parameters).
  `TransactionRecord.update(from:)` was removed. verify.sh checks the `private(set)`s and that `apply`
  is the only writer function; the compiler rejects a direct `record.x = …` anywhere else. There are
  no category/account delete-reassignment paths (both are archive-only), so none to route.
- **Import (I1a "Do no harm", docs/requirements/IMPORT.md).** FinanceCore `ImportExport/Import/`:
  `ImportReader` (limits 20 MB / 200,000 lines before parsing; UTF-8/BOM, UTF-16 BOM, Windows-1252;
  refusals with §6.3 text), `ImportDetector` (`ImportFormat` ids `native`/`monarch`/`mint` = the
  released `CSVPreset` raw values; `ImportKind` routes positions/values files; `PositionsCSV.detect`
  for brokerage markers), `ImportParser` (`ImportedRow`, exact `Decimal`, dates, transfer markers),
  `ImportPlan` (accounts, `TransferMatcher` pairing, exact duplicates as multisets, `LookAlikeMatcher`,
  categories as today via `TransactionCSV.ImportState`, IMP-10 opening balances, IMP-15 Keep today's
  balance, review flags, summary — the ONE source of preview numbers and of what is written),
  `ImportUndo` (`ImportUndoRecord` JSON, `ImportUndoPlan` IMP-30 a–d). App: `Services/ImportService`
  (read once in place, coordinated; `existing(context:)` snapshot; pure `prepare` off the main actor;
  `apply`: fingerprint stale check → unique import time (+1 ms) → clear `importUndo` → insert the
  plan + kept opening balances → ONE save (rollback; the previous undo put back) → write the undo
  record; `undo`: `ImportUndoPlan` → delete/restore → ONE save → clear → `.financeDataReplaced`).
  `BackupService.restore`/`eraseAllData` and `SampleDataService.clear` call `ImportService.clearUndo()`
  first. Views: `Features/ImportExport/ImportFlow.swift` (`ImportFlowModel`: picker or
  `-UITestImportFile`, reading with a "Reading N rows…" line + Cancel after 0.5 s, routing to the
  transactions preview, the existing positions/values previews via their new `prepare(data:…)`, the
  "Which brokerage?"/"Which app or bank…?" dialogs, §6.3 errors) and `ImportPreviewView.swift`
  (preview, accounts/look-alike/unpaired/unreadable lists; re-plans off the main actor on every
  choice; closes on `.financeDataReplaced`). Import / Export keeps its single `fileImporter` (modes
  file/backup); the Update Values sheet uses `.importFlow(isPicking:model:onImported:)`. verify.sh
  G5: in import code only `ImportService.undo` deletes. No stored-schema change (IMP-GR-13).
- **Import I1b "Make it easy".** FinanceCore: `ImportPlan.make(files:balances:…)` takes one or
  several `ImportPlanFile`s (IMP-45; rows carry `file`, identity `ImportRef` = file × 1,000,000 +
  line; overlapping files keep, per duplicate key, the rows of the file with the most of them —
  `inOtherFile`; pairing runs across files; review flags per file format) and the rows of a Monarch
  balances file (`ImportParser.balances`, IMP-38: starting balances of created non-investment
  accounts, `UnusedBalances` for the rest). `CategoryMapper` (IMP-18): folded unique matches,
  per-source synonym tables (`synonyms`, tested to resolve in the seeded categories), Create for
  migration sources (`ImportFormat.isMigrationSource`), bank guesses that never create;
  `ImportFileCategory` rows + `ImportChoices.categoryTargets` (IMP-19); `CategoryCreator` makes a
  created child with its parent's look. `ImportKind.howToGet` (IMP-39). App:
  `ImportService.prepare(_ files:kinds:…)` (several files: transactions files + at most one balances
  file, anything else refused naming the file), `Session.planned(_:)` → `PlannedImport` (the only
  maker; the preview re-plans off the main actor and Import applies that plan, so the main actor
  runs only the stale check, the inserts and the one save; the "N bills repeat" count runs off it
  after the save via `RecurringCheck`), `apply(_:choices:…)` kept for tests. `Services/ImportInbox`
  (IMP-3 / IMP-GR-8; the only file-deleting import code, G5 allow-listed: `deleteCopy` of a regular
  direct child of the standardised `Documents/Inbox`, called by `readFile` after every read;
  `cleanLeftovers` at launch). "Open in…": `Info.plist` document types (CSV, TSV, plain text, viewer,
  `LSSupportsOpeningDocumentsInPlace`), `RootView.onOpenURL` → `Features/ImportExport/IncomingImport`
  (`IncomingImport.shared`: batches URLs arriving within 0.4 s, waits while locked
  (`FinanceTrackerApp` sets `isLocked`), until the launch cleanup ran (RootView `.task`, after 1 s)
  and while anything is presented — `presentedDepth()` over the key window's root; then publishes
  `ready` for RootView (its own `ImportFlowModel`, presentations and result card with Undo) or, while
  onboarding shows (depth 1), for `OnboardingView`; while waiting, `IncomingBannerWindow` (level
  normal + 1, no touches, above the keyboard) shows the banner). Onboarding: Welcome → Currency →
  "How do you want to start?" → Bring my data (its own `ImportFlowModel` + `fileImporter`) / Start
  empty (first-account step) / sample data. The picker allows several files everywhere except
  Restore. DEBUG hooks: `-UITestImportFile a+b` (picked together), `-UITestOpenURL`,
  `-UITestOpenURLOnReturn` (`LaunchOptions.deliverAsOpenIn` copies into Documents/Inbox, then
  `IncomingImport.receive`).

