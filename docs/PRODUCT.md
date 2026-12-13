# Product — Finance Tracker

Owner: PM agent (acting for the user, who is also the primary customer). This file is the living
product record: who it is for, the principles every change is judged by, the decisions taken (each
with its reason) and the backlog. Requirements per feature: `docs/requirements/`. The customer in
detail (household, pay, brokers): `SESSION_HANDOFF.md` §1 — keep personal details there only.

## Customer and job

One person tracking their own spending on their iPhone, privately — and, often, their household's:
the user also enters their partner's spending and income on the same phone (accounts belong to
Me / Partner / Joint). The job: "know where my money
goes with as little typing as possible, without handing my data to anyone". Most entries are
everyday purchases, often with a paper receipt in hand; the rest are bills and income that repeat.

## UX principles (in priority order)

1. **Tenets first** (`AGENT_GUIDE.md`): local only, no internet / cloud (the one exception: the paired,
   Wi-Fi-only, foreground-only Open on Desktop server, DESKTOP1), no dependencies, user owns the data.
2. **The fastest path is the default path.** An expense is three taps plus the amount; with a
   receipt it is one tap to scan and one to save.
3. **One way to do a thing.** No duplicate buttons for the same action on one screen.
4. **The app fills, the user confirms.** Anything the app guesses (receipt, merchant history) is
   visible as a guess ("Filled … from the receipt. Check before saving."), never overwrites what the
   user typed, and is never applied silently to saved data.
5. **Nothing hidden below the fold that matters.** The primary actions of a screen are visible with
   the keyboard up.
6. **Calm.** No nagging, no gamification, no ads; plain language; status shown with text or symbols
   as well as colour.

## Decisions log (newest first)

- **2026-12-13 · CHART2 "Charts a paying user can read"** (read-only; no stored-schema change, generation
  unchanged; no new UserDefaults key — the new toggle is view state). A chart review on sample data found charts that
  were wrong-looking or empty for a real household (a home + mortgage, a partial month, data starting mid-year):
  - **Accounts report** is three charts, each on its own scale: Cash & cards, Investments, Property & loans
    (FinanceCore `AccountChartGroup` by `AccountType`); one scale had flattened every everyday account at $0. An
    account keeps one `Theme.series` colour across the charts.
  - **This month is "so far"**: its bars are faded (0.45) with a "<Mon> so far" caption, its line segment dashed,
    and a pick says "(so far)" on Trend / Cash ("Now" stays on Net worth / Accounts). Same on Year at a glance.
  - **Ranges start at the first month with data** (FinanceCore `ChartRange.trimmingLeadingEmpty…`): no run of $0
    months before the first entry, on the charts and their By month lists; months after data starts are never cut.
  - **"Leave out <name>"**: when one category is ≥ 50% of the period's spending (`Reports.dominantCategory`), a
    toggle above the donut / stacked bars removes it from the chart, centre total ("Total spent, without …"),
    legend and lists. Not saved; reset when the report, period or grouping changes. The donut stays a donut.
  - **Net worth help** is one line ("Assets minus debts at the end of each month."); the full rules are behind an
    ⓘ "About net worth" sheet.
  - **Trend uses the Period menu** like the other tabs (Last 3 / 6 / 12 months, This year; default 6).
  - **Year at a glance** gains an income vs spending bar chart (`year.chart`); months before the first activity are
    hidden (`YearSummary.activeMonths`). **Month in review** shows a thin bar per category (share of spending, or
    of its budget, red when over). **Accounts page** net worth chart has the Reports area fill.

- **2026-12-12 · LAUNCH1 "Pre-launch polish sweep"** (no stored-schema change, generation unchanged; no new
  UserDefaults key). A full sweep (code read of every feature + a 42-screenshot simulator tour, empty and sample
  data, AX XXXL, dark mode) found no launch blockers and 20 small items. All fixed:
  - **Dashboard:** floating + is 56 pt (bottom margin 76); at accessibility sizes Scan Receipt is title-only and
    wraps between words, and the comparison card and its category rows stack name over amount, each number on one
    line; in dark mode Scan Receipt is the filled accent button (the bordered fill was faint on black).
  - **Onboarding:** a failed currency/account save returns to that step (only a sample-data failure continues);
    Continue is pinned under the currency list; Add Account is the prominent button (disabled until a name).
  - **Entry:** Save is disabled with no active account, with a hint pointing to More → Accounts.
  - **Reports:** a single-month Accounts period shows a balance list (the line chart was one column of dots);
    switching to Net Worth from "This month" opens Last 12 months; plain help text; "Cash Flow" → "Cash" so the
    selected segment fits; a 10-colour series palette (`Theme.series`) so accounts never share a colour; Month in
    review hidden when last month had no activity.
  - **Budgets / Categories:** Remove Budget confirms; archiving a parent with active children confirms ("Also
    archives N subcategories"), and restoring a parent restores all its archived children (no stored flag tells
    "archived with the parent" from "archived alone", and a schema change was not worth it).
  - **Wording:** "Mark Reviewed" everywhere (was also "Looks Good" / "Reviewed"); Recurring suggestion pill
    "Remind me" (VoiceOver: "Add as reminder") with one suggestion icon; Bank Alerts and Open on Desktop use large
    titles like their siblings; Settings shows "USD — US Dollar" (the "(device default)" marker stays in
    onboarding).
  - **Store open failure:** `StoreOpenFailedView` replaces the `fatalError`: read-only, says nothing was deleted,
    shows the error, where backups are, and the help link. It never deletes, moves, resets or reopens the store;
    the GR-13 newer-store path is unchanged.
  - **Docs:** privacy site and App Store description mention that a paired browser can send one file for an
    import preview confirmed on the phone; APP_STORE_PREP notes why `ITSAppUsesNonExemptEncryption` is false.
  - **Tests:** tests tapping `settings.partnerName` scroll it clear of the tab bar first (the shorter Currency row
    left it under the tab bar); the AX XL pixel check moves the row out from under the floating +; smoke list
    names the renamed `testScanCardAndFloatingAddAtAccessibilityXL`.

- **2026-12-08 · CHART1 "Interactive reports" — as built** (read-only; **no stored-schema change**, generation
  unchanged; no new UserDefaults key). Competitor review (Monarch Money) found every Reports chart was a still
  picture: you could not read a month's value off a line, see where a month's spending went, or go from a slice to
  its transactions.
  - **Decision:** a tap on any Reports chart picks what is under the finger (a tap, not a drag: the charts sit in a
    scrolling list, and a drag gesture on the chart would swallow scrolls); the readout under the chart
    says it; the pick stays after the finger lifts and is cleared by the readout's Clear button, by tapping the
    picked "By month" row again, or by changing report, period, range, grouping or person filter (a pick never
    outlives its chart).
    - **Spending by category:** the touched slice grows, the rest fade, the centre shows its name, amount and
      share; "See transactions" opens the same drill-down as its row.
    - **Spending over time:** bars are now **stacked by the range's 4 largest categories (parents) + Other**
      (FinanceCore `Reports.spendingOverTimeByCategory`; each bar still totals exactly `spendingOverTime`). A
      picked month shows its total and a "<Month> by category" section whose rows open that month's
      transactions in that category.
    - **Income vs expense, Account balances, Net worth:** a dashed line at the picked month; the readout shows
      income / spending / net, each account's balance, or the net worth with "Up $X since <previous month>".
  - **The "By month" rows are buttons that pick the same month** (selected trait, hint). This is the way in for
    VoiceOver and Switch Control; the charts keep their spoken summaries and navigable marks.
  - **How:** FinanceCore `ChartSelection` (pure): `month(for:in:calendar:)` maps the chart's raw date to the
    month it falls in (clamped at both ends), `sliceIndex(forRunningValue:amounts:)` maps the donut's running-total
    angle to a slice (zero slices never picked). Views use Swift Charts' `chartXSelection` / `chartAngleSelection`
    (iOS 17) driven by a `SpatialTapGesture` through `chartGesture` + `ChartProxy.selectXValue` /
    `selectAngleValue`, and keep their own pick. Legend labels (`CategoryTrend.legendLabels`, a repeated name gets
    " (2)") and the account months (`AccountBalanceSeries.months`) are FinanceCore too.
  - **Why not more:** no tooltips floating over the chart (they cover the data at iPhone widths and the readout
    already sits right under it), no pinch-zoom, no daily buckets (C7), no Dashboard / Accounts-page charts (they
    stay glanceable; each opens Reports).
  - Tests: core `ChartSelectionTests` (13: period pick, clamping, gaps, slice running total, zero / negative
    slices, stacks add up to the trend totals, top N + Other, uncategorized and dangling ids, no spending, top 0, legend labels, account months);
    UI `InteractiveReportsUITests` (4: trend touch → month + categories → transactions, By month row picks and
    unpicks and another report clears it, donut touch → See transactions, net worth touch). `NetWorthTrendTests`
    now finds the "Now" row as a button. Not run here: the full gate and the UI classes (written on Linux, no
    Xcode) — run `scripts/verify.sh` and `scripts/ui-test.sh InteractiveReportsUITests NetWorthTrendTests` on
    the Mac and look at the screenshots before release.

- **2026-11-19 · DESKTOP2 "Send a file to the phone" — user decision (widens the DESKTOP1 server scope).** The user
  asked to pick ONE file in the desktop browser and send it to the phone, which opens it in its normal import
  preview; nothing is saved until the user confirms on the phone. They were reminded this widens the approved
  DESKTOP1 scope (the browser can now hand the phone a file to preview, not just read and add one transaction) and
  approved it with these exact limits. **The approved shape (widening any of it needs a new user decision):**
  1. **One route, `POST /api/import`.** The real gates are the valid session cookie AND the `X-CSRF-Token` header
     (the router requires both on every POST); `Origin` / `Sec-Fetch-Site` stay defence-in-depth only. One upload at
     a time.
  2. **Body limit decided at header time.** The FinanceCore HTTP parser takes a pure resolver `(path, headers) ->
     maxBody` (an injected closure; the parser stays pure and fuzz-tested). It returns **5 MB only when the path is
     `/api/import` AND the request carries the current session cookie + CSRF**; every other request stays **32 KB**.
     An unauthenticated `/api/import` is refused by the session check (401) with no large body buffered; an over-limit
     Content-Length is 413 before the body is read. No chunked / streaming / multipart (refused as today). 5 MB is
     below the importer's own 20 MB cap.
  3. **One raw body, `application/octet-stream`.** The upload path is carved out of the JSON-only POST gate (the
     check runs after the session check, so an unauthenticated upload is refused by the session, not told about its
     body); anything else on that path → 415.
  4. **Format from a fixed allowlist**, declared by the browser (a query parameter): bank/card CSV, OFX, QFX, QIF,
     XLSX, budgets, values, positions. An unknown value → 422. Restore / `backup.json` is NOT on the allowlist, and
     a renamed backup is still refused by the phone's import detector (`looksLikeBackup`, by content) — refused by
     both. The filename is a display label only (sanitised; never used as a path).
  5. **Hand-off = the paste path.** The server builds nothing itself: it hands the bytes to the app's import flow
     (outside `App/Sources/Desktop/`), which makes an `ImportService.PickedFile(fileName:data:)` from them and drives
     the existing `ImportFlowModel` preview on the phone. No temp file on disk. The POST answers 200 "Sent — check
     your phone" at once; the preview appears on the phone and only the user's confirm there writes, through the one
     existing import write path.
  6. **Refusals with a definite status, decided at request time, never queued:** App Lock engaged → 423, a restore /
     import / erase holding `DataOperationGate` → 503, an import already open on the phone → 409. Nothing is written
     in any refusal.
  7. **Everything else in DESKTOP1 is unchanged:** Wi-Fi binding, TLS, pairing, single session, lifecycle stops,
     CSP, 4 connections, 240 requests/minute, the 10-second request deadline, no Bonjour, no outgoing connections,
     networking only in `App/Sources/Desktop/`. **No stored-schema change**; generation unchanged; no new UserDefaults
     key. Guardrails: GUARDRAILS.md GR-21 (rewritten for the upload). **Reason:** sending a file from the big screen is
     the next friction remover after reading and adding there, and it keeps the data on the user's devices — the file
     goes straight from the browser to the phone over the Wi-Fi and is shown for confirmation, never saved behind the
     user's back.

- **2026-11-09 · Guardrails review: the merchant cleaner's readable-name test is a required guardrail.** `MerchantCleanerTests.testStatementTextBecomesReadable` must now be seen passing by name in verify.sh (a rename or removal fails the gate). No code change.
- **2026-11-09 · Guardrails review: QIF split parts that don't add up to the record's total are flagged, never silent.** Each part is still added (the user's file is the source), but every part of that record goes to To review with "The parts don't add up to the total in the file ($X vs $Y)", listed in the preview. No stored-schema change.
- **2026-11-09 · Guardrails review: only the paired browser keeps Open on Desktop running.** A request without the session (another device on the Wi-Fi, a stale tab) used to reset the 10-minute idle stop, and shared the per-minute limit with the paired browser (a flood could 429 it). Decision: only requests answered with the valid session (API calls, and the page's files with its cookie) count as activity; no-session requests have their own per-minute window with the same limit. Binding, TLS, pairing and the limits are unchanged.
- **2026-11-09 · Guardrails review: Undo of a bulk Account change also undoes what it taught the bank-alert account memory.** The memory snapshot (remembered key and the alert-log entry, before and after) is kept in the in-memory Undo record; Undo restores the earlier entry (or removes a key the change created) unless it was learned again since. Not stored; no schema change.
- **2026-11-09 · Guardrails review: a bank alert writes only its one row, in its own context.** An alert used to be able to create the settings row and, by saving the shared main context, save whatever unrelated edit the app had pending. Decision: the alert path reads settings without creating them, and inserts its one To-review row in a separate `ModelContext` with one save (rollback of only that context on failure). No stored-schema change.
- **2026-11-09 · Guardrails B2: an OFX FITID repeat is skipped only when its date, amount and payee match too.** Banks reuse FITIDs (per-day sequences, pending → posted, reversals); skipping on the id alone could drop a real transaction. Decision: same id + same details = the bank listed it twice (added once, listed as before); same id + other details = both added, both flagged for review with "Same bank id as another row, different details — check it" (a preview warning line per row). No stored-schema change.
- **2026-11-09 · Backup review GR-19 N-4: Finder's `.DS_Store` no longer blocks pruning and temp cleanup.** A Mac browsing the
  folder in iCloud Drive writes `.DS_Store` into it; the "nothing else in it" checks then kept the folder forever (safe, but
  space grew). **Decision:** ignore exactly `.DS_Store`, only as a regular file (not a folder or link), at the top and in
  `receipts/`. **Not** `Icon\r` (a custom folder icon is the user's own doing → the folder stays theirs), nor `._*` files
  or other case spellings. Deleting such a folder deletes Finder's file with it.
- **2026-11-09 · Backup review GR-19 N-5: a forward clock jump no longer drops shrink pins from the status.** Prune wrote back
  only the pins still active at `now`, so a clock set months ahead lost them for good. Now expired pins stay stored (the plan
  alone filters by time); a stored pin is dropped only when its folder is no longer in the chosen folder.
- **2026-11-09 · Backup review GR-19 N-7: G5 seatbelts count the allow-listed files' file operations.** BackupService and
  ReceiptStore were allow-listed wholesale. verify.sh now pins their counts (BackupService 3 `removeItem` / 1 `moveItem` / 2
  `.write(to:)`, ReceiptStore 1 / 0 / 1); the app-wide G5 grep also bans `moveItem` (AutoBackupService's one rename
  allow-listed by line) and matches `.write( to:` / `.write(toFile:` spellings.
- **2026-11-09 · Backup review GR-19 N-3: an automatic backup's name without its manifest is "incomplete".** A folder named
  `FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>(-n)` with `backup.json` but neither `backup-info.json` nor `inprogress.json`
  restored like a manual backup (photos "missing"). Now refused as incomplete. Manual names (`FinanceTrackerBackup-yyyy-MM-dd`,
  " 2", "… copy") restore as before; a folder with no `backup.json` keeps its old answer.
- **2026-11-09 · Backup review GR-19 N-1: a successful Restore forgets the bank-alert log.** Kept, a re-sent alert after
  restoring an older backup said "Already added" for a row the restored data doesn't have. Cleared once the records are
  replaced (a restore that changed nothing keeps it). **Only the log**: the learned accounts stay (unlike Erase) — they are
  the user's choices, not a claim about rows; a learned account the restored data lacks is simply not offered.
- **2026-11-09 · Backup review GR-19 N-2: Restore checks `backup.json` against the automatic backup's recorded hash.** The
  size check alone let a same-size change through. When `backup-info.json` lists `backup.json`, its sha256 must match, else
  "The backup could not be read: backup.json is damaged." and nothing changes; manual backups (no manifest) restore as before.
- **2026-11-09 · Backup review GR-19 B-1: retention never deletes backups that were in the folder before it was picked.**
  Ownership was by content only, so own automatic backups the user had moved into a folder "to keep forever" were
  pruned once that folder was chosen. `autoBackupStatus.folder.chosenAt` (optional, additive) is set by every pick;
  only own backups whose manifest `createdAt` ≥ `chosenAt` are candidates (re-checked inside `.forDeleting`).
  **Decision for existing users** (a status without `chosenAt`): the first good run sets `chosenAt` = that run's time
  and prunes nothing; from then on only newer backups prune. Cost: backups from before the update are never pruned
  automatically (space grows by that set once, the user can delete them in Files) — chosen over guessing.
- **2026-11-08 · NOTIFY1 "Reminders on this iPhone" — as built** (local notifications only; opt-in; **no
  stored-schema change**, generation unchanged).
  - Problem: a "Remind me" bill only reminds when the user opens the app (Dashboard / Recurring "Due now"); a
    budget running out is only seen on the Budgets tab. Calm: opt-in, few, plain, no badge, never repeating
    by itself.
  - Decision: Settings → **Reminders** (off by default; turning it on asks iOS). (a) **Bills due** — each active
    recurring **expense** with Remind me (and, if chosen, automatic ones; never income such as a twice-a-month
    payroll, nor transfers) gets one notification on the morning of the due day at the chosen time (default
    9:00) and optionally the day before; occurrences already marked paid / skipped, ended and paused rules get
    none. (b) **Budget heads-up** — once per budget per month at 80 % and once at 100 % (straight past 100 %
    sends only that one; several at once are one line), evaluated after saves / imports (debounced 2 s) and
    on app open, delivered at once. (c) **To review** (off by default) — at most one pending reminder, at the
    next chosen time, while the user's own items wait.
  - Privacy: App Lock on → **no names, merchants, counts or amounts** ("A bill is due today — open Finance
    Tracker"; one per moment, "2 bills are due today — …"); off → "Rent is due today · $1,800". Sample rules,
    budgets and transactions never remind.
  - How: FinanceCore `ReminderPlan` (pure, injectable clock / calendar) decides which, when and what text;
    `ReminderService` (the ONLY file with `UNUserNotificationCenter`, verify.sh) rebuilds idempotently from
    the saved store (fresh context, never saved): removes the pending requests with OUR prefix
    `com.codizard.financetracker.reminder.` (nothing else), adds the next 60 days, soonest first, at most 63
    (iOS keeps 64; one slot free for a heads-up). Triggers are floating local times (9:00 stays 9:00 across
    DST and travel). Settings and the "sent this month" markers are device-only UserDefaults (pinned keys).
    Taps: bill → Recurring ("Due now" at the top), budget → Budgets, review → To review, through
    `WidgetLink` (`financetracker://due`, `://budgets`, `://review`); files from "Open in…" still reach the
    import flow. Rebuilt at once after the App Lock toggle and each Reminders setting.
  - Why not more: no snooze / actions on the notification (a second write path), no badge, no sound for
    heads-ups and review (bills use the default sound), no per-bill opt-out (the rule's Remind me /
    automatic mode is the switch).
  - Tests: core `ReminderPlanTests` (14: off by default, due-day text and time, day before / chosen time,
    payroll and transfers aren't bills, month-end clamping, ended / paused / paid / automatic / sample rules,
    DST, 64-cap order, App Lock generic text, review once at the next time, 80 / 100 % once per month and a
    new month, several budgets one line, markers decode, deep links); app `ReminderServiceTests` (4: the store
    is unchanged (StoreSnapshot), only our prefix is removed / added and a rebuild is idempotent, sample data
    sends nothing and App Lock hides names / amounts, only the markers key is written) and
    `PinnedLocationsTests.testReminderLocationsArePinned` — required by name in verify.sh (app guardrail list
    + run list; core in CORE_GUARDRAILS). Not run here: the full gate and UI tests (no UI test written).
    Device checks: `HANDOFF.md` §2 step 25.
- **2026-11-08 · ASK1 "Ask Finance Tracker" — as built** (read-only App Intents for Siri, Shortcuts and
  Spotlight; **no stored-schema change**, generation unchanged).
  - Problem: "how am I doing?" needs the app opened (or a widget glance that can't answer a specific
    question). Decision (lead PM, pre-made): six spoken questions, answered on the iPhone without opening
    the app, each one short sentence built from the SAME FinanceCore functions the screens use.
  - **The questions** (`App/Sources/Features/Intents/AskIntents.swift`; each `openAppWhenRun = false`,
    `authenticationPolicy = .requiresAuthentication` — a locked iPhone asks to unlock before anything is
    read): **How much have I spent this month** (optional Category and Person), **How much is left in my
    <category> budget**, **What's my net worth**, **What's my balance in <account>**, **What bills are due
    this week**, **How many transactions are to review**. Each also returns the sentence as its value (for a
    user's own shortcut).
  - **One derivation**: FinanceCore `AskAnswers` — value functions (`spending` = the Dashboard's
    `MonthComparison` on the transactions in view, a category with its direct children like the Dashboard's
    roll-up and Budgets; `budgetProgress` = `BudgetCalculator`; `netWorth` = `Balances.summary` (non-archived
    accounts); `balance` = `Balances.balances`; `billsDue` = the Dashboard Upcoming's `RecurrenceEngine` logic
    for active expense rules, due reminders once per rule at the oldest, then the next 7 days from the start
    of today; `reviewCount` = the review flag) and sentence builders, e.g. "You've spent $1,240.00 this month
    — $180.00 less than this time last month." Money through the app's `Money.format` in the Settings
    currency (passed in as a closure).
  - **Entities**: Category (non-archived, by the user's order), Account (archived excluded), Person
    (Everyone / Me / the partner's name — the partner is offered only in a household; outside a household
    the filter has no effect, as on the Dashboard). **Decisions:** no person given = Everyone (the household;
    the sentence says "Together you've spent …" in a household); net worth, bills, budgets and To review are
    household-wide (as the widget and Budgets are).
  - **App Lock on → "Open Finance Tracker to see that."** for every question (no amounts, counts or names),
    and the entity queries offer no category / account names (only ids the user already chose in a shortcut
    are resolved). **Sample data** counts exactly like on the Dashboard; the answer adds "This includes sample
    data." **Data gate**: while a restore / erase / import holds `DataOperationGate` the answer is "Finance
    Tracker is busy restoring or importing. Try again in a moment." (checked before opening the store and
    again after reading); a newer store (GR-13) answers without reading.
  - **Read-only**: a fresh `ModelContext` that is never saved; `verify.sh` fails on any insert / save /
    delete / apply / rollback, writer service, UserDefaults, file write or record construction in
    AskIntents.swift. The only other change: `FinanceTrackerApp` calls
    `FinanceShortcuts.updateAppShortcutParameters()` on going to the background (Siri's category / account
    phrases follow the user's names).
  - **App Shortcuts: 9 of Apple's 10** (Log Expense, Add Bank Alert, Add Wallet Transaction + the six). One
    slot left — a new shortcut must replace one (lowest value: Add Wallet Transaction, used only from an
    automation, which doesn't need an App Shortcut to see the intent).
  - Tests: core `AskAnswersTests` (10: sentences table, comparison phrases, equality with
    `MonthComparison` / `BudgetCalculator` / `Balances`, person filter, bills window and grouping, review,
    App Lock → no digits, sample note); app `AskIntentsTests` (6: each intent's answer is the `AskAnswers`
    sentence on a sample store, the numbers equal `DashboardSnapshot` / `BudgetMonthSnapshot`, intents and
    queries write nothing (StoreSnapshot, also locked), App Lock, held gate / newer store, entities). Five app
    and two core names required in verify.sh; `AskIntentsTests` in the guardrail run. Device checks:
    `HANDOFF.md` §2 step 25. Also fixed: `UncategorizedGroupsTests` didn't compile after MERCH1 added
    `BulkEdit.Fields.merchant`.
  - Not done: the full gate and UI tests were not run (no UI added); Siri phrases and the unlock prompt are
    device-only checks; "this week" is today + 6 days, not the calendar week.

- **2026-11-08 · BUDSUG1 "Suggest budgets from my spending" — as built.** **No stored-schema change**; generation
  unchanged (budgets are written with their existing fields; no new UserDefaults key); **no new write path**.
  - Problem: after an import (the #1 priority) the next step is budgets, and a person with no YNAB / Monarch budget
    file re-types every limit. Now: Budgets → **"Suggest from my spending…"** → one preview → Save.
  - **Rules** (FinanceCore `BudgetSuggestions`, pure): the last **3 full months** before this one, only months on or
    after the month of the first transaction (a new user's empty months are not "no spending"; fewer than 2 months:
    "Not enough history yet"). Spending = expenses; **transfers never count**; a **refund** (an income whose category
    is not in the "Income" group — Insights' rule) lowers its month, never below 0. **Usual = the median** of the
    counted months (a zero month counts). **Suggest = usual rounded UP**: to $10 under $200, $25 under $1,000, $50
    from $1,000 (× 100 in a currency without minor units, like Insights' threshold). **Left out, listed with the
    reason**: spending in fewer than 2 of the months, a usual under $20, archived categories (without a budget).
  - **Keyed like budgets today: one per top-level category, children rolled up** — a parent's budget already
    includes its subcategories (`BudgetCalculator.spent`), so a child is never suggested next to its parent. A parent
    with no budget whose subcategory has one is left out ("You budget its subcategories (Groceries)"): suggesting it
    would budget the same spending twice. Uncategorized and the Income group are never suggested. Decided over
    per-child suggestions: fewer, calmer rows, and the totals on Budgets never double count.
  - **Scope**: every account — budgets are household-wide, so the person filter is never applied (as Budgets and
    Month in review already say). **Sample data**: left out when the store has the user's own transactions; with only
    sample data it is used and the preview says "From the sample data." (exploring the app). The budgets saved are the
    user's (not flagged sample), like a budget typed while exploring.
  - **Rows**: "Groceries · usually $612 · suggest $625", a **tick** (on by default), a **stepper** in the row's step
    for the amount, and where a budget exists **"Keep yours ($600)" (the default)** vs "Use $625"; the same amount says
    "Already your budget.". Largest usual first.
  - **One save through `BudgetEditing`** (`insert` / `setLimit`): `BudgetSuggestionService.apply` checks the store's
    budgets and categories are what the preview read (BUDIMP1's fingerprint; else "changed while the suggestions were
    open"), writes exactly the plan (`BudgetSuggestionPlan`: new budgets + chosen changes; never a category, never a
    delete) in **one save**, rolled back on failure. BUDIMP1's plan type didn't fit (it carries a file and lines), so a
    small plan type; the Undo record IS BUDIMP1's (`BudgetImportUndo`, new memberwise init).
  - **Undo**: "Undo suggested budgets" on Budgets (with a confirmation), in memory for the session like BUDIMP1's;
    only what it wrote and nobody changed since. It runs through BUDIMP1's undo, now split out as
    `BudgetImportService.undo(_:context:save:)` (the one place a budget write is taken back). Forgotten on restore,
    erase and clear sample data (`BudgetSuggestionService.clearUndo()` next to `BudgetImportService.clearUndo()`).
  - **Entry points**: Budgets → "Suggest from my spending…" (the import section); with **no budgets** a prominent
    button at the top instead (one per screen); **MOVE1's Budgets step**, once transactions are imported: "Suggest
    from my spending…" with "No budget file? …".
  - Guardrails: `BudgetSuggestionServiceTests` (9; 8 required by name in verify.sh, class in the guardrail run list),
    `BudgetSuggestionsTests` (14 core, 8 required); verify.sh static rule: `BudgetSuggestionService` inserts only
    through `BudgetEditing` and never deletes; the sheet writes nothing (BUDIMP1's rule extended). Data-safety files
    changed (BudgetImportService undo split, BackupService / SampleDataService clear calls) → Guardrails PM review.
  - Not run here: the full gate and UI tests (`BudgetSuggestUITests` written, not run).
- **2026-11-08 · Backlog hygiene: one "run the unrun UI classes" item.** Eight follow-ups each said "run X
  UITests and look at its screenshots"; they are one host UI run, so they are now backlog item 2 listing every
  written-but-unrun class (BulkEdit, Move, Performance, BudgetImport, CashAhead, Subscriptions, Insights,
  Household); the follow-ups keep only their real-use decisions. Done items dropped (MOVE1's Budgets step opens
  BUDIMP1's import; BULK1's bank-alert account question, answered above). The two unnumbered items are numbered;
  1–18.
- **2026-11-08 · ALERT1 / BULK1 follow-up: a bulk "Account…" change teaches the bank-alert account memory.**
  Moving alert rows to another account one by one in To review taught "this card → that account"; doing the same
  with BULK1's bulk Account action did not. `TransactionEditing.applyBatch`, after its one successful save, calls
  the same `BankAlertService.learnAccount` for each changed row tagged from a bank text, Wallet or a pasted alert
  (`BankAlertService.Source.of(tags)`); other rows and every other bulk change teach nothing; a failed or stale
  batch teaches nothing. BulkEditing.swift is unchanged. The bulk Undo does not unlearn (as a single edit's
  re-edit doesn't); Settings → Bank alerts "Forget" still clears it. Test:
  `BankAlertServiceTests.testBulkAccountChangeTeachesAlertAccounts`.
- **2026-11-08 · INSIGHT1 follow-up: the 50 threshold follows the currency's unit.** "At least 50" (meaningful
  change, new merchant, on track) was 50 of any currency: ¥50 is a coffee's crumbs. `Insights.minimumDifference(
  currencyCode:)` is 50 × 100 = 5,000 for a currency without minor units (ISO 4217 digits 0 via the system
  currency formatter: JPY, KRW, CLP, ISK, …), else 50 (USD, EUR, also 3-digit KWD; nil / unknown: 50). The 25 %
  rule is unchanged. The Dashboard (its cache key carries the code), Reports and the desktop report pass the app's
  currency. Test: `InsightsTests.testMinimumScalesWithTheCurrencyUnit` (EUR / JPY / KRW).
- **2026-11-08 · BUDIMP1 follow-up: the budget Undo is forgotten on restore, erase and clear sample data.** The
  in-memory "Undo budget import" outlived the records it refers to. `BudgetImportService.clearUndo()` now runs
  right next to `ImportService.clearUndo()` — before anything changes — in `BackupService.restore`,
  `BackupService.eraseAllData` and `SampleDataService.clear` (explicit calls, not a `.financeDataReplaced`
  observer: that notification also fires on loading sample data and on a transaction import's Undo, which must
  not drop it, and it is posted after the change). Test:
  `BudgetImportServiceTests.testBudgetUndoClearedByRestoreEraseAndClearSample`.
- **2026-11-08 · DESKTOP1 follow-up: the desktop page uses the phone's currency.** The page, its add form and its
  reports formatted money with `Money.defaultCurrencyCode` (the UserDefaults mirror / locale) instead of the
  Settings currency every phone screen shows. `DesktopDataProvider` now reads the Settings row's `currencyCode`
  per request with a plain fetch on its never-saved context (never `fetchOrCreate`: a store without a row stays
  without one), falling back to `Money.defaultCurrencyCode` like the phone. No route, binding, TLS, pairing,
  limit or lifecycle change. Test: `DesktopReportsAppTests.testPageAndReportsUseTheSettingsCurrency`.
- **2026-11-08 · SORT1 "Sort uncategorized" — as built** (**no stored-schema change**, generation unchanged; **no new
  write path**: every apply is BULK1's `TransactionEditing.applyBatch`, Undo its `undoBatch`). FinanceCore
  `BulkEdit/UncategorizedGroups.swift`, app `Features/Transactions/SortUncategorizedView.swift`.
  - Problem: after an import, hundreds of rows have no category, and BULK1 makes the user find and select each
    merchant's rows. The job is "file them, biggest pile first".
  - **The screen** ("Sort Uncategorized"): the uncategorized transactions in view (person filter), grouped by
    folded merchant (`MerchantSuggester.normalize`: case, spaces, accents, apostrophes) **and type** (a refund is
    not a purchase), biggest first (most rows, then the larger total, then A–Z): "Joe's Diner · 5 · -$77.65".
    Uncategorized = not a transfer and no category, or a deleted one (as Reports); an archived category is a
    category. **Sample rows are listed like any other** (BULK1: the flag is untouched). Each group: the
    **suggestion** button (one tap applies to the group), **Choose…** (the entry form's picker), **Skip** (for this
    visit only, never stored; "Show Skipped" brings them back). Expanding a group lists its rows to untick.
    Progress: "38 of 120 sorted" (uncategorized when the screen opened vs now; never negative if an import adds more).
  - **Suggestion priority**: (1) the category of the user's latest same-type categorized transaction from that
    merchant, if active (`CategoryMapper.bankHistory`, the rule imports use) — "From your earlier transactions at
    this merchant"; (2) **the bank's category hint: not available** — imports don't store the file's category on
    the row and SORT1 adds no field, so this step is skipped (revisit with the stored import history, I4 part 2);
    (3) expenses only: the built-in keyword guess (`CategoryGuesser`) — "Suggested from the name"; (4) none. Incomes
    get no Salary default: an uncategorized income after an import is as often a refund as pay.
  - **Writes**: one `applyBatch` of exactly the group's ticked, still-uncategorized rows (`UncategorizedGroups.plan`
    → `BulkEdit.plan(.category)`): only `categoryId` (+ `updatedAt`, IMP-GR-15), one save, all or nothing; never a
    transfer (not listed, and the plan drops one even if named). Undo banner "Sorted 5 transactions into
    Restaurants. Undo" (last change, in memory). The screen is in verify.sh's BULK1 static check (never writes a
    transaction itself).
  - **Entry points**: the Dashboard's calm line "12 transactions have no category — sort them" (from **5**; not a
    card, **no stored flag**: it goes away only by sorting below 5); Transactions, under the All / Needs Review
    filter: "Sort 12 without a category…" (any count, not while searching or selecting); an import's result
    (Import / Export, and the "Open in…" card as a sheet): "Sort 43 without a category…" — only that import's
    uncategorized non-transfer rows (`ApplyResult.uncategorizedIds`, in memory). Onboarding's result: not added.
  - Tests: core `UncategorizedGroupsTests` (8: which rows, grouping/order, `only`, suggestion priority table, whole
    history, plan = ticked still-uncategorized rows only the category, plan never a transfer, progress); app
    `SortUncategorizedTests` (7; five required by name in `verify.sh`, class in the Guardrails run: a group writes
    only `categoryId` of exactly the ticked rows, transfers never listed nor written, Undo restores exactly, nothing
    left writes nothing, **the screen, the Dashboard line and the Transactions row write nothing**; + the import
    sort line and the Dashboard count); three core guards in `CORE_GUARDRAILS`. UI `SortUncategorizedUITests`
    (1, written, not run — run it and look at the screenshots). Not run here: the full gate.
- **2026-11-08 · MERCH1 "Readable merchant names" — as built** (**no stored-schema change**, generation
  unchanged; one new device key `merchantCleanHintShown`, pinned). FinanceCore `Suggestions/MerchantCleaner.swift`,
  `ImportPlan` (`ImportChoices.cleanNames`, `cleansNames`, `cleanedNames`), `ImportFormat.cleansNamesByDefault`,
  `BulkEdit.Change.merchants` / `Fields.merchant`; app `ImportPreviewView` (Names section, `ImportNamesView`),
  `Features/Transactions/CleanNamesSheet.swift`, `ImportService.rawNamesHint`.
  - Problem: bank and card downloads write "AMZN Mktp US*2K3AB1", "PURCHASE AUTHORIZED ON 10/12 SAFEWAY #1234
    SEATTLE WA S38…": lists, search, suggestions and reports read like a statement, and the same shop is many names.
  - **Cleaner** (pure, offline): processor prefixes, card-network noise, store numbers, city + state, phones,
    reference ids, web tails, ~90-merchant table, Title Case with acronyms. **Conservative**: text that doesn't
    look like statement text (mixed case, no digits / `*` / `#` / `.com`) is never touched ("Costco Gas" stays);
    never empty; unsure → the original Title-Cased. Table-tested on 160+ realistic Chase / WF / Amex / BofA /
    Citi / Capital One / Discover strings.
  - **Import** — decision on defaults: **on** for bank/card presets, OFX/QFX, QIF (statement text); **off** for
    this app's CSV and Monarch, Mint, YNAB, Copilot, Rocket Money, Empower (names already the user's —
    cleaning could only rename what they chose); a mapped layout: on when its descriptions mostly look raw.
    The preview shows the switch only when some added name would change, and a list of names as imported
    with the file's text on tap. **Only the written name changes**: duplicate keys, overlap between files,
    look-alikes and unpaired groups keep the file's text; a saved row matches by the file's text OR its
    cleaned form, so the same file imported again adds nothing whatever the switch says (tested both ways).
    The original text is not kept anywhere (no field; IMP-17 keeps it out of notes) — the trade-off: a
    later re-clean can't go back to the bank's exact text; the preview shows it before Import, and Undo
    of the import removes the rows.
  - **Existing data**: Transactions → Select → **Names** opens Clean Names (old → new per row, all ticked,
    untick to keep); Change writes only `merchant` of the ticked rows through `TransactionEditing.applyBatch`
    (one save, all or nothing, stale plan refused) with the usual Undo banner. Transfers are never offered.
  - **One calm hint**: after an import, the first account it added rows to whose newest 300 names mostly look
    raw gets one line under the result ("Names in X look like bank text — tidy them in Transactions: Select,
    then Names."), once per account.
  - Not done: a UI test for the switch and the Clean Names sheet (no UI tests run in this iteration); a
    per-row "keep the file's text" in the import preview (the switch is per import).

- **2026-11-08 · MOVE1 "Move from another app" — as built** (read-only screens; **no stored-schema change**,
  generation unchanged; **no new write path**: every import goes through the existing flow and its preview).
  FinanceCore `ImportExport/Import/MoveProgress.swift` (`MoveChecklist`, `MoveProgress`, `MoveCheck`), app
  `Features/ImportExport/MoveChecklistView.swift` (`MoveChecklistView`, `MoveCheckView`).
  - Problem: the import program made each file easy, but a household moving from Monarch still has to know
    WHICH files to get, in which order, where each download lives, and whether the move is complete and right.
  - **Entry points**: Import / Export's first row "Move from another app…"; onboarding's Bring my data "Step by
    step from Monarch, Mint, YNAB or another app" (a sheet; after an import there, Done goes to "Your data is
    in" with the result lines); the empty Dashboard's welcome card "Moving from Monarch, Mint or another app?"
    (until hidden).
  - **Source picker** (never stored; starts on the last import's source, else Monarch): Monarch, Mint, YNAB,
    Copilot, Rocket Money, Empower, A spreadsheet, My bank's files. Ordered steps: Transactions (Monarch: pick
    the balances file with it, IMP-38) → Balances history (Monarch) / Values from your sheet (spreadsheet) →
    Investment positions (Fidelity, Wells Fargo, Chase, …) → Budgets (**"coming soon" text**: no BudgetImport
    flow in this tree; no code dependency; not shown for bank files) → Starting balances.
  - **One source of truth for the hints**: every "how to get the file" line is the existing text
    (`ImportKind.howToGet`, the presets' `howToGet`, `ImportKind.bankFileHints`); the format list's
    mapping and paste footers moved to `ImportKind.mappingHint` / `pasteHint` and both screens use them.
    Bank files list the OFX hint, Chase card, Chase checking, Wells Fargo (the household's), then "any other".
  - **Pre-pointed, never assumed**: a step's button opens the same import flow with `expectedKinds` (the
    format list, if the file doesn't say what it is, lists the step's kinds right after the candidates) and,
    for positions, `prefersPositions`. The file is still detected; the preview decides.
  - **Progress is derived, not stored**: an import batch = ≥ 2 non-sample, non-recurring transactions with the
    same `createdAt` (`ImportService.apply` stamps every inserted row with the import time; typed, scanned,
    pasted-alert and Desktop rows are saved one at a time). Source names: the last import's undo record
    (`formatIds`) for its own rows and the remembered "Which account?" answers (`importAccountMap` key prefix)
    for batches in those accounts; anything else reads "other files" ("Transactions: 2,314 from Monarch,
    Jan 2021 – Nov 2026"). Balances history = accounts with a `valuesFile` point ("Balances history: 18
    accounts"), or the last import set starting balances from Monarch's balances file. Positions = investment
    accounts with a `positionsFile` point, labelled from `positionsImportKey` ("Positions: Fidelity …5678 as
    of Nov 1"; generic / OFX keys show the account name). "Accounts with no starting balance: 3 — set them" =
    non-investment, non-property accounts with imported rows, opening balance 0 and no balance update;
    "Set starting balances" opens the existing Update Balances sheet for them.
  - **Check my move** (read-only; each line opens the screen that fixes it): (1) **Balances**: an account
    whose newest point is an imported value (values / positions file) that transactions dated after it have
    moved — the anchor rule of the IMP-11 check and the account detail (ACC-10) → account detail; checking,
    savings and cards have no stored imported balance, so "Compare balances with your file…" opens the import
    flow: the preview's existing IMP-11 check shows each account's balance next to the file's and adds nothing
    twice (developer decision: the honest reuse; a stored "last file balance" would be a schema change).
    (2) **Months with no transactions** inside each non-investment account's imported range → that account's
    transactions. (3) **Look-alike pairs**: transactions `DuplicateFinder` would pair (new
    `DuplicateFinder.key`, tested equal to `matches`), at least one imported, not all from one import (one
    file's two equal coffees are two coffees) → "Open 1 / Open 2" in the entry form (its own Delete).
  - **Device-only flag**: `moveChecklistDismissed` (UserDefaults, pinned in `PinnedLocationsTests`), written
    only by "Hide from the Dashboard"; it hides only the Dashboard line. Reset in UI-test in-memory runs.
  - Tests: core `MoveProgressTests` (11); app `MoveAppTests` (numbers are FinanceCore's; the checklist for every
    source, Check my move, Import / Export and the empty Dashboard write nothing — StoreSnapshot, store files,
    UserDefaults domain), required by name in `verify.sh`; UI `MoveUITests` (5, screenshots) written, **not run yet**.
- **2026-11-08 · XLSX1 "One Excel workbook" — as built** (read-only export; **no stored-schema change**,
  generation and backup schema unchanged; no new key). FinanceCore `ImportExport/XLSXWriter.swift`,
  `FinanceWorkbook.swift`; app `Services/WorkbookExport.swift`, Import / Export, `AutoBackupService.snapshot`.
  - Problem: the user wants the data "Excel-readable" and never lost. Five separate CSVs (and none for
    accounts, budgets, categories) are five saves and five files to line up; the requirement's 3.8 had ruled
    out `.xlsx` for lack of a zip writer.
  - Built: Import / Export → **"Export everything (Excel workbook)"** → `finance-yyyy-MM-dd.xlsx` (the
    one `fileExporter`, a new `ExportPayload.workbook`), seven sheets: Transactions, Accounts (name, type,
    kind, institution, owner, balance, archived), Balances, Values, Holdings, Budgets (category, monthly
    amount), Categories (category, parent, archived). The automatic backup folder also writes it as one
    more verified file (a new file, O_EXCL, in the run's temp folder before the manifest; listed with size +
    SHA-256 like the CSVs — exactly how the balances CSV was added).
  - Decisions: **(1)** The CSV-backed sheets are built from the SAME rows (`TransactionCSV.rows`,
    `BalancesCSV.rows`, `ValuesCSV.rows` / `holdingsRows`, refactored out of the CSV writers; CSV bytes
    unchanged, golden tests untouched), so a sheet can't drift from its CSV. **(2)** Scope = the backup's
    document (sample data left out, AB-8); holdings are dated by every stored value, as the holdings CSV.
    **(3)** Numbers are written as the stored decimal text, never through `Double`, and only when Excel
    holds them exactly (canonical, ≤ 15 significant digits); otherwise the cell is text with the exact
    digits (a 38-digit cost basis). Money columns use `#,##0.00`, quantity / price General. **(4)** Dates are
    1900-system serials with a `yyyy-mm-dd` style (Excel sorts and filters them as dates). **(5)** All text
    is an inline string, so a merchant `=HYPERLINK(…)` / `+…` / `-…` / `@…` is never a formula (no formula
    injection), and no `sharedStrings.xml` is needed. **(6)** STORED zip (no compression: nothing to get
    wrong, sizes are small) with the reader's CRC-32, fixed timestamps → the same data gives the same
    bytes. **(7)** Text over Excel's 32,767-character cell limit is cut in the workbook only (CSV and
    backup keep it); characters XML can't hold use Excel's `_xHHHH_` escape, which `XLSXReader` now
    decodes too (also helps importing real Excel files). **(8)** Restore ignores the workbook
    (`backup.json` stays the only source); a listed-but-missing workbook makes an automatic folder
    incomplete, like a missing CSV; an older folder without it is complete. **(9)** `AutoBackupNames.isRunFileName`
    now knows the workbook and (a gap since A2's follow-up) the balances CSV, so a killed run's temp folder
    holding them can be cleaned up (before, it was kept — the safe direction).
  - Tests: core `XLSXWriterTests` (every sheet read back by our `XLSXReader` = the CSV rows / expected text,
    incl. non-ASCII, a 32,009-character note, CR LF, `= + - @` text, `_x0041_`, a control character; no `<f>`
    anywhere; golden sheet XML; numbers / serials; the 32,767 cut; a valid deterministic zip) in
    `CORE_GUARDRAILS`; `AutoBackupCoreTests` run-file names; app `WorkbookExportTests` (writes nothing:
    StoreSnapshot, store files, UserDefaults; sample rows left out; the screen's one path) and
    `AutoBackupTests.testRestoreIgnoresTheWorkbook` (with / garbled / older folder restore the same) —
    required in `verify.sh`; `testFolderHoldsExactlyTheRunFilesAndTheCSVsAreTheExports` and
    `testEveryAutomaticBackupRestores` updated. Not yet checked by opening the file in Excel itself (Apple's
    Quick Look renders it; our reader reads it) — backlog. Data-safety files changed (AB snapshot, Services):
    Guardrails review needed. `DATA_FORMAT.md`, `PRIVACY.md`, `AUTO_BACKUP.md` updated.
- **2026-11-08 · DESKTOP1.1 "Reports in the browser" — as built** (read-only; **no stored-schema change**,
  generation unchanged; no new UserDefaults key). **Scope unchanged:** this stays inside the approved DESKTOP1
  shape (one paired browser can VIEW the data and ADD transactions). It adds only read-only `GET` JSON endpoints
  and page views; **no** new write, upload, delete or export endpoint, and **no** change to the binding, the
  interface, TLS, pairing, the limits (headers, body, connections, 240 requests/minute) or the lifecycle (when the
  server stops). CSP unchanged (`default-src 'self'`).
  - Problem: the reports are the screens people most want on a big screen, and the desktop page had only
    Dashboard, Transactions, Accounts, Budgets and Add. Now: a **Reports** section with Net worth over time,
    Spending by category for a chosen month beside last month (grouped into parents or not), Cash ahead 30 / 60 /
    90 days, Subscriptions, What changed, Month in review, Year at a glance (table only — **no CSV download from
    the browser**; the page says to export on the iPhone), Me & partner (listed and answered only when a partner
    name is set; otherwise 404) and Investments (allocation and gain).
  - **One derivation:** every number is the result of the same FinanceCore function as the phone's screen
    (`Reports.netWorthOverTime` with the trend window, `Reports.spendingByCategory`, `CashForecast.make`,
    `SubscriptionFinder.find`, `Insights.whatChanged`, `MonthReview.make`, `YearSummary.make`,
    `HouseholdReport.make`, `Performance.summary` / `allocation`); `FinanceCore.DesktopReports` only maps the
    results to JSON. Words come from FinanceCore too (lowest-balance and warning lines, insight lines, coverage).
  - Endpoints (all `GET`, all behind the session after the same router checks — rate limit → Host → method →
    Origin / Sec-Fetch → static / pairing → session; a POST to one is refused by CSRF, other methods 405):
    `/api/reports` (the list) and `/api/reports/{net-worth, spending, cash, subscriptions, changes, month, year,
    household, investments}`; formats in DATA_FORMAT.md. They are in `DesktopRouter.sessionPaths`, so the
    existing "requests without a session get no data" guardrail tests (core and app) cover each one.
  - **Decided while building:** the desktop page has no person filter, so every report is for **everyone** (the
    phone's "Everyone"); Me & partner shows the split. Cash ahead reads the phone's floor (`cashAheadFloor`) and
    Subscriptions the phone's "Not a subscription" list (`hiddenSubscriptionIds`) — read only, never written (the
    floor and hiding stay phone actions). The partner name is read with a plain fetch (a store without a settings
    row stays without one). The report script is a fourth page file, `/reports.js` (no data in it). Charts are
    inline SVG drawn by our own small script (the SVG namespace is read from an empty `<svg>` in the page, so no
    URL is spelled in the files); every chart has a caption summary and a data table, status is always also a word
    ("Over budget", "Warning: below zero.", "Looks cancelled"), and category colours are checked as `#RRGGBB`.
    Net worth uses the phone's trend window (last 12 month ends + now). Spending lists this month's categories
    largest first, then the ones spent only last month.
  - Tests: core `DesktopReportsTests` (each report equals its FinanceCore function on the sample set; report paths
    are session GETs only — `testReportPathsAreSessionGETsOnly` in CORE_GUARDRAILS), app `DesktopReportsAppTests`
    (each endpoint over the real router and provider on a sample store equals the phone screen's FinanceCore
    result; Me & partner only with a name — required by name in `verify.sh`), and the DESKTOP1 guardrails
    extended: `testRequestsWithoutSessionGetNoData` (every report path, `/reports.js` in the page files) and
    `testReadEndpointsWriteNothing` (every report, incl. query variants: no save, store snapshot equal, the
    device-settings suite unchanged, no settings row created). Guardrails: GUARDRAILS.md GR-21 note.

- **2026-11-08 · HOUSE1 "Me & partner" — as built** (read-only; **no stored-schema change**, generation
  unchanged; the new card id `household` lives only in the `dashboardLayout` JSON, which an older build keeps in
  place as an unknown id). FinanceCore `Reports/HouseholdReport.swift`, app `Features/Reports/HouseholdView.swift`.
  - Problem: one phone tracks both people's money, but every report is either everyone together or one person
    alone; "how did each of us do, and what did the joint account pay for?" needs three filter switches and
    mental arithmetic, and "who paid for the shared things this month?" has no answer at all.
  - **Reports → "Me & Sam"** (a row with Month in review and Year at a glance; **only once the partner has a
    name** in Settings — a single user never sees it). Period: **Month** (a month picker: every month with a
    transaction, newest first) · **3 Months** (this one and the two before, as Reports) · **Year** (this year
    through this month). Sections: Income / Spending / Saved in three columns **Me · Sam · Joint** (joint
    accounts are their own column, **never split silently**; Joint's "saved" shows "—" without joint income)
    and a "Together" line; **Split joint 50/50** (a switch, `@State` only — never stored; the footer says "A
    view only: nothing is split or saved"): each person's half of the joint spending and their spending with
    it, the halves to the cent with the odd cent in the partner's half so they always add up exactly;
    **Moved between you** ("Me → Joint $1,500"); **Top categories** for Me and Sam side by side (5 each,
    children rolled up; stacked at accessibility sizes); **Paid from joint accounts** by category; **Who paid
    for shared things**.
  - **Owner = the account's Belongs to** (Iteration 3b's rule; nothing per transaction). Archived accounts
    count for their owner (the money moved then); a transaction on an unknown account counts for nobody.
  - **Transfers** are never income or spending. Between two different owners (Me → Joint, Joint → Sam's card,
    Sam → Me) they are listed under "Moved between you"; within one owner they are ignored.
  - **Refunds**: the Insights rule — an income whose category is outside the "Income" group lowers that
    person's spending in that category (never below $0) and is not income. Decided over Reports' rule (refund
    = income) because a $40 refund on Sam's card is not Sam's income. Without refunds the columns add up to
    Reports' Cash Flow for the same month (tested on the sample set).
  - **Shared costs** (helper for "who paid"): expenses tagged `shared` (the existing tags field; case and spaces
    ignored) paid from a **personal** account, minus refunds tagged `shared`, per month, newest first: "Sam paid
    $240 of shared costs, you paid $410." — **factual, no "owes" wording**, no balance between you (a person's
    split rule is theirs to decide). Shared costs paid from a joint account are in the Joint column (the
    footnote names their total). The footnote says how to tag: "add the tag “shared” in the transaction's
    details (Tags) when it was for both of you".
  - **The person filter does not apply** (the view is about both people; every figure names its person, so
    nothing reads as everyone's or one person's by mistake): the screen says "For both of you, whatever the
    person filter." Sample data shows as on every other report (it is all "Me").
  - **Dashboard**: new card **"Household" — off by default** (`isShownByDefault`; editor caption "Shows once
    your partner's name is set"; appended after What changed, and inserted after it for older stored layouts):
    this month's spending for Me · Sam · Joint and this month's shared-costs line; opens Me & Sam. Shows only
    with a partner name.
  - Tests: `HouseholdReportTests` (8: owner from the account and per-column figures, joint column and the
    50/50 halves table, transfers between persons as moves / within one person ignored, refunds table,
    shared costs per month incl. joint-paid and untagged, archived / unknown accounts and period bounds, the
    three periods and the month list, the sample set all in Me and equal to Reports),
    `DashboardLayoutTests.testHouseholdCardIsHiddenUntilTurnedOn` (+ the existing layout tests with the new id),
    app `HouseholdAppTests` (the numbers are FinanceCore's over every record; **the view with 50/50 off and on,
    Reports and the Dashboard with the card on, under the partner's filter, write nothing** — required by name
    in `verify.sh`, class in the Guardrails run; core guards in `CORE_GUARDRAILS`), `PinnedLocationsTests` (card
    id). UI screenshots: `HouseholdUITests` (written, not run). Not run here: the full gate.
- **2026-11-08 · BULK1 "Change many at once" — as built** (**no stored-schema change**, generation
  unchanged; FinanceCore `BulkEdit/BulkEdit.swift`; app `Services/TransactionEditing.swift` (batch API),
  `Services/TransactionBulkDelete.swift`, `Features/Transactions/BulkEditing.swift`,
  `SimilarCategorySheet.swift`, `Features/Review/ReviewSelectView.swift`).
  - Problem: after an import, cleaning up means opening rows one by one — 14 "TRADER JOE'S #123" to
    recategorize, 40 rows to mark reviewed. Import cleanup is the #1 priority, so many rows must change
    in one go, safely.
  - **Select mode**: Transactions → "Select" (also on search results and the Needs Review filter); tap
    rows or "Select All N" (exactly the rows the search, review filter and person filter show now;
    hidden rows are never acted on). Review queue → "Select" opens the queue as a list in Select mode.
    Bottom bar: **Category…** (the entry form's picker), **Account…** (active accounts), **Tags** (Add a
    Tag…, or remove one of the selection's tags), **Reviewed** (needsReview = false), **Delete**.
  - **"Belongs to…" not built**: ownership (Me / Partner / Joint) is per ACCOUNT, not per transaction;
    moving rows to another account (Account…) is the way.
  - **One field only**: a bulk change writes only its field — it does NOT clear the review flag the way
    saving the entry form does (the user confirmed one field, not the row). Rows already as chosen are
    not written. Tags: as the form keeps them (trimmed, no leading `#`, no comma), case-insensitive
    (adding "trip" to a row with "Trip" changes nothing; removing removes every spelling).
  - **Transfers**: refused for Account (a transfer moves money between two accounts; moving one side
    alone would change both balances in a way the user didn't pick — change it with Edit) and for
    Category (transfers have none). The other rows change; an alert lists the skipped rows with the
    reason. Tags, Reviewed and Delete apply to transfers.
  - **Sample rows** are edited like any other (as with the entry form): the sample flag is not touched,
    so Clear sample data still removes them.
  - **Writes**: every change goes through `TransactionEditing.applyBatch` (the one `apply` path, so
    `updatedAt` moves and an import's Undo keeps the rows — IMP-GR-15) in ONE save, all or nothing: a
    row that changed since the plan (an import, a recurring item) refuses the whole change before
    anything is written; a failed save rolls back and the alert says nothing changed.
  - **Undo**: one banner after each change ("Changed the category of 14 transactions. Undo") — the last
    change only, in memory for as long as the screen is open (never stored). Undo restores exactly the
    earlier fields AND `updatedAt` of every row still as the change left it (so the row is as it was,
    also for an import's Undo); a row changed or deleted since is left alone and the alert says how
    many. Deletes: the single delete can't be undone today, so the bulk Delete confirmation says
    "Delete 5 transactions? $123.45 spent, $50.00 received, 1 transfer. This can't be undone." and no
    Undo is offered. Bulk delete = the single delete's rules (delete, ONE save, then
    `ReceiptStore.deleteUnreferenced` of their images — an image another row uses stays), rolled back
    if the save fails.
  - **Apply to similar** (detail): "Change category for all 14 from “TRADER JOE'S #123”…" when 2+
    transactions of the same type share the merchant after `MerchantSuggester.normalize` (case, spaces,
    accents, apostrophes — the key the suggestions and duplicates use; "#123" and "#456" are different
    stores). Choose a category → the preview lists every match ("Already" on those in it) → "Change N"
    (one batch, Undo banner on the detail). **No "remember for future imports" switch**: there is no
    remembered-category store, and none was invented. New entries and bank alerts already suggest the
    merchant's latest same-type category (`CategorySuggester`), so they follow the change — the preview
    says so; imports don't use history for categories (their own category column / mapping).
  - Not done: the ALERT1 account learning (a changed account on an alert's row is learned only from the
    review card's Edit, not from a bulk Account change); bulk editing of amount, date, merchant or notes;
    an Undo that survives leaving the screen. Tests: core `BulkEditTests` (12); app
    `BulkEditGuardrailTests` (9, in the gate by name); UI `BulkEditUITests` (4, written, not yet run —
    run it and look at the screenshots). GUARDRAILS.md GR-22.

- **2026-11-08 · SUBS1 "Subscriptions" — as built** (read-only but for the user's two actions; **no
  stored-schema change**, generation unchanged; FinanceCore `Detection/SubscriptionFinder.swift`, app
  `Features/Recurring/SubscriptionsView.swift`).
  - Problem: "what am I paying every month, and did anything get more expensive?" — the charges are in
    the history and the recurring rules, but nowhere together, and a price rise is easy to miss.
  - **What is listed**: (a) **detected** recurring charges — expenses grouped by folded merchant
    (`MerchantSuggester.normalize`: case, spaces, accents, apostrophes) and judged by the recurring
    suggestions' own `RecurringDetector.suggestion` (same bands weekly … yearly and twice a month, the
    same regularity, amount-variation and confidence rules) — **one detection, not a second one**; and
    (b) every **active expense rule** ("Set up"; its amount and schedule; its last charge from its own
    and same-merchant transactions). A group whose key is a rule's (active **or paused**), and a rule's
    own transactions, are never detected again (no doubles); a paused rule is not listed (a paused
    subscription is most likely cancelled). Rent and other bills set up as rules are listed too: the app
    can't tell a bill from a subscription — "Not a subscription" removes any row. **Refunds** (income
    from the same merchant) are ignored: they are neither a charge nor do they break a group.
  - **Totals**: monthly and yearly at today's prices (rule amount or latest charge × charges a year:
    weekly 52, every 2 weeks 26, twice a month 24, monthly 12, quarterly 4, yearly 1, custom n days
    365/n, n weeks 52/n, n months 12/n), exact `Decimal`, rounded to cents for display only. Items that
    look cancelled are **not** counted, and the footer says how many.
  - **Price change**, decided rule: charges split into price levels; a charge starts a new level when it
    differs from the level's first charge by **more than 10 %** (drift within 10 % — tax, currency,
    metered use — is not a change), **or by 5 % or more after 3 identical charges** (a steady price that
    moves is a change even under 10 %: Spotify $10.99 → $11.99 is +9 %). The latest level is compared
    with the latest earlier level of 2+ charges, so a one-off charge in between (a prorated month) is not
    reported. Shown as "Netflix went from $15.49 to $17.99 on Oct 3" (warning colour + symbol) on the row;
    the list's amount is the new price.
  - **"Not seen for 2 cycles — cancelled?"** (detected only; a rule is the user's own statement): expected
    dates after the last charge that are past by more than the band's tolerance (3 days weekly / every 2
    weeks / twice a month, 5 monthly, 10 quarterly, 20 yearly). 1 missed: the row says "expected Nov 1,
    not seen yet"; 2–3: the hint and out of the totals; 4+: dropped. Decided over the suggestions'
    staleness cut (which would hide exactly the ones worth asking about).
  - **Actions**: **Set up as recurring** (detected rows) opens the **existing** recurring editor
    prefilled from the detector's `makeRule` (Remind me, start = next expected date, so nothing is
    back-filled) — its Save is the existing write path; set-up rows have **Edit rule** instead. **Not a
    subscription** adds the id (`"<folded merchant>|expense"`) to UserDefaults `hiddenSubscriptionIds`
    (JSON `[String]`, like the dismissed suggestions; **device-only**, pinned in `PinnedLocationsTests`);
    a "Not a subscription" section lists them with **Show again**. The list is written only by those two
    buttons; unreadable data reads as empty and is not rewritten.
  - **Where**: Recurring → "Overview" → **Subscriptions** (Recurring only — not Reports); Dashboard →
    new card id `subscriptions` ("$84.20 a month · 7 subscriptions", up to two price changes, how many
    look cancelled), **off by default**, opening the screen. Both follow the person filter (toolbar menu
    on the screen, like Cash ahead): a person's subscriptions are the charges and rules of their accounts.
  - Tests: `SubscriptionFinderTests` (9: monthly / yearly / weekly and totals, charges a year, price-change
    table — +16 %, drift within 10 %, steady +9 %, a cent of tax, a prorated month, a cut, two raises —,
    the row's words, merchant folding and refunds, rules included and not detected twice (paused too),
    cancelled hint and drop, hidden, variable spend), `DashboardLayoutTests.testSubscriptionsCardIsHiddenUntilTurnedOn`,
    app `SubscriptionsAppTests` (the sample set's charges; **the screen, Recurring and the Dashboard with the
    card on write nothing**, also with an unreadable hidden list — required by name in `verify.sh`),
    `PinnedLocationsTests`. UI screenshots: `SubscriptionsUITests` (written, not run here). Not run here:
    the full gate.

- **2026-11-08 · FORECAST1 "Cash ahead" — as built** (read-only; **no stored-schema change**, generation
  unchanged; FinanceCore `Forecast/CashForecast.swift`, app `Features/Recurring/CashAheadView.swift`).
  - Problem: the app knows today's balances and every bill and payday the user set up, but not "will
    checking be enough before the next payday?". Answer it in one line: "Lowest: $412 on Dec 14 — before
    Payroll on Dec 15".
  - **What is projected**: the checking, savings and cash accounts in view (non-archived), summed — the
    Dashboard's person filter (Everyone / Me / Partner, joint only under Everyone) applies, with its
    menu in the toolbar. Start = today's `Balances` (the same derivation as the Dashboard). Then every
    **active** rule's occurrences after now up to the end of day 30 / 60 / 90 (segmented; not stored):
    income into a cash account +, an expense from one −, a transfer − on its from side and + on its to
    side (between two cash accounts in view: no change; a card payment: −; to an investment: −).
    Paused rules and rules past their end date add nothing (the engine's rules: month-end clamping,
    twice-a-month, end date inclusive). **Already due and not handled** (a reminder not marked paid, an
    auto-create not run yet) counts **today**, marked "not marked paid yet, counted today", unless a
    transaction of that rule on that day exists. Reason: the forecast's job is to warn; a forgotten
    reminder is money that will still leave.
  - **Cards: payments only from recurring rules.** A card expense never touches cash; card money reaches
    cash only through a recurring transfer to the card. No guessed statement payments (a wrong guess is
    worse than none; the footer says so). Investments, loans, property: not included.
  - **Typical spending is a separate, optional line, never mixed in.** Off by default ("Include typical
    spending" switch, not stored); drawn dashed, with its own lowest point and warnings ("With typical
    spending: lowest …"). Value: the **median of the last 3 full months' daily rate** (each month's
    non-recurring spending from the cash accounts in view ÷ its days) — decided over the median of ~92
    raw daily totals, which is $0 for anyone who pays mostly by card or shops twice a week. Non-recurring =
    expenses without a rule id and not a hand-logged copy of an active expense rule (same folded merchant
    / name). Card spending is not in it (it reaches cash through the card payment rule). Needs history
    starting in the first of those months; else "needs 3 full months of history".
  - **Lowest and warnings**: the lowest end-of-day balance (earliest on a tie), and the next income after
    it ("— before Payroll on Dec 15"). Warnings with a symbol and words, not colour alone: "Goes below $0
    on …" (negative colour) and "Goes below your $500 floor on …" (warning colour; shown when the floor is
    crossed before 0 or alone). **Floor**: "Warn me below" → an amount sheet (Save / Remove Floor),
    UserDefaults `cashAheadFloor` (canonical decimal text, **device-only**, not in backups — it is a
    preference, not data), pinned in `PinnedLocationsTests`; written only by that sheet; an unreadable or
    negative value reads as "no floor" and is never rewritten.
  - **Where**: Recurring → the "Overview" section → **Cash ahead** (the screen: lowest + warnings, a step
    line chart with the floor and $0 as rules, typical spending, "Coming up" with the balance after each
    item); Dashboard → new card id `cashAhead` ("Cash ahead · 30 days"), **off by default**
    (`isShownByDefault`, like Performance: calm — a projection is looked at on purpose), opening the
    screen. The layout JSON rules are unchanged (an older build keeps the unknown id in place). The card
    shows only when a cash account is in view.
  - One line for all cash accounts together: a transfer from savings to checking changes nothing, so
    checking alone could dip while the total doesn't. Per-account lows: backlog, if real use asks.
  - Tests: `CashForecastTests` (11: twice-a-month payroll lowest before the payday, month-end clamping,
    ended and paused rules, overdue reminder once, transfers / card / investment, person filter, DST in
    New York, zero and floor warnings, lowest today, typical median and its exclusions, 3-full-month
    rule), `DashboardLayoutTests.testCashAheadCardIsHiddenUntilTurnedOn` (+ the pinned id list), app
    `CashAheadAppTests` (numbers are FinanceCore's; **the screen, Recurring and the Dashboard with the
    card on write nothing**, also with an unreadable floor — required by name in `verify.sh`),
    `PinnedLocationsTests` (key + card id). UI screenshots: `CashAheadUITests` (written, not run here:
    the host's UI gate was busy). Not run here: the full gate.

- **2026-11-08 · YEAR1 "Year at a glance" + tax-time export — as built** (read-only; **no stored-schema
  change**, generation unchanged; formats in `DATA_FORMAT.md` "Year exports"). FinanceCore
  `Reports/YearSummary.swift`, `ImportExport/YearCSV.swift`; app `Features/Reports/YearView.swift`.
  - Problem: at tax time the user needs the year's totals per category and the receipts behind one tag
    ("medical", "tax"), and Reports' periods are rolling windows, not calendar years.
  - **Reports → Year at a glance**: a year picker (every year with a transaction, and this one, newest first; a
    typo year in the future adds none); "By month" with Income / Spending / Saved per month (this year: through
    this month — a month that hasn't started is not a zero) and the year's total; Spending by category (parents).
    Numbers = Reports → Cash Flow's months (`incomeVsExpense`) and `spendingByCategory`.
  - **Two exports, through the existing mechanism** (`fileExporter` + `CSVFileDocument`, like Import / Export;
    the app builds text from the records in memory; nothing is written to the store):
    1. **Category totals per month** `finance-2026-category-totals.csv`: `type,category,jan…dec,total` — always
       twelve month columns (a spreadsheet keeps working year to year), expense rows then income rows, the
       transactions export's `Parent > Child` paths (children not rolled up: the finest detail; a spreadsheet can
       group), transfers left out. Header and a golden row pinned (`WireFormatGoldenTests`).
    2. **Transactions with a tag** `finance-2026-tag-medical.csv`: the year's transactions with the chosen tag (case
       ignored; the picker lists the year's tags, each once in its most used spelling), oldest first, in **this
       app's transactions format** (`TransactionCSV.header`) — the file reads back in with "Import a file…".
       No tag in the year → the screen says how to add one; no empty export button.
  - **Scope**: the person filter (the accounts shown, said in the footer when filtered) and — one export scope
    (AB-8) — **no sample transactions** in either file ("Sample data is left out of the files." when present). The
    screen itself shows what Reports shows (sample included), so with only sample data the files have the header
    alone.
  - Tests: `YearSummaryTests` (months = Cash Flow's, stop at this month, roll-up, years, tag spellings, the
    category-totals CSV incl. empty and Σ expense rows = the year's spending, the tagged CSV = the transactions
    format, year bounds, file names), `WireFormatGoldenTests.testYearExportsHeaderAndRowAreStable`, app
    `InsightsAppTests.testYearScreenAndExportsWriteNothing` (**rendering and both exports write nothing**; sample
    rows left out; person filter — required by name in `verify.sh`). UI screenshots: `InsightsUITests` (written,
    not run).
- **2026-11-08 · REVIEW1 "Month in review" — as built** (read-only; **no stored-schema change**, generation
  unchanged; one new device-only UserDefaults key). FinanceCore `Reports/MonthReview.swift`, app
  `Features/Reports/MonthReviewView.swift`.
  - Problem: after a month ends the user wants "how did October go?" on one screen, not five Reports segments.
  - **One screen for the last finished month**: Income, Spending, Saved (or "Spent more than came in") and "Share
    of income saved" (saved ÷ income; not shown without income or when negative); the top 5 categories (children
    rolled up) with "Budget $500 · $40 left / $120 over" in words; the 5 biggest expenses (largest first, ties
    earlier first); Net worth at the end of the month and "Up / Down $X" from the end of the month before.
    **Every number is Reports'**: `incomeVsExpense`, `spendingByCategory`, `BudgetCalculator.status`,
    `netWorthOverTime`'s month-end points (no second derivation; an account that started this month gives no
    change — never a change "from $0").
  - **Budgets have no history**: the review compares with **today's** monthly limits and says so. Under a person
    filter the budget line is not shown ("Budgets are for the whole household, so they are not compared here"):
    one person's spending against a household budget would be a wrong comparison.
  - **No share button (privacy)**: a picture of a month's money is not handed to other apps; the screen is
    read-only.
  - **Reachable from Reports** (a row "October in review" at the top, with Year at a glance — not a sixth segment)
    and **the Dashboard's one-time calm line** "October in review is ready" (not a card, not dismissible, like the
    automatic-backup line) **on the 1st–5th**, only when last month had income or spending in view, until that
    review is opened.
  - **Seen flag** `monthInReviewSeen` (UserDefaults, device-only, not in backups, pinned in
    `PinnedLocationsTests`): the month's "2026-10", **written only when the user opens the review of the month the
    line offers** and only if different — opening a review on the 6th, an older month, or again writes nothing; a
    value this build can't read counts as not seen and is replaced only by that user action (the "preferences are
    written only on a user action" rule).
  - Person filter respected (the review is for the accounts in view; the line too).
  - Tests: `MonthReviewTests` (Reports' numbers, rate rounding and none without income, roll-up + today's budget
    status, biggest five and ties, net worth month ends and the no-start case, the line's days and seen table),
    app `InsightsAppTests` (**Month in review writes nothing**; **the seen flag only for the offered month** —
    both required by name in `verify.sh`), `PinnedLocationsTests` (the key). UI screenshots: `InsightsUITests`
    (written, not run).
- **2026-11-08 · INSIGHT1 "What changed this month" — as built** (read-only; **no stored-schema change**,
  generation unchanged; the new card id `whatChanged` lives only in the `dashboardLayout` JSON, which an older build
  keeps in place as an unknown id). FinanceCore `Reports/Insights.swift`, app `Features/Reports/InsightsViews.swift`.
  - Problem: "Spending vs last month" compares with one month, so one unusual month (a trip, a big shop) makes
    every next month look odd, and nothing says which merchant is behind a change.
  - **Up to three calm, factual lines**, month-to-date against the **same days of the last three months' average**
    (Oct 1–8 vs Sep 1–8, Aug 1–8, Jul 1–8; a short month is clamped, so Mar 31 compares with all of February),
    per category (children rolled up to their parent, as Top spending) and per merchant: "Spending on Dining is
    $180 above your usual by this day of the month.", "… below your usual …", "Spending on Groceries is on track
    with your usual.", "New this month: 3 charges at Costco, $240 in all." Whole dollars (a sense of size; Reports
    has the cents). Neutral symbols, never red/green (a change is not good or bad); no "overspent", no praise.
  - **Meaningful = at least $50 AND at least 25 % of the usual** (both, decided over either): below $50 a
    household's month-to-date moves by one dinner; 25 % keeps big categories quiet (Groceries $60 off a $900
    usual is 7 %: normal). A usual of $0 counts as above from $50. Constants in `Insights` (one place to tune with
    real use; amounts are in the app's currency, as every threshold in the app).
  - **Order**: the two largest changes, then the largest new merchant, then the rest by size; at most three.
    With room left, the largest usual category (≥ $50) that did not change says "on track" — one reassuring line,
    never a list of them.
  - **New merchant** = expenses at a merchant never charged before this month (whole history; case and spacing
    ignored), at least $50 this month.
  - **Short history → nothing**: no line until the first transaction in view is in the third month back or
    earlier (for November: August), so a new user's empty months never read as "above your usual".
  - **Refunds**: an income whose category is outside the "Income" group (a $40 Dining refund) lowers that
    category's spending in its window, never below $0 (so a refund never makes "below your usual" on its own month
    either); income in the Income group or without a category is income. Transfers never count. Reports' totals
    are unchanged (they count expenses only) — the insight compares like with like.
  - **Person filter**: the lines are for the accounts in view (Dashboard and Reports apply the filter once).
  - **Where**: Reports → Category with "This month": a "What changed" section between the chart and the list
    (only when there is a line). Dashboard: a new card **"What changed", off by default** (`isShownByDefault`;
    editor caption "Shows after three months of history"; at the end of the default order). Reason (calm, one way
    to do a thing): "Spending vs last month" already shows category movers on the default Dashboard; a second card
    of changes by default would repeat it. The card takes no space when there is nothing to say.
  - Tests: `InsightsTests` (thresholds table, lines and wording, parent roll-up, three-line cap and order,
    Uncategorized, short history, refunds, transfers, person filter, month boundaries incl. clamping and today's
    late entry, new-merchant rules, no judgmental words), `DashboardLayoutTests.testWhatChangedCardIsHiddenUntilTurnedOn`
    (+ the existing layout tests with the new id), app `InsightsAppTests` (the card's lines are FinanceCore's;
    **Dashboard with the card on + Reports write nothing** — required by name in `verify.sh`; core guards in
    `CORE_GUARDRAILS`). UI screenshots: `InsightsUITests` (written, not run here — host UI gate).
- **2026-11-08 · TENET CHANGE (user decision) — "no network" narrowed for DESKTOP1 "Open on Desktop".** The user
  asked to see the data and add transactions from a desktop browser. They were told the exposure (an HTTPS server
  on the phone, reachable by other devices on the same Wi-Fi while it runs) and offered a no-listener alternative
  (export / backup files), and chose the server, explicitly, with these exact limits. **New tenet:** no internet,
  no cloud, no analytics, no SDKs — data never leaves the user's own devices; the ONE network exception is a
  paired, Wi-Fi-only, off-by-default HTTPS server inside the app while its screen is open. **Reason:** typing and
  reviewing on a big screen is the most-asked friction remover after import, and a LAN-only, paired, foreground-only
  server keeps the data on the user's devices. **Exact limits (approved shape; widening any needs a new user
  decision):**
  1. Off by default; foreground only. Settings → Open on Desktop → Start. Stops on Stop, leaving the screen, the
     app inactive or in the background, the device locking, App Lock engaging, 10 minutes without a request, 5
     wrong pairing codes, or the iPhone leaving the Wi-Fi. No background execution, no Bonjour, no idle-timer
     override.
  2. `NWListener`, `requiredInterfaceType = .wifi` AND bound to the Wi-Fi IPv4 address, a random port
     49152–65535, TLS only (1.2 minimum, 1.3 preferred, ALPN http/1.1). `NSLocalNetworkUsageDescription` in
     Info.plist. The phone shows `https://<wifi IPv4>:<port>` and a QR code.
  3. Certificate: a per-install P-256 key made in the Keychain (this device only, only when unlocked), a
     self-signed X.509 v3 certificate built in-app (FinanceCore DER encoder, signed by `SecKeyCreateSignature`
     ECDSA SHA-256; subjectAltName = the Wi-Fi address, serverAuth, 820 days), kept while the address stays the
     same. The phone shows the SHA-256 fingerprint (first 8 bytes grouped, full on tap) to compare in the browser's
     warning. Only Apple crypto (Security, CryptoKit).
  4. Pairing: one 8-digit code at a time, valid 2 minutes, single use; 5 wrong codes stop the server and say why.
     Constant-time compares. Pairing → a 256-bit random session token in `__Host-ftsession` (`HttpOnly; Secure;
     SameSite=Strict; Path=/`) plus a 256-bit CSRF token required as `X-CSRF-Token` on every POST. ONE session;
     the phone shows "Connected: Safari on Mac" with Disconnect. No data before the session check (pairing page or
     401). `Host` must be exactly `<ip>:<port>`; a POST's `Origin` / `Sec-Fetch-Site` must be this page's; JSON
     only. Every response: `no-store`, CSP `default-src 'self'` (no inline script/style), `X-Frame-Options: DENY`,
     `no-referrer`, `nosniff`. Limits: 16 KB headers, 48 headers, 32 KB body, 4 connections, 240 requests/minute.
  5. Own minimal HTTP/1.1 (request line, headers, Content-Length bodies; no chunked, no folding), in FinanceCore,
     fuzz-tested.
  6. The page: bundled HTML/CSS/JS, no external URLs. Dashboard, Transactions (month / account / category /
     search), Accounts, Budgets, Add transaction (expense / income) saved through `TransactionEditing.addNew` —
     the phone's entry form path (same validation words, same "Already saved on …" sentence, which the browser
     asks to confirm), refused while App Lock is engaged or a restore / import holds `DataOperationGate`. **v1 has
     no edit, no delete, no export / backup / restore, no receipts, no transfers.** Reads use a fresh context that
     is never saved.
  - **Decided while building:** the certificate carries the Wi-Fi IP as subjectAltName (Apple's TLS rules want a
    SAN, ≤ 825 days and serverAuth even for a user-accepted certificate); a new address replaces the certificate
    (DesktopIdentity's one `SecItemDelete`, its own certificate label only — the AB-GR-9 Keychain rule otherwise
    unchanged) and the fingerprint changes with it. "Inactive" stops the server too (Control Center, a call, the
    app switcher), as the shape says; the phone is NOT kept awake, so its own auto-lock also stops it. The add
    writes only the transaction (no "recent choices" / settings row) in its own context, saved once. A day other
    than today is saved at noon (today: now, like the form). The Settings privacy row now says "No internet" and
    names the Wi-Fi exception. Guardrails: GUARDRAILS.md GR-21 / DESKTOP1.

- **2026-11-08 · BUDIMP1 "Bring your budgets" — as built** (IMPORT.md §5.1 "Later: budgets from YNAB Plan.csv /
  Monarch" → built; formats in `DATA_FORMAT.md` "Budget files"). **No stored-schema change**; generation unchanged
  (budgets and categories are written with their existing fields; no new UserDefaults key).
  - Problem: a person moving from YNAB or Monarch (or a budget spreadsheet) re-types every monthly limit one
    category at a time on the Budgets screen. Now: one file → one preview → Import.
  - **Sources**: YNAB `Plan.csv` (web and YNAB 4 headers) and Monarch's budget export — both **best known layouts**
    (no real file yet; the preview says so) — and any sheet with a category column and a monthly amount column,
    whose columns the preview asks ("Which column is the category / the monthly amount?", optional month).
    **Monthly amount = YNAB's Assigned of the latest full month** (the latest month before this one; only this
    or later months → the first): a budget here is one limit for every month, and the last finished month is the
    user's current intent without a half-assigned current month. Activity / Available are ignored.
  - **Left out, listed with the reason** (never silently): 0, not a number, negative, totals ("Total", "… total",
    a total group), group headings (a name without an amount), YNAB hidden categories, credit card payment
    categories and Inflow / Ready to Assign, Monarch Income and Transfers groups, the same category twice, a
    category name several of the user's categories share (unless the file's group names the parent), an archived
    match. Rows of other months are not listed.
  - **Categories**: folded match (normalize + `CategoryMapper.fold`) on any level; no match → **"New category"**,
    top-level, created with the import (not a child of the file's group: the user's tree stays theirs; a parent's
    budget already includes its children).
  - **Existing budgets: "Keep yours ($400)" is the default**, "Use file's ($450)" a per-row choice; the same
    amount does nothing. The import never changes anything else (never a second budget for a category).
  - **One write path**: budgets were written ad hoc in `BudgetEditorView`; now `BudgetEditing` (insert / setLimit
    staged, the editor's save / remove) is used by the editor and the import. `BudgetImportService.apply` checks
    the store is what the preview read, writes the plan in **one save**, rolls back on failure. The plan's new ids
    derive from the session id, so the preview's plan and the written one are the same records.
  - **Undo**: the last budget import, from the result line on Import / Export and Budgets ("Undo budget import
    (file)", with a confirmation). Same rules as IMP-30's: only what it wrote and nobody changed since (an added
    budget with the imported amount; an amount it changed, put back; a created category unchanged and unused).
    **Kept in memory for the session** — a stored record would be a new stored key / record (and a Guardrails
    pinned-key change); the result line says "Undo is available until you close the app." Decided over a stored
    record: budgets are few and easy to see; the session covers "that was the wrong file".
  - **Entry points**: Import a file… / paste / Open in… route a budget file here when no transactions layout fits
    strongly (a transactions, positions or values file never comes here); the format list has "Budgets — a
    category and a monthly amount per row"; **Budgets → Import budgets…** (and paste) reads any file as budgets;
    onboarding's "Bring my data" lists YNAB, Monarch and spreadsheet budget lines. A budget file picked with other
    files: "<file> is a budget file. Import it on its own…".
  - Guardrails: `BudgetImportServiceTests` (8, required by name in verify.sh and in the guardrail run list),
    `BudgetImportTests` (19 core, 9 required); verify.sh static rule: budgets written only through `BudgetEditing`
    (plus restore / sample data / the record's own init), a budget import deletes only in
    `BudgetImportService.undo`. Data-safety files changed → Guardrails PM review.
  - Not run here: the full gate and UI tests (`BudgetImportUITests` written, not run). Real YNAB / Monarch files
    still needed to confirm the layouts (Monarch's export header especially).
- **2026-11-08 · Import I4 part 2a "Investment OFX → positions preview" — as built** (IMPORT.md IMP-44,
  PORTFOLIO.md §14 P2a rules; formats in `DATA_FORMAT.md`). **No stored-schema change**; generation unchanged (the new
  preset id `ofx` lives only inside the free-text `positionsImportKey`, like `wellsFargo` / `chase`; an older build
  reading `ofx:5678` just doesn't pre-select).
  - **One pipeline.** FinanceCore `OFXReader` now reads `INVSTMTRS` into `BankFile.investments` (positions of
    `POSSTOCK` / `POSMF` / `POSDEBT` / `POSOPT` / `POSOTHER`, `SECLIST` ticker / name by `SECID`, `INVBAL/AVAILCASH`,
    `DTASOF`, `INVACCTFROM/ACCTID` → last 4 only inside the reader); `PositionsOFX` turns them into the same
    `PositionsFile` a positions CSV becomes (preset `ofx`). From there everything is the existing P2a path: the
    positions preview with its "Import into" menus (the positions flow's "Which account?"), `PositionsImportPlan`,
    `PositionsImportService.apply` in one save, same-day re-import replacing only that value's holdings. No second
    apply path.
  - **Key `ofx:<last 4>`** — the same string part 1 uses as the bank downloads' source key, pinned in
    `WireFormatGoldenTests`. It is stored in `positionsImportKey` (account record), not in `importAccountMap`; the
    next import of the same account pre-selects it. New account name "<FI ORG> …5678" (else "Investments …5678"),
    kind guessed from the name (Brokerage by default), note "Imported from an OFX file".
  - **Text kept:** `UNITS` / `UNITPRICE` become the same canonical decimal text as the CSV reader's (never through
    `Double`; a lone decimal comma is a decimal point — OFX has no grouping). **Cost basis: none** (OFX positions
    have none; `AVGCOSTBASIS`, where a broker writes one, is not read: average × units would be a derived basis) →
    P3 shows "Gain —"; the preview's footnote says so.
  - **Value = the file's `MKTVAL`**; without it units × price (options × `SHPERCTRCT`, 100 when absent; bonds
    face value × price % of par / 100). A `MKTVAL` that differs from units × price is used and **flagged with
    PositionsCSV's own rule** (max $0.05, 0.1 %; PORT-P2-5) — decided over the brief's "$0.01": prices in
    downloads are rounded (4 dp), so a cent-level rule would flag most large positions; one rule for both readers.
  - **Missing from `SECLIST`** → no symbol, name = the `UNIQUEID` (CUSIP), flagged "not in the file's security
    list … Check it.". Cash: `AVAILCASH` → one "Cash" line, **unless a cash position** (core money-market symbol,
    or a money-market fund at $1) **holds exactly that amount** (the same money twice); zero cash → no line.
    `MARGINBALANCE` / `SHORTBALANCE` not read. Day: `DTASOF`, else the latest `DTPRICEASOF` ("From the file.").
  - **Investment transactions (`INVTRANLIST`) are not imported** — counted only; the preview's footnote: "The
    file's N investment transactions (buys, sells, dividends) are not imported: only the positions on the file's
    date are." Reason: the app records values and holdings, not trades (PORTFOLIO §2).
  - **Mixed file (bank + investment):** the existing flows can't do both from one pick (one preview at a time),
    so — decided — Import / Export, Open in… and onboarding import the **bank part** as today and the preview says
    "This file also has investment positions — import it again from Update Values to add them."; **Update Values →
    Import Positions File…** (`ImportFlowModel.prefersPositions`) sends the same file to the positions preview,
    whose footnote says the bank part isn't imported there. An investment-only OFX goes to positions from any
    entry point; several files picked together with one → "import one at a time" (as positions CSVs).
  - **Refusals (nothing written):** truncated / damaged (part 1's reader rules); the investment part in another
    currency than the app's (`CURDEF`, or a position's own `CURRENCY/CURSYM`) → "This bank file is in CAD…", never
    converted; an investment statement with neither positions nor cash, and QIF `!Type:Invst` (trades only) → "This
    investment file has no positions (holdings) in it, only trades…".
  - Best known layout: no real investment OFX has arrived; the synthetic Fidelity-, Schwab- and Vanguard-like
    files in `PositionsOFXTests` follow the OFX 1.02 / 2.1.1 specs. Verify against a real download (cash double
    count, options, bonds) before relying on it.
  - verify.sh: the part 1 classes were missing from the gate's run lists (`ImportBankFileServiceTests` from the app
    `-only-testing` list, `ImportBankFileTests` from the core filter) — added, with the new names.
  - Not run here: the full gate and UI tests (host UI gate). No UI test written for this part.
- **2026-11-08 · WIDGET1 Home Screen + Lock Screen widgets — as built** (backlog "Home Screen widgets
  later"; read-only; **no stored-schema change**, generation unchanged; the store does not move).
  - Problem: to see "how am I doing this month?" or "is anything waiting for me?" the user has to open
    the app. Calm: a glance, no badge, no notification, nothing that nags.
  - Decision (lead PM, pre-made): the widget extension does NOT share the SwiftData store. The app
    writes a small snapshot (`widget-snapshot.json`, App Group `group.com.codizard.financetracker`) and
    the extension only reads it. One writer (`WidgetSnapshotService`), one file, atomic replace;
    written after launch, after saves (debounced 2 s), on leaving the app, and at once after Erase
    all data, Clear sample data, a restore and the App Lock toggle. Display strings and numbers only;
    the next bill's name is the only name besides budget category names.
  - Widgets: **This month** (small: "Spent in November", the amount, "vs $X last month"; medium: +
    the three budgets closest to their limit with "$X left" / "$X over" and a bar in the theme's
    positive / warning / negative colour), **To review** (small: the count or "All caught up";
    medium: + the next bill and net worth; tap → the review queue, `financetracker://review`),
    **Spent this month** on the Lock Screen (circular and rectangular). Tap anywhere else opens the
    app. Numbers are household-wide (no person filter: the widget can't know who looks).
  - Privacy: **App Lock on → no amounts at all**, every widget says "Locked — open Finance Tracker"
    (a Lock Screen widget is visible to anyone holding the phone). File protection "until first
    unlock" so the Lock Screen widget can read it. Sample data → a "Sample" tag. A new month without
    a fresh snapshot → "New month — open Finance Tracker to update", never last month's numbers as
    this month's.
  - Why not more: no interactive buttons (Mark reviewed from the widget would be a second write path
    into the store), no configurable widget (one obvious choice each), the user's accent isn't used
    (it is a device preference of the app; the widget uses the default green accent and the theme's
    status colours).
  - Tests: core `WidgetSnapshotTests` (8: locked → no amounts in the bytes, no merchants/notes,
    sample label, month boundaries, budgets order, next bill, newer file ignored, deep links); app
    `WidgetSnapshotServiceTests` (4: the store is byte-for-byte unchanged (StoreSnapshot), only its
    own file is written and replaced, App Lock writes no amounts, sample label and Clear / Erase
    rewrite) and `PinnedLocationsTests.testWidgetSnapshotLocationIsPinned`, all required by name in
    verify.sh. Not testable on a simulator from tests: adding widgets to the Home / Lock Screen —
    device checks in `HANDOFF.md` §2 step 23.

- **2026-11-08 · Import I4 part 1 "Bank download files" — as built** (IMPORT.md IMP-44, IMP-2, IMP-10, IMP-13,
  IMP-16, IMP-20, IMP-GR-9; formats in `DATA_FORMAT.md`). No stored-schema change; generation unchanged. The stored
  import history / "undo any import" (§9.2) stays in the backlog: it needs a generation bump.
  - **Readers:** FinanceCore `OFXReader` (OFX 1.x SGML with unclosed leaves and 2.x XML in one own tag reader — no
    XML parser, so no DTD/entity expansion; QFX = OFX) and `QIFReader`; both become a `BankFile` (statements per
    account) and then the same `ImportedRow`s, detection → "Which account?" → preview → one save → Undo. Recognised
    by content (an `.ofx`/`.qfx`/`.qif` name that isn't one is refused), never chosen from the format list; the
    preview shows no "Change" for them.
  - **Accounts:** one "Which account?" per account in the file, keyed `ofx:<last 4>` (from `ACCTID`; the full number
    is dropped by the reader and never kept) or `qif:<account name>` (Quicken's `!Account`; a file without it:
    `qif[:<last 4 of the file name>]`). New account prefill "<FI ORG> card …1234" / "… checking …1234"; the type from
    `CCSTMTRS` / `ACCTTYPE` / QIF `!Type`. Several statements of one account in one file are one account.
  - **Signs:** as given (OFX and QIF amounts are signed from the account's view: a card's charge is −). Card money in
    marked `PAYMENT` (TRNTYPE, or the word in the name — Chase writes "AUTOMATIC PAYMENT - THANK" as CREDIT) is the
    card's payment; `XFER` and QIF `[Account]` mark transfers, so a QIF of all accounts pairs both sides itself.
  - **`LEDGERBAL` → starting balance (IMP-10a "from the file") and the IMP-11 check:** read as the balance at the end
    of the newest row's day (when `DTASOF` is that day or later), else as a balance row. Dates: the day the bank
    writes (time and `[timezone]` are read past — converting would move a midnight-UTC posting to the day before).
  - **FITID: in-file only.** A transaction a file lists twice under the same id (in one account) is added once and the
    repeat is listed ("the bank lists this transaction twice … it's added once"). Reason: keeping FITIDs against
    earlier imports needs `TransactionRecord.externalId` (§9.2, a schema change); until then re-imports are matched by
    IMP-24's keys and look-alikes as for every file.
  - **Currency:** a statement whose `CURDEF` isn't the app's currency is refused calmly ("This bank file is in EUR…"),
    never converted. Decision: stricter than "non-USD": a USD file is also refused in an app set to EUR.
  - **Investment downloads** (`INVSTMTRS`, QIF `!Type:Invst`) are refused with "download your positions as CSV" (the
    positions preview from OFX stays later). Mixed files: the bank/card statements are read, the investment part ignored.
  - **QIF details:** dates decided over the whole file (IMP-13); `'` years (`1/15'26`) are 2000+; an order the file
    doesn't prove is asked in the preview (prefill month first, as YNAB). `Category:Sub/Class` → "Category > Sub"
    (class left out); QIF categories are treated as the user's own (Quicken's export: created or matched like a
    money app's); splits `S`/`E`/`$` are one row each (IMP-16). A last record without `^` (a cut-off file) refuses
    the whole file — a half-written amount must never be read.
  - **Best known layout:** no real OFX/QFX/QIF has arrived (IMP-40), so their rows are flagged for review like I3's
    presets; lift it once a real file confirms the readers.
  - Document types `com.intuit.ofx` / `com.intuit.qfx` / `com.intuit.qif` imported (UTImportedTypeDeclarations, viewer,
    alternate) and offered by the file picker; onboarding's "How to get the file" has two lines for bank downloads
    (best known menu wording: "Download activity → Quicken (QFX) / Web Connect / OFX / Microsoft Money"; Quicken
    File → Export → QIF).
  - Not run here: the full gate and UI tests (a host UI gate was running). No UI test was written for this part.
- **2026-11-08 · Portfolio P3 — Performance, as built** (`PORTFOLIO.md` §9; read-only, **no stored-schema
  change**, generation unchanged; FinanceCore `Performance/Performance.swift`, app
  `Features/Accounts/PerformanceViews.swift`). Lead PM rule kept: **wrong gains are worse than none.**
  - **Gain only from the file's cost basis.** A security's gain = file value − the stored total cost
    basis (`costBasisText`, stored since P2a), exact `Decimal` (the v0.5 fixture's 38-digit basis is
    exact to the last digit); percent = gain / |basis|, rounded to 1 dp **for display only**. No basis,
    or stored text this build can't read → the row says "Gain —" and the holding is left out of the
    totals. Totals say what they cover: "Gain for N of M holdings" (M = securities; **cash and pending
    lines have no gain and are not counted**), "Gain for all M holdings", or "No cost basis in your
    positions files". Never an average, never a guessed basis, never a basis carried over from an older
    file (an older day's holdings are not used). Zero basis: the gain shows, the percent doesn't.
    Reason: a partial number that says "2 of 4" is honest; filling the gaps would invent money.
  - **Where**: account detail — each holding row gets "Cost $X · Gain +$Y (+Z%)" / "Gain —"; a
    Performance section (the account's N of M); Accounts → Investments — a gain line under the section
    total (latest positions of every investment account); Reports → Net worth — "Investments over time"
    and "Allocation and gain"; Dashboard — the optional card.
  - **Allocation** of the latest positions per account and across all investment accounts, by a small
    **conservative** class from name and symbol: Stocks, ETFs, Bonds, Cash, Other. Cash and pending
    lines are Cash; a short list of money-market / broad-ETF / bond-ETF symbols; "money market" → Cash;
    "bond(s)" only together with a fund word (ETF, fund, index, portfolio, trust, market), or "fixed
    income" / "treasury bill/note/bond" / "municipal" → Bonds; "ETF" / "ETN" → ETFs; a company ending
    (Inc, Corp, Ltd, PLC, ADR, Class A…) → Stocks **unless** the name says fund / portfolio / trust /
    index (mutual funds have share classes too). Everything else — mutual funds, target-date funds,
    crypto — is **Other, never guessed**. Reason: a wrong class is a wrong number; Other is honest and
    the footer says why. Shown as a single-colour bar chart (Theme accent) **plus** text rows with value
    and share — status never by colour. Accounts without positions files are counted in words ("1
    investment account has no positions file; its value isn't broken down"). PORTFOLIO §9's "user tag
    per symbol" was not built: it would be a stored-schema change; deferred until real use asks.
  - **Change over time** (account detail): between two **recorded values** (default: the earliest to
    the latest; "From" picks any recorded day), split into Money in / Money out = Σ logged transactions
    on the account dated after the start's day up to the end's day (the same days as the value history)
    and **Market change** = the rest. Decision: *all* logged transactions count, not only transfers —
    an HSA's medical bill is money out, not a market loss; a logged dividend counts as money in (the
    app can't tell). The footer says market change includes what wasn't logged (payroll
    contributions). Fewer than two recorded values → the reason in words ("Needs two recorded values.
    This account has one (Oct 1)…"), never a change from a derived balance.
  - **Investments over time** is `Reports.netWorthOverTime` over the investment accounts (one
    derivation, ACC-GR-18): the now point equals the Investments subtotal. It is a section of Reports →
    Net worth, **not a sixth segment** (five already fill the control at iPhone widths).
  - **Dashboard**: a new card id `performance` ("Investment performance"), **off by default**
    (`DashboardCard.isShownByDefault`): the default layout, a stored layout without the id, and Reset
    to Default all leave it hidden; the user turns it on in Edit Dashboard. Reason: calm — most of the
    household's accounts have no basis; the existing Investments card stays as it was. The layout JSON
    rules are unchanged (an older build keeps the unknown id in place).
  - Tests: `PerformanceTests` (gain table with/without basis, loss, negative, zero, unreadable, 38
    digits, mixed N of M, latest positions only; class mapping table; allocation; change split and
    missing ends; investments series = net worth of investment accounts), `DashboardLayoutTests`
    (`testPerformanceCardIsHiddenUntilTurnedOn`), app `PerformanceAppTests` (numbers are FinanceCore's;
    **every P3 screen writes nothing** — required by name in `verify.sh`). UI screenshots:
    `PerformanceUITests` (written, not yet run). Sample data has no cost basis (unchanged), so the
    sample shows "No cost basis…" until a file with one is imported.

- **2026-11-08 · ALERT1 Bank alerts → To review — as built** (no stored-schema change; generation unchanged).
  User ask: "opt into notification reading — a bank transaction notification goes into the review stage".
  **iOS does not allow an app to read other apps' notifications** (no API exists; a notification is
  delivered only to the app that sent it, and a Notification Service Extension sees only its own app's
  pushes). The lead PM's route to the same outcome is iOS's own on-device automations, which the user
  sets up once and which run on the iPhone with no network:
  - **Texts from the bank**: Shortcuts personal automation "Message → from <bank> / containing …" →
    the App Intent **Add Bank Alert to Review** (text = Shortcut Input, optional sender).
  - **Apple Pay / Wallet**: Shortcuts' Wallet "Transaction" automation → **Add Wallet Transaction to
    Review** (Merchant, Amount, Card or Pass, Name).
  - **Push / email alerts** (no automation can see them): copy the text → **Paste a Bank Alert**
    (Settings → Bank alerts, or To review), which shows what will be added before adding.
  Both intents: `openAppWhenRun = false`, phrases registered in `FinanceShortcuts`.
  - **Parser** (`FinanceCore.BankAlertParser`, Linux-tested table of Chase, Wells Fargo, Amex, Citi, BofA,
    Capital One, Discover, Apple Card/Cash, Venmo, Zelle wordings): amount exact from the digits and only
    with a currency marker (`$`, `USD`, `($USD)`) — **never guessed; no amount → nothing added**; an
    amount right after balance / limit / threshold words is not the transaction's. Direction from words
    (deposit/credit/refund/received → income, else expense); transfer / card-payment / autopay words
    **flag** it ("Might be a transfer or card payment") — still added as expense/income, since a
    transfer needs both accounts. Merchant after at/with/to/from (+ Venmo's "You paid X" / "X paid you"),
    ALL CAPS → Title Case. Last 4 from "ending in", "…", "x", "card 1234" (Amex 5 digits → last 4). Date:
    the text's date (never future, never > 1 year old) else the time received. **Refused** (nothing added,
    shown nowhere but the one-line reply): codes/OTP, balance-only and low-balance, declined / failed /
    "did you attempt", statements, reminders/due/scheduled, sign-in alerts (only without an amount:
    "Log in to view" sits in purchase footers).
  - **One write, review only**: `BankAlertService.commit` inserts ONE `TransactionRecord` with
    `needsReview = true` (the shortcut's creation path; verify.sh pins it to one insert with
    `needsReview: true` and no other writer in the intents / paste / settings files).
  - **Account**: exactly one active account whose name or institution holds the last 4; else a
    remembered choice ("last4:1234" / "card:apple card" / "sender:chase" → account, learned when the
    user changes the account of an alert's transaction in To review); else a Wallet card named like an
    account; else the entry form's default, and the card says "No account matched …1234. Check the account."
    **Category**: `CategorySuggester` (merchant history, then keyword guess) — a suggestion, in review.
  - **Duplicate guard — decision**: a small persisted log in UserDefaults (`bankAlertLog`, ≤ 500
    entries / 60 days) holding a one-way FNV-1a hash of the normalized text + amount + day, never the
    text. Chosen over the record's notes/tags because (1) it still blocks a re-delivery after the user
    discarded the first one, (2) it keeps hashes out of the user's notes, CSV and backups, (3) no stored
    field changes. Wallet's key is merchant + amount + card + the minute received. A **matching saved
    transaction** (`DuplicateFinder.alertMatches`: same type and amount, ±2 days, similar merchant) still
    goes to review, marked "Looks like one you already have. Discard it if it's the same." (checked live
    on the card, so a bank text + a Wallet run for one purchase mark each other).
  - **Source** on the record as a tag (`from-bank-text`, `from-wallet`, `from-bank-alert`) — durable in
    backups/CSV, editable; the review card shows "From a bank text" / "From Wallet" / "From a pasted
    alert" and its Delete reads **Discard** ("The same alert won't add it again").
  - **Opt-in**: Settings → Bank alerts, "Add bank alerts to To review" (`bankAlertsEnabled`, default
    off, written only by the toggle). Off → the intents add nothing and say so. **Decision:** the paste
    works either way (the user adds it by hand, with a preview).
  - **Gate and lock**: while a restore / erase / import holds the `DataOperationGate`, nothing is written
    ("Try again in a moment — nothing added"); a newer store writes nothing (GR-13). Replies say only
    "Added $12.50 at Blue Bottle to To review." (+ "It looks like one you already have.") or why nothing
    was added — no other data, so the app lock is respected. Erase all data clears the log and learned
    accounts.
  - **No schema change**: reuses `tags`; everything else is in UserDefaults. Tests:
    `BankAlertParserTests` (8, core), `BankAlertServiceTests` (7), `BankAlertsUITests` (3); guardrail
    names in verify.sh. Not done: a Share-sheet action for Mail (iOS shows App Intents in the share sheet
    only through a user-made shortcut; the paste covers it); non-USD alerts.
- **2026-11-08 · I3 UI tests that were missing — as built** (no app change). New class
  `ImportZeroDecisionsTests` (4): the "Purchases are" check of Copilot (prefilled Positive, the example
  row "“Blue Bottle” 4.50 … is read as spending"; answering Negative re-reads the file and the example
  becomes the refund) and of Discover (after "Which account?"); Copilot's excluded row — "1 you had
  excluded in Copilot", the Excluded list, Add anyway → 3 → 4 to add; an `.xlsx` with two sheets with
  data → "Which sheet?" (Jan / Feb) → Feb's 1 transaction. Files are written by the test; the workbook
  is a minimal stored zip built in the UI test (`TestWorkbook`: inline strings, CRC-32, no binary
  fixture in the repo; the core tests' `TestZip` lives in the FinanceCore test target, which the UI
  bundle can't use).

- **2026-11-08 · Values import with sample data: "Sample" wording everywhere, an equal sample value becomes
  yours — as built** (backlog 7; data-safety change in `ValuationService.stageImported` — needs the
  Guardrails review, not run in this batch). Before: a sample value equal to the file's was "already
  there" and stayed a sample value, and the preview's summary, header, footer and keep-all button said
  "yours" while the row said "Sample".
  - **Decision (never lose data, calm):** an Import whose file has a sample value's exact value (same
    account, day, cents) makes that value **yours** — only its `isSample` flag is cleared (value, day,
    note, source and dates stay). Reason: the user's own file says the account had that value; left as
    sample, Clear sample data would delete it and backups / exports leave it out, so a value the user
    imported would silently be missing. It is consistent with the existing rule that a sample row the
    user switches to the file's value becomes theirs (`stageImported` already cleared the flag on an
    update). A sample value that differs and is kept stays sample data (the user chose to keep the
    sample, not their file). Nothing is written before Import; an adopt alone turns Import on.
  - **Wording** (`ValuesImportPlan`, FinanceCore): summary "0 to add · 2 already there (1 sample value
    becomes yours) · 1 differs from the sample data" (mixed: "3 differ (2 from yours, 1 from the sample
    data)"); header "Different from the sample data (1)" / "… from yours or the sample data (3)";
    keep-all "Keep the sample values for all 1" / "Keep the current values for all 3"; footer "Each
    value stays as it is unless you switch it on to use the file's value. A sample value you switch on
    becomes yours; one you keep stays sample data."; hint "… already there or kept as it is.". Without
    sample rows every line reads exactly as before. Result line: "… 1 sample value is yours now (the file
    has it too)."
  - **Safety:** `Changes.adopt` lists only sample values the plan found equal; `stageImported` refuses
    (writes nothing) an adopt of a value that is no longer a sample value of the value family. Tests:
    `ValuesCSVTests.testSampleValuesAreSaidSoAndAnEqualOneIsAdopted`, guardrail
    `ValuesImportServiceTests.testEqualSampleValueBecomesYoursByItsFlagOnly` (only that flag changes,
    every other record as planned, Clear sample data keeps it, the export has it, a forged adopt is
    refused), `ValuesImportTests.testDifferingRowKeepsYoursThenUseFile` (the sample wording).

- **2026-11-08 · Settings: one line about backups kept longer — as built** (AB2 "Not done": the "Kept
  until" line lived in the list only). Under "Show backups (N)" in Settings → Automatic Backup, one
  footnote line, part of the same row (tapping it opens the list): "2 backups are kept until Jan 5
  because your data shrank." / "1 backup from before a restore is kept until you delete it." / both:
  "3 backups are kept longer: 2 until Jan 5 because your data shrank, 1 from before a restore." No
  line when nothing is pinned. Decisions: **(1)** inside the Show backups row, not a second link to the
  same list (one way to do a thing); **(2)** several shrink pins name the LATEST date (the line says
  how long backups are kept longer at most; the list has each date); **(3)** words, not a warning
  symbol: being kept longer is safe, nothing to do (calm). Reads only the list the row already reads
  (`AutoBackupText.keptLongerLine`, FinanceCore). Tests: `AutoBackupRetentionTests.testKeptLongerLine`,
  `AutoBackupRetentionUITests.testRestoreSavesABackupOfTheCurrentDataFirst` (the line after a restore).

- **2026-11-08 · Automatic backup folder also has the balances spreadsheet — as built** (A2 follow-up (4);
  no stored change, no new write path). Every automatic backup (daily, Back up now, before restore /
  erase) now writes `finance-balances-yyyy-MM-dd.csv` next to the transactions, values and holdings
  spreadsheets: the exact Import / Export "Export balances" file (`BalancesCSV`, header
  `date,account,balance_update,source,note`, non-sample balance updates incl. screenshots, oldest
  first). It is written like the others — a new file (`BackupService.writeNew`, O_EXCL) inside the
  run's own temp folder, before the manifest — and is in the manifest's file list with its size and
  SHA-256, so the verify step checks it and a folder missing it is incomplete (B11). Decision: always
  written, also when there are no balance updates (header only), like the values and holdings files —
  the folder's contents never depend on the data. An older folder without it stays complete (its
  manifest doesn't list it). Tests: `AutoBackupTests.testFolderHoldsExactlyTheRunFilesAndTheCSVsAreTheExports`
  (exact file list, the file = the export, a balance row, listed size + hash) and
  `testEveryAutomaticBackupRestores`. `DATA_FORMAT.md`, `PRIVACY.md`, `AUTO_BACKUP.md` updated.

- **2026-11-08 · An automatic backup folder without its backup.json says "incomplete" on Restore — as built**
  (AB2 report, order of checks; B11). Restore read `backup.json` first, so a manifest folder whose
  `backup.json` hadn't arrived yet (still downloading) was refused as "That folder is not a Finance
  Tracker backup…", the wrong reason. Now, when `backup.json` is missing and the folder has a manifest
  (`backup-info.json`) or a claim (`inprogress.json`), the refusal says "This backup is incomplete (it
  may still be uploading)." **Only the message changed**: the refusal happens at the same point, nothing
  is read, restored or written; a folder with none of the three files is still "not a backup folder".
  Guardrail test (verify.sh list): `BackupServiceTests.testManifestFolderWithoutBackupJSONIsRefusedAsIncomplete`
  (manifest + claim / manifest only / claim only → incomplete; neither → not a backup folder; store and
  folder byte-identical each time).

- **2026-11-08 · Restore result alert after the preview closes (Import / Export, newer-backup Restore) — as built**
  (no data change; AB2 report). AB2 fixed the backups list: a restore's result alert set while the
  Restore preview sheet was dismissing was lost. The same pattern was in Import / Export's "Restore
  from backup…" and in Settings' "Restore…" of a newer backup (`AutoBackupPresentations`). Both now
  keep the result (`alertAfterSheet`) and show it from the sheet's `onDismiss`, the same way as the
  list; the sheet is closed after the result is set. Test hook `-UITestRestoreFolder <path>` (DEBUG):
  "Restore from backup…" skips the folder picker and picks that folder, read when tapped. UI test:
  `AutoBackupRetentionUITests.testRestoreFromImportExportShowsTheResult` (copies the automatic backup
  out of the backup folder, restores it from Import / Export, sees "Restore complete").

- **2026-11-06 · NITs: Dashboard toolbar, two static checks, three I2 details — as built** (no data change).
  - **Dashboard**: the toolbar's person-filter menu reads `CardContext.isHousehold` / `.partnerName`
    (computed once in `body`), no `@Query` read outside it.
  - **verify.sh `dashboardLayout`**: now an allowlist — every non-comment line in App/Sources naming
    `layoutJSON`, `_layoutJSON`, `$layoutJSON`, `DashboardLayoutStore.key` or `"dashboardLayout"` must
    be one of: the key, the two `@AppStorage` declarations, the two decode reads, the LaunchOptions
    reset, and exactly ONE `layoutJSON = updated.encoded()` that sits inside `DashboardEditView.edit(_:)`.
    (Before, the whole editor file was exempt.) Negative controls on temp copies, each caught: a
    `_layoutJSON.wrappedValue =` in DashboardView, a `$layoutJSON` binding, a second write in the
    editor, the write moved to another function, the raw key in Settings, an `@AppStorage` in another
    file; the tree passes.
  - **verify.sh IMP-GR-15**: inside `init` / `apply` in `TransactionRecord.swift`, a write with any
    receiver but `self` (`other.amount =`, `other.notes +=`, `[other].first!.merchant =`, `f.amount =`)
    fails — closes the "convenience init that writes another record" gap; `self.notes = other.notes`
    passes. Controls on temp copies as listed; the tree passes. GUARDRAILS GR-15's known limit updated.
  - **I2**: (1) a new value account that looks like a bank/loan account and is switched off shows no
    guessed kind (`“Chase Checking”`, not `(Brokerage)`); switched on it shows the kind it will be
    created with (`NewAccount.showsGuessedKind`). (2) A sheet's negative cells give one line per account:
    "Visa: 3 values can't be negative (the first: -300) — left out" at the first one's line (one negative
    keeps the old wording). (3) **Decision:** the "last day" of the CURRENT month is today (Oct 16 for
    "Oct 2026" on Oct 16), not the month's end — the user filled that column in now, and a future date
    was skipped as "in the future", losing the newest value. A later month stays future and skipped;
    the next import's "Oct 2026" then reads Oct 31 and adds that month-end point next to it (both are
    real values; the latest wins). Tests: `ImportI2NitTests` (3), `ImportAnyFileTests.testBankAndLoanColumnsStartOff`.
  - Found, not fixed (pre-existing): `HouseholdTests.testPartnerAccountAndFilter` crashes on this host
    at 7552f1b too (AttributeGraph precondition in `SettingsView.settingsRows` after typing the partner
    name — SESSION_HANDOFF §5's crash class). Backlog.

- **2026-11-06 · "Already saved" outside the entry form — as built** (no data change; backlog gap of
  the 2026-10-09 warning). **Mark paid**: a due reminder whose transaction would look like a saved one
  (`DuplicateFinder.markPaidMatch`: the rule's type and amount, its merchant else its name, the
  occurrence's day; nothing when the rule already has that day's transaction, since Mark paid then adds
  nothing; transfers never) shows, above the button, "Already saved on Oct 1 in Checking. Mark paid
  adds another one." on the Dashboard (`dashboard.markPaidDuplicate`) and "… Mark paid adds another
  one; Skip if it's the same." in Recurring → Due now (`recurring.markPaidDuplicate`). **Log Expense
  shortcut**: saves as before, and its dialog adds "Already saved on Nov 6 in Cash. Delete one there if
  it's the same." (checked before the insert). One wording for all four places (`DuplicateWarning`).
  **Folding**: `MerchantSuggester.normalize` maps every apostrophe (’ ‘ ʼ ´ ` ′) to `'` and drops
  accents, so "Joe’s" = "Joe's" and "Café" = "Cafe" in the warning, the merchant chips (one chip, the
  latest spelling), last choice, import category suggestions and recurring detection.
  Decisions: **(1)** inform before the tap instead of asking after it — the form's rule (never blocks,
  asks nothing; two real bills on one day exist), and Mark paid has no form to warn in; the Dashboard
  row has no Skip, so it doesn't mention one. **(2)** Matched against every person's transactions
  (Dashboard snapshot gets the unfiltered list), as the form does: one joint bill logged by both is
  the household double count. **(3)** Import keys stay unfolded (`MerchantSuggester.caseKey`): the
  file-account key, the unpaired-group key and the IMP-24 "already in the app" key — folding the last
  would make a re-import treat more rows as already there, a data-safety change that needs its own
  Guardrails review; plans read exactly as before. **(4)** "Joes" ≠ "Joe's" (a missing apostrophe is
  another name). Tests: `DuplicateFinderTests` (+3), `DuplicateWarningTests` (2),
  `QuickFixesF1Tests.testMarkPaidSaysAlreadySavedWhenTypedByHand`.

- **2026-11-06 · A2 follow-up: balances CSV export — as built** (no stored change; ACC-18's "in backups
  only" is no longer true). Import / Export has a **Balances** section with "Export balances (CSV)"
  (`importExport.exportBalances`) above Investments → `finance-balances-yyyy-MM-dd.csv`, header
  `date,account,balance_update,source,note` (pinned, golden test), every non-sample point of the balance
  family incl. `balanceScreenshot`, archived accounts included, oldest first; read-only. After the save:
  "Exported 14 balance updates."; the values export's line now ends "14 balance updates are in Export
  balances." and the Investments footer says the same. Decisions: **(1)** the amount column is
  `balance_update`, not `balance`: `date,account,balance` is detected as Monarch balances (and
  `value` as this app's values file), so re-importing the file would turn checking/card balances into
  investment values or new investment accounts (ACC-GR-17); with this header the detector sees an
  unknown layout (pinned by `BalancesCSVTests.testExportIsNotDetectedAsAValuesFile`). **(2)** The number
  is the stored balance (a card owing $803.10 = `-803.1`), not "what you owe": one sign rule for every
  row, the same as backups; the footer says owing is negative. **(3)** `source` is written verbatim so
  "from a screenshot" survives and a newer build's source isn't renamed. **(4)** Not added to the
  automatic backup folder's spreadsheets (the AB agent owns `AutoBackup*`; backups already carry every
  update) — a follow-up for AB if wanted. (Done 2026-11-08: the folder has it.) No balances import (backlog if asked).

- **2026-11-06 · A2 follow-up: ± on the import's "What you owe today" — as built** (no data change).
  The decimal pad has no minus, so a card or loan with a credit could not be entered in the import
  preview's new-account row. A ± button (`importAccounts.sign.<n>`, same control and VoiceOver hint as
  Update Balances) now sits before the field. Stored value unchanged: −owe exactly (owing −300 = a
  +$300.00 balance). **Decision:** the ± shows for every type `BalanceUpdate.allowsNegative` allows,
  so "Balance today" gets it too (an overdrawn checking account had the same gap; one rule with the
  Update sheet); property / investment never. UI test: `ImportTests.testAccountChoicesOwnerBalanceAndOtherSide`.
- **2026-11-06 · Import I3 "Zero decisions" — as built** (IMPORT.md IMP-2, -5, -12, -13, -14, -16, -17, -20,
  -23, -36, -39; formats in `DATA_FORMAT.md`). No real file of any I3 source has arrived (IMP-40): every
  preset is a **best known layout** and flags every row for review; real files verify later.
  - **Header search (IMP-5):** the header may sit below a title row or a bank preamble in the first 50
    rows — only when row 1 isn't a header and a later row is (≥ 2 cells, a date column, no number or
    date) **and the next row proves it** (a date in that column). Reason: dropping rows on a hunch could
    drop data; the proof keeps headerless files (Wells Fargo) and date-less headers (positions) on row 1.
    The delimiter comes from the first line that has one (a title line has none).
  - **Footers:** only Bank of America's "Beginning/Ending balance as of" rows are known and skipped
    silently; every other non-row line is listed. Reason: the spec skips only *known* footers, and no
    real file has shown us others.
  - **Presets:** Chase card + checking, Wells Fargo (shape), Amex, Citi, BofA checking + card, Capital One,
    Discover; YNAB, Copilot, Rocket Money, Empower. Bank/card files are single-account → "Which account?"
    keyed `<id>[:<last 4>]` (card-number column first, then the file name); "New account…" prefilled
    "Chase card …1234" / "Chase checking". **Decision:** plain `Date, Description, Amount` is a weak Amex
    candidate only when the file name says amex / `activity.csv` — otherwise any bank's generic file would
    show Amex first (a wrong suggestion; Amex's sign is the opposite of most banks).
  - **Signs:** Discover, Copilot, Rocket Money, Empower show the one-line "Purchases are" check prefilled
    with the best known rule and a row of the file as an example; an answer re-reads the file (like Change).
    Amex (positive = charge) is from sources (C) and gets no check.
  - **Bank markers (IMP-20):** "ONLINE TRANSFER" (+ BofA's "ONLINE BANKING TRANSFER") → transfer; on a
    card file money **in** with AUTOPAY / PAYMENT THANK YOU → card payment; on a checking file money **out**
    with them only next to a card word (CARD, CRD, CREDIT, AMEX, …). Reason: "COMCAST AUTOPAY" is a bill;
    marking it would leave it out of spending — a wrong number is worse than none.
  - **YNAB:** "Category Group > Category"; "Inflow: Ready to Assign" is no category (not created); split
    memos kept in notes; flag → `flag-<colour>`; dates decided over the column, an ambiguous column read
    with a prefill (`.` dates day first, else month first) **and asked in the preview**; decimal comma
    decided over Outflow/Inflow. **Decision:** "Starting Balance" rows become the created account's
    starting balance (an IMP-38 balance row dated the day before), never income — income would be
    overstated by every account's opening balance; an existing account's balance is never changed by it.
  - **Excluded rows** (Copilot `excluded`, Rocket Money "Ignored From"): left out, counted ("N you had
    excluded in Copilot"), listable with **Add anyway** (then flagged) — §12.
  - **IMP-23:** an unpaired marked row whose other side is already a saved **transfer** (same account and
    direction, cents, ≤ 4 days; the chosen other account if chosen) is "already in the app"; a saved
    expense/income stays a look-alike (IMP-25); saved rows are never converted.
  - **Bank categories:** never created; for a bank file the user's own history for the description comes
    before the bank's category through the reviewed table (✨) — the user's habit is better evidence than
    the bank's guess. An exact name match with the user's own category still wins (rule 2).
  - **A mapping the user confirmed for this exact header** (`importLayouts`) is used before a preset (P-7:
    the user's answer beats our best known layout).
  - **Excel serial dates (IMP-13):** a 5-digit number 18264–73050 (1950–2099) in any date column is a
    serial day (1900 system); smaller numbers are never dates.
  - **`.xlsx` (IMP-36):** own zip central-directory reader + Compression `COMPRESSION_ZLIB` (raw DEFLATE;
    Linux: stored entries only, the XML part is tested everywhere) + `XMLParser`; the visible sheet with
    data (header + a row), several → "Which sheet?", hidden sheets ignored. Cached values only; dates from
    date-formatted cells; numbers rounded to Excel's 15 significant digits as text (no floating point).
    Limits: 20 MB file, 100 MB declared uncompressed, **ratio > 100:1 only for entries over 1 MB** (small
    XML parts legitimately compress well; a bomb needs size), CRC-32 checked, no encryption / ZIP64 / DTD,
    `..`/absolute names ignored, 200,000 rows, 5,000,000 cells. Every refusal writes nothing and says
    "Open it in Numbers or Excel, choose Export → CSV". `.xls` and password-protected workbooks (OLE) keep
    a refusal with their own words. Positions / values sheets reach their readers as CSV text.
  - Document type `org.openxmlformats.spreadsheetml.sheet` (viewer) declared; the old "This is an Excel
    workbook…" refusal is gone.
- **2026-11-06 · Automatic backup AB2 "Keep it tidy, safely" — as built** (AB-21, -22, -24…27, -37;
  AB-GR-6, -7, -13, -14; `AUTO_BACKUP.md` §5.4, §5.6, §5.7). Prime directive: deleting a wrong folder
  is the worst bug this app can have, so every ambiguity below was decided towards keeping more.
  - **Retention is pure FinanceCore** (`AutoBackupRetention.plan`): newest (highest sequence) +
    status's last good + the newest of each of the 7 most recent local days that HAVE a backup + the
    newest of each of the 4 most recent calendar weeks (user's locale) among the backups not kept by
    the daily rule (≈ 11 in steady state, as §3.9 estimates) + pins; the rest oldest first, never
    below 7, ≤ 5 per run and per local day. **Decision:** "newest of the day" and "most recent days"
    are taken in sequence order (the clock may lie, the sequence doesn't).
  - **Clock suspension — decision:** suspended when ANY own backup is dated > 1 day after the device
    clock, not only the newest by sequence: after the clock is set back, this run's backup is the
    newest by sequence but carries the wrong (early) date, so "the newest's date" alone would never
    trigger. Settings shows "Old backups aren't being removed: the date looks wrong."
  - **Pins:** `beforeRestore` / `beforeErase` forever; **an unknown `reason` is treated as pinned**
    (never delete what this build can't explain). Shrink pins are in B's manifest AND copied into
    `autoBackupStatus.retention.shrinkPins` — **decision:** otherwise A loses its pin when B itself is
    pruned (B is often not a daily/weekly keeper within 60 days). A damaged `retention` part makes the
    whole status unreadable (→ a new lineage, nothing of the old one pruned) rather than resetting the
    day's count.
  - **Shrink guard:** per type by missing ids (accounts, categories, transactions, rules, budgets,
    values, holdings, **and receipt photos by file name** — decision: a lost photo set is a big
    change too); A = the last good backup in THIS chosen folder (another folder → no pin); unreadable
    or undecodable A → pin. Computed for every written backup, before-change ones included.
  - **Ownership by content** (`AutoBackupService.isOwnBackupFolder`): the manifest is read
    **uncoordinated** — an evicted (not downloaded) manifest is not a candidate (N3: never download to
    delete; also avoids nesting a coordinated read inside the `.forDeleting` block); the manifest's own
    date is checked like the files'; `receipts/` may hold only listed photos. Rejected killed runs are
    never candidates. The day's count is stored BEFORE each delete (a crash never lets a day exceed 5).
  - **Prune only in daily / "Back up now" runs** after this run's backup is verified, renamed and
    recorded — **never in a before-restore / before-erase run** (decision: keep the step that blocks a
    Restore short and free of deletes, and never delete the folder being restored from).
  - **Before Restore / Erase:** `AutoBackupModel.protect` begins the data-operation gate (a running
    backup is cancelled), writes the pinned backup under that hold (`run(…, hold:)`; the gate's
    `register(_:under:)` admits only the holder's own run), and only after it verified runs the replace
    with the same hold (`BackupService.restore/eraseAllData(…, hold:)` — the only Restore change: they
    reuse a held gate). **Decision:** one run at a time per process (a run lock), so the before-restore
    run waits for a cancelled daily run to finish instead of racing its status write. A before-change
    backup is never "up to date" and records the day's result like any good run (the next daily is the
    next day, AB-27). "Protected" = on, not a newer build's settings, a folder chosen; otherwise the
    confirmation offers "Back up everything… first" (manual save sheet, then the question again).
    Failure → alert "Restore anyway?" / "Erase anyway?", message "Couldn't back up your current data
    first: <reason>. …", Cancel (the preferred button) and Restore/Erase Anyway; the confirmation text
    says a backup is saved first.
  - **Show backups (N):** N = every folder the list shows (automatic, before restore/erase, kept until,
    saved by you — manual or renamed or added-to —, from another iPhone or an earlier setup, from a
    newer version, incomplete); folders that aren't backups (no `backup.json`, no claim, no manifest,
    no backup-like name) and links are not listed. Reads only (`AutoBackupListing`; verify.sh bans
    every write in it). Tap → the existing Restore preview (an incomplete one → its refusal message).
    The restore result alert is shown after the preview sheet has gone (it was lost when set while
    the sheet dismissed).
  - **Not done:** the Settings "Kept until" line per pinned backup lives in the list only (done
    2026-11-08: one line under Show backups); on this host
    the UI flows that write a real backup need ≥ 10 % of the Mac's disk free (the AB1 space floor; the
    host had 40 GB of 460 GB) — run with more space or they report noSpace.

- **2026-11-03 · Accounts & net worth A4 "From a screenshot" — as built** (ACC-29…35, ACC-GR-12;
  `ACCOUNTS_NET_WORTH.md` §5.6). User: "Let them upload screenshots wherever applicable. Like bank
  account, trading account."
  - **Where:** a "Read from a screenshot" row on top of Update Balances / Update Values (every entry
    point: Dashboard cards, Accounts sections, account detail) and in a NEW account's balance section
    (Add Account; not onboarding — one entry point per screen the user updates from). Photos picker,
    images only; on-device Vision (`OCRService`, text below 0.5 confidence left out) →
    FinanceCore `BalanceScreenReader` (pure, Linux-tested).
  - **Fill rules (wrong suggestions are worse than none):** one account — fill only a unique last-4 /
    exact-name match, else (not on a list of several accounts) the best label tier present when it
    holds one amount; otherwise chips ("On the screenshot — tap the right one"), nothing filled.
    Several accounts — fill only unique last-4 / exact-name matches whose label fits the account's
    type; everything else under "Also on the screenshot" with "Choose account" (never pre-chosen).
    A list's all-accounts total never fills one account. Excluded labels (available credit, credit
    limit, minimum payment, payment due, buying power, cash available to trade, today's change,
    escrow, rewards, pending, …), `+` changes, percentages and other currencies are never candidates.
  - **Decision:** a label-only row under an amount-only row pairs with it (bank lists show
    "$4,512.20 / Available balance"); when both neighbours are amount rows the screen's own pattern
    decides (another label row two rows down = labels under amounts). An account-list row with a
    last-4 and an amount but no label is a candidate for last-4 matching only. Robinhood's "Investing"
    number and a loan's payoff amount are chips only.
  - **Guesses:** banner "Filled N balances (values) from the screenshot. Check before saving." (+ "Date
    from the screenshot: Oct 22." when the screen shows an as-of date), a sparkle per filled field; a
    field the user typed in is never replaced by a later read (its candidate is listed/chipped
    instead); a chip or "Choose account" is the user's choice and fills; nothing is saved before Save.
    Filled text keeps cents ("4512.20") so it is easy to check against the screen.
  - **Source (ACC-33):** a row saved with its filled text unchanged → `balanceScreenshot` /
    `valueScreenshot`, history "From a screenshot"; edited first → a typed point (`balance` /
    `manual`). A new loan / property / investment created from a read gets the screenshot source on
    its first point; a new cash-flow account's opening balance has no source (not a point).
  - **Lead PM decision 2026-11-03: generation 8.** The two sources are new stored raw values, so they
    go into `Valuation.knownSources` / `schema.txt`'s `Enum ValuationSource` line AND the store
    generation goes 7 → 8. Reason: ACC-GR-9 is a rule, not a judgment — any change to a stored enum's
    raw values bumps the generation; it is cheap and ends the question (same call as A2). Older
    builds would read both with the right family today (prefix rule; pinned by
    `WireFormatGoldenTests.testScreenshotSourcesAreStableAndReadAsTheirFamilyByGeneration7`), but the
    rule must not depend on that analysis. Backup stays v5 (no new key). Fixture v0.8 is written
    after the A4 commit by a separate agent.
  - **Privacy (ACC-GR-12, ACC-35):** the image and its text live only inside the read; no file, no
    pasteboard, no export/share, no OCR text kept, account titles masked to their last 4 digits and
    only in the sheet's state. `PRIVACY.md` "Balance screenshots".
  - **Never:** positions/holdings from screenshots (Q-9).
  - Learning: Vision reads "(...5678)" as "(.5678)" — a single dot after "(" or a space counts as a
    last-4 marker.

- **2026-11-03 · Automatic backup AB1 "A verified backup every day" — as built**
  (`docs/requirements/AUTO_BACKUP.md` AB-1…20, -23, -28, -32…36, AB-GR-1…5, 8…12, 15…21; no stored
  schema change, store generation 7, backup schemaVersion 5). The user: "the data is local and I
  don't want us to lose it under any circumstance." D-1…D-17 as approved (§4, §15). Built choices:
  - The run is one synchronous function on a utility thread (`AutoBackupService.run`), started only
    from the Scene's scene-phase handler (`.active` after the recurring processor; `.background`
    inside a background task when the estimate fits min(backgroundTimeRemaining, 30 s)), the first
    backup after a pick, and Back up now. No BGTaskScheduler.
  - "Decoded document = snapshot" is proved as: `backup.json` decodes, and re-encoding it gives the
    snapshot's exact bytes (dates in backup.json are millisecond-precision, so the in-memory snapshot
    can't be compared with `==`).
  - Verify hashes non-receipt files directly and receipts through the streaming Restore read, which
    checks every listed size and every receipt's recorded hash — each receipt is read back once.
  - The folder identity (B12) is a new random id per pick; a bookmark that resolves to another path
    than the one picked (moved — e.g. into Recently Deleted) is "can't reach", never followed.
  - The newer-backup notice compares other installs' backups with the newest change in this data.
  - A first-time unreadable receipt makes the run "didn't finish" (counted); on the second run in a
    row the file is read through first, then listed `unreadable`, never half-copied.
  - A damaged (undecodable) `autoBackupStatus` is ignored and replaced; a NEWER one is never rewritten
    and nothing runs.
  - Restore also refuses an automatic folder whose receipt doesn't match its recorded hash, and a
    picked folder that changed between the preview and the confirmation (nothing changed).
  - AB1 writes no retention: `PRIVACY.md` says the app keeps every backup it writes until AB2.

- **2026-11-03 · User: skip iCloud sync for now; never lose data → automatic backups first.**
  Requirements `docs/requirements/AUTO_BACKUP.md` (feature PM, Guardrails pre-build review with 12
  blocking findings, one revision; approved by the lead PM). AB1 (next after A3 + fixture v0.7,
  before A4/I3): a verified daily backup to a folder the user picks once (recommended off the
  phone, e.g. an iCloud Drive folder — iOS moves the file, the app stays network-free), full
  restorable backup + CSVs, write → verify → rename, a consistent snapshot, streaming restore at
  real size, lineage across devices/restores, a space floor, honest upload status ("Saved on
  this iPhone, waiting to upload"), cleanup only of its own unfinished runs. AB2: retention 7 daily
  + 4 weekly with strict ownership, shrink pins, a backup before every Restore/Erase. Why: the data
  lives only on the phone; the user said "I don't want us to lose it under any circumstance."
- **2026-11-02 · Accounts & net worth A3 "Name it like the bank; debts and the house" — as built**
  (`docs/requirements/ACCOUNTS_NET_WORTH.md` ACC-19…28, ACC-38, ACC-GR-9…11/-13; **store generation
  6 → 7**, **backup schemaVersion 4 → 5**; rebuilt after the 2026-11-02 /tmp loss with both review
  rounds' findings built in). The user: "If I say checking, I need to be able to select Chase. If
  it's investment, then it's Wells Fargo, Robinhood etc. It can be optional." / "If I want to add
  stocks in Wells Fargo … I would expect to say brokerage name." / "How can I track debt like mortgage?"
  - **First step, no silent fallbacks (ACC-GR-10):** an account keeps its stored type verbatim —
    a type a newer build writes reads as Other and survives every edit, backup and restore; the type
    is written only when the Type picker changes it. Restore says "1 account of a type this version
    doesn't know is shown as Other."
  - **The form, in the order the user thinks "a Chase checking account":** Type → **Bank /
    brokerage** (optional free text; suggestions while typing — the household's own first, then a
    built-in list: "Ch" → Chase, Charles Schwab; footer "Optional — the bank, card issuer or brokerage
    that holds it.") → Kind → Name. While the name is empty a grey **suggested name** ("Chase
    Checking", "Wells Fargo Brokerage", "Fidelity 401(k)", "Rocket Mortgage") shows with "Suggested
    name — Save uses it"; none while the bank name is half-typed ("Ch"). A name another account
    already has (folded, as imports match) is never suggested and a typed one is blocked: "You
    already have Chase Checking — add something, e.g. …1234." (Save disabled). An existing account
    keeps institution "" (nothing filled silently); its editor offers one "Chase?" chip when its name
    starts with a known or used bank. Cash and Property have no Bank row (Cash keeps a stored one,
    hidden). The investment kind "Brokerage" reads **"Taxable brokerage"** (raw value unchanged).
    At accessibility sizes the Type row is a full-width menu whose label wraps (it truncated to "C…ing").
  - **Loans and property** are new types: Loan (Mortgage, Auto loan, Student loan, HELOC, Personal
    loan, Other) asks **"What you owe"** (stored −owe exactly; a typed negative is a credit — not
    forced ≤ 0) with "As of", created with its first balance update in one save; Property (Home,
    Vehicle, Other) asks **"Estimated value"** (≥ 0), its name comes from the kind ("Home"), never
    from an institution. Both are balance-family accounts (updated with Update, like checking; no
    import writes them). An existing account changed to Loan shows Kind "Not set" until chosen.
  - **Opening balance of a card or a loan is "What you owed at the start", a positive number**
    (stored as owed; no more "enter as a negative number"); an existing account's stored number is
    shown that way and written back only if the field is changed.
  - **Net worth** shows "Assets $A · Debts −$D" (any negative balance is a debt) on the Accounts page
    and the Dashboard; the Accounts page has sections **Cash & credit, Investments, Property, Loans**,
    each with its Total and Update. The Dashboard's Update Balances lists Cash & credit, then
    Property, then Loans. Rows read "Chase · Checking · Sam".
  - **A loan's words (review):** its unexplained change is "Not in your transactions" (not "Interest
    and other +$X", which read as more debt); its trend line, history rows and VoiceOver say
    **"Paid down $710.00 since Oct 1"** / "Owe $X more since …", never "Up" for less debt. Footer:
    "Interest, escrow and fees the app doesn't see. Payments you log as transfers to this loan are
    under Logged." Property: "Change in value", "Your estimates; the app doesn't look up prices."
  - **Payments (D-2):** the monthly mortgage payment stays an expense (Housing > Mortgage); extra
    principal is a transfer. Imports never pair a row on a loan or property by default (ACC-38):
    such groups start as Leave out with "Log your monthly payment as an expense; extra principal as
    a transfer."; loans are guessed for new import accounts from whole words only ("Loandepot" isn't
    one); property is never guessed. **Decision:** a two-sided transfer written in this app's own CSV
    format is imported as written (it is the user's own record, e.g. an extra principal payment).
  - **Positions import (ACC-27):** "Which brokerage?" lists the preset of the account's own brokerage
    first (from the Update Values sheet's accounts); it is never applied without a tap.
  - **Undo keeps an imported account whose bank name you set** (Guardrails review): the undo record
    holds the institution too (older records read as "").
  - **Sample data** adds Rocket Mortgage (statements −$710 a month) and Home (two estimates).
  - **Generation 7 / backup v5:** A2 and older builds refuse an A3 store and an A3 backup ("update
    the app"); a v5 backup always carries `institution` (a file without it is refused as damaged);
    writing an older backup version holding loans, property or bank names is refused. Fixture v0.7
    follows the commit (separate agent).
  - Test hardening (sign-off): `ValuesImportTests`' switched-off/nothing-hint test, which crashed the
    app through XCTest's logging quarantine, is three tests, each a fresh app, every query scoped to
    the top list.

- **2026-10-24 · A2 polish (sign-off NITs, no data change)**: a card's difference reads in what-you-owe
  terms — "You owe $1,245.58 less than the app shows" / "… more …" in the Update sheet, and in the
  card's Balance updates list ("In the app you owed $X · You owe $Y less than the app showed",
  "Owe $710.00 less since Oct 1"): "+$1,245.58" read as owing more. F1's row caption "Updated
  <date>" is now **"Last transaction <date>"** ("Update" is the balance action since A2; an account
  with a balance update keeps "as of <date>"). The Update sheet's Cash row says "Count what's in your
  wallet at the end of the day." (same-day spending is inside the update). Guardrails NIT test:
  the values plan never counts a same-day balance update equal to the file's value as "already there".

- **2026-10-24 · Accounts & net worth A2 "Correct any balance" — as built** (`docs/requirements/
  ACCOUNTS_NET_WORTH.md` ACC-9…18, ACC-37, ACC-GR-2…9/-13/-14/-16/-17/-19; **store generation 5 → 6**,
  no property change; backup stays v4). The user: "Cash and credit should also have update values …
  an edit button on both of these widgets". Fixing a checking or card balance used to mean editing
  the opening balance (rewrites the past) or a fake transaction (pollutes spending).
  - **A balance update is "on day D the bank says B"**, stored like an investment value (a
    `ValuationRecord` with source `balance`), never a transaction (D-1, D-4). Balance = the latest
    update on or before a day + transactions after it; without one, opening balance + transactions,
    exactly as before. The difference is information only: "Not in your transactions: −$42.10".
  - **Families**: an investment uses its values, every other type its balance updates; the other
    family's points are kept and never used, compared, replaced or counted (one point per account per
    day per family — Guardrails B1). A type change deletes nothing; changing back uses them again.
    The editor footer counts the unused ones ("2 balance updates are kept but not used while the type
    is Investment.").
  - **Where**: an **Update** button (icon + word) on the Dashboard Accounts card header (every
    non-investment account in view) and Investments card header (Update Values; the in-card row
    moved there with its id — one Update per card), on the Accounts page's Cash & credit and
    Investments section headers (one per section; the Investments row moved to the header), and
    **Update Balance** in each non-investment account's detail.
  - **Update Balances sheet** = the Update Values sheet with a second title: one date, an empty field
    per account, above it "In the app: $4,512.20" / "You owe $803.10 in the app" (the app's balance
    for the END of the chosen day; "… on Oct 20" for another day), once typed "Not in your
    transactions: ±$X" or "Replaces $X you entered for Oct 22". Field titles "Balance" / "What you
    owe" (cards). A ± button (the decimal pad has no minus): overdraft, or a card credit. One Save
    writes every filled row, all or nothing. No "Import Positions File…" row (investments only).
  - **"What you owe" = −owe exactly** (N7): owing 803.10 → −803.10, owing −25 → a +$25.00 credit. The
    same fix in the import's "What you owe today" (was −abs). The import preview field keeps its
    decimal pad (no ±): a credit there is rare; the user corrects it with Update Balance after.
  - **Account detail**: header "Updated Oct 22 · incl. −$12.50 logged since", a **Balance updates**
    list (newest first; the first update compared with the balance the app had that day — "In the
    app: $600.00 · Not in your transactions −$42.00"; later ones "Up/Down $X since … · Logged …
    · Not in your transactions …"), edit by tap (Edit Balance Update, any sign), delete by swipe with
    one confirmation ("The account then uses the update before it, or its transactions"). The
    balance chart marks months with an update filled. Rows of an updated account say "as of Oct 22"
    (spoken "balance as of …"), as investments do.
  - **Imports respect updates** (ACC-17, N9). **Decision (contradiction resolved, safest):** the
    spec's ACC-17 acceptance says "update only before the rows → [Keep today's balance] offered as
    today", while N9 / the brief say Keep today's balance never applies to an *anchored* account
    (= any balance update). Offering it there would move the opening balance without keeping today's
    balance (the update, not the opening balance, sets it) — a silent change of the past that does
    not do what it says. So it is **never offered or applied for an account with any balance
    update**; the preview says "Chase Checking follows your update on Oct 22; 140 rows before it
    don't change today's balance." (or "… 3 rows after it are added to it"). Values and positions
    imports never compare with or replace a balance update. The I2 balance check starts from the
    latest update.
  - **Exports**: the values and holdings CSVs carry investment values only; after a values export:
    "Exported 120 values. 14 balance updates are in backups only." (B2). Backups carry everything (v4,
    no new key: a v4 backup from A2 restored by an older build keeps every update and ignores it).
  - **Generation 6** (lead PM, B3): an older build (gen 5) refuses an A2 store with the calm GR-13
    message instead of showing old-formula balances that look right. `schema.txt` now lists every
    stored enum's raw values and the valuation sources (N6): a new raw value fails the tripwire.
    Fixture v0.6 follows the commit (separate agent).
  - Copy now names balance updates (deliberately left out in A1): "Your net worth chart starts in
    October 2026. Each month and each balance update adds to it." (an update moves the month-end
    points, so it does add to the chart), Reports' footer "Archived accounts count until their last
    transaction, value or balance update." + "Balances you entered are used; between them, logged
    transactions change the balance." Accounts footer: "Add any account with +. Keep balances current
    with Update, from your statement or your bank's app. Values stay on this iPhone."
  - **Chart scale (NIT)**: Reports → Net worth drew its area from $0 while the Accounts chart sat near
    the data, so the same months looked flat in one and steep in the other. One rule now for every
    balance chart (`BalanceTrend.chartDomain`): from the lowest to the highest point with 10 % room,
    rounded to a 1/2/2.5/5 step, crossing $0 only when the data does; the Reports area fills from the
    bottom of that range.
  - Test hardening (lead PM): long UI tests query the top list (`app.collectionViews.firstMatch` —
    the presented sheet's form while one is up) and scroll with short drags, never whole-app
    swipes (two quarantine crashes, SESSION_HANDOFF §5).

- **2026-10-24 · Accounts & net worth A1 "See the trend" — as built** (`docs/requirements/
  ACCOUNTS_NET_WORTH.md` ACC-1…8, 8a, ACC-GR-1/-2/-18; read-only: no stored-schema change,
  generation stays 5, nothing written to the store). The user asked for "nice charts … mainly over
  time how the net worth has changed"; the chart existed only two screens away in Reports.
  - **Accounts page**: under the Net worth headline a line chart of the last 12 month ends + now
    (from the chart start if shorter), points marked, "$…K" y-axis, and always in words "Up $X
    since Oct 2025" / "Down …" / "No change since …". A tap opens Reports → Net worth for the last
    12 months (the chart's range; periods live there, no picker here). Fewer than two points: no
    chart, the line "Your net worth chart starts in October 2026. Each month adds a point to it."
  - **Dashboard Accounts card**: the Net worth row gets the same change text and a small sparkline
    (decorative for VoiceOver; the row reads "Net worth, $X, Up $Y since …"), for the accounts in
    view (person filter). No new card id, the layout untouched.
  - **Account detail**: "Balance over time" for every account (12 month ends + now); an investment
    account's points from a value entered that month are filled, worked-out ones hollow (footer
    says so); the same change text.
  - **One derivation**: every chart (Reports, Accounts, Dashboard, detail) is `Reports.netWorthOverTime`
    / `accountBalancesOverTime`, and the last point is **now** = the headline exactly (`Balances`
    with no "as of", the number every row shows). The current month has no month-end point.
  - **Past totals change once (N4), the decision logged here:** an account now counts only from its
    start (earliest transaction either side, recorded value or creation — an account added today
    with a $10,000 opening balance no longer lifts every past month), and an archived account
    counts until the month of its last activity (it used to vanish from every month). An archived
    account with money left shows as a step down after its last month. Current balances and the
    headline are unchanged (archived accounts still don't count now). Reports → Net worth shows
    once: "Past months now count each account only from its start, and archived accounts until
    their last activity." (device-only flag `netWorthPastTotalsNoticeSeen`, pinned, not in backups,
    written only when shown), and its footer always says "Archived accounts count until their
    last transaction or value."
  - Copy decisions (lead PM to confirm): the approved copy names "balance updates", which arrive in
    A2; until then the texts say what exists: "…until their last transaction or value." and
    "Each month adds a point to it." (a balance update adds no chart point — points are month ends
    — so "each balance update adds to it" would not be true even after A2). A2 adds "or balance
    update" to the footer.
  - The Dashboard uses the same 12-month series and text as the Accounts page ("since Oct 2025",
    not §5.5's illustrative "since Sep 30"): one series, one sentence, and ACC-7's acceptance is
    "text matches the series".
  - Reports → Net worth: "This month" shows the headline and one "Now" row without a chart (one
    point is no trend); every period ends with the "Now" row.
  - Account detail order: an investment's holdings stay first, then "Balance over time", then the
    value history ("above the history list", §7.5); other accounts: chart, then transactions.
  - VoiceOver: each trend chart is ONE element that speaks its summary ("Net worth, up $X over 5
    months, from … to … now."); the marks are not separate elements (per-mark elements also flooded
    XCTest's accessibility snapshots and crashed the UI runner). The sparkline is hidden; the row
    speaks the change. Axis labels stop growing at xLarge (at AX sizes the months ran together);
    the change text and summary grow.
  - Existing UI tests adapted to the taller Accounts page / detail (scroll to the investment rows,
    holdings and value history; the AX XL pixel check samples a settled, tab-bar-clear row).

Entries of shipped features are kept to the decision and its reason (the reason is what stops a
later change from undoing it). Full detail: the requirements doc, `ARCHITECTURE.md` as-built,
`GUARDRAILS.md`, and `git show <commit>` (hashes in brackets). Every iteration below was signed
off (and Guardrails-reviewed where it touched data) before its commit.

- **2026-10-23 · Iteration F1 "Quick fixes from real use"** [790d1f1] (the user's first feedback
  from the phone; lead PM decisions in the brief; no stored-schema change, no saved data changes).
  Each item with its reason:
  - **Bug: "day care (no category, recurring) isn't on the Dashboard as spending".** Two real causes,
    both fixed. (a) The Dashboard's **Top spending** listed category parents only, so any expense
    without a category (or in a deleted or archived category) never appeared there, although it was
    in the month's Spending total; it now comes from FinanceCore `Reports.spendingByCategory`
    (children rolled up to parents, dangling ids and no category → **"Uncategorized"**, archived
    categories counted under their name), so Σ rows = the month's spending. "Uncategorized" keeps
    the app's existing US spelling (Reports, Spending vs last month) — one word for one thing.
    (b) A new recurring rule defaults to **Remind me** (never move money without the user opting
    in), so nothing is recorded until Mark paid — and the Dashboard never said so; a due reminder
    from an earlier day was not on the Dashboard at all. The Upcoming card now starts with each due
    reminder ("Due Oct 1 · not counted until you mark it paid") and a **Mark paid** button
    (`RecurringProcessor.markPaid`, the same write as Recurring → Due now); upcoming reminder rows
    say "· Reminder". The default stays Remind me (reason above). Spending vs last month already
    counted uncategorized spend (`MonthComparison` keeps `categoryId == nil`; now tested).
  - **Default category "Other" > "Childcare"** (daycare, nanny) for new installs (seeder). Existing
    stores are not changed on launch (GR-1 launch path; `hasSeededDefaults` guards it) — the user adds
    it in Categories. Brown (#A2845E), so it doesn't look like Uncategorized's grey. **Existing users:
    add Childcare under Categories → +** (as a child of a parent of their choice).
  - **One compact quick-add row** instead of the tall Scan Receipt card: **Add Transaction** (wide,
    prominent) and a camera button (**Scan Receipt**, `dashboard.scanReceipt`) next to it. The card id
    stays `scanReceipt` (GR-9 pinned); its editor name is "Add & Scan Receipt". This puts Add
    Transaction on the Dashboard as well as the Add tab (lead PM decision: the most used action
    belongs where the user lands; revises 3c's "one way to add"); on the empty Dashboard the welcome
    text no longer has its own Add Transaction button while this row shows (one per screen).
  - **Accounts by balance**: Dashboard Accounts and Investments cards and the Accounts list (More →
    Accounts, each section and Archived) sort most money first, debts/negative last; equal balances
    keep the list order (FinanceCore `Balances.orderedByBalance`). The cards show the top 3 and
    **"See all (N)"** (the Accounts list); headers count the accounts: "Accounts (4)",
    "Accounts · Sam (1)", "Investments (2)". Display order only: `sortOrder` is not touched.
  - **"Updated <date>"** under every non-investment account row (Dashboard and Accounts list): the
    date of its latest transaction (either side of a transfer) up to today; a future-dated row is
    not an update; nothing when it has none (FinanceCore `Balances.latestTransactionDates`).
    Investments keep "as of <value date>".
  - **Totals**: the Accounts list's Cash & credit section starts with a **Total** row like
    Investments (whose total moved from the header into a Total row too); the Dashboard Accounts card
    shows the cash & credit Total under Net worth. Only when there are investments as well:
    without them Net worth already is that number (one number, not two — calm).
  - **Opening balance starts empty** (placeholder "0", saved as 0 if left empty) in Add Account and
    onboarding: nothing to delete before typing. Editing an account still shows its stored balance.
  - **Onboarding's first account mirrors Add Account**: one shared form (`AccountFormSections`):
    the same types (Investment included, with its kind, current value and date — this replaces
    portfolio R17 "no Investment as the first account") and **Belongs to Me / Partner / Joint**.
    It saves through Add Account's path (`AccountEditing.create`); an investment is not made the
    entry form's default account. Guardrails NIT: an own account besides the seeded Cash also counts
    as "has user data" (`OnboardingGate.hasUserData`), so a kill between that save and onboarding's
    completion doesn't offer the first-account step again.
  - At accessibility text sizes name + amount rows (account rows, Net worth, Total) stack
    (`NameAmountLayout`: amount on its own line, leading) and the month card shows one metric per
    line; side by side they broke words letter by letter.
  - **Dollar signs**: Reports chart axes read "$1.2K" (were bare "1.2K"); the Update Values field has
    the currency symbol in front like every other amount field. **CSV exports stay plain numbers**
    (`1234.56`: no "$", no grouping) so spreadsheets read them as numbers and export → import stays
    exact (pinned by `QuickFixesF1Tests.testExportsWritePlainNumbersWithoutCurrencyOrGrouping`).
  - **App icon**: drawn in code (`scripts/make-app-icon.swift`, Core Graphics, no third-party art):
    a green square (accent green #1EA67A family) with three white rising bars and a "$" coin; Light,
    Dark and Tinted 1024×1024 variants in `AppIcon.appiconset`.

- **2026-10-23 · User feedback from real use → F1 quick fixes + F2 accounts & net worth** [3276275].
  F1 (no schema change): the items above. CSV exports stay plain numbers (no `$` or grouping):
  spreadsheets must read them as numbers and export → import must stay exact. F2 requirements
  `docs/requirements/ACCOUNTS_NET_WORTH.md` (feature PM, Guardrails pre-build review, one revision):
  A1 trend charts → A2 dated balance updates (generation 6) → A3 bank/brokerage names, loans and
  property (generation 7) → A4 balances from a screenshot (on-device OCR, guesses until Save). Lead
  PM: bump the generation in A2 (older builds must not reinterpret balance points). Open with the
  user: iCloud sync (tenet change; lead PM recommends an automatic iCloud Drive backup instead).

- **2026-10-23 · User: bundle id `com.codizard.financetracker`** [e36c1f3] (was
  `com.amazon.financetracker`), set by the user before putting real data on the phone. Never change
  it again: the phone keeps the app's data under the bundle id, so a new id is a new, empty app.

- **2026-10-20 · Import I2 "Any file"** [a90b97f] (IMPORT.md §5.2; sign-off and Guardrails approved
  2026-10-24). **Any bank or card file and any spreadsheet**: the format list has "None of these —
  tell the app which column is which"; the mapping screen shows the first rows and one menu per field
  (Date, Amount or Money out + Money in, Description; Category, Account, Notes, Tags, Balance,
  Status), each column the app filled from the header marked "Guessed from the column name — check
  it", a live "how the first rows read", and ONE sign control ("Purchases are: Negative (−4.50) /
  Positive (4.50)") with the file's own first negative and positive rows. **Which account?** for a
  file without an Account column (your accounts, owner shown in a household, or New account…); next
  time preselected ("Last time this file went into this account."). **Remembered layouts**: the same
  header next time skips the mapping ("Format: Your layout from Oct 20 · Change", sign and date order
  still shown). **Paste** cells from Numbers / Excel / Google Sheets (system Paste control).
  **Day-first dates** decided over the whole column; an ambiguous column asks once ("Is 03/04/2025
  March 4, 2025 or 3 April 2025?"). **`;` and tab** files, **decimal comma** by evidence. **Pending
  rows** left out ("1 pending — it'll be added when you import after it posts."). **Balance check**
  for an existing account when the file has a balance column (information only); a new account gets
  its starting balance from that column. **Wide portfolio sheets** (the user's own case): a date
  column and one column per account (or one row per account and a column per date) goes straight to
  the mapping screen with its shape prefilled, totals ("Total", "Net worth", …) listed and off, then
  the existing values preview with its rules unchanged; next month's file goes straight to the values
  preview. No stored-schema change.
  Developer decisions (safest option where the spec left room):
  - **Paste entry**: IMP-35 puts Paste only in the format list and the mapping screen, which are
    reached only after a file was picked — so pasting needed a file first. Added one system Paste
    control under "Import a file…" in Import / Export (the spec's "not a separate menu item" is kept
    in spirit: same flow, a pasted block is a file named "Pasted rows").
  - **A wide values sheet skips the format list** (none of its formats fit) and opens the mapping
    screen directly, its shape marked as a guess. Other unknown files still show the format list first.
  - **The sign is never prefilled** (Continue waits for it), and the **date order only from the
    column's own evidence** — neither is ever a guess, so neither flags rows. Header guesses flag every
    row (IMP-29) until the user picks each column or taps "The guessed columns are right".
  - **A mapped layout's categories are treated like a bank's**: matched or suggested, never created
    unless the user chooses Create for that category (a mapped file may be a bank's or the user's own
    spreadsheet; creating by default could add a bank's categories).
  - **Until "Which account?" is answered, the rows go nowhere** (target Skip); nothing is preselected
    except the remembered answer (if that account still exists and isn't archived) or the one account
    whose name contains the file name's last 4. Last 4 = one run of exactly four digits in the file
    name that isn't a year (1900–2099); none or two → no last 4. A "New account…" type comes only
    from clear words ("visa", "card", …); "credit union" is not a card.
  - **Remembered only after the import's save** (`importLayouts`, `importAccountMap`; the preview,
    the mapping and the question write nothing). A stored value this build can't read is ignored; a
    damaged one is replaced at the next import that remembers something; one from a newer build is
    never rewritten, nor pruned by Undo. A remembered layout is re-checked against the new file: dates
    or a decimal comma the file proves win; an order the file needs but the layout doesn't know opens
    the mapping screen again.
  - **Month-only labels** ("Jan 2026") are read only with the user's answer: last or first day of the
    month (review fix). Excel's "31-Jan-26", "Jan 31, 2026" and numeric dates are read.
  - **Decimal comma** only for mapped layouts and values sheets and only with evidence (`5,00`,
    `1.234,56`) and none against; the known formats (this app, Monarch, Mint) read as before.
  - **Balance check** compares the app's balance at the end of the file's newest balance day (after
    the import, with Keep today's balance as chosen) with the file's balance that day — not "today",
    which would include rows typed after the file. It never changes anything.
  - **Wide sheets go through the values import unchanged** (GR-14): values ≥ 0, the 5 MB / 20,000
    limits, columns for non-investment accounts are skipped "is not an investment account", unknown
    names become new investment accounts you can switch off (bank / card / loan / property-looking
    ones start off). A sheet column for checking/savings is therefore not imported — a later
    decision (backlog).
  - A remembered single-account layout works in a several-files import (each source key asks once);
    an unknown layout in a several-files import is still refused, naming the file.

- **2026-10-19 · Import I1b "Make it easy"** [601761f] (IMPORT.md §5.2; sign-off and Guardrails
  approved 2026-10-20). **Open in / share / AirDrop / Mail** for CSV, TSV and plain text: the file
  opens straight into the import preview over whatever screen is showing. **Several files at once**:
  one preview, one Import, one Undo; overlapping downloads add nothing twice; payments pair across a
  checking and a card file. **Categories**: the old app's names go to yours when they match (or a
  fixed table is sure, marked "Suggested — check it" and sent to review), the rest are created; a
  Categories list in the preview changes any of them. **Onboarding**: Welcome → Currency → "How do
  you want to start?" — **Bring my data** · Start empty (first account) · sample data. **Monarch
  balances** give each new checking/savings/card account its starting balance. **How to get the
  file**: one line per format. The old `TransactionCSV.import` is removed. **50,000-row import**:
  the main-actor part went from ~13.4 s to ~7.6 s on the simulator (planning and the recurring count
  run off the main actor).
  Developer decisions (safest option where the spec left room):
  - A file waits behind ANY presented screen (sheet, alert, picker, menu), not only forms with unsaved
    input: the app can't tell reliably what is unsaved, and waiting never loses anything. The banner
    "A file is ready to import — finish or cancel this first." sits at the bottom (at the top it hid
    the sheet's Cancel and Save) and takes no touches; lead PM (review): **hidden while the keyboard
    is up** (it covered the field being typed), shown when it goes away; announced once on arrival.
  - Launch cleanup of leftover Inbox copies runs 1 s after launch, before any import flow may start,
    and keeps every file handed over in this run plus copies created OR modified in the last 2
    minutes (a file iOS put there for this launch is never deleted before it is read). The worst case
    of the timing is a file deleted at the next launch, never the user's original.
  - Several files: positions and values files are imported one at a time; a file whose layout isn't
    recognised is refused in a several-files import, naming it (no format guessed for one file of
    many); at most one balances file.
  - A balances file only sets starting balances of accounts the import CREATES (IMP-38). Its rows for
    investment accounts are not imported in the same step (that would be two plans in one save): the
    preview says to import the balances file on its own (the values import); rows for accounts you
    already have change nothing (the balance check came in I2).
  - Category matching: a unique folded match also counts when that category is archived (it is the
    user's own; shown "(archived)"). A name or PARENT name shared by more than one category ("Food"
    twice, "Food"/"Foods") is left uncategorised with "More than one category is named Food" —
    creating would add another "Food" on every import (IMPORT.md IMP-18 said "falls through to
    Create"; the lead PM decided this for parents, the developer applied it to a single ambiguous name
    for the same reason). An explicitly chosen target is not a guess (not flagged). A created child
    takes its parent's symbol and colour.
  - Onboarding Bring my data: Cancel in the preview goes back to the choice; after the import a short
    "Your data is in" step with the result line; Undo stays in Import / Export.
  - `TransactionCSV.import` removed; its tests drive ImportParser → ImportPlan. Intended differences:
    descriptions are whitespace-collapsed, row messages are IMPORT.md §6.3's, and a single category
    name must match uniquely (no "parent preferred").
  - Review fixes: notes are imported exactly (spaces, line breaks; whitespace only = none); a plan
    applies only to the session it was made for; across files two file accounts mapped into one app
    account keep both of an identical purchase; the Balance today field is not offered when a balances
    file sets it.
  - The "how to get this file" lines come from IMPORT.md §3's sources and are NOT yet verified
    against real files (IMP-40); Monarch and Mint stay best known layouts (rows flagged for review).

- **2026-10-18 · User: launch = path A — the household uses the app daily on the user's own
  iPhone; no App Store yet** [95dd80e]. The App Store (icon, app name, developer account, listing,
  TestFlight) is decided later with real-use feedback. Before real data: the device-only smoke steps
  (`HANDOFF.md` steps 9, 11, 17) on test data, then Erase all data and onboard for real; back up
  before every new build. Import real history after I1a is committed.

- **2026-10-16 · Import I1a "Do no harm"** [bc159b9] (IMPORT.md §5.2; sign-off and Guardrails
  approved 2026-10-19 after three rounds). More → Import / Export starts with **Import a file…** (the
  format picker and the three separate import rows are gone); the file says what it is (this app,
  Monarch, Mint; positions; values), otherwise "Which app or bank is this file from?". The preview
  says what is added, what is not and why, Keep today's balance per account, and "Nothing else in the
  app changes." Import is one save; the result line has **Undo**. Monarch and Mint rows are flagged
  for review (best known layouts); this app's own export is not.
  Developer decisions (safest option where the spec left room):
  - Amounts with a comma not in a thousands position (`5,00`) are refused as unreadable, never read
    as 500 (decimal commas came in I2). A wrong number is worse than none.
  - A failed import save puts the previous undo record back (nothing changed, so it is still
    right): reconciles IMP-GR-3 ("undo record unchanged") with IMP-GR-16 ("cleared before the save").
  - Undo also refuses when a non-sample row OUTSIDE the recorded accounts carries the import's exact
    time, and after a refusal it is no longer offered (it can't become safe later). Undo clears
    "remember recent choices" if they point at an account or category it removed (same save).
  - Look-alikes (IMP-25) are checked for expenses and income only; transfers are matched exactly
    (the "other side already saved" rule is I3). Unpaired transfers are grouped by description (I1a
    formats don't name the other account).
  - An account that no added row would use is not created (e.g. a Monarch account with only Balance
    Adjustments); "Keep today's balance" counts from the account's earliest saved transaction, as
    from- or to-account.
  - The picker also accepts Excel, Numbers, PDF and JSON files so the app can say what to do with
    them (§6.3) instead of greying them out.
  - `CSVImportService` was removed (it doubled re-imports and flagged every row); the GR-11 test
    keeps its name. The old `TransactionCSV.import` was kept unchanged until I1b (rewriting it as an
    adapter would have changed its released messages for no user gain).
  - IMP-GR-15: every stored `TransactionRecord` property is `private(set)`; the one writer
    `apply(now:_:)` always moves `updatedAt` (an unchanged entry-form Save counts as the user's);
    `setValue(forKey:)` is banned (SwiftData's KVC writer bypassed the one write path).
  - Review fixes: transfers the old importer saved as an expense + an income (or under other text)
    are "already in the app" / look-alikes on re-import; undo after Keep today's balance restores
    previous − Σ the kept earlier rows, so today's balance doesn't move; "Balance today" / "What you
    owe today" is a label that stays visible.

- **2026-10-16 · User: import from other apps and spreadsheets is the primary focus "until we get it
  right"** [3abd3aa]. Requirements: `docs/requirements/IMPORT.md` (feature PM draft, Guardrails PM
  review of the data-safety part before build, one revision; approved by the lead PM). Lead PM
  decisions (reasons in IMPORT.md §15): iterations ordered by harm, then coverage — **I1a "Do no
  harm"**, **I1b "Make it easy"**, **I2 "Any file"**, **I3 "Zero decisions"** (bank/card and app
  presets, `.xlsx`), I4 later (OFX/QIF, stored history: the only schema change). Real files don't
  block sign-off: formats without one are "best known layout" and keep flagging rows. No share
  extension ever (a second store opener, GR-13). Undo is made safe first (Guardrails): one write path
  that bumps `updatedAt`, a unique import time, undo only of unchanged rows and unused created
  records, `importUndo` cleared before the save. The Dashboard (Iteration B) finished its review and
  was then parked.

- **2026-10-16 · Iteration B — configurable Dashboard** [c2d2342] (`THEMES_AND_DASHBOARD.md` §5–§7,
  DASH-1…12). The last row of the Dashboard is **Edit Dashboard**, the only way in (not in Settings
  or the toolbar: one way to do a thing, and it sits where the cards are). The sheet lists every card
  by its plain name with a Show toggle and a drag handle; VoiceOver / Switch Control get "Move up" /
  "Move down"; changes apply at once and Done only closes. **To review** is a fixed first row
  because it is the only way to the review queue. Conditional cards keep their condition and say so
  in the editor. With every card hidden: "All cards are hidden." ("All other cards are hidden." when
  the review card shows — it can't be hidden, so the line must not claim everything is). The upcoming
  card is **"Upcoming"**, not "Upcoming bills": it lists due income too (lead PM). One layout for the
  household: the person filter changes content, never the cards. **Reset to Default** asks once.
  With no edit the Dashboard is exactly as before.
  - Storage: UserDefaults `dashboardLayout` (JSON), pinned with the card ids (GR-9); not in
    backups. Written **only when the user edits**; reading never writes it back, so a value from a
    newer build (or a damaged one) stays as it is until the user chooses. Fields and array elements
    this version can't read are kept and written back in place, a non-boolean `shown` reads as shown
    and is written back unchanged, and Reset keeps unknown entries in their slots — all so that a
    downgrade then upgrade loses nothing (DASH-11).
  - The scan card's id stays `dashboard.scanReceipt` (existing tests and docs). DEBUG hook
    `-UITestReviewItem` flags one sample transaction, because the sample set has none and recurring
    due items depend on today's date.

- **2026-10-15 · Portfolio P2b — values CSV in and out; holdings CSV out** [0ed4761, follow-up
  d5c9bc4] (`PORTFOLIO.md` §14.7.4). Lead PM: **P2b completes the portfolio request**. Import values
  (presets This app and Monarch balances — a *best known layout*, labelled so), Export values, Export
  holdings (stored text exactly). The preview writes nothing; every differing row shows "Yours: $X ·
  File: $Y" and **keeps yours** unless you switch it (or "Use the file's value for all K"); equal
  values are untouched; a value with holdings is never replaced ("re-import positions instead");
  non-investment accounts are skipped; unknown names become new investment accounts (kind guessed,
  else Brokerage; owner Me) you can switch off; for one account and day the file's later line wins. One save. Exports, like backups, leave
  sample data out.
  - **Your note is never changed** by a values import (the file's note fills only an empty one) —
    the preview shows values, not notes, so changing a note would be unseen. Notes are imported
    exactly as written (blank = no note), so export → import keeps them.
  - **More than one investment account with the name, archived or not, skips the line** — an active
    account taking an archived one's exported history would change its balance unseen; a single
    archived match may be backfilled (values are history; positions imports still refuse archived
    targets).
  - Import refuses a new account whose name was created since the preview; the summary counts only
    what would be written; the disabled-Import hint names its cause.
  - Deliberate, deferred (backlog): a sample value equal to the file's stays sample; the preview
    keeps the "yours" wording while the row says "Sample".

- **2026-10-15 · Lead PM: GR-13 — an older build never opens a newer store** [db26211]. Two releases
  in a row (0.3 over 0.4, P1 over P2a) were measured to open a newer store without an error and
  permanently drop the data they don't know. The store has a generation number (P2a … A1 = 5, A2 = 6, A3 = 7) and a build
  refuses a store a newer build has opened, before SwiftData touches it. The user sees one calm
  full-screen message, no data and **no button**: "Nothing has been changed. Your data was saved by a
  newer version of Finance Tracker. Install that version to open it." (the reassurance first: at the
  largest text sizes it shows without scrolling). Why no "reset" or "start fresh": the data is intact
  and the fix is to install the newer version; any destructive option on this screen would turn a
  safe refusal into the very loss it prevents (one tap, often by someone who doesn't know a newer
  build exists), and GR candidate 7 says a store that fails to open is never deleted or replaced. No
  "Back up" either: a backup needs the store opened by a build that doesn't understand it. The Log
  Expense shortcut says the same and logs nothing. Other open errors still stop the app. Limit:
  builds made before this one can't be protected retroactively (`HANDOFF.md`: back up first).

- **2026-10-15 · User: the household's brokers first, "maybe an Other for less common brokers"**
  [8c36331]. The positions import's broker list is Fidelity, Wells Fargo, Chase, then Schwab,
  Vanguard (built and tested, kept for others), then **Other** (renamed from "Other (Generic)":
  header-name matching for any other broker, 401(k) or HSA file). Wells Fargo and Chase have their
  own ids (so each remembers its accounts) but read with Other's rules until a real export of each
  has been seen — guessing a layout would be worse than the generic reader. One export per broker was
  asked for (numbers changed is fine).

- **2026-10-13 · Portfolio P2a — holdings from positions files** [704edc1] (`PORTFOLIO.md` §14).
  The monthly ritual: download the positions file, Update Values → "Import Positions File…" → a
  preview that writes nothing → Import, one save. Account detail shows "Holdings as of …" ("Values
  are from the file, not live prices."). Holdings are read-only.
  - Lead PM: **P2 is split** — P2a positions import + holdings, P2b values CSV and holdings export. A
    **"New investment account" gets its kind from its name, else Brokerage** (a positions file comes
    from a brokerage; an account without a kind would read "Investment" until edited).
  - The imported value is the sum of the rows (a file total that differs is a warning, never used); a
    negative total refuses that account; two file accounts into one app account block the whole
    import; the file name's date is only a fallback, labelled "From the file name"; a file account
    without an id gets no import key; an imported value's note is set only when the day's note was
    empty; a re-imported day says what it replaces.
  - Sign-off fixes: a Generic account column that holds a NAME ("Acme 401k Plan") is not an account
    number (two plans ending in "Plan" pre-selected each other); only a unique name match
    pre-selects. Cash words in a description ("PACER US CASH COWS ETF") make a row cash only with no
    share price or a $1 price.
  - The targets always show the owner ("401(k) · Sam"), also for a single user (the flow is
    household-wide); a file dated after today starts at today with a note.

- **2026-10-12 · User feedback: Scan Receipt opens one window** [b76fc90]. "Two windows open, one for
  the transaction and another for uploading the photo." Now one sheet: the capture first, then the
  filled form; the form's own Scan Receipt row takes over the sheet and Cancel brings the form back
  with what was typed. The camera itself stays full screen (iOS). Revises iteration 1's "the entry
  form with the capture already open".

- **2026-10-12 · Portfolio P1 — investment values** [f00add5] (`PORTFOLIO.md` §3–§8). Investment
  accounts get a kind and dated values; balance = latest value + what is logged after its day; net
  worth, Accounts, Dashboard and Reports use it. Update Values (one date, one field per account, one
  Save) is the only way to record values. An account row opens its detail (Edit in its toolbar) —
  one place per account.
  - No adjustment transactions (they pollute spending), no reminders (calm), the as-of date always
    in text. Value history says "Logged", never "gain" (it includes HSA spending). A new investment
    account starts with "Current value / As of" instead of an opening balance.
  - Known limit: payroll 401(k) contributions show as "Other" in the history.
  - An existing account without a kind shows "Not set" and nothing is written until the user picks
    (never change saved data silently); sample values are never put on the user's own account of the
    same name. (Onboarding's "no Investment as the first account" was reversed in F1.)
  - A value typed on a day that has a sample value becomes the user's (it was lost on Clear sample
    data). Update Values has the hide-keyboard bar only, no "Next" (a Next would be a second control
    for a 2–6 row form).

- **2026-10-12 · More's rows open again after Add** [a296249]. Choosing the Add tab made it the
  selection for a moment, after which More's rows stopped opening. Now Add only opens the entry sheet
  and the current tab stays selected; More's rows are value-based links.

- **2026-10-12 · Portfolio requirements** [982f55c] (`PORTFOLIO.md`; lead PM review §13/§16). User:
  "track my portfolio as well — stocks, ETFs, 401k, HSA… stick to our tenets." Tenet: no network
  means no live quotes or brokerage linking — values come from the user or a file exported from the
  broker; live quotes would be a tenet change (user). P2 (holdings from files) is part of the request
  (the user named stocks and ETFs); cost basis stored, not shown (P3). Order: More fix → P1 → P2 →
  Iteration B.

- **2026-10-12 · Themes** [6f4489c] (Iteration A of `THEMES_AND_DASHBOARD.md`). Settings →
  Appearance: System / Light / Dark and an accent (Green default, Blue, Indigo, Purple, Teal,
  Graphite); all colours from `FinanceCore.ThemePalette`, contrast-tested, no colour literals in
  views (verify.sh). No Black/OLED theme in v1 (Dark × 6 accents covers "dark ones"; true black needs
  custom backgrounds on every screen). Light-mode contrast fixed for everyone (accent text was
  3.1:1, income green 2.2:1); faint category colours drawn darker, stored colours unchanged.
  Preferences are device-only UserDefaults, not in backups (no schema change). Orange is not an
  accent (it means "approaching"). Home Screen widgets later. Filled buttons use the accent's Light
  value in every appearance (`.prominentButton()`), because the Dark value left white labels at 2:1.
  The lock cover's Dark look is checked on the device (`HANDOFF.md` step 11): the simulator has no
  passcode to lock with.

- **2026-10-09 · "Already saved" note at large text sizes** [ef46461]: at accessibility sizes it gets
  its own line above the keyboard-bar buttons (sharing the row cut it off).
- **2026-10-09 · Receipt photos are deleted only when nothing uses them (GR-7)** [076c541]: one
  `ReceiptStore.deleteUnreferenced`, which deletes nothing if the store can't be read. Done before
  the icon because a bug there loses the user's receipts.
- **2026-10-09 · v0.3 store fixture before the app icon** [4002c47]: the user was about to put real
  household data on 0.3, which added stored fields; without a real 0.3 store in the gate the next
  release could lose them unnoticed. The icon was not a user blocker.
- **2026-10-09 · "Already saved" warning** [1070dcd]: a new entry matching a saved one (same type, not
  transfers; amount at 4 places — stored amounts carry REAL noise; merchant ignoring case/spacing,
  never empty; same day) gets "Already saved on Oct 9 in Cash. Save only if this is another one."
  Never blocks Save, asks nothing (calm; two coffees on one day are real). It names the account (with
  the person filter on it may be another person's); a partner's matching entry counts (one joint
  receipt logged by both is the household double count). Gaps: backlog.
- **2026-10-09 · New income starts as Salary** [87337a2]: the most-used active income category, else
  Income > Salary, as a marked guess (typing, picks, saved data and that payer's history win). Never
  when editing (fixing a typo in an uncategorized income's
  payer must not make it Salary). No default for a payer the user has only paid (a "Target" refund):
  Salary there would inflate pay in reports; cost: the first paycheck from a shop needs one pick.
- **2026-10-09 · GR-1 + GR-2 enforced** [66ba7c0, 852fc8c]: a real v0.2 store fixture is opened and
  compared field for field, the launch path may only add, and a schema tripwire fails on any
  stored-model change; both proven with negative controls.
- **2026-10-09 · User feedback: categories fit the type** [826834b]: Income shows the Income group (and
  groups used for income), Expense hides it, the rest is folded. No schema change (group names +
  history) — data safety first.
- **2026-10-09 · Guardrails PM** [84d530e]. User: AI agents can write bad code or take destructive
  actions; never lose or overwrite client data; a Guardrails PM whose tests form a gate, as the last
  priority. PM pulled GR-1/GR-2 forward: the user was about to put real data on the phone and the
  first upgrade is the riskiest moment.
- **2026-10-08 · Iteration 3b — a household on one phone** [e72e594, 80b0028]: **owner per account**
  (Me / Partner / Joint) instead of the user's proposed per-transaction "Self / Spouse / Combined" —
  zero extra taps per entry, and "combined" is a *view*, not an owner (per-transaction override only
  if real use needs it). One app-wide filter Everyone · Me · <Partner>, shown only once a partner or
  joint account exists, always naming the person as text so one person's numbers can't be read as
  everyone's; a transfer shows if either side is theirs; Joint only under Everyone; budgets stay
  household-wide. Sync stays out (tenet): the partner's own entries come in by import. Backups
  schemaVersion 2 so 0.2 apps refuse them clearly. Recurring detection: twice-a-month before
  biweekly, but gaps all exactly 14 days (or 14±1 with fewer than 5 dates) are biweekly.
- **2026-10-08 · Iteration 3c — one way to add** [e72e594]: the "+" left Dashboard and Transactions
  (the Add tab is always there; revised by F1's quick-add row). The Budgets header says "Spent in
  budgeted categories" (it never was total spending).
- **2026-10-08 · Iteration 3a — twice-a-month pay** [67f030e]: `Frequency.semiMonthly` (31 = last day,
  clamped to the month), defaulting to the 15th & last day (the most common US payroll); two monthly
  rules was the workaround.
- **2026-10-08 · Iteration 2 — categories for first-time merchants** [89f1669, 1cec7c2, 4a8e32b]:
  on-device keyword rules (merchant words 3, receipt words 1, minimum 2 so one stray receipt word
  can't decide); history always wins; no learning state, no network. Keyword guesses are expense-only
  (an "Amazon" paycheck is not Shopping); a picked, chip- or receipt-filled category is never
  replaced; phrases outweigh single words; history counts only the same type; numbers on receipts are
  never evidence. A swipe-down never throws away a half-entered
  transaction. The amount pad has a text "Next" because on an iPhone SE the merchant sits under the
  keyboard (navigation, not a second commit).
- **2026-10-08 · Iteration 1 — entry form and receipts** [770bcec, 4097dd0, 9ca0fde]: Save is the only
  commit button (the keyboard "Done" read like a second Save; a hide-keyboard icon stays because the
  decimal pad has no return key and drag-to-dismiss isn't reachable with VoiceOver/Switch Control).
  One Scan Receipt row under the amount. A receipt fills every field the user hasn't typed or picked
  (defaults the form chose itself — today, last-used account — are replaced);
  editing a saved transaction never changes values silently ("Use Receipt Values" lists what would
  change); replacing or removing a receipt undoes its fills. After a scan the keyboard stays down so
  the filled form can be checked.
- **2026-10-05/06 · v0.1–v0.2** (before this git history; `PM_PLAN.md`): built hands-off on Linux;
  backups exclude sample records (sample data is not user data); restore is staged before anything
  is replaced.

## Backlog (ranked; top = next)

1. **Feedback from real use** (path A) goes to the top as it arrives.
- **CHART1 follow-ups**: run `InteractiveReportsUITests` and `NetWorthTrendTests` and look at their screenshots
  (stacked-bar colours and legend at the smallest width and in Dark, the donut touch area); decide with real use
  whether 4 categories + Other is the right split and whether the pick should also filter the Top categories list.
2. **Run the written-but-unrun UI classes and look at their screenshots** (one host UI run, `scripts/ui-test.sh
   <Class> …`, then `scripts/contact-sheet.swift`): `BudgetSuggestUITests` (BUDSUG1), `BulkEditUITests` (BULK1), `MoveUITests` (MOVE1),
   `PerformanceUITests` (Portfolio P3), `BudgetImportUITests` (BUDIMP1), `CashAheadUITests` (FORECAST1),
   `SubscriptionsUITests` (SUBS1), `InsightsUITests` (INSIGHT1 / REVIEW1 / YEAR1), `HouseholdUITests` (HOUSE1: three
   columns at the smallest width and at accessibility sizes). Fix what they find before the follow-ups below.
3. **BUDSUG1 follow-ups**: full gate and Guardrails review (the BUDIMP1 undo split, the new clear calls); tune with
   real months whether the median of 3 and the rounding tiers feel right, whether a parent whose subcategory is
   budgeted should still get a suggestion, and whether the Undo should be stored (with BUDIMP1's, the "Real files" item).
4. **BULK1 follow-ups**: Guardrails review of GR-22 (batch writes, undo restoring `updatedAt`, bulk delete, and the
   bulk Account change teaching ALERT1's account memory, 2026-11-08); decide with real use whether Undo should
   outlive the screen.
5. **MOVE1 follow-ups**: decide with the real Monarch files whether a checking / card "last file balance" is worth
   storing (a schema change) so Check my move can compare without re-picking the file.
6. **Portfolio P3 follow-ups**: check the class mapping and the cost basis columns against the user's real
   positions files (Wells Fargo, Chase: best-known layouts); decide with real use whether payroll contributions
   become records (§9) and whether per-symbol class tags (a stored-schema change) are worth it.
7. **F2 Accounts & net worth** (`ACCOUNTS_NET_WORTH.md`): A1 trends and A2 dated balance updates
- **SORT1 follow-ups**: run `SortUncategorizedUITests` and look at its screenshots; full gate; Guardrails review
  (it reuses GR-22's batch path); decide with real imports whether the bank's category should be kept on the row
  (a stored-schema change) so it can be the second suggestion, whether the Dashboard threshold (5) is right, and
  whether onboarding's "Your data is in" should offer the sort too.
- **MERCH1 follow-ups**: UI tests for the preview's Clean up names / Names list and Transactions → Select →
  Names (written none); grow the merchant table from real files (the household's Chase and Wells Fargo
  downloads); decide with real use whether a per-row "keep the file's text" is needed in the import preview,
  and whether Apply to similar should offer the cleaned name too.
- **BULK1 follow-ups**: run `BulkEditUITests` and look at its screenshots (written, not run); Guardrails
  review of GR-22 (batch writes, undo restoring `updatedAt`, bulk delete); decide with real use
  whether a bulk Account change on bank-alert rows should teach ALERT1's account memory, and whether
  Undo should outlive the screen.
- **MOVE1 follow-ups**: run `MoveUITests` and look at its screenshots; when the BudgetImport flow lands, turn the
  checklist's Budgets step from "coming soon" into a step that opens it; decide with the real Monarch files
  whether a checking / card "last file balance" is worth storing (a schema change) so Check my move can compare
  without re-picking the file.
8. **Portfolio P3 follow-ups**: run `PerformanceUITests` and look at its screenshots; check the class
   mapping and the cost basis columns against the user's real positions files (Wells Fargo, Chase:
   best-known layouts); decide with real use whether payroll contributions become records (§9) and
   whether per-symbol class tags (a stored-schema change) are worth it.
9. **F2 Accounts & net worth** (`ACCOUNTS_NET_WORTH.md`): A1 trends and A2 dated balance updates
   (generation 6; fixture v0.6 and the ACC-GR-14 older-build measurement right after its commit) and
   A3 institutions, loans, property (generation 7, backup v5; fixture v0.7 right after its commit)
   built; A4 balances from a screenshot built (generation 8; fixture v0.8 right after its commit;
   real screenshots from the user, Q-11, still asked).
10. **Import I4**: OFX/QFX/QIF built (part 1, 2026-11-08; real files still needed to confirm the
   readers and I3's 13 best-known layouts). Still open: the stored import history / "undo any import" and FITID
   kept across imports (IMPORT.md §9.2: store generation bump, backup v6), a UI test for an OFX import and for an
   investment OFX → positions preview (part 2a built 2026-11-08; a real investment download still needed: cash
   double count, options, bonds).
11. **Real files** (asked, not received; list in `SESSION_HANDOFF.md` §1): until then those formats are
   best known layouts and flag rows for review.
   BUDIMP1: a real YNAB `Plan.csv` and Monarch budget export to confirm those layouts; decide with real use whether
   the budget Undo should be stored (a new key, pinned) instead of session-only.
12. Wide sheets (I2): columns of checking / savings / card accounts are skipped by the values rules
   (investment accounts only). Decide with the user's real sheet whether they should set those
   accounts' balances (a balance is not a value: needs its own rule, like IMP-38).
13. Guardrails review of the 2026-11-08 batch's data-safety change: a values import adopts an equal
    sample value (`ValuationService.stageImported`'s `adopt`; decision in the log). (The wording part
    of the old item 7 is done.)
14. Open with the user: iCloud sync (tenet change; lead PM recommends an automatic iCloud Drive
    backup instead).
15. App Store path, after real use: app name, developer account, listing, TestFlight, a launch screen
    (today the empty `UILaunchScreen` dictionary), an optional designer pass on the code-drawn icon.
    (Home Screen widgets: built, WIDGET1 2026-11-08.)
16. **FORECAST1 follow-ups**: decide with real use whether checking needs its own low line (the total hides a
    checking dip covered by savings) and whether the horizon / typical switch should be remembered.
17. **SUBS1 follow-ups**: check the price-change rule (10 % / 5 % after 3 equal charges) and the cancelled hint
    against the user's real history; decide whether bills set up as rules (rent, mortgage) should be listed by
    default.
18. **NOTIFY1 follow-ups**: run the device checks (`HANDOFF.md` step 25); a UI test for Settings → Reminders
    (the permission prompt needs `addUIInterruptionMonitor` or a pre-granted simulator) and the deep links;
    decide with real use whether the budget threshold (80 %) and the review reminder's "same time as bills"
    are right, and whether a heads-up while the app is open should show as a banner (today: yes, once).
19. **WIDGET1 follow-ups**: run the device checks (`HANDOFF.md` step 23, incl. that the free personal
    team signs the App Group); decide with real use whether the widget should follow the person filter
    or the user's accent (both would need the snapshot to carry them), and whether a "Mark reviewed"
    widget button is worth a second store writer (today: no).
20. **INSIGHT1 / REVIEW1 / YEAR1 follow-ups**: tune the insight thresholds (50 — 5,000 in a currency without
    minor units — and 25 %) and the "on track" line with real months; decide with real use whether Month in review
    needs a month picker and budgets need a stored history (a stored-schema change: today's limits are used);
    whether the category-totals CSV should also roll up children.
21. **HOUSE1 follow-ups**: check with the household whether "shared" tagging is used, whether the shared-costs line
    should also show a running total over the period, and whether a per-transaction "Belongs to" override is
    needed after all (Iteration 3b deferred it; a stored-schema change).
22. **XLSX1 follow-ups**: open a real `finance-<day>.xlsx` in Excel (Mac and iPhone), Numbers and Google
    Sheets and confirm no "repair" prompt, the frozen header, the date and 2-decimal styles; Guardrails
    review of the automatic backup's new file; decide with real use whether the workbook should carry
    recurring rules and receipt references too, and whether the five CSV buttons can then go.
23. **ASK1 follow-ups**: run the device checks (`HANDOFF.md` step 25: Siri phrases, unlock prompt, App Lock
    answers) and the full gate; decide with real use whether "no person" should follow the app's person filter
    instead of Everyone, whether "this week" should be the calendar week, and whether spoken amounts should drop
    the cents.
24. **GR-19 backup-area review, design follow-ups N-6 and N-8** (2026-11-09 Guardrails review; B-1, N-1…N-5, N-7 fixed that
    day): not changed in that pass because each needs a design decision, not a narrow fix — take them from the review's
    text, decide, then fix with tests and negative controls as for the others (GUARDRAILS.md GR-19).
- **Last: Guardrails PM program** (user decision 2026-10-09): an independent Guardrails PM agent
  audits every destructive path, writes GR requirements, builds the tests, and owns the data-safety
  gate (G1–G5) that every change must pass. Charter: `GUARDRAILS.md`.
