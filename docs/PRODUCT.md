# Product — My Private Tally

Owner: PM agent (acting for the user, who is also the primary customer). This file is the living
product record: who it is for, the principles every change is judged by, the decisions taken and
the backlog. `PM_PLAN.md` is the history of the v0.1–v0.2 build (written before any Mac existed).

## Customer and job

One person tracking their own spending on their iPhone, privately — and, often, their household's:
the user also enters their partner's spending and income on the same phone (accounts belong to
Me / Partner / Joint). The job: "know where my money
goes with as little typing as possible, without handing my data to anyone". Most entries are
everyday purchases, often with a paper receipt in hand; the rest are bills and income that repeat.

## UX principles (in priority order)

1. **Tenets first** (`AGENT_GUIDE.md`): local only, no network, no dependencies, user owns the data.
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

- **2026-10-19 · Import I1b "Make it easy" — as built** (IMPORT.md §5.2; awaiting sign-off and
  Guardrails review). **Open in / share / AirDrop / Mail**: My Private Tally is offered for CSV, TSV
  and plain text; the file opens straight into the import preview over whatever screen is showing,
  and the result line (with Undo, Done) shows there. **Several files at once** (picker and share):
  one preview naming each file and its format, one Import, one Undo; overlapping downloads add nothing
  twice ("N rows are also in another of these files"); payments pair across a checking and a card
  file. **Categories**: the old app's names go to yours when they match (or a fixed table is sure:
  Mint "Gas & Fuel" → Transportation > Gas, Monarch "Restaurants & Bars" → Food > Restaurants, …,
  marked "Suggested — check it" and sent to review), the rest are created; a Categories list in the
  preview changes any of them (your categories / Create / Leave uncategorised). **Onboarding**:
  Welcome → Currency → "How do you want to start?" with **Bring my data from another app or bank**
  (picker + how to get each file + "I'll do it later") · Start empty (first account, as before) ·
  sample data. **Monarch balances for every account**: picked with the transactions, a balances file
  gives each new checking/savings/card account its starting balance. **How to get the file**: one
  line per format in the format list (now a sheet) and in Bring my data. The old
  `TransactionCSV.import` is removed. **50,000-row import**: the main-actor part (stale check, inserts,
  ONE save) went from ~13.4 s to ~7.6 s on the simulator (planning ~1.1 s and the recurring count
  ~0.9 s now run off the main actor; reading + first plan ~2.2 s, off it as before).
  Developer decisions (safest option where the spec left room):
  - A file waits behind ANY presented screen (sheet, alert, picker, menu), not only forms with unsaved
    input: the app can't tell reliably what is unsaved, and waiting never loses anything. The banner
    "A file is ready to import — finish or cancel this first." sits at the bottom (at the top it hid
    the sheet's Cancel and Save) and takes no touches; lead PM (review): **hidden while the keyboard
    is up** (it covered the field being typed), shown when it goes away; announced once on arrival.
  - Launch cleanup of leftover Inbox copies runs 1 s after launch, before any import flow may start,
    and keeps every file handed over in this run plus copies younger than 2 minutes (a file iOS put
    there for this launch is never deleted before it is read). The worst case of the timing is a
    file deleted at the next launch, never the user's original.
  - Several files: positions and values files are imported one at a time; a file whose layout isn't
    recognised is refused in a several-files import, naming it (no format guessed for one file of
    many); at most one balances file.
  - A balances file only sets starting balances of accounts the import CREATES (IMP-38). Its rows for
    investment accounts are not imported in the same step (that would be two plans in one save):
    the preview counts them and says to import the balances file on its own (the values import);
    rows for accounts you already have change nothing (the balance check is I2).
  - Category matching: a unique folded match also counts when that category is archived (it is the
    user's own; the list shows it "(archived)"). Review fix: a name or PARENT name shared by more
    than one category ("Food" twice, "Food"/"Foods") is left uncategorised with "More than one
    category is named Food" — creating would add another "Food" on every import. (IMPORT.md IMP-18
    said "falls through to Create"; the lead PM decided this for parents, and the developer applied
    the same to a single ambiguous name for the same reason.) An explicitly chosen target is no longer a guess
    (not flagged). A created child takes its parent's symbol and colour.
  - Onboarding Bring my data: Cancel in the preview goes back to the choice; after the import a short
    "Your data is in" step with the result line and Continue finishes onboarding (Undo stays in
    Import / Export). Start empty's "Add Account" / "Skip" now finish directly (the separate
    "Start empty / sample data" screen moved before the account step).
  - `TransactionCSV.import` removed; its tests now drive ImportParser → ImportPlan. Intended
    differences: descriptions are whitespace-collapsed (a line break inside a merchant doesn't round
    trip), row messages are §6.3's, and a single category name must match uniquely (no "parent
    preferred").
  - Review fixes (2026-10-19): category menus are a full-width line whose label wraps (AX XL);
    notes are imported exactly (spaces, line breaks; whitespace only = none); a plan applies only to
    the session it was made for; the launch cleanup keeps a copy created OR modified in the last two
    minutes; across files two file accounts mapped into one app account keep both of an identical
    purchase; "balance row not used" copy names the reason and gives the values-import hint for an
    investment-looking name; the Balance today field is not offered when a balances file sets it.
  - The "how to get this file" lines are from IMPORT.md §3's sources and are NOT yet verified against
    real files (IMP-40); Monarch and Mint stay best known layouts (rows flagged for review).

- **2026-10-18 · User: launch = path A — the household uses the app daily on the user's own
  iPhone; no App Store yet.** The App Store (icon, a non-`com.shash` bundle id and name, developer
  account, listing, TestFlight) is decided later with real-use feedback. Before real data: the
  device-only smoke steps (HANDOFF.md §5 steps 9, 11, 17) on test data, then Erase all data and
  onboard for real; back up before every new build. Import real history after I1a is committed.

- **2026-10-16 · Import I1a "Do no harm" — as built** (IMPORT.md §5.2; awaiting sign-off and
  Guardrails review). More → Import / Export starts with **Import a file…** (the format picker,
  "Import CSV…", "Import positions file…" and "Import values (CSV)…" are gone); Update Values'
  "Import Positions File…" opens the same flow. The file says what it is (this app, Monarch, Mint;
  positions → the positions preview, brokerage from its layout or "Which brokerage?"; values → the
  values preview); otherwise "Which app or bank is this file from?". The preview says what is
  added (count, months, spending/income, transfers, new accounts and categories), what is not and
  why (already in the app, look like ones you entered, transfers with no other side, unreadable
  rows, skipped accounts, Monarch balance adjustments), Keep today's balance per account, and
  "Nothing else in the app changes." Import is one save; the result line has **Undo**, and
  "N bills and paychecks repeat — see Recurring." when new suggestions appeared. Monarch and Mint
  rows are flagged for review (best known layouts); this app's own export is not.
  Developer decisions (safest option where the spec left room):
  - Amounts with a comma not in a thousands position (`5,00`) are refused as unreadable, never read
    as 500 (decimal commas are I2). A wrong number is worse than none.
  - A failed import save puts the previous undo record back (nothing changed, so it is still
    right): reconciles IMP-GR-3 ("undo record unchanged") with IMP-GR-16 ("cleared before the save").
  - Undo also refuses when a non-sample row OUTSIDE the recorded accounts carries the import's exact
    time, and after a refusal it is no longer offered (it can't become safe later). Undo clears
    "remember recent choices" if they point at an account or category it removed (same save).
  - Look-alikes (IMP-25) are checked for expenses and income only; transfers are matched exactly
    (the "other side already saved" rule is I3). Unpaired transfers are grouped by description (I1a
    formats don't name the other account).
  - An account that no added row would use is not created (e.g. a Monarch account with only
    Balance Adjustments); "Keep today's balance" counts from the account's earliest saved
    transaction, as from- or to-account.
  - The picker also accepts Excel, Numbers, PDF and JSON files so the app can say what to do with
    them (§6.3) instead of greying them out.
  - `CSVImportService` was removed (it doubled re-imports and flagged every row); its tests now
    drive `ImportService` (the GR-11 test keeps its name). FinanceCore's old `TransactionCSV.import`
    is kept unchanged with its tests (rewriting it as an adapter would change its released
    messages for no user gain); the app no longer calls it — remove in I1b.
  - IMP-GR-15: every stored `TransactionRecord` property is `private(set)`; the one writer
    `apply(now:_:)` always moves `updatedAt` (an unchanged entry-form Save counts as the user's).
    Category/account reassignment paths don't exist (archive-only), so there was nothing to route.
  - Investments export rows stay in their own section; its footer points to Import a file….
  - Review fixes (2026-10-18): transfers the old importer saved as an expense + an income are
    "already in the app" on re-import (each marked row is matched against saved expense/income rows
    first; one side saved → the other is left out as unpaired); undo after Keep today's balance that
    keeps some earlier rows restores previous − Σ those rows, so today's balance doesn't move;
    `TransactionRecord` lives alone in its file and `setValue(forKey:)` is banned (SwiftData's KVC
    writer bypassed the one write path); identical same-day transfers pair in file order; two
    chosen groups that are the two sides of the same transfers add ONE transfer each; the refusal
    copy says some imported rows were moved or changed; the result line says when a file account
    had nothing to add ("· 1 account in the file had nothing to add").
  - Round 3: a transfer the old importer saved under other text (e.g. Mint wording, a Monarch file
    now) is a look-alike on both halves — not added unless "Add anyway" (then paired, flagged);
    the static IMP-GR-15 checks also ban `setValue`, `persistentBackingData` and indirect writers in
    TransactionRecord.swift; "Balance today" / "What you owe today" is a label that stays visible.

- **2026-10-16 · User: import from other apps and spreadsheets is the primary focus "until we get it
  right".** Requirements: `docs/requirements/IMPORT.md` (feature PM draft, Guardrails PM review of
  the data-safety part before build, one revision; approved by the lead PM). Lead PM decisions
  (reasons in IMPORT.md §15): iterations ordered by harm, then coverage — **I1a "Do no harm"**
  (one "Import a file…" entry with detection instead of the format picker; no doubles, incl.
  look-alikes of hand-entered rows; transfers paired, unpaired ones left out; balances right, "Keep
  today's balance" on; Undo last import; no review-queue flood except for unverified formats),
  **I1b "Make it easy"** (Open in / AirDrop, several files, category mapping, onboarding "Bring my
  data", Monarch balances for all accounts), **I2 "Any file"** (column mapping, paste from a
  spreadsheet, "Which account?" remembered — makes every bank file and spreadsheet importable),
  **I3 "Zero decisions"** (bank/card and app presets, `.xlsx`), I4 later (OFX/QIF, stored history:
  the only schema change). Real files don't block sign-off: formats without one are "best known
  layout" and keep flagging rows. No share extension ever (a second store opener, GR-13).
  Undo is made safe first (Guardrails): one write path that bumps `updatedAt`, a unique import
  time, undo only of unchanged rows and unused created records, `importUndo` cleared before the
  save. The Dashboard (Iteration B) finishes its review and is then parked.
- **2026-10-16 · Iteration B — configurable Dashboard.** (`THEMES_AND_DASHBOARD.md` §5–§7,
  DASH-1…12; `PORTFOLIO.md` PORT-19.) The last row of the Dashboard is **Edit Dashboard**, the only
  way in (not in Settings or the toolbar: one way to do a thing, and it sits where the cards are).
  The sheet lists every card by its plain name in the current order, each with a Show toggle and a
  drag handle; VoiceOver / Switch Control get "Move up" / "Move down"; changes apply at once and
  Done only closes. **To review** is a fixed first row ("always shown when something needs a
  check") because it is the only way to the review queue. Conditional cards keep their condition
  and say so in the editor (Spending vs last month: "Shows once you have transactions";
  Investments: "Shows once you have an investment account"). An empty store still shows the
  welcome first; with every card hidden the Dashboard says "All cards are hidden." above Edit
  Dashboard ("All other cards are hidden." when the review card shows — it can't be hidden, so
  the line must not claim everything is). The editor calls the upcoming card **"Upcoming"**, not
  "Upcoming bills": it lists due income too (lead PM). One layout for the household: the person
  filter changes content, never the cards.
  **Reset to Default** asks once. With no edit the Dashboard is exactly as before (default = today's
  order, all shown, `investments` after `accounts`).
  - Storage: UserDefaults `dashboardLayout` (JSON), pinned with the card ids (GR-9); not in
    backups. It is written **only when the user edits**; reading never writes it back, so a value
    from a newer build (or a damaged one) stays as it is until the user chooses.
  - Choices while building (developer, for lead PM review): (1) DASH-11's "a downgrade then
    upgrade loses nothing" is applied per field too: fields of an entry and array elements this
    version can't read are kept and written back in place (the draft dropped them on the first
    edit); a non-boolean `shown` reads as shown. (2) Reset to Default keeps unknown entries in their
    slots for the same reason. (3) The scan card's id stays `dashboard.scanReceipt` (existing tests
    and docs); cards with a header carry `dashboard.card.<id>` on the header, the review card on its
    row. (4) Reset to Default is the editor's last row; its confirmation reads "Show every card in
    the default order?". (5) New DEBUG hook `-UITestReviewItem` flags one sample transaction for
    review, because the sample set has none and recurring due items depend on today's date.
  - Review round (2026-10-16): a non-boolean `shown` is written back unchanged until the user
    toggles that card (or resets); duplicate unknown ids are all kept (first-wins only for known
    ids); the editor writes nothing when an action changes nothing; verify.sh fails on any write of
    `dashboardLayout` outside `DashboardEditView`.

  - Backlog (reviews, not blocking): the Update Values sheet closure and the toolbar still read
    `@Query` values outside the card loop (pre-B code) — move them into `CardContext`; make the
    verify.sh `dashboardLayout` check an allowlist (also `_layoutJSON`, one write in `edit(_:)`).
- **2026-10-15 · Portfolio P2b — values CSV in and out; holdings CSV out.** (`PORTFOLIO.md` §14.7.4,
  PORT-P2-21…24.) Lead PM: **P2b completes the portfolio request** (P1 values, P2a holdings from
  files, P2b backfill and export). More → Import / Export → Investments now has "Import values
  (CSV)…" (presets This app and Monarch balances — the latter a *best known layout*, labelled so in
  the picker), "Export values (CSV)" (`finance-values-yyyy-MM-dd.csv`) and "Export holdings (CSV)"
  (`finance-holdings-yyyy-MM-dd.csv`, stored text exactly). The import preview writes nothing and
  says "N to add · M already there · K differ from yours"; every differing row shows "Yours: $X ·
  File: $Y" and **keeps yours** unless you switch it (or "Use the file's value for all K"); equal
  values are untouched; a value with holdings is never replaced ("Has holdings from a file;
  re-import positions instead"); non-investment accounts are skipped; unknown names become new
  investment accounts (kind guessed, else Brokerage; owner Me) you can switch off; for one
  account and day the file's later line wins. One save. Exports, like backups, leave sample data out.
  - Lead PM decisions after review: **your note is never changed** by a values import (the file's
    note fills only an empty one) — the preview shows values, not notes, so changing a note would
    be unseen; **more than one investment account with the name, archived or not, skips the line**
    ("More than one account is named …") — an active account taking an archived one's exported
    history would change its balance unseen; a single archived match may be backfilled (values
    are history; positions imports still refuse archived targets). The preview lists what it adds
    ("To add (N)": "Brokerage · 12 values, Oct 2025 – Sep 2026"), labels a sample value "Sample:
    $X", and says why Import is off ("Nothing to change: every value is already there or kept as
    yours.").
  - Choices while building: a holding whose value is gone is exported with an empty date;
    the result line says "Added 2 values (1 new account)." / "Replaced 1 value.".
  - Follow-up (review NITs, lead PM 2026-10-16): notes are imported exactly as written (blank = no
    note), so export → import keeps them; Import refuses a new account whose name was created since
    the preview; the summary and "To add" count only what would be written (a switched-off new
    account is left out), "To add" is grouped by account and marks "(new)" / "(archived)"; the
    disabled-Import hint names its cause ("every line was skipped (see Skipped lines)" / "the new
    accounts are switched off" / the old text); the plan looks values up by account and day once
    (no longer rows × values); the UI tests write their files at run time, dated relative to today.
    Deliberate, deferred (backlog): a sample value equal to the file's stays sample; the preview
    keeps the "yours" wording in its summary, header and footer while the row says "Sample".

- **2026-10-15 · Lead PM: GR-13 — an older build never opens a newer store.** Two releases in a row
  (0.3 over 0.4, P1 over P2a) were measured to open a newer store without an error and permanently
  drop the data they don't know. From this build on, the store has a generation number (P2a = 5)
  and a build refuses a store a newer build has opened, before SwiftData touches it. What the user
  sees is one calm full-screen message, no data and **no button**: "Nothing has been changed. Your
  data was saved by a newer version of My Private Tally. Install that version to open it." (the
  reassurance first: at the largest text sizes it shows without scrolling). Why no
  "reset" or "start fresh": the data is intact and the fix is to install the newer version; any
  destructive option on this screen would turn a safe refusal into the very loss it prevents (one
  tap, often by someone who doesn't know a newer build exists), and GR candidate 7 says a store that
  fails to open is never deleted or replaced. No "Back up" either: making a backup needs the store
  opened by a build that doesn't understand it. The Log Expense shortcut says the same and logs
  nothing. Other open errors still stop the app (unchanged). Limit: builds made before this one
  can't be protected retroactively — they still drop newer data (`HANDOFF.md`: back up first).

- **2026-10-15 · User: "we use Fidelity, Wells Fargo, Chase; maybe an Other for less common
  brokers."** The import's broker list puts theirs first: Fidelity, Wells Fargo, Chase, then
  Schwab, Vanguard (built and tested, kept for others), then **Other** (renamed from "Other
  (Generic)": header-name matching for any other broker, 401(k) or HSA file). Wells Fargo and
  Chase have their own ids (so each remembers its accounts) but read with Other's rules until a
  real export of each has been seen — their layouts aren't known; guessing one would be worse than
  the generic reader. Asked the user for one export per broker (numbers changed is fine).

- **2026-10-13 · Portfolio P2a — holdings from positions files.** (`docs/requirements/PORTFOLIO.md`
  §14, PORT-P2-1…9 (the FinanceCore parser), PORT-P2-10…20, 25–28.) The monthly ritual: download the positions file from the brokerage,
  then Update Values → "Import Positions File…" (or More → Import / Export → "Import positions
  file…") → choose Fidelity / Schwab / Vanguard / Other (Generic) → pick the file → a preview that
  writes nothing (as-of date from the file with its source, each file account with "…5678" and a
  target menu pre-filled from the last import, counts, totals, what it replaces, skipped lines,
  warnings, Generic's column mapping) → Import, one save, and "Imported 7 holdings into 2 accounts
  for Oct 12." where the flow started. Account detail shows "Holdings as of …" (largest first,
  shares × price, cash and pending in text, "Values are from the file, not live prices."), 25 rows
  then "Show all N". Holdings are read-only; the value history says "From file"; deleting a value
  names its holdings.
  - Lead PM decisions: **P2 is split** — P2a = positions import + holdings (this), P2b = values
    CSV import/export and the holdings CSV export (later; their rows are not on Import / Export
    yet). A **"New investment account" gets its kind from its name, else Brokerage** (a positions
    file comes from a brokerage; an account without a kind would read "Investment" until edited).
  - Kept from the FinanceCore build: the imported value is the sum of the rows (a file total that
    differs is a warning, never used); a negative total refuses that account; two file accounts
    into one app account block the whole import (not just one of them); the file name's date is
    only a fallback and is labelled "From the file name"; a file account without an id gets no
    import key (nothing to recognise next time); the note of an imported value is "Imported from
    <broker> file" only when the day's note was empty; a re-imported day's preview says "Replaces
    the Oct 12 import ($X, N holdings)" and a typed value's "Replaces the value $X you entered for
    Oct 12"; Vanguard accounts are named "Vanguard …1234".
  - Sign-off fixes (2026-10-13): a Generic account column that holds a NAME ("Acme 401k Plan") is
    not an account number — no import key, no "…1234" (two plans ending in "Plan" pre-selected each
    other); only a unique name match pre-selects. Cash words in a description ("PACER US CASH COWS
    ETF") make a row cash only when it has no share price or a $1 price; `**`, known cash symbols and
    "Cash & Cash Investments" stay cash. "HEALTH SAVINGS ACCOUNT" guesses HSA. Preview amounts use
    the app's currency. With every target on Skip the preview says "Choose where each account goes
    to import."; at accessibility sizes the target menu sits under its label.
  - App choices: the targets always show the owner ("401(k) · Sam"), also for a single user (the
    flow is household-wide); the detail footer names the broker of the account's last mapping
    (Generic or sample: "a positions file"); a file dated after today starts at today with a note.

- **2026-10-12 · User feedback: Scan Receipt opens one window.** "When I click on scan receipt,
  two windows open, one for the transaction and another for uploading the photo." The Dashboard's
  scan opened the entry sheet and the capture sheet over it. Now one sheet: it shows the capture
  first and becomes the filled form after the photo is read (Cancel on that first capture closes
  it, as before). The form's own Scan Receipt row works the same way: the capture takes over the
  sheet and Cancel brings the form back with what was typed. The camera itself stays full screen
  (iOS). Revises iteration 1's "the same entry form with the capture already open".

- **2026-10-12 · Portfolio P1 — investment values.** (`docs/requirements/PORTFOLIO.md` §3–§8.)
  Investment accounts get a kind (Brokerage, 401(k), IRA, Roth IRA, HSA, 529, Crypto, Other) and
  dated values. Balance = latest value + what is logged after its day; net worth, Accounts, the
  Dashboard and Reports all use it. Update Values (one date, one empty field per account with
  "Last: $X on Oct 1", one Save) is the only way to record values, from the Dashboard's new
  Investments card, the Accounts list or an account's new detail screen (value history split into
  "Logged" and "Other", never called a gain). The as-of date is always text; no reminders.
  - An account row now opens its detail (Edit is in its toolbar) — one place per account.
  - Lead PM decisions while building: a new investment account starts with "Current value / As of"
    instead of an opening balance; an existing account without a kind shows "Not set" and nothing
    is written until the user picks (never change saved data silently); sample values are never put
    on the user's own account of the same name (the sample set reuses such accounts); onboarding no
    longer offers Investment as the first account.
  - Review fixes: a value typed on a day that has a sample value becomes the user's (it was lost on
    Clear sample data); the editor's save is one tested path (account + first value together, or
    nothing, with an error); Settings → Accounts pushes by value too (a row opened under the list);
    the last value and "Replaces …" sit above the field (they were under the keyboard); at
    accessibility sizes dates and amounts stack; "No change since …"; a failed delete says so.
  - Copy: the history says "Logged" (not "Logged transfers"): it includes HSA spending. Update
    Values has the hide-keyboard bar only, no "Next" (each row is short and its last value is above
    it; a Next would be a second control for a 2–6 row form).
  - Known limits: no holdings yet (P2, next), payroll 401(k) contributions show as "Other". A 0.3
    build opening this store drops the values (back up first, `HANDOFF.md`).

- **2026-10-12 · More's rows open again after Add.** Pre-existing bug (found while testing Themes):
  More → Settings → Add → Cancel → Back, and no row in More opened any more. Cause: choosing the Add
  tab made it the selection for a moment and bounced back. Now choosing Add only opens the entry
  sheet and the current tab stays selected; More's rows are value-based links (needed for the
  portfolio's pushed screens too). UI tests for the exact path, proven to fail before the fix.

- **2026-10-12 · Portfolio (requirements: `docs/requirements/PORTFOLIO.md`).** User: "track my
  portfolio as well — stocks, ETFs, 401k, HSA… fit nicely into the app; refactor if needed; stick to
  our tenets." A hired PM wrote the requirements; lead PM review in its §13/§16.
  - Tenet: no network means no live quotes or brokerage linking. Values come from the user (Update
    Values) or a file the user exports from their broker. Live quotes would be a tenet change (user).
  - P1 "Investment values": investment accounts get a kind (401(k), Roth IRA, HSA, …) and dated
    values; balance = latest value + transfers/spending logged after its day; net worth everywhere
    uses it; one Update Values sheet; Account detail with history; Dashboard Investments card;
    backup v3. No adjustment transactions (they pollute spending), no reminders (calm), the as-of
    date always in text.
  - P2 "Holdings from files" is part of this request (the user named stocks and ETFs): positions CSV
    import → holdings (exact share/price text), valuations CSV. Cost basis stored, not shown (P3).
  - Order changed: Portfolio P1 → P2 before Iteration B (configurable Dashboard); B adds the
    `investments` card id. The More navigation fix comes first (P1 pushes new screens).

- **2026-10-12 · Themes (Iteration A of `docs/requirements/THEMES_AND_DASHBOARD.md`).** User asked
  for themes ("dark ones for example") after a hired PM researched other apps. Settings →
  Appearance: System (default) / Light / Dark and an accent colour (Green default, Blue, Indigo,
  Purple, Teal, Graphite). All app-owned colours come from `FinanceCore.ThemePalette`, tested for
  contrast in every appearance incl. Increase Contrast; views can't hold colour literals (verify.sh).
  Lead PM decisions: no Black/OLED theme in v1 (Dark × 6 accents covers "dark ones"; true black
  needs custom backgrounds on every screen); fix Light-mode contrast for everyone now (accent text
  was 3.1:1, income green 2.2:1); preferences are device-only UserDefaults, not in backups (no schema
  change); Home Screen widgets later. Also: category icons too faint for their background are drawn
  with a contrast-safe variant (store untouched); orange is not an accent (it means "approaching").
  - Found while testing: menu pickers keep the tint they were built with, so Settings draws its
    pickers' values itself (`TintedMenuPicker`) and the tab roots are rebuilt on an accent change.
  - Visible in Light (THEME-8, accepted): 6 of the 13 category colours (orange, yellow, green,
    mint, teal, cyan) were under 3:1 on white and are now drawn darker; stored colours unchanged.
    The category editor puts black, not white, on light swatches (yellow etc.).
  - Sign-off round 2: filled ("prominent") buttons took the accent's Dark text value as their fill,
    so their white label fell to 2:1 (Teal) – 3.1:1 (Green) in Dark and under 3:1 for every accent
    with Increase Contrast. All of them now use `.prominentButton()` (the accent's Light value in
    every appearance, like swipe actions); verify.sh rejects a bare `.borderedProminent` and every
    hued colour literal. A UI test measures the white label on the fill for all 6 accents in
    Light and Dark (screenshots of each). Accent rows have their own "Accent Color" section; at
    accessibility sizes Settings' menu rows put the value under the title. The lock cover's Dark
    look is checked on the device (HANDOFF step 11): the simulator has no passcode to lock with.
  - Found while testing (pre-existing, separate fix next): after Add → Cancel from a pushed More
    screen, going back left More's rows unable to open.

- **2026-10-09 · "Already saved" note at large text sizes.** Sign-off NIT: at accessibility
  Dynamic Type sizes the keyboard-bar note shared a row with Next and the hide button and was cut
  off. At those sizes it now gets its own line above the buttons (UI test at Accessibility XL).

- **2026-10-09 · Receipt photos are deleted only when nothing uses them (GR-7).** PM: before the
  icon, because a bug there loses the user's receipts. The entry form's file bookkeeping moved to
  `FinanceCore.ReceiptFileOwnership` (tested); every delete (entry Cancel/Save, swipe/detail/review
  delete, clear sample data) goes through one `ReceiptStore.deleteUnreferenced`, which keeps an image
  another saved transaction still uses and deletes nothing if the store can't be read. No
  user-visible change.

- **2026-10-09 · v0.3 store fixture now, before the app icon.** PM: the user is about to put real
  household data on 0.3, and 0.3 added stored fields (owners, partner name, twice-a-month rules);
  without a real 0.3 store in the gate, the next release could lose them unnoticed. The icon is not
  a user blocker. Fixture written by the 0.3 code in a worktree; typed manifest from a reopened
  store; GR-1 checks household data reads back as entered. Data safety only, no user-visible change.

- **2026-10-09 · Backlog 1 — "already saved" warning.** Scanning the same receipt twice, or typing a
  paycheck that a recurring rule already created, made a silent duplicate that skews every total.
  `FinanceCore.DuplicateFinder`: same type (not transfers), same amount (compared at 4 places:
  stored amounts carry REAL noise), same merchant ignoring case/spacing (never an empty one), same
  day. New entries only: a line under the merchant "Already saved on Oct 9 in Cash. Save only if
  this is another one." It never blocks Save and asks nothing (calm; two coffees on
  one day are real). No schema change.
  - Sign-off fixes: with the keyboard up on the amount the line sat under the keyboard, so the
    keyboard bar carries a short "Already saved on Oct 4" (not while typing the merchant: the full
    line is in view then). The line names the account ("in Sam's Visa": with the person filter on it
    may be another person's) instead of repeating amount and merchant; the year shows when it isn't
    this year; VoiceOver announces it once. A partner's matching entry counts (one joint receipt
    logged by both is the household double count).
  - Known limits (backlog 3): "Mark paid" on a remind rule and the Log Expense shortcut don't go
    through the form, so they don't warn; straight vs curly apostrophes ("Joe's"/"Joe’s") don't match
    (same as the merchant chips).

- **2026-10-09 · Backlog 1 — income starts as Salary.** A new income landed as "Uncategorized"
  (typed income with a new payer, every new income rule), so every paycheck needed a trip into the
  picker. `FinanceCore.CategorySuggester.incomeDefault`: the user's most-used active income
  category, else the seeded Income > Salary. It is a guess like any other (sparkle; typing,
  picks and saved data win; history of that payer wins over it). Entry form: choosing Income
  fills it even before a merchant is typed; switching back to Expense removes it. Recurring editor
  (new rules only): choosing Income fills it with a "Suggested for income" footer; switching away
  removes it; a user's pick is never replaced. Keyword guesses stay expense-only (an "Amazon"
  paycheck is still not Shopping).
  - Sign-off fixes: never when **editing** (fixing a typo in an uncategorized income's payer must
    not make it Salary). The recurring editor follows the payer's income history as the entry form
    does, and re-checks as the merchant is typed; a pick in its picker is the user's.
  - PM decision (refunds): income from a payer the user has only paid (e.g. a "Target" refund) gets
    **no** default — Salary there would inflate pay in reports. Cost: the first paycheck from a
    company the user also shops at ("Amazon") needs one pick; after that its history decides.
  - Follow-up (re-review NITs): in the recurring editor an explicit "None" pick is final too; the
    footer says "Last used for this payer." when the payer's history decided; history is mapped once
    per data change, not per keystroke.
  - Found while testing: tapping the merchant while the keyboard was down (the usual path after
    choosing Income) left the "Suggested category" line under the keyboard bar; the merchant section
    now scrolls up again once the keyboard is shown (UI test checks the line is not covered;
    negative control proved the check fails without the fix).

- **2026-10-09 · GR-1 + GR-2 enforced.** Real v0.2 store (written by the v0.2 code in a worktree)
  is a fixture; the gate opens a copy with the current build and compares every field of every
  record, and runs the launch path (seeding + recurring) which may only add. The schema tripwire
  fails on any stored-model change until reviewed. Both proven to fail with negative controls.

- **2026-10-09 · User feedback: categories fit the type.** "Income showed Groceries and every
  other category." `FinanceCore.CategoryScope`: for Income the picker shows the Income group (and
  any group the user has used for income); for Expense it hides the Income group (unless used for
  expenses). The rest is one folded "Other categories" row; a selected category is always shown.
  No schema change (uses group names + history) — data-safety first. Recurring editor: fitting
  groups first, then a divider.

- **2026-10-09 · Guardrails PM.** User: AI agents can write bad code or take destructive actions;
  we must never lose or overwrite client data; add a "Guardrails PM" whose tests form a gate,
  as the last priority. PM: agreed; charter in `GUARDRAILS.md`. Pulled GR-1 (migration from a real
  previous-build store) and GR-2 (schema tripwire) forward, because the user is about to put real
  data on the phone and the first upgrade is the riskiest moment.

- **2026-10-08 · Iteration 3b — a household on one phone.** The user tracks their wife's spending
  and income too, on their own phone (no sync needed; confirmed by the user).
  - User proposed "Self / Spouse / Combined" per transaction. PM decision: **owner per account**
    (`Account.owner`: Me / Partner / Joint) instead — zero extra taps per entry (low friction), and
    "combined" is a *view*, not an owner. A per-transaction override is out of v1 (add only if real
    use needs it).
  - One app-wide filter **Everyone · Me · <Partner>** (`FinanceCore.PersonFilter`) on Dashboard,
    Transactions, Reports (and the category drill-down). A transaction belongs to its account's
    person; a transfer shows if either side is theirs; Joint shows only under Everyone. Budgets
    stay household-wide. The filter appears only once some account is the partner's or joint: a
    single user never sees it. It always shows the name as text ("Sam ⌄"), so one person's numbers
    can't be read as everyone's.
  - Partner's name in Settings → Household; "Belongs to" in the account editor; account rows say
    whose they are. Backups carry `owner` and `partnerName` (older backups load as "me").
  - Sync stays out (tenet): the partner can't enter on their own phone; CSV import is the path.
  - Sign-off fixes: the Dashboard accounts card shows only the accounts in view ("Accounts · Sam");
    the review queue follows the filter (its count matched only Sam's); Budgets, Recurring and
    Accounts say "Shown for everyone in the household" while a person filter is on; a person with
    no transactions gets an empty state explaining how transactions count for them; "Belongs to"
    is a quiet menu row (footer explains the partner filter and that Joint shows under Everyone).
  - Recurring detection recognises twice-a-month pay (dates on two days of the month, weekend
    paydays moved; the most common day per group) before biweekly — but gaps that are all exactly
    14 days are always biweekly (a few weeks of biweekly pay also sits on two days of the month;
    a sweep test covers every start day with 4–8 payments); semi-monthly dates are computed per window (fast for
    old rules); the editor needs two different days and says "day", not "payday", for expenses.
  - Iteration 3 signed off 2026-10-08 (gate green twice). Detector: with fewer than 5 dates,
    14±1-day gaps also count as biweekly (holiday-shifted payday).
  - Backups are schemaVersion 2 (0.2 apps refuse them clearly instead of failing to decode).
  - Found while testing: the recurring and account editors had no way to close the decimal pad.
    Both now get the hide-keyboard bar (`.keyboardHideBar()`), and a scroll dismisses it too.
- **2026-10-08 · Iteration 3c — one way to add.** Removed the "+" from Dashboard and Transactions:
  the Add tab is always there (empty states keep their guiding button). Dashboard scan caption now
  plain secondary (contrast) and mentions the category. Budgets header says "Spent in budgeted
  categories" (it never was total spending).

- **2026-10-08 · Iteration 3a — twice-a-month pay.** The user's partner is paid on the 15th and
  the last day; the app had weekly/biweekly/monthly only (two monthly rules was the workaround).
  New `Frequency.semiMonthly(firstDay:secondDay:)`: two fixed days per month, 31 = last day, each
  clamped to the month (Feb 28/29), a day colliding in a short month gives one date, the start
  month's earlier day is skipped. Editor: "Twice a month" with First/Second payday pickers,
  defaulting to the 15th & last day (the most common US payroll). Label: "Twice a month (15th & last day)".

- **2026-10-08 · Iteration 2 — categories for first-time merchants.**
  - Problem: a receipt or a typed merchant with no history landed as "Uncategorized", so the
    fastest path still needed a trip into the category picker.
  - `FinanceCore.CategoryGuesser`: on-device keyword rules keyed to the default category names
    (merchant words weigh 3, receipt-text words 1, minimum 2 so one stray word on a receipt can't
    decide). History always wins over a guess. No learning state, no network.
  - Receipts: the guess fills the category like any other receipt value ("Filled … and category").
  - Typing: the category follows the merchant as a *suggestion* until the user picks one; clearing
    the merchant clears it. A picked, chip-filled or receipt-filled category is never replaced.
  - Visibility (principle 4/5): while typing, a "Suggested category" line sits under the merchant
    and the merchant section scrolls to the top on focus, so chips and the guess are above the
    keyboard; afterwards a sparkle in the category row marks the guess.
  - Sign-off fixes: keyword guesses are for **expenses only** (an "Amazon"/"Delta" paycheck is not
    Shopping/Travel; history still applies to income); one `FinanceCore.CategorySuggester` decides for
    both typing and receipts; phrase matches outweigh single words and rules run specific → general
    ("Costco Gas" → Gas, "Uber Eats" → Restaurants, "Delta Dental" → Healthcare); generic words
    ("table", "water", "power") count on receipts only. Only the user's typing suggests (not the
    app's own writes). A receipt's keyword guess carries the sparkle too. Removing a receipt restores
    a typed suggestion as a suggestion. A guess's sparkle ("is a guess") is separate from "follows
    the merchant" (only typed suggestions): retyping the merchant never replaces a receipt's category.
    History counts only transactions of the same type; numbers on receipts are never evidence.
  - A swipe-down no longer throws away a half-entered transaction: once anything was typed or
    picked, the sheet only closes through Cancel (or Save).
  - Small phones: on the amount's decimal pad the keyboard bar has a text "Next" (to the merchant), because
    on an iPhone SE the merchant field sits under the keyboard. Navigation, not a second commit.

- **2026-10-08 · Iteration 1 — entry form and receipts.**
  - Removed the keyboard "Done" text button: it read like a second Save. Save is the only commit
    button. The keyboard bar keeps a small hide-keyboard icon (sign-off finding: the decimal pad has
    no return key, and drag-to-dismiss is not discoverable or reachable with VoiceOver/Switch
    Control); a scroll also dismisses it.
  - One receipt entry point per form: a "Scan Receipt" row directly under the amount (visible with
    the keyboard up). Removed the toolbar camera icon and the "Attach Receipt" row at the bottom.
  - Receipts fill the form by default (`FinanceCore.ReceiptAutofill`): every field the user hasn't
    typed or picked in this session (amount, merchant, date, category and account from that merchant's
    history). Defaults the form chose itself (today, last-used account) are replaced.
  - Editing a saved transaction never changes values silently: attaching a receipt offers
    "Use Receipt Values (amount, date…)" listing exactly what would change.
  - Replacing a receipt first undoes what the old one filled; removing a receipt undoes its fills
    (it was usually the wrong receipt). Fields the user edited are never touched. Dates compare by
    day, merchants without case, so a same-day receipt doesn't claim to change the date.
  - Dashboard "Scan Receipt" opens the same entry form with the capture already open (one flow, one
    fill logic). Cancelling that first capture closes the form — the user changed their mind.
  - After a scan the keyboard stays down so the filled form is visible for checking.
  - Tooling: UI-test harness with screenshot export, receipt photo fixtures with real OCR, a full
    `scripts/verify.sh` gate, and this file + `AGENT_GUIDE.md` for agent-driven development.

## Backlog (ranked; top = next)

1. App icon artwork (no artwork yet; App Store blocker, not a user blocker).
2. Duplicate warning outside the form: "Mark paid" (`RecurringProcessor.markPaid`) and the Log
   Expense shortcut's dialog; fold apostrophes/diacritics in `MerchantSuggester.normalize` (chips too).
3. Values import, sample data (deliberate for P2b, revisit with real use): a sample value equal to
   the file's stays a sample value (it is "already there"; it isn't marked as yours); the preview's
   summary / header / footer keep the "yours" wording while a sample row says "Sample".
- **Last: Guardrails PM program** (last, user decision 2026-10-09): an independent Guardrails PM agent
    audits every destructive path, writes GR requirements, builds the tests, and owns the data-safety
    gate (G1–G5) that every change must pass. Charter: `GUARDRAILS.md`.

