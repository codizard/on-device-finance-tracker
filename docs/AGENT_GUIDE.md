# Agent guide — how to change this app safely and fast

New session? Start with `SESSION_HANDOFF.md` (state, pending tasks, learnings).

Read this first. It is the working manual for agents (and humans) developing My Private Tally.
Design contract: `ARCHITECTURE.md`. Product intent and decisions: `PRODUCT.md`. Formats: `DATA_FORMAT.md`.

## The loop

Every change goes through the same loop. Do not skip steps; the sign-off step is what keeps quality
from drifting when no human is watching.

1. **Think** — write the problem and the decision in `PRODUCT.md` (Decisions log) before coding.
   Check it against the tenets (below). Prefer removing friction over adding features.
2. **Develop** — logic in `FinanceCore` (with unit tests), UI in `App/`. Follow the conventions below.
3. **Test** — `scripts/verify.sh` must be green. Add or update a UI test for every user-visible
   behaviour, and look at the screenshots yourself (`scripts/contact-sheet.swift`).
4. **Sign-off** — a fresh-context reviewer agent (prompt template below) reviews the diff, the test
   output and the screenshots. Fix every blocking finding, then re-run 3–4.
5. **Commit** — one commit per signed-off iteration; message says what changed for the user.
6. **Think again** — walk the app (screenshots) and pick the next most valuable friction to remove.

## Data safety

Read `GUARDRAILS.md`. Never lose or silently overwrite user data. Any change to Persistence,
Services, stored/backed-up models or anything that deletes needs the Guardrails gate and the
Guardrails PM's review. Receipt images are deleted only through
`ReceiptStore.deleteUnreferenced` (after the save); `verify.sh` fails on `removeItem` anywhere else.

**Changing a stored model = bump the store generation (GR-13).** In the same change:
1. `PersistenceController.storeGeneration` += 1 (never lower it, never reuse a number).
2. `App/MigrationFixtures/schema.txt`: the `# storeGeneration: n` header to the same number, and the
   property lines to the "Current schema" that `SchemaTripwireTests` prints (keep the `#` lines).
3. The literal in `StoreGenerationTests.testCurrentGenerationIsPinned` and the numbers in
   `GUARDRAILS.md` GR-13 / `PRODUCT.md` (which release is which generation).
Then builds with the old generation refuse a store your build has opened (instead of dropping its new
tables/columns). The tripwire fails until the header and the constant match. Never rename the
UserDefaults key `storeGeneration` and never remove/reset it (verify.sh allows it only in
`PersistenceController`). UI test of the refusal screen: `launch(newerStore: true)` (`-UITestNewerStore`,
a throwaway suite — never set the real key on a simulator: the app would refuse its own store).

## Commands (Mac, Xcode 15+; this repo is verified on Xcode 27 / iOS 18.2 simulator)

| What | Command |
|---|---|
| Full gate (tenets, core tests, app tests, UI tests) | `scripts/verify.sh` (`--fast` skips UI tests) |
| Core tests only (also on Linux) | `cd Packages/FinanceCore && swift test` |
| UI tests + screenshots | `scripts/ui-test.sh [Class[/test]]` → `.build/ui-snaps/latest/<test>/*.png` |
| Contact sheet of screenshots | `swift scripts/contact-sheet.swift out.png a.png b.png …` |
| Regenerate receipt fixtures | `swift scripts/make-receipt-fixtures.swift` |
| Regenerate the Xcode project | `xcodegen generate` (after adding/removing files) |

Simulator: `SIM_NAME` env (default "iPhone 16"). There may be no Simulator.app window on the build
machine; tests and `xcrun simctl` work headless.

## Test hooks (DEBUG builds only — `App/Sources/App/LaunchOptions.swift`)

| Launch argument | Effect |
|---|---|
| `-UITestInMemory` | fresh in-memory store each launch |
| `-UITestSampleData` | load the deterministic sample set |
| `-UITestReceiptImage <path>` | "Take Photo" returns this image (real OCR runs on it) |
| `-UITestKeepPreferences` | keep `appearance` / `accentColor` / `dashboardLayout` across an in-memory relaunch |
| `-UITestReviewItem` | with `-UITestSampleData`: one sample transaction is flagged for review (the Dashboard's review card shows; the sample set has none) |
| `-UITestNewerStore` | GR-13 refusal screen: the real generation check on a throwaway "generation 99" defaults suite and a temp store path (the real store and `storeGeneration` key are never touched) |
| `-UITestImportFile <p1,p2+p3,…>` | "Import a file…" (Import / Export, Update Values, onboarding's Bring my data): the file picker is skipped and these picks are "picked" in turn, the last repeating; `+` joins files picked together (IMP-45) (fixtures `App/TestFixtures/import-*.csv`, `positions-*.csv`, `values-*.csv`, or an absolute path a test wrote). The files are then detected like picked ones. In-memory runs also remove the `importUndo` key (`prepareDefaults`) |
| `-UITestSlowImport` | "Import a file…" waits 3 s before planning (the "Reading N rows…" line is always seen) |
| `-UITestOpenURL <p1+p2>` | "Open in…" (IMP-2): one second after launch these files arrive the way iOS delivers a Mail/AirDrop file — copied into the app's `Documents/Inbox`, then handed to `IncomingImport` like `onOpenURL` (so the real Inbox deletion runs) |
| `-UITestOpenURLOnReturn <p1+p2>` | the same, each time the app comes back from the background (`XCUIDevice.shared.press(.home)`, then `app.activate()`): a file arriving while a sheet is open |
| `-hasCompletedOnboarding YES` | skip onboarding |

`FinanceUITestCase.launch(onboarding:sampleData:receipt:importFile:importFiles:newerStore:reviewItem:openURL:openURLOnReturn:)` wraps these. Find elements by
`accessibilityIdentifier` (`id("entry.amount")`), not by label text, where an id exists.
Naming: `<screen>.<element>` (`entry.save`, `entry.scanReceipt`, `dashboard.scanReceipt`).

## Conventions that have bitten before (keep them)

- **Name clashes**: write `FinanceCore.Transaction` / `FinanceCore.Category` in app code (SwiftUI and
  the ObjC runtime have their own). Core tests use the `Category` typealias in `TestSupport.swift`.
- **Actor isolation** (Swift 5 mode, iOS 17 SDK): views that build other views in helpers are
  `@MainActor`; services are not actor-isolated. See `HANDOFF.md` risk 1.
- **Navigation**: `RootView` owns each tab's `NavigationStack`; tab screens never add one; sheets do.
  Push by value (`NavigationLink(value:)` + `.navigationDestination(for:)`, e.g. `MoreRoute`). The
  Add tab never becomes the selection (the selection binding opens the entry sheet).
  Never change the `.id` of a `NavigationStack` that is a direct `TabView` child (UIKit crash);
  re-identify the root view inside it instead.
- **Scene-phase state in `FinanceTrackerApp`**: view-level `onChange` does not reliably see changes
  made from the Scene's `onChange(of: scenePhase)`; call the side effect directly.
- **"User edited" tracking**: a `TextField` writes its unchanged text back on focus. Only count a
  write as a user edit when the value changes (`TransactionEntryView.userBinding`).
- **No `ToolbarItem(placement: .keyboard)`**: on iOS 18 every keyboard toolbar logs SwiftUI
  "Invalid frame dimension", which crashed XCTest's log hook (flaky "app crashed" UI runs). Use
  an own bar via `.safeAreaInset(edge: .bottom)` while a field is focused (`TransactionEntryView.keyboardBar`).
  `scripts/verify.sh` fails on any SwiftUI runtime warning in the UI-test log. Other forms with a
  decimal pad use `.keyboardHideBar()` (`Shared/KeyboardHideBar.swift`).
- **`@AppStorage` state leaks between UI tests** (UserDefaults survives the in-memory store). Reset
  new keys in `LaunchOptions.prepareDefaults()`; don't use `-key value` launch arguments for state
  the test changes (the argument domain overrides every write).
- **Preferences are written only on a user action**: a stored UserDefaults value the build can't
  read (newer build, damage) reads as the default and stays untouched until the user chooses
  (`PreferencesNotRewrittenTests`). Don't "repair" a key on read; `@AppStorage` readers never assign.
- **Custom accessibility actions** ("Move up" / "Move down") can't be performed by XCUITest, and a
  hosted SwiftUI view builds no accessibility tree in a unit test (no assistive technology is on).
  Keep the action list in FinanceCore and test it there (`DashboardLayout.accessibilityMoves`);
  the view only maps each entry to a Button.
- **UI tests never `swipeDown()` on a sheet**: if the content fits, the swipe dismisses the sheet
  instead of scrolling (flaky). Use `showTopOfEntryForm()` or a short drag on the list.
- **Receipts**: the entry form owns all form filling (`ReceiptAutofill`); `ReceiptCaptureView` only
  captures, reads and hands back an `EntryPrefill`.
- **Colours**: use `Theme.positive/.negative/.warning/.info`, `Theme.accent(…)` / `.tint`, and the
  `…Fill` variants under white glyphs; `verify.sh` fails on `.green`/`.red`/`.orange`/`.blue`/
  `Color.accentColor` in views, on every hued system colour, RGB/hex literals and a bare
  `.borderedProminent` (use `.prominentButton()`: its fill is the accent's Light value, so the white
  label stays readable in Dark). Menu pickers keep the tint they were built with: Settings uses
  `TintedMenuPicker`, and the tab roots rebuild on an accent change (`RootView.rootIdentity`).
- **No business logic in views**: merging, parsing, maths → `FinanceCore` with tests.
- **A file from "Open in…" never interrupts the user** (IMP-2): `IncomingImport` waits while anything
  is presented (a sheet, an alert, a picker), while the app is locked and until the launch Inbox
  cleanup ran. A new screen that presents something over the root is covered automatically (it counts
  presented view controllers); don't dismiss sheets for an import.
- **Files are deleted only by `ImportInbox.deleteCopy`** (the Inbox copy) besides ReceiptStore /
  BackupService (G5). Never read `Documents/` or follow a symlink there for anything else.
- **Menus open at the chosen item**: a UI test that needs an item at the top of a long menu swipes
  down inside the menu first (`ImportEasyTests.testCategoryListSuggestsAndChanges`).

## Tenets (from the spec; they win every trade-off)

Privacy first (no analytics, SDKs, network) · offline first · the user owns the data (CSV + backup)
· free, zero third-party dependencies · local by default (no sync) · low friction (an expense is
three taps plus the amount) · everything needed is in the repo. `scripts/verify.sh` enforces the
mechanical part (no networking APIs, no remote packages).

## Sign-off reviewer prompt (template)

> You are the sign-off reviewer for My Private Tally (iOS, SwiftUI, local-only). Repo:
> `<path>`. Read `docs/AGENT_GUIDE.md`, `docs/PRODUCT.md` (latest decisions) and
> `docs/ARCHITECTURE.md` (hard rules). Review `git diff <base>..HEAD` (or the working tree).
> Run `scripts/verify.sh` and look at the screenshots in `.build/ui-snaps/latest` (use
> `scripts/contact-sheet.swift`). Check: (1) correctness and edge cases, (2) tenets and hard rules,
> (3) UX — is it simpler and more obvious for a person tracking their own spending, does anything
> regress, (4) tests actually cover the new behaviour, (5) docs updated. Reply with
> `SIGN-OFF: APPROVED` or `SIGN-OFF: CHANGES REQUIRED` and a numbered list of findings, each marked
> BLOCKING or NIT, with file:line and a concrete fix. Do not edit files.
