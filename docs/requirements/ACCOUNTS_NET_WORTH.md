# Requirements — Accounts and net worth (institutions, balance updates, history, debt, screenshots)

> **Status 2026-10-24 — approved, in progress:** A1 "See the trend" built; A2 "Correct any balance"
> built (awaiting sign-off, Guardrails review and fixture v0.6; as built and the ACC-17 decision:
> `PRODUCT.md`); A3 built and committed (generation 7); A4 "From a screenshot" built 2026-11-03
> (generation 8 — lead PM decision, §6; as built: `PRODUCT.md`), awaiting reviews and fixture v0.8.

Status: **approved by lead PM 2026-10-23 (after one revision)** · Author: feature PM (requirements only,
no code) · Lead PM decisions and the Guardrails findings B1–B3, N4–N9 are in §15.
Builds on: `PORTFOLIO.md` (values, holdings — the model this doc generalises), `IMPORT.md` (I2/I3
balance hooks), `GUARDRAILS.md` (GR-1, GR-6, GR-8, GR-11, GR-13), `DATA_FORMAT.md` (backup v4).
Out of scope here (quick-fix iteration **F1**): Dashboard compaction, sorting, totals, "as of"
wording, dollar signs, app icon, the reported bug.

User feedback from real use (verbatim, 2026-10-22/23):

> 1. "I think brokerage should be an option regardless unless it's cash. If I say checking, I need to
>    be able to select Chase. If it's investment, then it's Wells Fargo, Robinhood etc. It can be
>    optional though."
> 2. "Brokerage addition is confusing. If I want to add stocks in Wells Fargo, I select investment and
>    brokerage. But I would expect to say brokerage name or something too."
> 3. "Cash and credit should also have update values. How about we make it an edit button on both of
>    these widgets instead? I think this page also needs nice charts and graphs. Mainly over time how
>    the net worth has changed."
> 4. "Are we storing all values without overwriting so that we can show nice charts?"
> 5. "How can I track debt like mortgage?"
> 6. "Let them upload screenshots wherever applicable. Like bank account, trading account."

Reading of the feedback (feature PM): the user now uses the app daily with real accounts and wants
the Accounts page to be **the place where the household's net worth lives**: every account named
the way the bank names it, every balance correctable in one step without faking transactions, debts
and the house counted, a chart that shows the trend, and the least typing possible — a screenshot
of the bank app instead of retyping a number.

**Delivery (approved, §8, §15):** A1 "See the trend" (charts, read-only) → A2 "Correct any balance"
(balance updates for every non-investment account, Update on both Dashboard cards; store generation
6) → A3 "Name it like the bank; add debts and the house" (Bank / brokerage, Loan and Property types
— the property change; generation 7) → A4 "From a screenshot" (on-device reading of a balance screen). Later:
balance history from files (with Import I2), positions from screenshots (recommend never).

---

## 1. Problem — what the code does today

| Fact (code at `e36c1f3`) | Consequence for the user |
|---|---|
| `Account` has `name`, `type` (`checking/savings/creditCard/cash/investment/other`), `investmentKindRaw` (`Domain/Account.swift`, `Domain/Types.swift`). No institution. Kind labels: "Brokerage", "401(k) / 403(b)", … (`Shared/Styling.swift`). | "Brokerage" is both the place (Wells Fargo) and the kind of account (taxable). The user picks Investment → Brokerage and still has nowhere to say *Wells Fargo* except the name. Feedback 1 and 2. |
| Only `type == .investment` is value-tracked (`Account.isValueTracked`). Every other balance = `openingBalance + income − expense ± transfers` (`Balances.balances`). | A checking or card balance that is off by $42 can only be fixed by editing the **opening balance** (rewrites the whole past) or by logging a fake expense/income (pollutes spending, budgets, reports). Feedback 3. |
| `ValuationRecord` is keyed by `accountId` and is not limited to investment accounts; values on a non-investment account are kept and ignored ("N values are kept but not used while the type isn't Investment", `AccountEditorView`). `ValuationService.record` refuses negative values. | The storage for dated balances already exists; it needs a rule for non-investment accounts and a sign rule (a card or loan balance is negative). |
| Net worth over time exists only in **Reports → Net worth** (`Reports.netWorthOverTime`, `NetWorthChart`). The Accounts page and the Dashboard show one number (`AccountListView`, `DashboardView.accountsCard`). | The chart the user asks for exists but is two screens away; the user did not find it. |
| `netWorthOverTime` drops archived accounts from **every** month and counts every account's opening balance in **every** month, also months before the account existed (`Reports.accountBalancesOverTime`). | The past changes when the user archives a closed account; an account added today with a $10,000 opening balance makes net worth "two years ago" $10,000 higher. A chart built on this would be wrong. |
| No liability or property type. Sample data logs "Mortgage" $2,150 as an **expense** (Housing > Mortgage) from checking (`SampleData.swift`); the seeder has a "Mortgage" category. | A mortgage can't be in net worth; the house can't either. Feedback 5. |
| Receipts are read on device: `OCRService.recognizeText` (Vision, no network) + `ReceiptParser`; `PhotosPicker` already used (`ReceiptCaptureView`). | Reading a balance screenshot needs a new parser, not new technology. Feedback 6. |
| `AccountRecord.accountType`'s setter and `update(from:)` write `typeRaw` from the enum; an unknown raw value reads as `.other` (`DomainMapping.swift`). Backups decode `type` strictly as `AccountType` (`BackupCodec.WireAccount`). | A new `AccountType` case is a data-safety change: older readers fail on it (backup) or rewrite it to `other` on an unrelated edit (store). See §6. |

## 2. "Are we storing all values without overwriting?" — the precise answer

What is kept **today** (code at `e36c1f3`):

| Data | Stored? | Overwritten when | Chart consequence |
|---|---|---|---|
| Investment values (`ValuationRecord`) | **Yes**, one per account per day, kept until the user deletes it | A second value for the **same day** replaces that day's value in place (same id, `updatedAt` moves; PORT-9, PORT-GR-11): the earlier same-day number is not kept. Editing a value row (PORT-13) replaces its value/date/note. A values import replaces a differing value only with the user's per-row choice (GR-14). | Investment history is real, at day resolution. |
| Holdings (`HoldingRecord`) | Yes, per value | A positions re-import of the same day replaces that day's holdings set (GR-12). | — |
| Checking / savings / card / cash / other balances | **No.** Never stored. Computed from `openingBalance` + transactions on every screen. | The opening balance is one number: changing it (editor, or the import's "Keep today's balance") moves **every past balance**; editing or deleting a transaction moves every balance after it. | The past is recomputed from today's data. Nothing to "overwrite", but also no record of what the bank said. |
| Net worth | **No.** Never stored. `Reports.netWorthOverTime` recomputes month ends. | Archiving an account removes it from every past month (§1). | The past chart changes with today's edits. |

**Answer for the user:** "Partly. Investment values are kept, one per day, and nothing is deleted
unless you delete it. Bank, card and cash balances and net worth are not stored at all — the app
works them out from your transactions every time, so a fix to a transaction also fixes the past.
From A2 on, every balance you enter is kept the same way as investment values."

**Recommendation (decision D-1):** keep the design "store what the user tells us, derive the rest":
- Store **user-entered points** only (values, balance updates — one per account per day, A2).
- **Never store computed balances or net worth** (no automatic monthly snapshots). A stored computed
  number disagrees with the transactions as soon as the user fixes one, and then one of them is
  wrong. Derived history corrects itself.
- Keep "one per account per day; a same-day update replaces in place" (a chart of one day with two
  numbers is noise; the user is correcting today's number). No revision log (backups are the
  safety net; YAGNI).
- Fix the two derivation rules that make the past wrong (A1, ACC-4/ACC-5): an account counts from
  its **start**, and an archived account counts **until its last activity**.

## 3. Research summary (author's knowledge, no web; verify where it matters)

| App | Institution | Updating a manual balance | Debt / property | History | Lesson for us |
|---|---|---|---|---|---|
| Monarch | Institution + account name; type and subtype | "Update balance" with a date; balance history kept and editable | Loans (mortgage, auto, student) and "Real estate"/"Vehicle" (with value estimates) as account types; liabilities shown negative | Net worth chart, step between updates; balance-history CSV per account | Dated balance updates for every account type; liabilities negative (matches our credit-card sign). |
| Copilot | Institution logo + name | Manual balance updates | "Other assets" / loans | Net worth chart | Balance-only updates suffice for manual accounts. |
| YNAB | Account name only | **Reconcile → adjustment transaction** | Loan accounts with interest settings (since 2023) | Net worth report | Adjustment transactions show up in the transaction list and reports; users complain. Avoid. |
| Empower | Institution | Manual balance edits | Mortgage + home value (Zillow feed) | Strong net worth chart | Home value without a feed = the user's estimate with a date. |
| Spreadsheets / Kubera | Row per account | Paste a number monthly | Rows for house, mortgage | Month-end columns | The monthly ritual is "one screen, every number, one Save" (= Update Values). |

Take-aways: (1) a **dated balance update** is the universal manual primitive; (2) liabilities are
negative balances in net worth; (3) never fake money movement to correct a balance; (4) a net worth
chart is the expected payoff of entering numbers.

## 4. Scope

**In:** institution field and the account form (§5.1); balance updates for every non-investment
account (§5.2); balance history per account and net worth over time on Accounts + Dashboard (§5.5);
Loan and Property types (§5.4); reading a balance from a screenshot (§5.6); every stored-schema
change and its safety (§6).

**Out:** live prices, bank linking, logos fetched from anywhere (tenet: no network); amortization /
interest calculation (§5.4 Q); positions from screenshots (§5.6, recommend never); Dashboard layout
compaction, sorting, totals, "as of" wording, currency symbols, icon, the bug (F1); multi-currency.

---

## 5. Model

### 5.1 Institution, account name, investment kind — one model, one form

Three different things, each answered once:

| Field | Question it answers | Examples | Stored | Required |
|---|---|---|---|---|
| **Type** | What kind of money is this? | Checking, Savings, Credit Card, Cash, Investment, Loan (A3), Property (A3), Other | `typeRaw` (exists) | yes |
| **Bank / brokerage** (institution) | Who holds it? | Chase, Wells Fargo, Fidelity, Robinhood, Rocket Mortgage | `institution` (new, A3), free text, "" = none | no; **hidden for Cash** |
| **Kind** | Which sub-type? | Investment: Taxable brokerage, 401(k) / 403(b), Traditional IRA, Roth IRA, HSA, 529 plan, Crypto, Other · Loan: Mortgage, Auto, Student, HELOC, Personal, Other · Property: Home, Vehicle, Other | `investmentKindRaw` (exists; the column now holds the sub-kind of investment, loan **and** property accounts — never renamed, GR-9) | only for those three types (default first item) |
| **Name** | What does the user call it? | "Chase Checking", "Sam's 401(k)" | `name` (exists) | yes, but **suggested** |

Form order (account editor, new and edit): **Type → Bank / brokerage → Kind → Name → Belongs to →
balance section**. Why: the user thinks "a Chase checking account", so the first two rows say that;
the name follows from them.

- **Bank / brokerage row** (not for Cash): a text field with suggestions under it while typing:
  first the institutions the household already uses (from other accounts, most used first), then a
  short built-in list in this order: Chase, Wells Fargo, Fidelity, Bank of America, Citi, Capital
  One, Charles Schwab, Vanguard, Robinhood, American Express, Discover, U.S. Bank, Ally, SoFi,
  Coinbase, E*TRADE, Merrill. Free text is always allowed (credit unions, mortgage servicers). No
  logos. Footer only when empty: "Optional — the bank, card issuer or brokerage that holds it."
- **Kind** label "Brokerage" becomes **"Taxable brokerage"** (label only; raw `brokerage` pinned,
  GR-8). This removes the clash with the brokerage *name*: "Wells Fargo" + "Taxable brokerage"
  reads as what it is. The row is titled "Kind".
- **Name suggestion**: while the user has not typed a name, the name field shows a suggestion built
  from institution + kind/type ("Chase Checking", "Wells Fargo Brokerage", "Fidelity 401(k)",
  "Rocket Mortgage" for a loan whose institution already says it) and Save uses it. Typing replaces
  it (the user's text is never replaced afterwards — principle 4). If the suggestion equals the name
  of an existing account (folded), it is not offered; the field says "You already have Chase
  Checking — add something, e.g. …1234." (Names stay matchable by imports, IMP/GR-14 rules.)
- **Existing accounts** keep `institution = ""` after the upgrade (never fill saved data silently).
  The editor of an account with an empty institution whose name **starts with** a known or used
  institution name shows one suggestion chip ("Chase?") under the empty field; tap fills the field;
  nothing is written until Save.
- **Type change to Cash** hides the row but keeps the stored institution (shown again if the type
  changes back); nothing is erased by a type change.
- **Uses of the institution** (A3): the row subtitle ("Chase · Checking · Sam"); the positions
  import's "Which brokerage?" lists FIRST the preset whose name equals the account's institution
  (folded: Fidelity, Schwab, Vanguard, Wells Fargo, Chase) — never applied without a tap (as built,
  A3 decision); the screenshot
  reader's account matching (§5.6). No grouping by institution (Q-7).

### 5.2 Updating a non-investment balance — balance update, not an adjustment transaction

**What "update balance" means:** "On day D the bank says this account's balance is B." It is a
**dated balance update**, stored like an investment value (`ValuationRecord`, one per account per
day), **not** a transaction.

| | Balance update (recommended) | Adjustment transaction (rejected) |
|---|---|---|
| Spending, income, budgets, review queue | Untouched | Polluted (or needs a new transaction type / hidden category — a wire change of `TransactionType` that every released backup reader refuses) |
| History | Past stays derived from transactions; the jump is visible and explained ("Not in your transactions: −$42.10") | A fake row in the transaction list, edited/deleted by accident, counted by imports' duplicate rules |
| Rewrites history? | No: transactions and opening balance untouched | No, but adds fiction |
| Storage | Existing entity, no new property (generation bump only, §6) | Existing entity, but new meaning for rows the user can edit |
| Consistency | Same rule as investments (PORTFOLIO §4.2): one concept, one sheet | Second concept |

**Balance rule (FinanceCore `Balances`, generalised):**
1. Every account may have **anchors**: its recorded points of the matching **family**:
   - *Value family* (investment accounts): `sourceRaw` = `manual`, `positionsFile`, `valuesFile`,
     `valueScreenshot` (A4) or any unknown source **not** starting with `balance` (today's rule:
     unknown = manual, PORT-GR-9).
   - *Balance family* (every other type): `sourceRaw` starting with **`balance`** — `balance` (typed,
     A2), `balanceScreenshot` (A4), `balancesFile` (later, with I2).
2. Balance at `asOf` = latest anchor of the account's family on or before `asOf`'s day + Σ
   transactions dated after that day; no anchor → the old formula (`openingBalance + flows`).
   An update "as of Oct 22" **includes** everything dated Oct 22 or earlier (as PORTFOLIO Q3).
3. Points of the other family are **kept and not used** — so the v0.4 fixture's "investment changed
   to checking that still has values" keeps exactly today's balance (stale investment values never
   start anchoring a checking account), and a checking account changed to investment doesn't turn
   its balance updates into market values. The editor footer counts both cases (ACC-14).
4. Sign: a balance update is the **balance** (same sign convention as `Balances`): a card or loan
   owing $1,203.10 is stored as −1,203.10. "What you owe" accepts a negative number (a credit
   balance): stored balance = **−owe exactly**, never −abs(owe) (owing −$25.00, i.e. a $25.00
   credit, is stored +25.00). Value-family points (investment) and property estimates stay ≥ 0
   (PORT Q11 unchanged); loans ≤ 0 is **not** enforced (an overpaid loan exists). (N7)
5. **One point per account per day per family** (Guardrails B1): every lookup that finds "the
   point of this day" — `ValueHistory.existing` / `upsert`, `ValuesImportPlan`,
   `PositionsImportPlan`, `ValuationService.stageImported` / `record` / `edit` (day clash) and the
   editor's counts — matches only points of the family being written or read. A point of the
   other family on that day is never updated, replaced, compared or counted (ACC-GR-16).

Examples (FinanceCore acceptance, Linux):
- E1 Checking opening $1,000, transactions −$400 → $600. Update $558 on Oct 22 → $558; history
  line "Not in your transactions: −$42.00". Expense $20 dated Oct 23 → $538.
- E2 Same, an expense $30 dated Oct 20 entered after the update → balance stays $558 (assumed
  included); the update's line becomes "Not in your transactions: −$12.00".
- E3 Credit card: purchases −$1,250, payment transfer +$500 → −$750. Update "owe $803.10" Oct 22 →
  −$803.10. Transfer +$803.10 from checking Oct 25 → $0.00; checking −$803.10; net worth unchanged.
- E4 Account investment with values, changed to checking → old formula (values ignored, kept); its
  balance equals the P2a build's to the cent (ACC-GR-2).
- E5 Two updates on Oct 22 (second typed later) → one point, in place ("Replaces $558.00 you
  entered for Oct 22").
- E6 Delete the only update → balance back to the old formula exactly (E1's $600).
- E7 Transfer Checking → Savings dated Oct 22, both accounts updated on Oct 22 → the transfer is
  inside both updates; neither moves.
- E8 (B1) An investment-family value and a balance-family update on the same account and day (an
  account whose type changed): `upsert` of a balance update replaces only the balance point; the
  value keeps its id, value and `updatedAt`; a values import of that day compares with the value
  only.
- E9 (N7) Card "What you owe" −25.00 (a credit) → stored +25.00; "What you owe" 803.10 → −803.10.

**Never silently rewrite history (ACC-GR-4):** an update writes one `ValuationRecord` and nothing
else: no transaction, no opening balance, no other account. The difference is information.

**Same-day timing note:** the rule is day-based (like investments and imports, which store noon).
"Available balance" in bank apps includes today's card swipes, so a purchase logged later the same
day is usually in it; the screenshot reader prefers "Available balance" for checking/savings (§5.6).

### 5.3 Where the difference shows

Account detail of every non-investment account with updates (A2): header "Balance $X" +
"Updated Oct 22 · incl. −$12.50 logged since" (as investments' "Value as of … · incl. … logged
since"); a **Balance updates** section, newest first, each row: date, balance, and the change since
the previous point split into "Logged" and a family label for the rest:

| Family / type | Label for the rest (`otherChange`) | Footer |
|---|---|---|
| Checking, savings, cash, other, credit card | "Not in your transactions" | "Differences are transactions the app doesn't have (or amounts that differ). Nothing is added for them." |
| Loan | "Interest and other" | "Interest, escrow and fees the app doesn't see. Payments you log as transfers to this loan are under Logged." |
| Property | "Change in value" | "Your estimates; the app doesn't look up prices." |
| Investment | "Other" (unchanged, PORT-12) | unchanged |

For the **first** update of a cash-flow account the comparison is with the balance the app had
for that day (opening + flows), so a first update already explains "Not in your transactions:
−$42.00". Rows are edited by tap and deleted by swipe with one confirmation (PORT-13 behaviour).

### 5.4 Debt and property

New `AccountType` cases (A3): **`loan`** ("Loan") and **`property`** ("Property"). Sub-kinds in the
existing `investmentKindRaw` column: `LoanKind` = `mortgage, auto, student, heloc, personal, other`;
`PropertyKind` = `home, vehicle, other`. Symbols: loan `house.and.flag`/`car`/`graduationcap`
by kind (developer picks SF Symbols), property `house.fill`/`car.fill`.

Why new types and not `other` + kind: the meaning (a liability, its sign, its labels, its section)
belongs to the type; `other` already means "ordinary account" in released data. A3 is a stored
change anyway (institution), so the cost — generation bump, fixture, backup v5 — is paid once (§6).

**How each counts in net worth** (Σ balances, unchanged definition):

| Type | Balance | Entered as | Sign in net worth | Section on Accounts |
|---|---|---|---|---|
| Loan (mortgage, auto, student, personal) | Latest "what you owe" update + transfers logged after it | "What you owe" (positive) | negative | **Loans** (subtotal) |
| Loan — HELOC | Same; draws are transfers HELOC → checking (owed grows), payments transfers in | "What you owe" | negative | Loans |
| Property (home, vehicle, other) | Latest estimate + transfers logged after it | "Estimated value" (≥ 0) | positive | **Property** (subtotal) |

Net worth row caption (A3): "Assets $A · Debts −$D" under the total, so a mortgage never hides in
one number; the sections show each subtotal. No "exclude home" switch (Q-5).

**Payments (recommendation D-2):** log the monthly mortgage/auto/student payment **as today: an
expense** (Housing > Mortgage; the sample data and seeded category already do this) from checking.
Spending and budgets keep showing what housing costs the household; the loan's owed amount follows
the statement ("Update"), and its history shows "Paid down $710" per statement. **Extra principal
payments** and HELOC draws/payments are **transfers** to/from the loan (they move it at once, and
are not spending). A new loan's editor footer says exactly this in one line: "Log your monthly
payment as you do today (an expense, e.g. Housing > Mortgage). Update what you owe from your
statement. Extra principal: log a transfer to this loan."

Worked example (acceptance, FinanceCore): Mortgage owes $312,400 (update Oct 1). Oct 5 expense
$2,150 Housing > Mortgage from checking → checking −$2,150, loan −$312,400, net worth −$2,150,
October spending +$2,150. Nov 1 update "owe $311,690" → loan −$311,690; history "+$710 · Logged
$0 · Interest and other +$710" shown as "Paid down $710"; net worth +$710. With a $1,000 extra
principal transfer on Oct 20 → loan −$311,400 at once; Nov 1 update $310,690 → Logged +$1,000,
rest +$710.

**Interest (decision D-3):** the app does not compute interest or amortization. Statements arrive
monthly; a computed balance between statements would be a guess shown as a fact ("wrong
suggestions are worse than none"). No rate, term or payment fields (no schema for them).

**New loan / property account editor:** instead of "Opening balance", **"What you owe" / "Estimated
value"** with **"As of"** (default today, ≤ today) — exactly PORT-3's "Current value / As of" —
saved together with the account as its first update (one save, `AccountEditing.create`).

### 5.5 History and charts — stored vs derived

| | Stored | Derived (pure FinanceCore, Linux-tested) |
|---|---|---|
| Per account | User points: values (investment), balance updates (others) | Balance at any instant (`Balances`), month-end series (`Reports.accountBalancesOverTime`) |
| Household | Nothing | Net worth at month ends + **now** (`Reports.netWorthOverTime`) |

Derivation fixes (A1; change past chart points only, never a current balance — ACC-GR-2):
- **Account start**: an account counts from the start of the day of its earliest of: first
  transaction (either side), first value/update, `createdAt`. Before that, it contributes nothing
  (today: its opening balance in every month, fiction).
- **Archived accounts**: count up to and including the month of their last activity (last
  transaction either side or last value/update), not after (today: dropped from every month). The
  current headline still excludes archived accounts (unchanged), so the chart's last point = the
  headline.
- **Now point**: the series ends with the current net worth at "now" (not the current month's
  end), equal to the headline.
- **Chart starts** at the month of the earliest account start. With fewer than 2 points: no chart,
  one line instead: "Your net worth chart starts in October 2026. Each month and each balance
  update adds to it."
- An archived account whose balance was **not zero** at its last activity drops out of the chart
  after that month: the chart shows a step down by that balance. Reports' Net worth footer says so:
  "Archived accounts count until their last transaction or balance update." (N4)
- **One-time change of past totals (N4):** A1 changes past month-end totals once (start and archived
  rules). Reports → Net worth shows a caption until the user has seen it once (device-only
  UserDefaults flag, pinned, GR-9, not in backups): "Past months now count each account only from
  its start, and archived accounts until their last activity." The decision is logged in `PRODUCT.md`.
- **One derivation (ACC-GR-18):** Reports → Net worth and Account balances, the Accounts page chart,
  the Dashboard sparkline and the account detail chart all call `Reports.netWorthOverTime` /
  `Reports.accountBalancesOverTime` — no second implementation.

Where charts show:
- **Accounts page** (A1): under the Net worth headline, a line chart of the last 12 month-ends +
  now (or since the start if shorter), points marked, y-axis in the app currency; under it, always
  in text: "Up $12,400 since Oct 2025" / "Down …" / "No change since …" (text, not colour only —
  principle 6). Tap → Reports → Net worth (periods live there; no range picker here: one control
  fewer).
- **Dashboard Accounts card** (A1): the Net worth row gets the same text line ("Up $1,240 since
  Sep 30") and a small sparkline (no axes, decorative for VoiceOver; the text carries it). Follows
  the person filter like the rest of the card. No new card id (no layout change, GR-9 pins).
- **Account detail** (A1 for all accounts): "Balance over time" chart of that account (12
  month-ends + now; points with a user value/update drawn filled, derived ones hollow) above the
  history list.
- Swift Charts (`import Charts`, Apple framework, already used by Reports): no dependency added.

### 5.6 Reading a balance from a screenshot (A4)

Flow (one entry point per sheet, visible with the keyboard up): the Update Balances / Update
Values sheet and the new-account balance section get a **"Read from a screenshot"** row at the top
→ `PhotosPicker` (images only; no photo-library permission needed) → "Reading…" (on device:
`OCRService.recognizeText`, Vision, no network) → FinanceCore **`BalanceScreenReader`** (pure,
Linux-tested with OCR line fixtures) → the sheet's fields are **filled as guesses** with the
receipt pattern: "Filled 2 balances from the screenshot. Check before saving." and a sparkle on
each filled field; nothing is saved until the user taps Save. Never a silent value.

Rules (`BalanceScreenReader`):
- Candidates = amounts (`$4,512.20`, `-$803.10`, `$803.10 CR`, `(1,203.10)`) next to a **balance
  label** on the same row or the row above. Preferred labels by type: checking/savings "Available
  balance" (then "Current/Present balance", "Balance"); credit card "Current balance" (then
  "Statement balance"); investment "Total value", "Account value", "Total balance", "Balance",
  "Portfolio value"; loan "Principal balance", "Unpaid principal balance", "Current principal" (then
  "Payoff amount" as a candidate only); property "Zestimate", "Estimated value", "Home value".
- **Never filled**, even as a guess: "Available credit", "Credit limit", "Minimum payment",
  "Payment due", "Amount due", "Buying power", "Cash available to trade/withdraw", "Today's
  change"/"Day's gain", "Escrow balance", "Rewards", percentages. They are not balances.
- **One account (opened from an account or a one-account sheet):** fill only when exactly one
  candidate carries that type's best label; otherwise show the candidates as one-tap chips ("Available
  balance $4,512.20 · Present balance $4,600.00") and fill nothing.
- **Several accounts (batch sheet):** a candidate fills a row only when its row text contains a
  last-4 (`…1234`, `(...1234)`, `x1234`, `ending in 1234`) that appears in exactly one account's
  name **or** its folded label equals exactly one account's name (IMP-9's "unique last-4 in an
  account name" rule). Everything else is listed under "Also on the screenshot" with an account
  menu ("Choose account"), never pre-chosen.
- **Date:** a date shown on the screen next to "as of"/"updated"/"balance as of" fills the sheet's
  date as a guess; else today. (The image's file date is not trusted: screenshots are often
  saved/forwarded later.)
- **Sign:** the type decides (owed amounts stored negative); a `CR`/minus on a card means a credit.
- **Kept:** only the confirmed numbers, with `sourceRaw` `balanceScreenshot` / `valueScreenshot`
  (history row "From a screenshot"). The image, the OCR text and any account number are **never
  stored** (no file write, no `ocrText`; ACC-GR-12) — the screen often shows full account numbers.

Which screens are realistic:

| Screen | Realistic? | Why |
|---|---|---|
| Bank app account list (Chase, Wells Fargo, BofA): name, "…1234", one balance each | **Yes** (batch) | One labelled amount per row; last-4 present |
| One account's detail (checking, savings, card) | **Yes** | One "Available/Current balance" |
| Brokerage/401(k) summary (Fidelity, Schwab, Vanguard, Robinhood account page) | **Yes** | One "Account value"/"Total value"; Robinhood's large unlabeled number on Home → chips only |
| Mortgage servicer (Rocket, Mr. Cooper), auto/student loan app | **Yes** | "Principal balance" |
| Zillow/Redfin estimate | **Yes** (property) | One labelled estimate |
| Positions / holdings lists | **No** (Q-9) | Scrolls over several screenshots, truncated names, rounded shares; holdings must be exact text (P2-GR-8) and files exist (positions CSV) |
| Photos of paper statements, PDFs | Not targeted | Perspective/glare; PDFs are files (Import says what to do) |

---

## 6. Data and storage impact — every stored change and the smallest safe path

| Iteration | SwiftData schema (`schema.txt`) | `storeGeneration` (GR-13) | Fixture (GR-1) | `backup.json` | Wire pins (GR-8) | An older build (gen 5: P2a … I1b) on the new store / backup |
|---|---|---|---|---|---|---|
| **A1** charts | none | 5 (unchanged) | none | v4 (unchanged) | none | n/a (writes nothing) |
| **A2** balance updates | no property change — reuses `ValuationRecord`; new `sourceRaw` value `balance` (listed in `schema.txt`'s enum raw values, N6); negative values allowed for the balance family | **6** (lead PM, Guardrails B3: stored data gains a meaning older builds don't know) | **v0.6** from the committed A2 code (ACC-GR-19) | v4 (unchanged): valuations already carry `source` verbatim and money strings with any sign | `balance` raw value; the "`balance` prefix = balance family" rule | Gen-5 builds **refuse** the store (GR-13 message, nothing changed). A v4 backup from A2 restored by a gen-5 build keeps every balance update verbatim and ignores it (old-formula balances) — proven in-build and **measured once** (ACC-GR-14). |
| **A3** institution, Loan, Property | **`AccountRecord.institution: String = ""`** (one property) + new enum raw values | **7** (`schema.txt` header + constant) | **v0.7** from the committed A3 code (ACC-GR-9) | **v5**: account key `institution` (absent = ""), `type` may be `loan`/`property`, `investmentKind` may hold a loan/property kind | `AccountType` + `loan`, `property` (appended; the six existing unchanged); `LoanKind`, `PropertyKind` raw values; backup key `institution` | Gen-5 and gen-6 builds **refuse** the store (GR-13 message, nothing changed) and refuse a v5 backup ("update the app"). Pre-gen-5 builds (0.3, 0.4/P1, P2a before GR-13) would drop `institution` and read loans as Other — can't be fixed retroactively; HANDOFF "back up first" covers it. |
| **A4** screenshots | no property change; `ValuationRecord.sourceRaw` gains `balanceScreenshot`, `valueScreenshot` (in `schema.txt`'s `Enum ValuationSource` line) | **8** (lead PM 2026-11-03: a new stored raw value always bumps, ACC-GR-9) | **v0.8** from the committed A4 code (separate agent) | v5 (unchanged): sources verbatim | `balanceScreenshot`, `valueScreenshot` | Gen-7 and older builds with the marker **refuse** the store (GR-13 message, nothing changed). Read anyway, both keep their family (prefix rule) and show as typed points. |

Why this is the smallest safe path:
- **No new entity**: balance updates are `ValuationRecord`s — every existing guardrail (one per
  day, delete only by id / restore / erase / Clear sample data, backup v3+ fields, G5 allow-list
  for `ValuationRecord` deletes, sample scope, precision) applies unchanged.
- **The family is in `sourceRaw`, not a new column**: A2 adds no property and needs no migration
  step; the family rule (§5.2) keeps every released number exactly as it is. A2 still **bumps the
  generation to 6** (lead PM, B3): the stored data gains a meaning older builds don't know, and a
  refusal is the calm, lossless answer; ACC-GR-14 proves an older build would not lose them anyway.
- **One property change (A3)** carries both the institution column and the new type raw values: one
  migration step, generation 7, one fixture (v0.7), one backup version (v5).
- **Enum raw values are part of the approved schema (N6)**: `typeRaw` and the other enum columns are
  `String`s, so a new raw value never moved `schema.txt`. From A2 on, `schema.txt` lists the raw
  values of every stored enum and source set (`AccountType`, `TransactionType`, `AccountOwner`,
  `FrequencyUnit`, `RecurrenceMode`, `InvestmentKind`, `LoanKind`, `PropertyKind`, `HoldingKind`,
  valuation sources); any change fails `SchemaTripwireTests` with "STORED SCHEMA CHANGED — bump
  storeGeneration" (ACC-GR-9).
- **No silent fallback** (ACC-GR-10): today `AccountRecord.update(from:)` writes `typeRaw` from the
  domain enum, so an account whose raw type this build doesn't know (read as `.other`) would be
  rewritten to `other` by an unrelated edit. A3 fixes this as its **first step, before any loan or
  property is written** (N5): `toDomain` keeps the raw value, and `update(from:)` and the
  `accountType` setter write `typeRaw` only when the Type picker changed (as PORT-GR-9 does for
  kinds). GR-13 already stops newer stores reaching older builds; this is future-proofing for the
  next type.

---

## 7. UX per screen

### 7.1 Accounts page (More → Accounts)
- Top: Net worth headline + (A3) "Assets · Debts" caption + (A1) chart + change text (§5.5).
- Sections: **Cash & credit**, **Investments**, (A3) **Property**, **Loans**, each header with its
  subtotal and (A2) a trailing **Update** button (icon + the word "Update"; one per section, opening
  the sheet for exactly that section's non-archived accounts). Investments' existing "Update Values"
  row becomes its header button (one way per section; existing id `accounts.updateValues` moves with it).
- Rows (A3): "Chase · Checking · Sam" subtitle; value-tracked and updated rows keep "as of Oct 22".
- Footer copy updated: "Add any account with +. Keep balances current with Update — from your
  statement or a screenshot (A4). Values stay on this iPhone."

### 7.2 Dashboard
- **Accounts card** (A2): header trailing **Update** → Update Balances for every non-investment,
  non-archived account **in view** (person filter), grouped Cash & credit / Property / Loans.
  (A1) Net worth row: sparkline + change text.
- **Investments card** (A2): header trailing **Update** → Update Values (the in-card "Update Values"
  row is removed; id `dashboard.updateValues` moves to the header button).
- Header buttons show text, not only an icon (learning: toolbar labels render icon-only). Coordinate
  placement with F1's compaction; F1 owns spacing, this doc owns that both cards have it.

### 7.3 Update Balances sheet (A2; `ValueUpdateSheet` generalised — one component, two titles)
- One **As of** date for the batch (≤ today), one empty field per account (no prefill, PORT Q10),
  above each field: "In the app: $4,512.20" (cash-flow) / "You owe $803.10 in the app" (card, loan)
  / "Last: $X on Oct 1" (investment, property). Field titles: "Balance", "What you owe", "Estimated
  value", "Value".
- After typing: "Not in your transactions: −$42.10" (cash-flow) or "Replaces $X you entered for
  Oct 22" (same day). Both above the field (keyboard up).
- Save writes only rows with a number, one save, all or nothing (ACC-GR-3). Minus allowed in
  "Balance" (overdraft) and "What you owe" (a credit: stored = −owe exactly, §5.2 rule 4); not in
  "Value"/"Estimated value".
- Hide-keyboard bar only (no Next), as Update Values. (A4) "Read from a screenshot" row on top.

### 7.4 Account editor (A3)
- §5.1 order; Bank / brokerage row with suggestions; name suggestion; Kind for Investment, Loan,
  Property; new Loan/Property: "What you owe"/"Estimated value" + "As of"; new Investment unchanged.
- Footer (type change across families, A2): "3 values are kept but not used while the type isn't
  Investment." / "2 balance updates are kept but not used while the type is Investment."

### 7.5 Account detail (A1 chart; A2 history for every account)
- Header §5.3; "Update Balance" button (A2) for every non-archived non-investment account (as
  "Update Value" for investments); "Balance over time" chart (A1); "Balance updates" list (A2);
  transactions (unchanged).

### 7.6 Reports
- Net worth / Account balances use the A1 derivation fixes; footer adds "Balances you entered are
  used; between them, logged transactions change the balance." (A2).

---

## 8. Iteration plan (ranked: smallest valuable slice first)

| # | Name | Delivers (user words) | Requirements | Data risk | Why this rank |
|---|---|---|---|---|---|
| **A1** | See the trend | "My net worth over time, on the Accounts page and the Dashboard; each account's balance over time; the past no longer changes when I archive or add an account." | ACC-1…ACC-8 | **None stored** (read-only; derivation changes past chart points only) | Answers "nice charts" in days, from data the user already has (investment values + transactions). No Guardrails migration review. |
| **A2** | Correct any balance | "Update on both Dashboard cards; type what the bank says for checking, savings, card, cash; the app shows the difference and keeps every update." | ACC-9…ACC-18, ACC-37 | No property change; new rule over an existing entity; negative values; **generation 6, fixture v0.6** | The daily friction (feedback 3) and the chart's real data points. Uses the existing value machinery. |
| **A3** | Name it like the bank; debts and the house | "Chase / Wells Fargo / Robinhood on every account; mortgage, car loan, house in net worth." | ACC-19…ACC-28, ACC-38 | The property change: generation 7, fixture v0.7, backup v5 | Two feedback items (1, 2, 5) share one migration. Needs A2's balance-family rule (loans/property are updated the same way). |
| **A4** | From a screenshot | "Pick a screenshot of my bank or brokerage app; the numbers are filled, I check and Save." | ACC-29…ACC-35 | None stored (image never kept) | Removes typing but depends on A2 (and A3 for loan/property screens). Needs real screenshots (Q-11). Can be built before A3 if those arrive first (cash-flow + investment screens only). |
| Later | Balance history from files | With Import I2/I3: Monarch balances (`Date, Balance, Account`) and bank files' running balance become `balancesFile` updates for **every** account type (preview, keep yours by default, GR-14 rules) → years of chart on day one. | specified with I2 | None (same entity) | Biggest chart payoff but belongs to the import work (IMP-11, IMP-38 hooks). |
| Never (recommend) | Positions from screenshots; computed interest | — | — | — | §5.6, D-3. |

---

## 9. Requirements — product

Tags: [A1] … [A4] = iteration.

| ID | Requirement | Acceptance |
|---|---|---|
| ACC-1 [A1] | Accounts page shows under the Net worth headline a net worth chart: last 12 month-ends + now (or from the chart start if shorter), points marked, currency y-axis; tap opens Reports → Net worth. | UI: sample data → chart present, screenshot; tap → Reports Net worth. |
| ACC-2 [A1] | Under the chart, always as text: "Up $X since <month year>" / "Down $X since …" / "No change since …" (signed with words, not colour only). VoiceOver reads the line; the chart itself is summarised (Swift Charts accessibility) or hidden. | FinanceCore: change text from a series; UI: label assertion. |
| ACC-3 [A1] | Fewer than 2 points → no chart; the line "Your net worth chart starts in <month year>. Each month and each balance update adds to it." | FinanceCore + UI on a fresh store with one account. |
| ACC-4 [A1] | **Account start**: in every derived series an account contributes from the start of the day of the earliest of its first transaction (either side), first value/update and `createdAt`; nothing before. | FinanceCore: account created Oct 1 2026 with opening $10,000 and no earlier rows → net worth Sep 2026 excludes it; imported rows from 2024 → counted from 2024. |
| ACC-5 [A1] | **Archived accounts** contribute to past points up to and including the month of their last activity, not after; current headline unchanged (excludes archived). | FinanceCore: closed card (last row Mar 2026, balance 0) archived → present Jan–Mar, absent Apr+; headline unchanged. |
| ACC-6 [A1] | The series' last point is **now** and equals the headline net worth (same filter). | FinanceCore + UI: last point label = headline text. |
| ACC-7 [A1] | Dashboard Accounts card: the Net worth row shows a sparkline and the ACC-2 text for the accounts in view (person filter). No new card id; the layout is unchanged (DASH-10). | UI: filter partner → text matches partner's series; `dashboardLayout` untouched (PreferencesNotRewrittenTests). |
| ACC-8a [A1] | One-time caption in Reports → Net worth and the archived-accounts footer line (§5.5, N4); `PRODUCT.md` decision line. The "seen" flag is device-only UserDefaults, pinned (GR-9), never in backups. | UI: first open shows the caption, the next doesn't; `PinnedLocationsTests` key. |
| ACC-8 [A1] | Account detail: "Balance over time" chart for every account (12 month-ends + now); points from a user value/update filled, derived ones hollow; text line as ACC-2. | UI screenshot on an investment and a checking account. |
| ACC-9 [A2] | **Balance updates** for checking, savings, credit card, cash, other: stored as `ValuationRecord` with `sourceRaw = "balance"`, one per account per day (`ValueHistory.upsert`), date ≤ today, rounded to cents, any sign. | FinanceCore upsert/normalize tests with negative values; app `ValuationService` tests. |
| ACC-10 [A2] | Balance rule §5.2 (families by `sourceRaw` prefix; latest anchor of the family + later transactions; else old formula; other family kept, unused) everywhere a balance shows (Accounts, Dashboard, detail, Reports, entry form's account balances if any, import previews). | FinanceCore E1–E7; PORTFOLIO §4.2 examples 1–9 still pass. |
| ACC-11 [A2] | Update Balances sheet §7.3 opened from: Dashboard Accounts card header (accounts in view), Accounts page section headers (that section), account detail "Update Balance" (one account). | UI: open from each; enter two of three; Save; rows show new balances and "as of" today. |
| ACC-12 [A2] | Dashboard Investments card: the Update Values row moves to the card header ("Update"); the header button is the only Update control on the card. Same on the Accounts page's Investments section. | UI: `dashboard.updateValues` is in the header; no second button. |
| ACC-13 [A2] | The sheet shows the app's current balance above each field and, once typed, "Not in your transactions: ±$X" or "Replaces $X you entered for <day>"; field titles by type (§7.3); minus only where §7.3 allows. | UI at default and Accessibility XL (labels wrap, Save visible). |
| ACC-14 [A2] | Editor footer counts points of the other family kept and unused (§7.4); a type change deletes nothing. | App unit: checking with 2 updates → investment → footer text; back → balance uses the updates again. |
| ACC-15 [A2] | Account detail for non-investment accounts with updates: header "Updated <day> · incl. ±$X logged since", "Balance updates" list with Logged / family label (§5.3), first update compared with the app's balance that day; edit by tap, delete by swipe with one confirmation. | FinanceCore history entries incl. first-update difference; UI delete → previous update or old formula. |
| ACC-16 [A2] | Net worth and its caption: cash-flow accounts with updates count in Cash & credit; the "values as of" caption covers value-tracked accounts only (unchanged meaning). | FinanceCore `NetWorthSummary` tests. |
| ACC-17 [A2] | Imports and an anchored account (**anchored = the account has any balance-family point**, N9): rows dated on/before the account's latest update don't change today's balance and the preview says so ("Chase Checking follows your update on Oct 22; 140 rows before it don't change today's balance."). IMP-15 "Keep today's balance" is neither offered nor applied for an account with any balance-family point on or after the earliest imported row of that account. | App `ImportServiceTests.testKeepTodaysBalanceNeverAppliesToAnAnchoredAccount` (update after the rows → not offered, opening balance byte-identical; update only before the rows → offered as today); IMP-GR-6 off path byte-identical. |
| ACC-18 [A2] | **Export scope (B2):** the values CSV and holdings CSV exports contain value-family points only; balance-family points are left out and counted in the result line ("Exported 120 values. 14 balance updates are in backups only."). A balances export comes later with its own pinned header. Values import and I2's wide sheets never create, compare or change balance-family points. | FinanceCore/app: a store with both families → exports have no balance rows; export → import round trip lossless (ACC-GR-17). |
| ACC-37 [A2] | **Sign of "What you owe" (N7):** every "What you owe" field (Update Balances, new loan in A3, I1a's import "What you owe today") stores −owe exactly; a typed negative is a credit. Fixes `ImportPlan`'s `-abs(typed)` for cards (`ImportPlan.swift`, opening-balance step) in the same iteration. | FinanceCore: import plan with owe −25 → treated as a +25 balance; UI: card credit entered → balance +$25.00. |
| ACC-19 [A3] | `institution` on every account (free text, trimmed on input, "" = none), backup v5 key `institution`; row hidden for Cash; kept across type changes. | Mapping + codec round-trip; UI: Cash hides the row, switch back shows the stored text. |
| ACC-20 [A3] | Bank / brokerage row with suggestions (household's own first, then the §5.1 list); free text allowed; no logos. | UI: type "We" → "Wells Fargo" suggested; free "Navy Federal" saved. |
| ACC-21 [A3] | Name suggestion from institution + kind/type until the user types; not offered when it equals an existing name (folded) — then the hint text; Save uses the suggestion. | UI: Chase + Checking + empty name → Save creates "Chase Checking"; second time → hint, Save disabled until a name is typed. |
| ACC-22 [A3] | Kind label "Taxable brokerage" (raw `brokerage` unchanged); Kind row for Investment, Loan, Property. | UI; `WireFormatGoldenTests`. |
| ACC-23 [A3] | Existing accounts: institution stays ""; the editor shows a "Chase?" chip only when the name starts with a known/used institution; nothing written until Save. | App unit: open + Cancel → store byte-identical; chip tap + Save → institution set. |
| ACC-24 [A3] | Row subtitle "Institution · Type/Kind · Owner"; detail header the same. | UI screenshot. |
| ACC-25 [A3] | `AccountType.loan` with `LoanKind`, `AccountType.property` with `PropertyKind` (§5.4); new loan/property editor asks "What you owe"/"Estimated value" + "As of" and creates the account and its first update in one save. | App `AccountEditing` tests; FinanceCore mortgage worked example (§5.4). |
| ACC-26 [A3] | Accounts page sections Property and Loans with subtotals and Update; net worth caption "Assets $A · Debts −$D"; Dashboard Accounts card lists them (in view). | UI with sample data incl. a home and a mortgage. |
| ACC-27 [A3] | Positions import lists first the brokerage preset equal (folded) to the target account's institution; never applied without a tap; no match → asks as today. (As built: listed first, not pre-selected — A3 decision.) | FinanceCore `AccountsA3Tests.testPositionsPresetOfTheInstitutionIsListedFirst` (order). |
| ACC-38 [A3] | **No default transfers into loans/property (N8):** an import never pairs or creates a transfer to or from a loan or property account by default; unpaired groups that would target one start as **Leave out**, with the D-2 line ("Log your monthly payment as an expense; extra principal as a transfer."). The user may choose otherwise. | FinanceCore `ImportPlanTests` + app preview test: a "MORTGAGE PMT" group with a loan account present → Leave out. |
| ACC-28 [A3] | Import account guesses for accounts an import **creates**: whole words "mortgage", "heloc", "loan" (with "auto"/"car" → auto, "student" → student) → Loan; no property guess (too vague). Existing accounts never changed. | FinanceCore `TransactionCSV.guessAccount` table incl. "Home Depot Card" → card, "Loandepot"→ not loan. |
| ACC-29 [A4] | "Read from a screenshot" row at the top of Update Balances / Update Values and the new-account balance section; PhotosPicker images only. | UI with a fixture screenshot (DEBUG hook like receipts). |
| ACC-30 [A4] | `BalanceScreenReader` (FinanceCore, pure): candidates, preferred/excluded labels by type, amount formats, last-4 patterns, as-of date (§5.6). | FinanceCore tests on OCR line fixtures per screen type, incl. every excluded label never chosen. |
| ACC-31 [A4] | One account: fill only a single best-label candidate; else chips, nothing filled. Batch: fill only unique last-4 / exact-name matches; the rest under "Also on the screenshot" with "Choose account". | FinanceCore + UI: Chase overview fixture fills 2 of 3 rows, the third listed. |
| ACC-32 [A4] | Filled fields are guesses: banner "Filled N balances from the screenshot. Check before saving.", sparkle per field; typing in a field is never replaced by a later screenshot read; nothing saved before Save. | UI; app unit: read → store unchanged. |
| ACC-33 [A4] | Saved points from a screenshot carry `balanceScreenshot` / `valueScreenshot`; history row "From a screenshot". | App unit; `WireFormatGoldenTests`. |
| ACC-34 [A4] | "Couldn't find a balance on this screenshot." when there is no candidate; the sheet is unchanged. | UI with a non-finance image fixture. |
| ACC-35 [A4] | `PRIVACY.md`: screenshots are read on this iPhone and not kept; only the numbers you save are stored. | Doc review. |
| ACC-36 [all] | Docs: `PRODUCT.md` decisions; `ARCHITECTURE.md` balance rule and families; `DATA_FORMAT.md` (A2 sources, A3 backup v5); `HANDOFF.md` (A2 downgrade note, A3 back up first); `GUARDRAILS.md` GR rows. | Sign-off checks docs. |

## 10. Requirements — data safety (for the Guardrails PM)

| ID | Requirement | Failure it prevents | Acceptance (test, by name in `verify.sh`) |
|---|---|---|---|
| ACC-GR-1 [A1] | Charts write nothing: no record, no UserDefaults key. | A "cache" of computed history written to the store. | App unit: open Accounts/Dashboard/detail on an on-disk temp store → every file and defaults domain byte-identical. |
| ACC-GR-2 [A1, A2] | **Upgrade changes no current number**: on every fixture (v0.2–v0.5) every account balance and net worth now equals the P2a/I1b build's to the cent — incl. v0.4's investment-changed-to-checking account that still has values (stale values never anchor). Past chart points may change only by ACC-4/ACC-5. | The new rule silently moves balances. | `MigrationGuardrailTests.testBalancesUnchangedAfterUpgrade` extended (old formula vs new, per account); negative control: anchor on every valuation regardless of family → fails on v0.4. |
| ACC-GR-3 [A2] | A balance-update Save writes exactly one point per filled row through `ValuationService` (upsert in place for the day), in one save, rollback on failure; touches no transaction, no opening balance, no other account. | Partial batch; history rewritten. | App unit (every record of every type compared before/after); failed-save injection. |
| ACC-GR-4 [A2] | No code path creates a transaction or changes an opening balance from a balance update or its difference. | A "helpful" auto-adjustment. | Static (verify.sh): files of the update flow don't reference `TransactionRecord` writers or `openingBalance =`; app unit above. |
| ACC-GR-5 [A2] | Balance updates are deleted only as values are today (user delete by id, restore/erase, Clear sample data for flagged ones); G5 `ValuationRecord` allow-list unchanged. | New delete path. | Existing G5 check + `PortfolioServiceTests` delete-exactly-one with a balance update. |
| ACC-GR-6 [A2] | **Sign and precision**: a negative balance update (−1,203.10; −999,999,999,999.99) round-trips exactly through the on-disk store and backup v4 money strings; value-family points still refuse negatives. | Sign lost, REAL noise. | App unit on-disk; FinanceCore `BackupCodecTests`; golden v4 file with a negative balance update. |
| ACC-GR-7 [A2] | **Families never re-mean data**: a type change across the investment boundary keeps every point; the other family's points are kept, unused, counted in the footer; changing back restores the balance exactly. | A type change turns statement balances into market values or vice versa. | FinanceCore + app unit (both directions). |
| ACC-GR-8 [A2] | **Launch path writes no point**: seeding, recurring processor and the Dashboard never create balance updates (no auto-snapshots). | Computed history stored and later disagreeing. | `testLaunchPathOnAnOldStoreOnlyAddsTheDueItems` valuation set identical. |
| ACC-GR-9 [A2 enum lists; A3] | **Every stored change is reviewed and explicit (N6)**: from A2, `schema.txt` lists the raw values of every stored enum and source set (`AccountType`, `TransactionType`, `AccountOwner`, `FrequencyUnit`, `RecurrenceMode`, `InvestmentKind`, `LoanKind`, `PropertyKind`, `HoldingKind`, valuation sources); a changed list fails `SchemaTripwireTests` with "bump storeGeneration". A3: `AccountRecord.institution` (default "") and the `loan`/`property`/kind values in `schema.txt`; `storeGeneration` 7 = header. Fixture **v0.7** from the committed A3 code: every type incl. loan (every kind) and property (every kind), an unknown type raw and unknown kind, institutions (empty, non-ASCII, 200 characters), balance updates on checking, card (negative), loan, property, same-day pair, stale investment values on a checking account, balance updates on an investment account, archived loan, sample-flagged points; typed manifest; added to `versions`. | Next release breaks A3 data unnoticed; a new raw value slips in without a bump. | `SchemaTripwireTests` (negative control: append an `AccountType` case without a bump → fails), `StoreGenerationTests` (constant 7), `MigrationGuardrailTests` (v0.2–v0.6 → institution "", no loan/property), `testEveryFixtureFolderIsTested`. |
| ACC-GR-10 [A3, first step] | **No silent fallbacks (N5, future-proofing):** built before any loan or property is written: `toDomain` keeps the raw type; `update(from:)` and the `accountType` setter write `typeRaw` only when the Type picker changed; an unknown `typeRaw` shows as Other and is kept verbatim on read and on any other edit; unknown kinds verbatim (PORT-GR-9); institution verbatim (trimmed only when the user edits the field). | An edit rewrites a type a later build adds → "other". | App unit: record `typeRaw = "futureType"` → rename → raw unchanged; negative control: today's `update(from:)` → fails. |
| ACC-GR-11 [A3] | **Backup v5**: `currentSchemaVersion = 5`; every account field incl. `institution` and new types round-trips; v1–v4 load (institution "", no new types); v6 refused; golden `backup-v5.json`. A v4 reader refuses v5 with "update the app" (inherent; recorded). | Restore loses institutions or fails. | FinanceCore `BackupGoldenTests`, `BackupCodecTests`; app `BackupServiceTests` every field. |
| ACC-GR-12 [A4] | **Screenshots are never stored or passed on**: the flow writes no file (no `.write(to:`, no `ReceiptStore` call, no temp file), uses no `UIPasteboard` and no file export or share, keeps no OCR text, stores no account number; the image buffer is released after OCR (not kept in view state); a read writes nothing to the store; only Save writes, with the `…Screenshot` source. | Account numbers or images left on disk, on the clipboard or shared; silent values. | Static (verify.sh G5): screenshot flow files may not write files or reference `ReceiptStore`, `UIPasteboard`, `fileExporter`, `ShareLink`, `UIActivityViewController`; app unit: read → store, Documents, tmp and Caches byte-identical (file lists and contents). |
| ACC-GR-13 [A2, A3] | **Imports respect updates**: no import (transactions, values, positions, I2 wide sheets) creates, compares or changes a balance-family point (until the "Later" iteration specifies it); none changes `institution`, type or kind of an existing account; IMP-15 Keep today's balance never applies to an account with any balance-family point on or after the imported rows (N9) or to a value-tracked account; no transfer to or from a loan/property account by default (N8, ACC-38). | Import moves a balance the user confirmed. | App `ImportServiceTests` (incl. ACC-17's test), `ValuesImportServiceTests` (both families on one day → only the value compared), `CSVImportCommitTests` (GR-11 test extended). |
| ACC-GR-14 [A2] | **Older-build proof (B3)**: A2 bumps the generation (gen-5 builds refuse the store). In-build proof that nothing would be lost by an older reader anyway: a v4 backup written by A2 with balance updates decodes with the v4 wire rules (golden file, no new key) and every balance update round-trips verbatim; once, the Guardrails PM restores that backup in the I1b build on a temp copy and records counts/fields in `GUARDRAILS.md` candidate 8. | A2 assumed safe for older readers without proof. | `BackupGoldenTests.testV4WithBalanceUpdatesRoundTrips`; measurement documented. |
| ACC-GR-16 [A2] | **Family scope (B1):** one point per account per day **per family**; `ValueHistory.existing`/`upsert`, `ValuesImportPlan`, `PositionsImportPlan`, `ValuationService.stageImported`/`record`/`edit` and the editor's counts match only the family being written or read; the other family's point of that day is never updated, replaced, compared or counted. | A balance update overwrites a same-day investment value (or a positions import replaces a balance point) of an account whose type changed. | FinanceCore `ValueHistoryTests.testUpsertTouchesOnlyItsFamily`, family cases in `ValuesCSVTests` and `PositionsImportPlanTests`, app `PortfolioServiceTests` (both families same day: write each, the other byte-identical); negative control: drop the family filter in `existing` → fails. |
| ACC-GR-17 [A2] | **Export scope (B2):** values and holdings CSV exports contain value-family points only; the result line counts the left-out balance updates; values import never touches balance-family points. | Balance updates exported as investment values and re-imported as such (or refused for their sign). | App/FinanceCore: store with both families → exports have no balance rows; export → import round trip lossless (record sets equal). |
| ACC-GR-18 [A1] | **One derivation:** Reports, the Accounts page chart, the Dashboard sparkline and the account detail chart all call `Reports.netWorthOverTime` / `accountBalancesOverTime`; the chart's last point equals the headline net worth. | Two charts disagreeing with each other or with the headline. | App unit: Accounts and Dashboard series = the Reports function's output; last point = `Balances.summary` total (sample data, person filter on and off). |
| ACC-GR-19 [A2] | **Generation 6 and fixture v0.6:** `storeGeneration` = 6 = `schema.txt` header (with the N6 enum lists); fixture **v0.6** written from the committed A2 code: balance updates on checking, savings, cash, card (negative and a credit), a same-day pair, an account with both families on the same day, stale investment values on a checking account, a balance update on an investment account, an archived account with updates, sample-flagged updates, an unknown source; typed manifest; added to `versions`. | A3 (or later) breaks balance updates unnoticed. | `StoreGenerationTests` (constant 6), `MigrationGuardrailTests` on v0.6, `testEveryFixtureFolderIsTested`. |
| ACC-GR-15 [all] | Every new guardrail test is in `verify.sh`'s required list by name; each proven with a negative control on a temp copy. | Gate shrinks. | Rename one → gate fails. |

## 11. Test plan (summary)

- **FinanceCore (Linux):** `BalancesTests` E1–E7 + families + signs; `ValueHistoryTests` first-update
  difference, family labels' numbers; `ReportsTests` account start, archived last activity, now
  point, change text; mortgage worked example; `BalanceScreenReaderTests` (A4: one fixture per screen
  in §5.6, excluded labels, CR/parentheses, last-4 forms, dates); `TransactionCSVTests` loan guesses;
  `BackupCodecTests`/`BackupGoldenTests` (v4 negative update; v5); `WireFormatGoldenTests`
  (`AccountType` + 2 appended, `LoanKind`, `PropertyKind`, sources); `SampleDataTests` (A3 sample home
  + mortgage with monthly updates, deterministic).
- **App unit:** `ValuationService` with balance family; `AccountEditing` (institution, type change
  families, loan create one save, unknown type verbatim); import interplay; export filter; store and
  defaults byte-identical for charts and screenshot reads.
- **UI (screenshots reviewed):** Accounts chart + text; Dashboard sparkline + Update on both cards;
  Update Balances from each entry point incl. AX XL; detail history and delete; A3 editor flow
  (Chase + Checking → "Chase Checking"; Wells Fargo + Taxable brokerage; mortgage "What you owe");
  A4 screenshot fixtures (Chase overview, Fidelity summary, card with "Available credit").
- **Guardrails:** §10 by name, negative controls.

## 12. Edge cases

- **Expense dated on/before the latest update** entered later: no change to the balance; the
  update's "Not in your transactions" shrinks (E2). The detail header's "incl. … logged since"
  makes it visible.
- **Overdraft / credit balance**: minus allowed in "Balance" / "What you owe" (§7.3).
- **Update in the future**: refused (date ≤ today), like values.
- **Update on an archived account**: not offered; archived accounts' history stays viewable.
- **Sample accounts**: a user update on a sample account keeps that account at Clear sample data
  (PORT-GR-8 rule for any `ValuationRecord`); a user update on a sample point's day becomes the
  user's (existing upsert).
- **Restore while the sheet is open**: rows look up accounts by id and drop gone ones (existing).
- **Account switched card ↔ checking**: same family; updates keep their sign and keep anchoring.
- **Loan paid off**: update "What you owe" 0, then archive; the chart keeps it until that month.
- **Property sold**: proceeds as a transfer Property → Checking, then update 0 (or archive);
  logging proceeds as income would inflate income (footer of property detail says so).
- **Mortgage escrow / PMI**: inside the payment expense; the loan's "Interest and other" shows only
  what the statement implies.
- **Joint mortgage and home**: owner Joint (shows under Everyone only — existing rule).
- **Account added today with history imported with Keep today's balance off**: the past may look
  wrong (opening 0); the chart shows it honestly; fix = set the opening balance (Q-6).
- **Same institution, many accounts**: suggestions list each institution once.
- **Screenshot with two accounts ending in the same last-4** (card and checking): not unique → not
  filled; listed with "Choose account".
- **Screenshot of a different currency** ("€", "£"): not a candidate (single currency app).
- **Dark-mode screenshots / small text / Dynamic Island crop**: Vision handles; low-confidence reads
  (< 0.5) are not candidates.
- **Huge numbers** (12 integer digits): accepted and exact (ACC-GR-6).

## 13. Open questions — each with the feature PM's recommendation

1. **Q-1 Balance update vs adjustment transaction?** *Recommend: balance update* (§5.2). Adjustments
   pollute reports and need a wire change.
2. **Q-2 Mortgage payment: expense or transfer?** *Recommend: expense as today; extra principal and
   HELOC flows as transfers* (D-2). Spending stays honest about housing cost; net worth is right at
   every statement. Alternative (transfer for everything) hides the largest bill from spending.
3. **Q-3 Compute interest / amortization?** *Recommend: no* (D-3). Statements are monthly; a
   computed balance is a guess shown as fact.
4. **Q-4 New types vs `other` + kind for loans/property?** *Recommend: new types in A3*, together
   with the institution migration (one bump, one fixture). `other` + kind would avoid new raw values
   but makes "Other" mean two things in released data.
5. **Q-5 "Net worth without the house" switch?** *Recommend: no setting*; Property and Loans sections
   with subtotals and the "Assets · Debts" caption show it. Revisit with real use.
6. **Q-6 Offer "also correct the past" on a first balance update?** *Recommend: not now.* One way
   to do a thing; Keep today's balance already makes imports consistent. Revisit if real use shows
   wrong pasts after A1's chart.
7. **Q-7 Group accounts by institution?** *Recommend: no*; group by type family (what net worth is
   made of); the institution is in the subtitle.
8. **Q-8 Keep same-day overwrites / a revision log?** *Recommend: no* (D-1): one point per day,
   in place; backups are the safety net.
9. **Q-9 Positions (holdings) from screenshots?** *Recommend: never* unless real use shows a
   broker without a positions file (Robinhood: use the account value screenshot). Wrong share counts
   are worse than none and P2 stores holdings as exact text.
10. **Q-10 Bump `storeGeneration` in A2 although no property changes?** *Feature PM recommended
    no.* **Lead PM decided: bump (A2 = 6, fixture v0.6; A3 = 7, fixture v0.7)** — Guardrails finding
    B3; see §15.
11. **Q-11 Real screenshots for A4?** *Ask the user* for one screenshot per screen they'd use
    (Chase accounts list, a card, Wells Fargo brokerage, Fidelity 401(k), Robinhood, the mortgage
    servicer; numbers changed is fine). Until then A4's labels are "best known" and every filled
    value is a guess the user confirms anyway.
12. **Q-12 Accept screenshots from the Photos share sheet ("Open in Finance Tracker")?** *Recommend:
    later.* One entry point (the Update sheet) first; an image document type would also compete with
    receipts and needs a "which flow?" decision.
13. **Q-13 Dashboard: a separate net worth chart card?** *Recommend: no new card id* (sparkline in
    the Accounts card; the full chart on Accounts). Fewer cards, no layout migration.
14. **Q-14 Chart range control on the Accounts page?** *Recommend: none* (12 months + tap to
    Reports, which has the periods). One control fewer.
15. **Q-15 Built-in institution list — which names?** *Recommend: the §5.1 list, the household's
    brokers (PRODUCT 2026-10-15) first among built-ins once used.* No
    logos (trademarks, no network).
16. **Q-16 Order A3 vs A4?** *Recommend: A3 first* (two feedback items, one migration); A4 may go
    first if screenshots arrive before A3 starts.

## 14. Decisions (approved, §15; log in `PRODUCT.md`)

- D-1 Store user points only; never store computed balances or net worth; one point per account per
  day.
- D-2 Loan payments: expense as today; extra principal and HELOC flows as transfers.
- D-3 No interest/amortization calculation.
- D-4 Balance updates reuse `ValuationRecord`; the family lives in `sourceRaw` (`balance…` prefix);
  points of the other family are kept and never used.
- D-5 A2 bumps the generation to 6 (fixture v0.6; backup stays v4); A3 adds `institution` +
  `loan`/`property` → generation 7, fixture v0.7, backup v5; `typeRaw` kept verbatim from A3's first
  step on; `schema.txt` lists every stored enum's raw values from A2.
- D-7 One point per account per day per family; exports carry value-family points only.
- D-6 Screenshots: on device, guesses only, never stored; no positions from screenshots.

## 15. Lead PM review

Reviewed 2026-10-23 by the lead PM together with the Guardrails PM's findings. **Approved for build
after one revision.** Iteration order stays **A1 → A2 → A3 → A4**, each signed off and committed
separately; the data-safety iterations (A2, A3) also get the Guardrails review and their fixture
right after their commit.

Decisions on §13, with reasons:
- **Q-1, Q-3, Q-7, Q-8, Q-12–Q-16: accepted as recommended.**
- **Q-2 mortgage payment = expense** (extra principal and HELOC flows as transfers): spending keeps
  the household's largest bill; net worth is right at each statement; no new flow to learn.
- **Q-4 new `loan` / `property` types in A3**: the meaning belongs to the type; "Other" keeps one
  meaning in released data.
- **Q-5 no "without the house" setting**: the sections and the Assets · Debts caption show it.
- **Q-6 no "correct the past" option now**: one way to do a thing; revisit with real use.
- **Q-9 never positions from screenshots**: holdings must be exact text, and files exist.
- **Q-10 changed: bump the store generation in A2** (A2 = 6, fixture v0.6 from the A2 commit;
  A3 = 7, fixture v0.7). Reason (Guardrails B3): A2 gives stored data a meaning older builds don't
  know. A refusal costs nothing and loses nothing; an older build showing old-formula balances
  shows a wrong number that looks right. ACC-GR-14 stays as the in-build proof.
- **Q-11: the lead PM asks the user for screenshots**; until they arrive, A4's labels are best known.
- Wording: "the user", they/them, throughout.

Guardrails findings, all accepted and written in:
- **B1 one point per day per family** → §5.2 rule 5, E8, ACC-GR-16 (negative control: no family
  filter in `existing`).
- **B2 export scope** → ACC-18, ACC-GR-17; ACC-GR-13 (values import / I2 wide sheets never touch
  balance-family points); a balances export later with its own pinned header.
- **B3 generation bump in A2** → §6, ACC-GR-19; ACC-GR-14 reworded as the in-build proof.
- **N4 one-time change of past totals** → §5.5, ACC-8a (Reports caption, archived footer,
  `PRODUCT.md` line).
- **N5 ACC-GR-10 is future-proofing**, built as A3's first step before any loan/property is written.
- **N6 tripwire for enum raw values** → §6, ACC-GR-9 (lists from A2).
- **N7 "What you owe" sign** → §5.2 rule 4, E9, ACC-37 (fixes I1a's `-abs` in A2).
- **N8 no default transfers into loans/property on import** → ACC-38, ACC-GR-13.
- **N9 "anchored" = any balance-family point** for IMP-15 → ACC-17 with its named test, ACC-GR-13.
- **New ACC-GR-18**: one derivation for every chart; the last point equals the headline.
- **ACC-GR-12 extended**: no `UIPasteboard`, no file export or share in the screenshot flow; image
  buffer released after OCR; Documents, tmp and Caches byte-identical.
