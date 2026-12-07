# Agent guide — how to change this app safely and fast

The working manual for agents (and humans) developing Finance Tracker. New session? Start with
`SESSION_HANDOFF.md` (state, this host's simulators, pending tasks, learnings). Design contract:
`ARCHITECTURE.md`. Product intent and decisions: `PRODUCT.md`. Formats: `DATA_FORMAT.md`. Data
safety: `GUARDRAILS.md`.

## The loop

Every change goes through the same loop. Do not skip steps; the sign-off step is what keeps quality
from drifting when no human is watching.

1. **Think** — write the problem and the decision in `PRODUCT.md` (Decisions log, newest first, with
   the reason) before coding. Check it against the tenets (below). Prefer removing friction over
   adding features.
2. **Develop** — logic in `FinanceCore` (with unit tests), UI in `App/`. Follow the conventions below
   and the pitfalls in `SESSION_HANDOFF.md` §5.
3. **Test** — iterate with targeted UI classes and `scripts/verify.sh --quick`; before review the
   FULL gate `scripts/verify.sh` must be green ("Which gate when" below). Add or update a UI test for
   every user-visible behaviour, and look at the screenshots yourself (`scripts/contact-sheet.swift`).
4. **Sign-off** — a fresh-context reviewer agent (prompt template below) reviews the diff, the test
   output and the screenshots. Fix every blocking finding, then re-run 3–4.
   - The reviewer is a fresh `general-purpose` agent; its brief names its simulator
     (`SIM_NAME="iPhone 16 Pro"` on the current host), the developer's FULL-gate log to read, and
     never to edit repo files. It reruns, in the developer's copy without recompiling, every check
     and every non-UI test (`scripts/verify.sh --fast --reuse-build`) and the UI classes the change
     touches (`scripts/ui-test.sh --reuse-build <Class> …`) — not the whole UI suite again. Reuse the
     same agent (SendMessage) for re-reviews of its own findings.
   - Data-safety changes (Persistence, Services, stored/backed-up models, anything that deletes)
     also need the Guardrails review: ask the reviewer to try to break the guardrails with negative
     controls on a temp copy.
5. **Commit** — one commit per signed-off iteration; message says what changed for the user. Move
   the tag `guardrails-signed-off` only after a Guardrails sign-off.
6. **Think again** — walk the app (screenshots) and pick the next most valuable friction to remove.

## Working in parallel

- Copies live in `~/FinanceTracker-work/<name>` (macOS empties `/tmp` on restart — we lost work that way), and each agent pushes WIP to `wip/<name>` in the main repo at every milestone.

- Developer agents build in a full copy (`rsync -a --exclude .build --exclude '*.xcodeproj'
  <repo>/ /tmp/ft-x/`, which keeps `.git`); reviewers review that copy or the repo working tree
  read-only.
- The lead brings the result in with `git add -A -N . && git diff HEAD --binary > p.patch` in the
  copy and `git apply --3way --binary p.patch` in the repo. Doc conflicts so far were only in
  PRODUCT.md / SESSION_HANDOFF.md — keep both, newest first.
- To rebase a copy onto a newer `main`: commit in the copy, `git cherry-pick -n` it onto `main`
  (3-way), resolve conflicts keeping both sides, then a compile-only check before a gate.
- **Store fixtures** are written by a fresh agent from the COMMITTED code in a `git worktree` right
  after a schema-changing commit (`App/MigrationFixtures/README.md`), then Guardrails-reviewed and
  committed; only then may the user put that build on real data.

## Data safety

Read `GUARDRAILS.md`. Never lose or silently overwrite user data. Any change to Persistence,
Services, stored/backed-up models or anything that deletes needs the Guardrails gate and the
Guardrails PM's review. Receipt images are deleted only through
`ReceiptStore.deleteUnreferenced` (after the save); `verify.sh` fails on `removeItem` anywhere else.

**Changing a stored model = bump the store generation (GR-13).** In the same change:
1. `PersistenceController.storeGeneration` += 1 (never lower it, never reuse a number).
2. `App/MigrationFixtures/schema.txt`: the `# storeGeneration: n` header to the same number, and the
   property lines to the "Current schema" that `SchemaTripwireTests` prints (keep the `#` lines).
3. The literal in `StoreGenerationTests.testCurrentGenerationIsPinned` (and the newer / older
   literals of the other `StoreGenerationTests`) and the numbers in `GUARDRAILS.md` GR-13 /
   `PRODUCT.md` / `HANDOFF.md` (which release is which generation).
A **new stored raw value** counts as a stored-model change (from A2, ACC-GR-9): `schema.txt`'s
`Enum …` lines list every stored enum (`AccountType`, `TransactionType`, `AccountOwner`,
`FrequencyUnit`, `RecurrenceMode`, `InvestmentKind`, `HoldingKind`) and the valuation sources
(`Valuation.knownSources`); a new case or source fails `SchemaTripwireTests` until they and the
generation are updated. A released raw value is never removed or renamed (fixtures' `Enum` lines).
A2's generation 6 had no property change: it marks that stored points (balance updates) gained a
meaning older builds don't know. A3's generation 7 adds `AccountRecord.institution` and the
`loan` / `property` raw values (+ `LoanKind`, `PropertyKind` enum lines) in one bump. A4's generation 8
adds only the valuation sources `balanceScreenshot` / `valueScreenshot` (lead PM: a new stored raw
value ALWAYS bumps, even when older builds would read it correctly).
**Never write a stored raw value from a domain enum on an unrelated edit** (ACC-GR-10): a raw value
this build doesn't know reads as a fallback (`.other`) and must survive — domain `Account` carries
`typeRaw` verbatim, setters write only on a real change (`AccountEditing.Form.typeChanged`), and a
new stored field goes into the Undo snapshot (`ImportAccountSnapshot`) and `StoreSnapshot` too.
Then builds with the old generation refuse a store your build has opened (instead of dropping its new
tables/columns). The tripwire fails until the header and the constant match. Never rename the
UserDefaults key `storeGeneration` and never remove/reset it (verify.sh allows it only in
`PersistenceController`). UI test of the refusal screen: `launch(newerStore: true)` (`-UITestNewerStore`,
a throwaway suite — never set the real key on a simulator: the app would refuse its own store).

## Commands (Mac, Xcode 15+; verified on Xcode 27 / iOS 18.2 simulator)

| What | Command |
|---|---|
| Full gate (must be green before review and every commit) | `scripts/verify.sh` |
| Quick gate (per change: everything but the UI suite, + the smoke UI subset) | `scripts/verify.sh --quick` |
| No UI tests at all | `scripts/verify.sh --fast` |
| Rerun on the existing build (no compile; refused if a source changed) | add `--reuse-build` to any of them |
| Core tests only (also on Linux) | `cd Packages/FinanceCore && swift test` |
| UI tests + screenshots | `scripts/ui-test.sh [--reuse-build] [--smoke] [Class[/test] …]` → `.build/ui-snaps/latest/<test>/*.png` |
| Only the test build (build-for-testing) | `scripts/test-build.sh` (`--check`: is the existing one current?) |
| Contact sheet of screenshots | `swift scripts/contact-sheet.swift out.png a.png b.png …` (then read the PNG) |
| Regenerate receipt fixtures | `swift scripts/make-receipt-fixtures.swift` |
| Regenerate balance screenshot fixtures (A4) | `swift scripts/make-balance-screenshot-fixtures.swift` |
| Redraw the app icon | `swift scripts/make-app-icon.swift` |
| Regenerate the Xcode project | `xcodegen generate` (after adding/removing files; `.xcodeproj` is git-ignored) |

Simulator: `SIM_NAME` env (default "iPhone 16" — on the current host that is the user's own
simulator, so always set it; which one to use: `SESSION_HANDOFF.md` §3). There may be no
Simulator.app window on the build machine; tests and `xcrun simctl` work headless.

Two opt-in env vars let the gate run inside a restricted agent/CI sandbox that blocks nested
`sandbox-exec`; both default to OFF, so a normal host runs the gate unchanged: `FT_SWIFT_TEST_FLAGS`
is appended to every `swift test` (set it to `--disable-sandbox`) and `FT_EXTRA_SWIFT_FLAGS` is passed
as `OTHER_SWIFT_FLAGS` to the `xcodebuild` test and Release builds (set it to `-disable-sandbox` so the
Swift macro plugin server can start). Neither changes the built artifact.

`verify.sh` steps: tenet check (no network APIs, no remote packages) → **G5** (file deletion only in
the allow-listed services) and the other static data-safety checks → **Theme** check (no colour
literals in views outside `Shared/Theme.swift`) → FinanceCore tests → **test build** (app + both test
bundles, `build-for-testing` once; every later test step runs `test-without-building` on it) →
**Guardrails gate** (every required test must be seen passing by name + golden wire tests +
`ReceiptFileOwnershipTests` + the `CORE_GUARDRAILS` core tests) → app unit tests → Release build
(test hooks must be absent) → UI tests: all (full gate), the smoke subset (`--quick`) or none
(`--fast`); fails on any SwiftUI runtime warning. Every step but the UI one is the same in every
mode. Gate reruns and long-command rules: `SESSION_HANDOFF.md` §5 "Process".

### Which gate when

| Who, when | Run | Time on this host (low load) |
|---|---|---|
| Developer, while iterating | the UI classes you touch: `scripts/ui-test.sh [--reuse-build] <Class>[/test] …` | minutes |
| Developer, per change | `scripts/verify.sh --quick` | QUICK_TIME |
| Developer, once per iteration, before asking for review | `scripts/verify.sh` (FULL) — keep its log (`… 2>&1 \| tee <copy>/.build/full-gate.log`) | FULL_TIME |
| Reviewer | read the developer's full-gate log; rerun `scripts/verify.sh --fast --reuse-build` and the changed UI classes with `scripts/ui-test.sh --reuse-build <Class> …` in the developer's copy | minutes |
| Lead, before commit | the developer's or reviewer's FULL gate on the final tree (ALL GREEN) | FULL_TIME |

- `--quick` and `--fast` skip only UI tests: the static checks, FinanceCore, the Guardrails gate (every
  name), app unit tests and the Release check run in every mode. A quick gate ends `QUICK GATE GREEN …
  run the full gate before review`, never `ALL GREEN`.
- The smoke list is `scripts/ui-smoke.txt` (one or two tests per main flow; every name must exist and
  pass). When you add a main flow, add its main test there.
- `--reuse-build` (verify.sh, ui-test.sh) skips the compile and fails if any file under `App/`,
  `Packages/FinanceCore/Sources`, `Package.swift` or `project.yml` is newer than the build
  (`scripts/test-build.sh --check`).
- UI tests run WITHOUT animations (`-UITestNoAnimations`, set by `FinanceUITestCase.launch`).
  `UI_ANIMATIONS=1 scripts/ui-test.sh …` runs them with animations; one test can pass
  `launch(animations: true)`. A test that only passes with animations is fixed, not exempted.
- `UI_WORKERS=<n>` runs the UI tests on n cloned simulators in parallel (default UI_WORKERS_DEFAULT; 1 = serial).

## Test hooks (DEBUG builds only — `App/Sources/App/LaunchOptions.swift`)

| Launch argument | Effect |
|---|---|
| `-UITestInMemory` | fresh in-memory store each launch |
| `-UITestSampleData` | load the deterministic sample set |
| `-UITestReceiptImage <path>` | "Take Photo" returns this image (real OCR runs on it) |
| `-UITestKeepPreferences` | keep `appearance` / `accentColor` / `dashboardLayout` across an in-memory relaunch |
| `-UITestBalanceScreenshot <p1,p2,…>` | "Read from a screenshot" (Update Balances / Values, a new account): these images in turn instead of a Photos pick, the last repeating (real OCR runs on them; fixtures `App/TestFixtures/balance-*.png` from `swift scripts/make-balance-screenshot-fixtures.swift`). Only the paths are kept; each image is loaded at its "pick" and released after the read |
| `-UITestReviewItem` | with `-UITestSampleData`: one sample transaction is flagged for review (the Dashboard's review card shows; the sample set has none) |
| `-UITestNewerStore` | GR-13 refusal screen: the real generation check on a throwaway "generation 99" defaults suite and a temp store path (the real store and `storeGeneration` key are never touched) |
| `-UITestImportFile <p1,p2+p3,…>` | "Import a file…" (Import / Export, Update Values, onboarding's Bring my data): the file picker is skipped and these picks are "picked" in turn, the last repeating; `+` joins files picked together (IMP-45) (fixtures `App/TestFixtures/import-*.csv`, `positions-*.csv`, `values-*.csv`, or an absolute path a test wrote). The files are then detected like picked ones. In-memory runs also remove the `importUndo`, `importAccountMap` and `importLayouts` keys (`prepareDefaults`), so a remembered layout never skips another test's mapping screen |
| `-UITestSlowImport` | "Import a file…" waits 3 s before planning (the "Reading N rows…" line is always seen) |
| `-UITestOpenURL <p1+p2>` | "Open in…" (IMP-2): one second after launch these files arrive the way iOS delivers a Mail/AirDrop file — copied into the app's `Documents/Inbox`, then handed to `IncomingImport` like `onOpenURL` (so the real Inbox deletion runs) |
| `-UITestOpenURLOnReturn <p1+p2>` | the same, each time the app comes back from the background (`XCUIDevice.shared.press(.home)`, then `app.activate()`): a file arriving while a sheet is open, as iOS does |
| `-UITestBankAlertText <text>` | ALERT1: "Paste a Bank Alert" starts with this text, as if pasted (UI tests can't fill the pasteboard through `PasteButton`); in-memory runs also reset `bankAlertsEnabled`, `bankAlertLog`, `bankAlertAccounts` |
| `-UITestNoAnimations` | no animations: UIKit animations off, every window's layer clock fast, SwiftUI transactions without animation (`LaunchOptions.applyAnimationSwitch`); every UI test sets it unless `launch(animations: true)` or `UI_ANIMATIONS=1` |
| `-UITestAutoBackupFolder <path>` | Automatic backup: "Choose Folder…" skips the folder picker and picks this folder (created if missing). In-memory runs keep the feature's keys in a throwaway suite (`com.codizard.financetracker.UITestAutoBackup`) and the install id in memory — the real keys and Keychain are never touched |
| `-UITestAutoBackupOutcome <name>` | with the folder above: a fixed state for screenshots (`success`, `waitingToUpload`, `uploaded`, `notUploaded`, `upToDate`, `folderUnreachable`, `noSpace`, `verifyFailed`, `interrupted`, `stale` (Dashboard line), `newerBackup`, `unreadable`, `running`, `newerSettings`); no automatic runs |
| `-UITestAutoBackupFailBeforeChange` | AB2: the before-restore / before-erase backup fails at once ("Can't reach the backup folder."), so "Restore anyway?" / "Erase anyway?" shows without touching files |
| `-UITestRestoreFolder <path>` | Import / Export's "Restore from backup…": the folder picker is skipped and this folder is "picked" (read when tapped, so a test may copy a backup there after launch) |
| `-hasCompletedOnboarding YES` | skip onboarding |

`FinanceUITestCase.launch(onboarding:sampleData:receipt:importFile:importFiles:newerStore:reviewItem:openURL:openURLOnReturn:)`
wraps these; `launch(contentSize:)` sets Dynamic Type per launch, `launch(keepPreferences:)` keeps
appearance, accent and the Dashboard layout across a relaunch. Find elements by
`accessibilityIdentifier` (`id("entry.amount")`, typed queries), not by label text, where an id
exists. Naming: `<screen>.<element>` (`entry.save`, `entry.scanReceipt`, `dashboard.scanReceipt`).
A pasted block in a UI test is read like a file named "Pasted rows".

## Conventions (keep them; the reviewer checks them)

The platform and test pitfalls behind several of these are in `SESSION_HANDOFF.md` §5.

- **Name clashes**: write `FinanceCore.Transaction` / `FinanceCore.Category` in app code (SwiftUI and
  the ObjC runtime have their own). Core tests use the `Category` typealias in `TestSupport.swift`.
  FinanceCore never declares a type named `FinanceCore`.
- **Actor isolation** (Swift 5 mode, iOS 17 SDK, where only a `View`'s `body` is main-actor): a view
  that builds another main-actor view from a helper (`private var section: some View`,
  `func row(…) -> some View`) is itself `@MainActor`; services (`RecurringProcessor`,
  `BackupService`, `SampleDataService`, `ReceiptStore`, `OCRService`, `AppLock`, …) are deliberately
  not actor-isolated, so any view helper can call them. Small leaf views (`ReceiptThumbnail`) are not
  `@MainActor` at type level (that would make their memberwise init main-actor); only the method
  that touches UIKit is. Errors such as "call to main actor-isolated initializer … in a synchronous
  nonisolated context" are fixed by adding `@MainActor` to the calling view type, not the service.
- **Navigation**: `RootView` owns each tab's `NavigationStack`; tab screens never add one; sheets do.
  Push by value (`NavigationLink(value:)` + `.navigationDestination(for:)`, e.g. `MoreRoute`,
  `AccountRoute`). The Add tab never becomes the selection (the selection binding opens the entry
  sheet).
- **No business logic in views**: merging, parsing, maths → `FinanceCore` with tests. Keep lists a
  view only renders (e.g. accessibility actions, `DashboardLayout.accessibilityMoves`) in FinanceCore.
- **Dashboard cards** read only the plain `CardContext` computed in `body`, never a `@Query`.
- **Keyboard**: no keyboard `ToolbarItem`; forms with a decimal pad use the app's own bar
  (`keyboardBar` / `.keyboardHideBar()`); what the user must see while typing sits above the keyboard.
- **"User edited" tracking** goes through a binding that counts only changed values
  (`TransactionEntryView.userBinding`).
- **Preferences are written only on a user action**: a stored UserDefaults value the build can't
  read (newer build, damage) reads as the default and stays untouched until the user chooses
  (`PreferencesNotRewrittenTests`). Don't "repair" a key on read; `@AppStorage` readers never assign.
- **Receipts**: the entry form owns all form filling (`ReceiptAutofill`); `ReceiptCaptureView` only
  captures, reads and hands back an `EntryPrefill`.
- **Colours**: app colours live in `FinanceCore.ThemePalette`; views use
  `Theme.positive/.negative/.warning/.info`, `Theme.accent(…)` / `.tint`, and the `…Fill` variants
  under white glyphs; `verify.sh` fails on `.green`/`.red`/`.orange`/`.blue`/`Color.accentColor` in
  views, on every hued system colour, RGB/hex literals and a bare `.borderedProminent` (use
  `.prominentButton()`: its fill is the accent's Light value, so the white label stays readable in
  Dark). Menu pickers in Settings use `TintedMenuPicker`; appearance and accent reach every window
  through `Theme.applyToWindows()`.
- **A file from "Open in…" never interrupts the user** (IMP-2): `IncomingImport` waits while anything
  is presented (a sheet, an alert, a picker), while the app is locked and until the launch Inbox
  cleanup ran. A new screen that presents something over the root is covered automatically (it counts
  presented view controllers); don't dismiss sheets for an import.
- **Files are deleted only by `ImportInbox.deleteCopy`** (the Inbox copy) besides ReceiptStore /
  BackupService (G5). Never read `Documents/` or follow a symlink there for anything else.
- **Paste** only through the system control (`PasteButton`); no `UIPasteboard` in App/Sources
  (verify.sh).
- **One sheet after another** in the import flow: queue the next one with
  `ImportFlowModel.whenDismissed` (run from every flow sheet's `onDismiss`).

## Tenets (from the spec; they win every trade-off)

Privacy first (no analytics, SDKs, internet or cloud) · offline first · the user owns the data (CSV + backup)
· free, zero third-party dependencies · local by default (no sync) · low friction (an expense is
three taps plus the amount) · everything needed is in the repo. `scripts/verify.sh` enforces the
mechanical part (no networking APIs, no remote packages). The ONE network exception (user decision
2026-11-08, PRODUCT.md): `App/Sources/Desktop/` — the paired, Wi-Fi-only, foreground-only HTTPS server
"Open on Desktop" (DESKTOP1, GUARDRAILS.md GR-21); verify.sh allow-lists exactly that folder and
only the listener side of Network.framework.

## Sign-off reviewer prompt (template)

> You are the sign-off reviewer for Finance Tracker (iOS, SwiftUI, local-only). Repo:
> `<path>`. Read `docs/AGENT_GUIDE.md`, `docs/SESSION_HANDOFF.md` §5 (learnings),
> `docs/PRODUCT.md` (latest decisions) and `docs/ARCHITECTURE.md` (hard rules). Review
> `git diff <base>..HEAD` (or the working tree).
> Read the developer's FULL-gate log (`<copy>/.build/full-gate.log`, must end ALL GREEN on the tree
> you review). In that copy, with `SIM_NAME="<your simulator>"`, run `scripts/verify.sh --fast
> --reuse-build` and `scripts/ui-test.sh --reuse-build <the UI classes the change touches>`, and look
> at the screenshots in `.build/ui-snaps/latest` (use `scripts/contact-sheet.swift`). Check: (1) correctness and edge cases, (2) tenets and hard rules,
> (3) UX — is it simpler and more obvious for a person tracking their own spending, does anything
> regress, (4) tests actually cover the new behaviour, (5) docs updated. Reply with
> `SIGN-OFF: APPROVED` or `SIGN-OFF: CHANGES REQUIRED` and a numbered list of findings, each marked
> BLOCKING or NIT, with file:line and a concrete fix. Do not edit files.
