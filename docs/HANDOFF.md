# Mac bring-up handoff

For the first person to open this project on a Mac. The app was written and reviewed without one:
`FinanceCore` builds and passes its tests on Linux, but **no app file has ever been compiled
against the iOS SDK**. Two rounds of independent API review (six reviewers) fixed about fifteen
compile errors on paper; more are expected. Your job is to get it building, run the smoke test,
and report what broke.

## 1. Prerequisites

- macOS with Xcode 15.0 or later (iOS 17 SDK). Xcode 16 also works in principle; see risk 1.
- An iOS 17+ simulator (any current iPhone). A physical iPhone is needed for the camera, real
  OCR on a photographed receipt, Face ID, and Siri (steps 9, 11 and 17 below).
- Homebrew, then `brew install xcodegen`.
- For a device: an Apple ID added in Xcode > Settings > Accounts (a free personal team is enough).

## 2. Generate and build

```sh
git clone <this repo> && cd PersonalFinanceTracker
(cd Packages/FinanceCore && swift test)      # should report 131 tests, 0 failures
xcodegen generate                            # writes FinanceTracker.xcodeproj and App/Info.plist
open FinanceTracker.xcodeproj
```

In Xcode: scheme `FinanceTracker`, destination an iPhone simulator, Product > Build (⌘B). Then
Product > Test (⌘U) to run `App/Tests`. For a device, select the `FinanceTracker` target >
Signing & Capabilities > Team, and change the bundle id if `com.codizard.financetracker` is taken.

The `.xcodeproj` is generated and git-ignored; never edit it by hand. After adding or removing a
file, run `xcodegen generate` again.

## 3. Expected first-build problems and how to report them

Most likely, by a wide margin: actor-isolation errors (risk 1). Also possible: a SwiftUI
type-checker timeout ("unable to type-check this expression in reasonable time") in a large
`body`, name clashes between SwiftUI's `Transaction` and `FinanceCore.Transaction` (app code must
qualify `FinanceCore.Transaction` / `FinanceCore.Category`), and a few signature mismatches in
Charts, App Intents or `fileExporter`. A missing-artwork warning for `AppIcon` is expected.

How to report: open the Issue navigator (⌘5), select all errors, copy, and paste the **complete
list** back to the agent, together with your Xcode version (`xcodebuild -version`). Don't fix
errors one at a time and rebuild in between; the first errors often cascade. From the command line
the same list is:

```sh
xcodebuild -scheme FinanceTracker -destination 'platform=iOS Simulator,name=iPhone 15' build 2>&1 \
  | grep -E "error:|warning: .*(isolat|Sendable)" > build-errors.txt
```

For runtime crashes, paste the crash message and the top of the stack from the debugger.

## 4. Risk list: APIs and patterns never compiled

Grouped by how likely they are to need a fix. File paths are under `App/Sources/` unless noted.

1. **Actor isolation (highest; the #1 class of findings in both review rounds).** The code is
   Swift 5 language mode against the iOS 17 SDK, where a `View`'s `body` is main-actor but its
   other methods and computed properties are *not*. The convention that follows:
   - A view that builds another main-actor view from a helper (`private var section: some View`,
     `func row(...) -> some View`) is itself marked `@MainActor`: `DashboardView`,
     `TransactionEntryView`, `TransactionDetailView`, `ReviewQueueView`, `OnboardingView`,
     `RecurringListView`, `RecurringEditorView`, `BillCalendarView`, `ReceiptCaptureView`, the
     app-lock helpers in `App/FinanceTrackerApp.swift` and `Services/AppLock.swift`,
     `QuickExpenseLogger` and `LogExpenseIntent.perform()`, `PersistenceController.preview`, and
     every test class.
   - Services are deliberately *not* actor-isolated, so any view helper can call them:
     `RecurringProcessor`, `BackupService`, `CSVImportService`, `SampleDataService`,
     `ReceiptStore`, `OCRService`, `AppLock`, `RecurringSuggestions`, `OnboardingGate`,
     `AppSettingsRecord.fetchOrCreate`, and `AppLockWindow` (only its `update` is `@MainActor`).
   - Small leaf views such as `ReceiptThumbnail` are not `@MainActor` at type level (that would
     make their memberwise init main-actor); only the method that touches UIKit is.
   Expected error text when the convention is broken somewhere: "call to main actor-isolated
   initializer 'init(…)' in a synchronous nonisolated context", "main actor-isolated property
   '…' can not be referenced from a nonisolated context", or "expression is 'async' but is not
   marked with 'await'". Usual fix: add `@MainActor` to the calling view type (not to the
   service). On Xcode 16 / iOS 18 SDK `View` itself is `@MainActor`, which removes most of these
   but may add Sendable warnings.
2. **SwiftData models and queries.** `@Model` classes declare their own `id: UUID` (so `Identifiable`
   uses UUID, not `PersistentIdentifier`); `Decimal`, `[String]` and optional `UUID` stored
   properties; recurring frequency stored as a JSON string; new 0.2 columns `needsReview` and
   `isSample` have defaults so a v0.1 store migrates lightweight. `@Query` is used only with
   `SortDescriptor`s; there is **no `#Predicate`** anywhere (filtering is in memory). Records link
   by UUID, no `@Relationship`. `Persistence/Records.swift`, `PersistenceController.swift`.
3. **One shared container.** `PersistenceController.shared` is the single on-disk
   `ModelContainer`, used by the scene and by `LogExpenseIntent` (lock-guarded, caches only a
   successful open). Check that a shortcut run while the app is open updates the visible lists,
   and that the shortcut still works when the app is not running (step 17).
4. **App Intents metadata** (`Features/Intents/`). `LogExpenseIntent` and the
   `AppShortcutsProvider` (`FinanceShortcuts`) live in the app target; Xcode extracts their
   metadata at build time. If the shortcut is missing from the Shortcuts app, look for
   App Intents metadata warnings in the build log. Phrases must contain `\(.applicationName)`;
   the `Double` amount cannot be in a phrase, so Siri asks for it. No authentication policy is
   set, so whether it runs from the Lock Screen is iOS's default; check it.
5. **App lock in a separate window** (`Services/AppLock.swift`). The lock and privacy cover are
   hosted in their own `UIWindow` at `.alert + 1` level so they cover sheets and full-screen
   covers; an in-hierarchy overlay remains as a fallback before a scene exists. Watch for the
   window not appearing, not going away after unlock, eating touches after unlock, or an unlock
   prompt loop when the Face ID prompt itself makes the scene inactive. Driven by
   `Scene.onChange(of: scenePhase, initial: true)` in `App/FinanceTrackerApp.swift`.
6. **Deleted-model access.** Reading a deleted model traps. Guards: `PersistentModel.isGone`
   (`Records.swift`) used by the transaction detail and every editor sheet; ids captured before
   delete in list sheets; delete confirmations use `confirmationDialog(…, presenting:)` so the
   action gets its own copy; `RootView` rebuilds three tab stacks on `.financeDataReplaced` after
   restore/erase (the More stack is kept). Test: delete from detail, restore while a detail is open.
7. **Staged restore and leftover folders** (`Services/BackupService.swift`). Restore writes photos
   to `Application Support/Receipts-restore-<uuid>`, replaces records, then moves `Receipts` to
   `Receipts-previous-<uuid>` and the staging folder into place. Nothing cleans up these folders
   at launch: if the app is killed mid-restore, or deleting the old folder fails, a
   `Receipts-restore-*` or `Receipts-previous-*` folder stays behind and uses space. Harmless to
   data, but check the container (Xcode > Devices > Download Container) after step 11.
8. **SF Symbols never seen rendered.** Every symbol name was checked against the iOS 17 set by
   reading, not by running; two were replaced in review. A wrong name shows a blank image (no
   crash). Look for empty icons in onboarding, the review queue, recurring suggestions, the bill
   calendar and the category picker.
9. **List layouts.** Leading *and* trailing `.swipeActions` on the same row
   (`Transactions/TransactionListView.swift`: flag/clear review on the left, delete on the right);
   a segmented `Picker` inside a `List` section with `.searchable` on the same list (All | Needs
   Review filter); a segmented List | Calendar picker above a `ScrollView` grid in
   `Recurring/RecurringListView.swift`.
10. **Formatting and accessibility APIs.** `Decimal.formatted(.percent.precision(.fractionLength(0)))`
    (Dashboard vs-last-month card, Reports); `.accessibilityLabel` / `.accessibilityValue` on
    Swift Charts marks, given plain `String`s so the String overload is chosen
    (`Reports/ReportCharts.swift`); `@ScaledMetric(relativeTo: .largeTitle)` in views that also
    have a custom `init` (`Entry/TransactionEntryView.swift`, `Receipts/ReceiptCaptureView.swift`;
    a custom init must not try to assign it); `accessibilityReduceMotion` in onboarding.
11. **`sheet(item:)` with `@Model` items** (`Budgets/BudgetsView.swift` passes a `CategoryRecord`
    directly; Accounts/Categories/Recurring/Review wrap ids in targets; `ImportExportView` uses
    plain structs). Onboarding is a `fullScreenCover` from `RootView`.
12. **Focus and keyboard in sheets.** The entry form focuses the amount field shortly after
    presentation; the app's own keyboard bar (`safeAreaInset`, not a keyboard `ToolbarItem`, which
    logs "Invalid frame dimension" on iOS 18) has "Next" and a hide-keyboard icon (not "Done": Save
    is the only commit action) and a scroll also dismisses it (`Entry/TransactionEntryView.swift`). Check the
    keyboard appears on open and stays down after a receipt scan.
13. **`Picker` with `UUID?` tags** (`Text("Choose…").tag(nil as UUID?)`, `.tag(account.id as UUID?)`)
    in the entry form, recurring editor and category editor. A tag type mismatch shows no error but
    the picker silently won't select.
14. **Swift Charts marks** (`Reports/ReportCharts.swift`): `SectorMark` (iOS 17),
    `BarMark`/`LineMark`/`AreaMark` with `.position(by:)`, `.foregroundStyle(by:)`,
    `chartForegroundStyleScale`, `LineMark(x:y:series:)`, `AxisMarks`/`AxisValueLabel(format:centered:)`.
15. **Directory `FileWrapper` export / folder import** (`ImportExport/ExportDocuments.swift`,
    `ImportExportView.swift`): one `fileExporter` with an enum `FileDocument` (`ExportPayload`) whose
    backup case writes a directory wrapper typed `.folder`; restore uses `fileImporter` with
    `allowedContentTypes: [.folder]`. Verify the saved backup is a real folder in Files, not a
    package or a zip, and that it can be re-picked.
16. **Security-scoped URLs and file coordination** (`Services/BackupService.swift`,
    `ImportExportView.swift`): `startAccessingSecurityScopedResource` + `NSFileCoordinator` reading
    a folder, including one in iCloud Drive that is not downloaded yet.
17. **Vision orientation** (`Services/OCRService.swift`): OCR runs on the original `UIImage`'s
    `cgImage` with `CGImagePropertyOrientation` mapped from `imageOrientation`. A portrait camera
    photo is `.right`; wrong mapping yields garbage text. `ReceiptStore` separately bakes
    orientation into the saved JPEG.
18. **Camera / Photos pickers**: `UIImagePickerController` in a `UIViewControllerRepresentable`
    (`Receipts/CameraPicker.swift`, falls back to `.photoLibrary` on the simulator) and
    `PhotosPicker` + `loadTransferable(type: Data.self)` (`Receipts/ReceiptCaptureView.swift`).
19. **LocalAuthentication** (`Services/AppLock.swift`): `LAContext.evaluatePolicy` async with
    `.deviceOwnerAuthentication`.
20. Smaller items: `ContentUnavailableView` (including `.search(text:)`), `.presentationDetents`,
    `.contextMenu`, `NotificationCenter` publisher via `onReceive` (needs `import Combine`,
    present in `RootView`), `LabeledContent` with a view builder, `@AppStorage` for the onboarding
    flag and dismissed suggestions.
21. Not code: `AppIcon` has no artwork (warning now, App Store validation failure later); no
    launch screen beyond the empty `UILaunchScreen` dictionary.

## 5. Manual smoke test (21 steps)

Run on a simulator first, then the device steps (9, 11, 17) on an iPhone. Start from a fresh
install (delete the app first).

1. **Onboarding (fresh install).** The app opens on a full-screen welcome. Get Started → choose a
   currency → add "Chase Checking" (checking, opening 1,000) → **Start empty**. The Dashboard shows
   the welcome card. More > Categories lists the defaults (Housing, Food, Transportation with
   children; Shopping, Entertainment, Healthcare, Travel, Subscriptions; Income > Salary / Other
   Income). More > Accounts shows "Cash" and "Chase Checking". Relaunch: onboarding does not return.
2. **Accounts and categories.** Add "Visa" (credit card, opening −200). Add a child category
   "Pharmacy" under Healthcare. Archive it, then unarchive. Net worth on the Dashboard is 800.
3. **Expense in 3 taps.** Tap (+) → keyboard is already up on the amount → type `12.50` → type
   "Costco", pick Food > Groceries, account Chase → Save. Add a second Costco expense: tap (+), type
   `130`, tap the "Costco" suggestion chip (category and account pre-fill), Save. That is three taps
   plus the amount.
4. **Income and transfer.** Add income 2,000 (Income > Salary) to Chase. Add a transfer of 300 from
   Chase to Visa: no category field, Visa balance rises, Dashboard income/expense unchanged.
5. **Edit and delete.** Add a throwaway expense (5, Shopping). Open it, Edit, change the amount,
   Save; then Delete from the detail screen. App returns to the list without crashing; balances
   are back to what they were.
6. **Recurring.** More > Recurring: add "Rent" 1,500 monthly, start date last month, mode
   Auto-create → its past occurrence(s) appear in Transactions immediately. Add "Gym" 40 weekly,
   Remind me, start two weeks ago → "Due now" shows the oldest occurrence; Mark paid creates a
   transaction and the next one surfaces; Skip advances without creating one. Pause and resume a
   rule. Background and reopen the app: no duplicate Rent transactions.
7. **Budgets.** Budgets tab: set Food 150. With 142.50 spent it shows "approaching" (≥80%); add 10
   more → "over", remaining negative. A budget on the parent includes the Groceries child. Switch
   to the previous month and back.
8. **Search and reports.** Transactions search: `>100` lists only amounts over 100 (the 130 Costco,
   the 300 transfer, the 2,000 income, the Rent rows); `Costco` lists both Costco expenses; also try
   `#tag`, `account:visa`, `type:income`, the current month as `yyyy-MM`. More > Reports: open each
   of the five reports and each period; tap a category in Spending by category to drill into its
   transactions.
9. **Receipt scan (device).** Dashboard > Scan Receipt → photograph a real receipt in portrait →
   "Reading receipt…" → entry form pre-filled with total, merchant, date → Save. The detail shows
   the thumbnail, full-screen viewer and recognised text. Also attach a photo from the library to
   an existing transaction.
10. **CSV export and import.** More > Import / Export > Export transactions → save to Files and
    open it (columns per `docs/DATA_FORMAT.md`). Import that file with the "This app" preset: the
    preview lists rows and any skipped rows; confirm. (This duplicates every row, by design.)
    Optionally import a Monarch or Mint export.
11. **Backup, restore, erase, Face ID (device).** Back up everything → save the folder to Files.
    Settings > Erase all data (two confirmations) → app is back to defaults, receipts gone. Restore
    from the backup folder → counts match, receipt images are back, no crash on any tab. Settings >
    App Lock on (authenticates first) → background the app → it locks and the app switcher shows
    the cover → unlock with Face ID; cancel once and use the Unlock button. Then Settings >
    Appearance Dark, accent Teal → lock again: the cover is dark and the Unlock button's white
    label is easy to read (THEME-2 cover acceptance; not UI-testable on a simulator without a passcode).
12. **Review queue.** The Rent rows from step 6 and the rows imported in step 10 are flagged: the
    Dashboard shows "N transactions to review" and the rows have a review dot. Open the card: one
    transaction at a time, oldest first. Looks Good clears one; Edit → Save clears one, Edit →
    Cancel keeps it; Delete asks first. Transactions > Needs Review filter shows only flagged rows,
    combined with a search; swipe a row right to flag or clear it. Mark All Reviewed empties the
    queue and the card disappears.
13. **Spending vs last month.** With expenses this month and last month (enter one dated last
    month if needed), the Dashboard card shows this month so far, "vs <amount> last month" and a
    percent change. Add an expense and the numbers move.
14. **Sample data.** Settings > Load sample data → six months of transactions, extra accounts,
    recurring bills and budgets appear; no second "Cash" account. Settings > Clear sample data →
    every sample item is gone; Chase Checking, Visa and all your own transactions are untouched.
    Load it again and make a backup: the backup has no sample records (check the counts on restore).
15. **Recurring suggestions.** With sample data loaded, More > Recurring shows "Suggested" items
    (e.g. Netflix, Spotify). Add one as a reminder and one as auto-create: each becomes a
    rule starting at its next expected date, with no past transactions back-filled. Dismiss one:
    it stays gone after leaving and reopening the screen and after a relaunch.
16. **Bill calendar.** Recurring > Calendar: days with bills show dots; tap a day to list its
    bills; tap a bill to open its rule; previous/next month buttons work.
17. **Log Expense shortcut (device, plus simulator via the Shortcuts app).** With the app open on
    the Transactions list, run "Log an expense in My Private Tally" from Siri or Shortcuts: give an
    amount and "Costco" → the dialog says "Logged …"; switch back to the app and the new row is
    already in the list, flagged for review, with Costco's last category and account. Run it again
    with the app force-quit: the row is there on next launch. Try amount 0: it is refused.
18. **VoiceOver.** Turn on VoiceOver and swipe through the Dashboard (cards read as one element
    with numbers and status, e.g. "Spending up 12 percent") and the entry form (every field and
    button has a label; the category picker and amount field are announced sensibly). Also swipe
    through one chart in Reports: each bar or slice speaks a name and value.
19. **Largest Dynamic Type.** Settings > Accessibility > Larger Text at the maximum size: the entry
    form's amount and fields stay usable without clipped text; on Budgets, check that amounts and
    the status text are readable, not truncated.
20. **App lock over an open sheet (device or simulator with passcode).** With the lock on, open
    (+) and type an amount, then background the app. The lock screen covers the sheet (the sheet
    is not visible in the app switcher either); after unlocking the sheet is still there with the
    amount, and the keyboard was dismissed while locked.
21. **Airplane mode.** Enable airplane mode (and on the simulator disconnect the Mac's network)
    and repeat steps 3, 8, 9 and 17: everything works and nothing waits on the network.

Before a release (0.3): install over a **v0.2 build that has data** on a device and launch it. The
store must open without a crash and keep every record (new columns `ownerRaw`, `partnerName` have
defaults, so SwiftData migrates lightly; `MigrationGuardrailTests` opens a real v0.2 store in the
simulator on every gate run — this device check confirms it on real hardware).

**Never run an older build over a newer store without a backup (checked 2026-10-12).** A 0.3 build
opens a store written by the portfolio build (0.4) without an error but permanently DROPS the
account values table and the investment-kind column (SwiftData removes entities it doesn't know).
Before installing an older build on a phone with data: Settings → Back up, save the folder to
Files. That backup is schemaVersion 3, which a 0.3 app refuses; restore it with a 0.4+ build.
The same for holdings (checked 2026-10-13): a P1 (0.4) build opening a P2a store silently and
permanently drops every holding and every remembered positions-file mapping; back up first
(schemaVersion 4, which a 0.4 app refuses) and restore with a P2a+ build.
**From the store-generation build on (GR-13, 2026-10-15; generation 5)** an older build REFUSES a
newer store instead of dropping data: it shows "Nothing has been changed. Your data was saved by a
newer version of My Private Tally. Install that version to open it." and opens nothing (the Log
Expense shortcut says the same and logs nothing); reinstall the newer build and everything is
there. This only protects from this build on: builds made BEFORE it (0.3, 0.4/P1, P2a without the
marker) have no check and still silently drop newer data — back up first whenever one of those
might be installed over a newer store. Device check before a release: install the release over a
build with a HIGHER generation (e.g. a test build with `storeGeneration` 6 that has opened the
store) → the refusal screen shows; reinstall the higher build → all data is there.

Optional, restore failure safety: restore from a backup folder whose `backup.json` you have edited
to break (e.g. delete a closing brace). The app reports the problem and nothing changes. Then
check the app container for stray `Receipts-restore-*` / `Receipts-previous-*` folders (risk 7).

Report any step that fails with the step number, what you saw, and a screenshot or crash log.
