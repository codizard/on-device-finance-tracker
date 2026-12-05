# Requirements — Portfolio (investment accounts and their values)

> **Status 2026-11-08 — P3 performance built (read-only, no stored-schema change):** unrealized gain
> per holding / account / all investments only from the files' cost basis ("Gain for N of M
> holdings", "—" without one), allocation of the latest positions (Stocks / ETFs / Bonds / Cash /
> Other, conservative), change between two recorded values split into money in / out and market
> change, Reports → Net worth → "Investments over time", optional Dashboard card (off by default).
> Decisions as built in `PRODUCT.md` ("Portfolio P3 — as built"). Still open: payroll contributions
> as records (§9, decide with real use); per-symbol allocation tags (§9) not built — names are mapped.
> **2026-11-08 — I4 part 2a:** an investment account's OFX / QFX download is a positions file too (OQ-P2-9
> answered): read by `PositionsOFX` into the same `PositionsFile`, then this section's preview, plan, one save and
> same-day rule unchanged; key `ofx:<last 4>`; quantity / price text kept like the CSV reader's; **no cost basis**
> (OFX has none — never guessed); value = `MKTVAL`, mismatch flagged with PORT-P2-5's rule; a security missing
> from `SECLIST` is named by its CUSIP and flagged; investment transactions are not imported. As built:
> `PRODUCT.md` "I4 part 2a — as built".
> Earlier: P1 investment values (f00add5), P2a holdings from positions files (704edc1), P2b values
> CSV in/out + holdings CSV out (0ed4761, d5c9bc4).

Status: **approved (lead PM, §13)** · 2026-10-12 · Author: feature PM (requirements only, no code)
User request: "I want to track my portfolio as well — stocks, ETFs, 401k, HSA, etc. It should fit
nicely into our existing app. If you have to refactor stuff to make it fit, do it. Stick to our
tenets."
Reading of the request (feature PM): the household wants its **investments in net worth, with a
history**, updated in a few taps from numbers the user already sees on a statement or in a
brokerage app. It does not need a trading or performance tool. Live prices and brokerage linking
are excluded by the tenets (no network), not by choice.

**Delivery (lead PM, §13):** Iteration A → P0 → **P1 → P2** → Iteration B, each signed off and
committed separately. P1 and P2 are specified to build; P3 waits for real use.
- **Prerequisite P0 — More navigation fix** (already pending, `SESSION_HANDOFF.md` §6 task 2):
  value-based `NavigationLink(value:)` + `.navigationDestination(for:)`. P1 pushes a new screen from
  two stacks and must use that pattern.
- **Iteration P1 — Investment values** (v1): PORT-1 … PORT-26, PORT-GR-1 … PORT-GR-18.
- **Iteration P2 — Holdings from files**: PORT-P2-1 … PORT-P2-30, PORT-P2-GR-1 … PORT-P2-GR-20 (§14).
- **Iteration P3 — Performance**: cost basis, gains, allocation, contributions (§9).

## 1. Problem and customer job

The customer tracks their own and their partner's money on one phone (accounts are Me / Partner /
Joint). They have, typically: two 401(k)s (one each, payroll-funded), one or two IRAs, an HSA (with
a debit card for medical bills), a taxable brokerage account funded by transfers from checking, and
maybe a small crypto balance.

Job: "know what we're worth and whether it's going up, without typing every trade, and without
handing my data to anyone."

Today the app can't do this honestly:

| Fact (code at `ef46461` + working tree) | Consequence |
|---|---|
| `AccountType.investment` exists (`Domain/Types.swift`); its balance is `openingBalance + income − expense − transfersOut + transfersIn` (`Balances.balance`) | An investment's value changes with the market, not with transactions. The only way to "update" a 401(k) is to edit its opening balance (rewrites all history) or to log a fake income/expense (pollutes income, spending, budgets and reports). |
| Net worth = Σ non-archived balances (`Balances.netWorth`), shown on Dashboard (`accountsCard`), Accounts list, Reports → Net worth (`Reports.netWorthOverTime`) | Net worth is wrong by the amount the market moved since the opening balance was set; net worth over time has no market history at all. |
| Transfers never count as income/expense | Good: a contribution from checking into a brokerage account is already not spending. Keep it. |
| Payroll 401(k) contributions never touch checking; the user records net pay | The app never sees them; only the account's value shows them. |
| HSA: spending from it is real spending (Healthcare), but it also grows | Needs both: expenses on it **and** a market value. |
| Account row tap opens the editor sheet (`AccountListView`) | No place for an account's value history. |
| SQLite stores `Decimal` as REAL (GR candidate 6; "stored amounts carry REAL noise", PRODUCT.md) | Share quantities (8 decimals for crypto) and prices would not round-trip exactly if stored as `Decimal`. |
| `backup.json` decodes `AccountType` strictly; schemaVersion 2 | A new account type case, or a new record type, makes older apps fail or silently drop data on restore. |

## 2. Research summary (author's knowledge, no web)

| App | Manual investment account | How the value changes | Holdings without a feed | History / net worth over time | Lesson for us |
|---|---|---|---|---|---|
| Monarch | Yes: manual account with type + subtype (brokerage, 401k, IRA, Roth, HSA, 529, crypto…) | "Update balance" with a date; balance history kept; can edit past points | Manual holdings = ticker + quantity, but **prices come from Monarch's feed** | Net worth chart from balance history (step between updates) | Subtype matters for labels; dated balance updates are the baseline; holdings depend on a feed we can't have. |
| Copilot Money | Manual accounts (incl. "other assets") | Manual balance updates | No (investments are linked-only) | From balance updates | Balance-only is enough for manual accounts. |
| Empower (Personal Capital) | Manual investment account: "balance only" or "manual holdings" | Balance edits, or holdings priced by feed | Ticker + shares, price from feed; custom "manual" securities need manual price | Strong net worth chart; allocation, fees, cost basis from linked data | Gains/allocation need lots of data; that is P3 at best. |
| YNAB | "Tracking" (off-budget) account | **Reconcile** → creates an *adjustment transaction* for the difference | No | Net worth report from transactions | Adjustment transactions pollute the transaction list and confuse reports. We avoid them. Transfers from budget to tracking are outflows in YNAB; ours stay transfers. |
| Kubera / spreadsheets (common manual approach) | Rows per account, value per date | Paste a value monthly | Paste broker CSV | Month-end snapshots | A monthly "update all values" ritual on one screen is the low-friction path. |

Take-aways:
1. **Balance-only with dated updates** is what every manual flow reduces to. It covers 401(k), IRA,
   HSA, 529 and crypto completely, and brokerage well enough.
2. **Holdings are only low-friction with a price feed.** With no network, the only low-friction
   source is the brokerage's own positions export (CSV) → P2.
3. **Don't fake values with transactions** (YNAB's adjustments): keep values in their own record.
4. Subtypes (401(k), Roth IRA, HSA…) are shown everywhere and cost nothing; one picker row.

## 3. Scope

**P1 — in (the minimum that is genuinely useful)**
1. Investment accounts get a **kind** (Brokerage, 401(k)/403(b), Traditional IRA, Roth IRA, HSA,
   529 plan, Crypto, Other) — a sub-kind of `AccountType.investment`, not new account types.
2. **Values**: the user records "this account was worth $X on <day>". Each entry is kept
   (value history). No holdings, no tickers, no prices.
3. **Balance of an investment account = its latest value + transactions dated after that value's
   day** (transfers in/out, HSA medical expenses). Before its first value, the old formula applies
   unchanged. Net worth uses this everywhere (Dashboard, Accounts, Reports).
4. **Update Values** sheet: every investment account in view on one screen, one date, type the
   new numbers, Save. Also opened for one account from its detail screen.
5. **Account detail screen** (new, for every account): balance, and for investments the "as of"
   date, Update Value, and the value history with "change since previous" split into logged
   transfers vs other change.
6. Dashboard **Investments** card (new card id `investments`), Accounts list grouped
   ("Cash & credit" / "Investments" with a subtotal), "as of" dates in text everywhere.
7. Reports → Net worth and Account balances use values (step between updates).
8. Contributions from checking = existing **transfers** (not spending). HSA spending = existing
   **expenses** on the HSA account.
9. Backup **schemaVersion 3** with valuations and kinds; v1/v2 backups still load. Sample data
   gets two investment accounts with a year of values.

**Out of P1, and why**
| Item | Why not now | When |
|---|---|---|
| Holdings (ticker, shares, price) | Manual prices for every holding = many taps per update: the opposite of low friction. No user value until a file can fill them. | P2 (positions CSV import) |
| Live quotes, price APIs, brokerage linking (Plaid etc.) | **Tenet: no network.** | Never |
| Cost basis, realized/unrealized gains, returns (TWR/IRR) | Needs holdings + lots or a positions file with basis; wrong gains are worse than none. | P3 |
| Asset allocation (stocks/bonds/cash) | Needs holdings. | P3 |
| Payroll 401(k) contributions and employer match as records | The app never sees them; modelling them as income inflates income (the user tracks net pay). They show as "other change" in P1 (PORT-12). | P3 (decide with real use) |
| Contribution limits, RMDs, tax lots, dividends ledger | Tax tooling, not tracking. | Not planned |
| Valuations in the transactions CSV | Values are not transactions; mixing them breaks the CSV contract and every importer. Backup carries them in P1. | P2 (own CSV) |
| Value-tracked "other" assets (house, car) and loans | Same math works, but different UX words; keep P1 focused. Math is generic so it is cheap later. | Later candidate |
| Reminders to update values | Calm: no nagging. The "as of" date is the signal. | Not planned |
| A Portfolio tab | 5 tabs today (Add is one); a 6th pushes into iOS "More" overflow. Investments are accounts. | Not planned |

## 4. Proposed model

### 4.1 FinanceCore types (Foundation only, Linux-tested)

```swift
// Domain/Types.swift — AccountType is UNCHANGED (no new cases; raw values pinned by GR-8).
public enum InvestmentKind: String, Codable, Hashable, Sendable, CaseIterable {
    case brokerage          // taxable brokerage
    case retirement401k     // 401(k), 403(b), 457, TSP — label "401(k) / 403(b)"
    case ira                // traditional / rollover / SEP IRA
    case rothIRA
    case hsa
    case plan529
    case crypto
    case other
}

// Domain/Account.swift — one new stored field, plus a computed view of it.
public var investmentKindRaw: String         // "" = none. Kept VERBATIM (an unknown future value survives, PORT-GR-9)
public var investmentKind: InvestmentKind? { InvestmentKind(rawValue: investmentKindRaw) }  // nil = "Investment" label

// Domain/Valuation.swift — new.
public struct Valuation: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var accountId: UUID
    /// The as-of day, stored at local noon (same convention as CSV import dates).
    public var date: Date
    /// Market value of the whole account on that day, in the app currency. >= 0. 2 decimal places.
    public var value: Decimal
    public var note: String          // optional free text, "" by default (e.g. "Q3 statement")
    /// Where the value came from: "manual" (Update Values), "positionsFile" / "valuesFile" (P2).
    /// Stored as a raw string, kept verbatim; unknown = shown as "manual". Added in P1 so P2 needs
    /// no second migration of this entity (correction 2026-10-12, §15).
    public var sourceRaw: String
    public var createdAt: Date
    public var updatedAt: Date
}
```

Why a sub-kind and not new `AccountType` cases: `AccountType` raw values are pinned
(`WireFormatGoldenTests`), decoded strictly by every released backup reader, switched over in app
code, and guessed by CSV import. A new case would make a 0.3 app fail on a backup that merely
contains a 401(k). A separate optional field keeps every existing value meaning the same thing.

### 4.2 Balance and net worth (the core change)

New FinanceCore unit `Balances` (extended) + `ValueHistory` (new):

- An account is **value-tracked** iff `type == .investment` (`Account.isValueTracked`).
- Day comparison uses the passed-in `Calendar` (`startOfDay`), like the rest of FinanceCore.
- For a value-tracked account at instant `asOf` (default: now):
  - `anchor` = the valuation with the latest day `≤ day(asOf)`; ties on the same day → latest
    `updatedAt`, then `id` (deterministic; PORT-GR-11).
  - If there is no anchor: **old formula, unchanged** (`openingBalance + flows ≤ asOf`).
  - Else: `anchor.value + Σ delta(t)` for transactions with `day(t.date) > day(anchor.date)` and
    `t.date ≤ asOf`. A value "as of Oct 1" **includes** everything dated Oct 1 or earlier.
- Not value-tracked accounts: unchanged formula; valuations for them are ignored (kept in store).
- `netWorth` = Σ balances of non-archived accounts (unchanged definition, new balance function).
- `NetWorthSummary { total, cashAndCredit, investments, oldestValueDate: Date?, accountsWithoutValue: Int }`
  for captions ("Investment values as of Sep 1").
- `ValueHistory.entries(account:valuations:transactions:calendar:)` → per valuation, newest first:
  `value`, `change` vs previous valuation, `loggedFlows` (Σ delta of transactions in
  `(previousDay, thisDay]`), `otherChange = change − loggedFlows`. First entry: no change.
- `ValueHistory.upsert(...)`: the rule "one value per account per day" (PORT-GR-11) as a pure
  function the app calls before writing.
- Rounding: `Valuation.normalize(_ value: Decimal) -> Decimal` rounds to 2 places (`.plain`) —
  used on every write and every comparison (PORT-GR-12).

Examples (acceptance for FinanceCore tests, Linux):
1. Brokerage opening 0, no values, transfer in $500 Oct 5 → balance $500 (old formula).
2. Value $50,000 on Oct 1; transfer $500 checking → brokerage Oct 5 → brokerage $50,500, checking
   −$500, **net worth unchanged**, month spending unchanged.
3. Same, but the transfer is dated Oct 1 → brokerage $50,000 (assumed included in the value).
4. HSA value $8,000 on Sep 30; Oct 3 expense $120 (Healthcare) on the HSA → $7,880; October
   spending +$120.
5. Values Sep 1 $48,000, Oct 1 $50,000, transfers in between $500 → change +$2,000, logged
   +$500, other +$1,500.
6. Archived account with values → excluded from net worth (unchanged rule).
7. `asOf` Sep 15 with values Sep 1 and Oct 1 → uses Sep 1 + flows Sep 2…15.
8. Two valuations on the same day → the later `updatedAt` wins; both stay in the list.
9. Account changed from investment to checking → valuations ignored, balance = old formula; change
   back → values apply again (nothing deleted).

### 4.3 Stored records (SwiftData) — schema change

```swift
@Model final class ValuationRecord {          // NEW entity
    var id: UUID = UUID()
    var accountId: UUID = UUID()              // FK by UUID (no @Relationship), like every record
    var date: Date = Date()
    var value: Decimal = 0
    var note: String = ""
    var sourceRaw: String = "manual"          // "manual" | "positionsFile" | "valuesFile" (P2 writes the last two)
    var isSample: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

// AccountRecord — one new property, defaulted so older stores migrate lightly:
var investmentKindRaw: String = ""            // "" = none; raw value of InvestmentKind otherwise
```

Conventions kept: every property has a default, nothing `.unique`, no `@Relationship`, enum as raw
`String`, `ValuationRecord` added to `PersistenceController.modelTypes` (and only there).
P2 adds `HoldingRecord` (§14.4) with **quantity and price stored as canonical decimal strings**,
not `Decimal`, so REAL noise never touches them.

### 4.4 backup.json — schemaVersion 3

- `schemaVersion: 3`. Reason for the bump: a 0.3 app (reader v2) would decode a v3 file, ignore
  `valuations` and the new account key, and on restore **replace all data without the values** —
  silent loss. With v3, a 0.3 app refuses it with "update the app".
- Account: new optional key `investmentKind` (raw value; absent = none). An unknown raw value is
  kept verbatim (decoded as a string, mapped at the edge), never replaced by `other` (PORT-GR-9).
- Top level: new array `valuations` (optional on read; absent in v1/v2 = `[]`). Valuation:
  `id`, `accountId`, `date` (ISO 8601 UTC ms), `value` (money string), `note` (omitted when empty),
  `source` (omitted when `manual`; read as `manual` when absent; unknown strings kept verbatim),
  `createdAt`, `updatedAt`.
- No new `settings` keys.

### 4.5 CSV

- Transactions CSV: **format unchanged** (export and all import presets). Values are not exported
  there; `DATA_FORMAT.md` "Not in the CSV" adds "account values (use a backup)".
- Import: an account created by import whose name guesses `.investment` also gets a guessed kind
  ("401k"/"401(k)"/"403b" → retirement401k, "roth" → rothIRA, "ira" → ira, "hsa" → hsa (new
  word, also makes the type investment), "529" → plan529, "crypto"/"coinbase"/"bitcoin" → crypto,
  "brokerage" → brokerage, else nil). Existing accounts are never changed by import.
- P2: separate valuations CSV `date,account,value,note` (export + import) and positions import (§14).

## 5. Refactor plan (existing code that changes, and why)

| # | Where | Change | Why |
|---|---|---|---|
| R1 | `FinanceCore/Balances/Balances.swift` | `balance`, `balances`, `netWorth` take **required** `valuations:` and `calendar:` (no defaults); `delta` reused; new `NetWorthSummary`. | A default of `[]` would let a forgotten call site silently show the old (wrong) net worth. Required params make the compiler find every call site. Existing tests pass `valuations: []` and must give identical results (proves no behaviour change for non-investment data). |
| R2 | `FinanceCore/Reports/Reports.swift` | `accountBalancesOverTime` / `netWorthOverTime` take valuations; month-end point uses §4.2 at `periodEnd − ε`. | Net worth over time must include market history. |
| R3 | `FinanceCore` new `Domain/Valuation.swift`, `Balances/ValueHistory.swift`, `InvestmentKind` | New types + pure rules (anchor, history split, upsert, normalize, kind guess). | All logic in FinanceCore. |
| R4 | `FinanceCore/ImportExport/BackupCodec.swift` | v3, `WireValuation`, `WireAccount.investmentKind`, `BackupDocument.valuations`. | §4.4. |
| R5 | `FinanceCore/ImportExport/TransactionCSV.swift` | `guessAccountType` → `guessAccount(name) -> (AccountType, InvestmentKind?)`; add "hsa". | §4.5. |
| R6 | `FinanceCore/SampleData` | Add "Brokerage" (brokerage) and "401(k)" (retirement401k) with month-end values for the sample year (deterministic drift from the seeded RNG) and a monthly $300 transfer rule Checking → Brokerage. | Sample data shows the feature; deterministic. |
| R7 | `App/Persistence/Records.swift`, `DomainMapping.swift`, `PersistenceController.modelTypes` | `ValuationRecord`, `AccountRecord.investmentKindRaw`, mapping both ways. | §4.3. |
| R8 | `App/Shared/RenderCache.swift` (`DataSignature`) | `valuations(_:)` signature; `accounts(_:)` includes the kind. | Dashboard/Reports caches must refresh after a value update. |
| R9 | `AccountBalances.swift` (`AccountBalanceSnapshot`), `DashboardSnapshot`, `ReportsView` | `@Query` valuations, map, pass to FinanceCore. | R1/R2. |
| R10 | `AccountListView` | Row tap **pushes Account detail** (value-based link) instead of opening the editor; sections "Cash & credit" and "Investments" (subtotal + "as of"); editor moves to the detail's Edit button. | One place per account for its history; consistent for all accounts. |
| R11 | New `Features/Accounts/AccountDetailView.swift`, `ValueUpdateSheet.swift` | §6.2, §6.3. Detail looks the account up **by id** (never holds a record across a restore). | More's stack survives restore (`RootView`), so a pushed detail must cope with its account vanishing. |
| R12 | `AccountEditorView` | Kind picker (only when type = Investment); on create of an investment account "Current value" + "As of" (creates the first valuation; opening balance 0); opening balance hidden for investment accounts that have a value; footer when changing type away from Investment with values. | The app fills / the user confirms; no confusing "opening balance" for a 401(k). |
| R13 | `DashboardView` | Accounts card lists non-investment accounts only (net worth row still = all, with caption); new conditional `investments` card. | §6.4. |
| R14 | `Styling.swift` | `InvestmentKind.uiLabel` / `uiSymbolName`; account row subtitle uses the kind ("401(k) · Sam"). | Labels. |
| R15 | `BackupService` | `makeDocument` (valuations, sample scope incl. accounts-in-use via valuations), restore inserts valuations, `recordCounts` + confirmation text include values. Erase/restore delete via `modelTypes` (already generic). | §8 GR. |
| R16 | `SampleDataService` | Insert sample valuations flagged; Clear removes only flagged ones; a sample account referenced by a user valuation is kept and un-flagged. | GR-4 parity. |
| R17 | `OnboardingView` | Type picker excludes Investment (first account is where you spend); investment accounts are added later from Accounts. | Onboarding's "Opening balance" would be the wrong concept for an investment. |
| R18 | `RootView` / P0 nav fix | Register `AccountRoute` destinations on the Dashboard and More stacks. | Push from two stacks, value-based. |

## 6. UX per screen

### 6.1 Accounts (More → Accounts)

```
Accounts                                   [+]
┌──────────────────────────────────────────┐
│ Net worth                     $214,380.12│
│ Investment values as of Sep 1            │  ← caption, only if investments exist
└──────────────────────────────────────────┘
CASH & CREDIT
 🏦 Chase Checking   Checking · Me   $4,210.55 ›
 💳 Sam's Visa       Credit Card · Sam −$812.40 ›
INVESTMENTS                         $205,980.00
 📈 Fidelity 401(k)  401(k) · Me      $98,400.00 ›
                     as of Oct 1
 📈 Vanguard Roth    Roth IRA · Sam   $41,580.00 ›
                     as of Sep 1
 📈 HSA Bank         HSA · Me          $7,880.00 ›
                     as of Sep 30
 [ Update Values ]                              ← one button, under the investment rows
Archived (1) ›
footer: "Investment accounts (401(k), IRA, HSA, brokerage) are added with + and kept current
with Update Values. Values stay on this iPhone."
```
- Household-wide (existing `HouseholdWideNote`). Swipe-to-archive unchanged.
- An investment account with no value yet: subtitle "No value entered" instead of "as of".

### 6.2 Account detail (new; pushed; every account)

- Title = account name; toolbar **Edit** (opens the existing editor sheet).
- Header: balance (large), type/kind · owner; for value-tracked: "Value as of Oct 1" and, if
  transactions were added after it, "incl. +$500 logged since" (text).
- Value-tracked only: **Update Value** button (prominent, first row) → §6.3 for this account.
- Value-tracked only: **Value history** section, newest first:
  `Oct 1, 2026   $50,000.00   Up $2,000 since Sep 1 · Logged transfers +$500 · Other +$1,500`.
  Swipe to delete (confirmation: "Delete the value of Oct 1? The account then uses the value
  before it."). Tap a row → edit that value/date/note in the same sheet.
- All accounts: the last 5 transactions of this account (read-only rows) and "Show all", which
  pushes a filtered list inside the same stack. No jump to the Transactions tab (a cross-tab jump
  would be a second navigation model). (Open question 7.)
- Empty value history (investment, no values): "Enter the value from your statement or your
  provider's app. Transfers you log afterwards are added on top." + Update Value.

### 6.3 Update Values sheet (new; the one way to record values)

```
Cancel        Update Values          Save
As of        [ Today ▾ ]                     ← one date for the batch, date picker, ≤ today
┌──────────────────────────────────────────┐
│ Fidelity 401(k) · Me                     │
│ [ $                      ]               │  ← decimal pad, empty
│ Last: $98,400.00 on Oct 1                │
├──────────────────────────────────────────┤
│ Vanguard Roth · Sam                      │
│ [ $                      ]               │
│ Last: $41,580.00 on Sep 1                │
└──────────────────────────────────────────┘
footer: "Leave a row empty to keep its value. Transfers you log are added on top of a value."
```
- Opened from the Dashboard Investments card and the Accounts list ("Update Values" = every
  non-archived investment account **in view**), or from Account detail (just that account).
- Empty rows are not saved. Save is enabled when at least one row has a number; Save is in the
  toolbar (visible with the keyboard up). Keyboard bar: hide button + "Next" (next row) — the
  entry form's pattern, no `ToolbarItem(.keyboard)`.
- If the account already has a value on the chosen day, the row says "Replaces $98,400.00 entered
  for Oct 1" before saving (not silent).
- Value ≥ 0; a negative or unparsable entry blocks Save with a row message.
- First field focused on open; the focused row scrolls above the keyboard.
- Touches no transaction, never creates adjustment transactions.

### 6.4 Dashboard

- Card `investments` ("Investments"), shown only when a non-archived investment account is in
  view (conditional like `comparison`). Content: total of investments in view, each account row
  with value and "as of" date, one **Update Values** button. Row tap pushes Account detail.
- Card `accounts`: lists non-investment accounts; its **Net worth** row stays = all accounts in
  view, with caption "Investment values as of Sep 1" when investments are included.
- Header labels follow the person filter as today ("Investments · Sam").
- P1 adds the card to today's fixed Dashboard, after `accounts`. Iteration B (built after P2) lists
  `investments` as a known `DashboardLayout` id (PORT-19, moved to B's scope by §13).

### 6.5 Reports

- Net worth and Account balances use values (step function). Footer under both charts when any
  investment account is in view: "Investment accounts use the values you entered; between two
  values only logged transfers and spending change them."
- No new report in P1 ("Investments over time" is P3).

### 6.6 Entry form, Transactions, Budgets, Recurring

- Unchanged behaviour. Investment accounts stay in the account pickers (transfers to/from them;
  HSA expenses). The "to account" of a transfer may be an investment account (already allowed).
- Recurring transfer rule Checking → Brokerage is the way to model a monthly contribution.

## 7. Requirements — product (P1)

| ID | Requirement | Acceptance |
|---|---|---|
| PORT-1 | `InvestmentKind` with 8 cases (§4.1). The account editor shows a **Kind** menu row only when Type = Investment (default Brokerage for a new one). Kind labels: Brokerage, 401(k) / 403(b), Traditional IRA, Roth IRA, HSA, 529 plan, Crypto, Other. Non-investment accounts store no kind. | UI: new account, Type Investment → `account.kind` appears; Type Checking → absent. Unit: mapping round-trip. |
| PORT-2 | Account rows' subtitle shows the kind instead of "Investment" ("401(k) · Sam"); an investment account without kind shows "Investment". | UI screenshot; app unit test of the label function. |
| PORT-3 | New investment account: the editor shows **Current value** (decimal, ≥ 0, optional) and **As of** (date, default today, ≤ today) instead of Opening balance. Save creates the account (opening balance 0) and, if a value was typed, its first valuation. | UI: create "Fidelity 401(k)" $98,400 → Accounts shows $98,400.00 "as of" today. |
| PORT-4 | Balance of a value-tracked account follows §4.2 everywhere a balance or net worth is shown (Dashboard, Accounts, detail, Reports). | FinanceCore examples 1–9 (§4.2); UI: value then transfer (PORT-24). |
| PORT-5 | Accounts with no valuation and every non-investment account show exactly the balance they showed before the upgrade. | FinanceCore: existing `BalancesTests`/`ReportsTests` pass with `valuations: []`; app: PORT-GR-3. |
| PORT-6 | Every value-tracked balance shown carries its as-of date in **text** ("as of Oct 1"; year shown when not this year); with no value, "No value entered". Net worth rows that include investment values carry "Investment values as of <oldest date>". No colour-only staleness, no badge, no reminder. | UI: row texts; VoiceOver label includes "value as of October 1". |
| PORT-7 | **Update Values** sheet (§6.3) is the only way to record a value: opened from the Dashboard Investments card, the Accounts list (both: accounts in view) and Account detail (one account). | UI: open from each; enter two values; Save; both rows show the new values and today's date. |
| PORT-8 | The sheet saves only rows with a number; one date applies to the batch; date ≤ today; values ≥ 0, rounded to cents. | FinanceCore: normalize; UI: one row empty → only one valuation created. |
| PORT-9 | One value per account per day: saving for a day that has one updates that valuation in place, and the row says so before Save ("Replaces $X entered for Oct 1"). | FinanceCore `upsert` tests; UI: enter twice same day → history has one entry for the day. |
| PORT-10 | Account detail screen (§6.2) for **every** account, pushed from Accounts list rows and Dashboard account/investment rows by **value-based** navigation (`AccountRoute.detail(id)`); the editor opens from its **Edit** button. | UI: tap Checking row → detail with balance; Edit → editor sheet. |
| PORT-11 | Value history list (newest first) with change vs previous value, split "Logged transfers ±$" (transactions dated in between, incl. HSA spending) and "Other ±$". Words "Up"/"Down" plus sign, not colour only. | FinanceCore `ValueHistory` tests; UI screenshot. |
| PORT-12 | The split never claims "gain" or "return": the label is "Other", with the footer "Other = market change and contributions you didn't log (e.g. from payroll)". | Copy review by sign-off. |
| PORT-13 | Edit a value (value, date, note) by tapping its history row; delete by swipe with one confirmation. Deleting makes the account use the previous value (or the old formula if none). | UI: delete newest → row shows the previous value and its date. |
| PORT-14 | Accounts list groups "Cash & credit" and "Investments" (with subtotal), and shows one Update Values button under the investment rows when any exist. | UI with sample data. |
| PORT-15 | Contributions: a transfer from any account into an investment account is a transfer (not income/expense, not in budgets) and, when dated after the account's latest value, raises its balance. Withdrawals likewise lower it. | FinanceCore example 2; UI PORT-24. |
| PORT-16 | HSA: expenses (and incomes) may be recorded on an HSA account like any account; they count in spending/income as today and change its balance after its latest value. | FinanceCore example 4. |
| PORT-17 | Payroll 401(k) contributions and employer match are **not** recorded in P1; they appear in "Other" (PORT-12). No UI asks for them. | — (scope) |
| PORT-18 | Dashboard Investments card (§6.4): conditional on a non-archived investment account in view; total, rows with as-of dates, Update Values button; header "Investments · <person>" under a filter. Accounts card lists the other accounts; its Net worth row still includes investments, with caption. | UI: no investment account → no card; sample data → card with 2 rows. |
| PORT-19 | Iteration B: card id **`investments`** is a known `DashboardLayout` id, default position after `accounts`, shown; listed in the editor with the caption "Shows once you have an investment account". **Scope: Iteration B** (§13); P1 hard-codes the card after `accounts`. | FinanceCore `DashboardLayoutTests`: stored layout without `investments` → inserted after `accounts`, shown. |
| PORT-20 | Person filter: valuations belong to their account's person; Dashboard card, net worth and Reports include only accounts in view; Joint only under Everyone; Accounts list and its Update Values stay household-wide (existing note). The Update Values sheet shows the owner on each row in a household. | UI: filter = partner → card shows only partner's accounts; sheet rows say "· Sam". |
| PORT-21 | Reports Net worth / Account balances use values (step between values); footer copy §6.5. | FinanceCore R2 tests (month with no value → previous value + flows). |
| PORT-22 | Empty states: no investment accounts → nothing new anywhere except the Accounts footer line; investment account without value → "No value entered" row text and detail empty state (§6.2). | UI. |
| PORT-23 | Sample data includes "Brokerage" and "401(k)" with 12 month-end values and a monthly $300 transfer rule; deterministic; flagged sample; Clear removes them. | FinanceCore `SampleDataTests` (determinism, values ≥ 0); app `SampleDataServiceTests`. |
| PORT-24 | End-to-end truth: after "value $50,000 on day D" and "transfer $500 Checking → Brokerage on D+1", Brokerage = $50,500, Checking −$500, net worth unchanged, the month's spending unchanged, budgets unchanged. | UI test with screenshot. |
| PORT-25 | Accessibility: Update Values and Account detail work at Accessibility XL (wrapping, nothing truncated; Save reachable); every value field labelled "<account> value"; history rows read as one element ("October 1, 50,000 dollars, up 2,000 since September 1, logged transfers 500, other 1,500"); decimal pads have the hide control. | UI at `AccessibilityXL`; VoiceOver labels asserted via accessibility label queries. |
| PORT-26 | Docs: `PRODUCT.md` decisions, `ARCHITECTURE.md` domain contract (balance rule, Valuation), `DATA_FORMAT.md` (backup v3, valuations, kind, CSV note), `PRIVACY.md` (values stay local), `AGENT_GUIDE.md` (no new hooks unless added). | Sign-off checks docs. |

## 8. Requirements — data safety (for the Guardrails PM)

Every item below is blocking for P1. "Fixture" = a real store written by that release's code
(`App/MigrationFixtures/README.md`).

| ID | Requirement | Failure it prevents | Acceptance (test) |
|---|---|---|---|
| PORT-GR-1 | **Schema change is reviewed:** `ValuationRecord` (9 properties, incl. `sourceRaw`) and `AccountRecord.investmentKindRaw` (default `""`) are added to the approved `schema.txt` only with a Guardrails PM review; no existing property is renamed, retyped or removed. | Unreviewed model drift. | `SchemaTripwireTests` fails before the `schema.txt` update and passes after; `testNothingReleasedWasRemoved` passes against v0.2 and v0.3. |
| PORT-GR-2 | **Lightweight migration from every released store:** v0.2 and v0.3 fixtures open with the P1 build; every record field for field; zero `ValuationRecord`s; every `AccountRecord.investmentKindRaw == ""`; `toDomain()` gives `investmentKind == nil` with no fallback. | Upgrade loses or misreads data. | `MigrationGuardrailTests` (existing tests, unchanged expectations) + `testEveryMigratedRecordDecodesWithoutFallbacks` extended for the new property. |
| PORT-GR-3 | **Upgrade changes no number:** for each fixture, every account balance and net worth computed by the P1 build equals the value computed with the old formula. GR candidate 5 notes the released fixtures lack an `investment` account; the test therefore also runs on a synthetic copy where one fixture account's type is set to `investment` (no values → old formula). | The new balance rule silently changes old balances. | New `MigrationGuardrailTests.testBalancesUnchangedAfterUpgrade` (compares `Balances` with `valuations: []` vs with the migrated store's valuations, which are none). |
| PORT-GR-4 | **New fixture `v0.4`**, written from the **committed P1 code right after P1 commits** (§13: the user installs from `main`): investment accounts of every kind, a joint and a partner one, a valuation with an unknown `sourceRaw` and an account with an unknown `investmentKindRaw`, an archived one with values, ≥ 3 values per account incl. two on the same day, a past-year value, a value with a note with non-ASCII text, a value with 12 integer digits + cents, sample-flagged values, an account changed from investment to checking that still has values; plus GR candidate 5's list. Added to `versions` and `fixtureDates`; manifest format 2. | The *next* release breaks P1 data unnoticed. | `testEveryFixtureFolderIsTested`; manifest covers every stored field (`testManifestCoversEveryStoredField`). |
| PORT-GR-5 | **Launch path adds nothing new:** seeding and the recurring processor never create, change or delete a `ValuationRecord`. | A launch-time job writes values. | `testLaunchPathOnAnOldStoreOnlyAddsTheDueItems` extended to the v0.4 fixture: valuation set identical before/after. |
| PORT-GR-6 | **Backup v3:** `currentSchemaVersion = 3`; v3 carries `valuations` and `investmentKind`; every field of every valuation and account survives export → decode → restore (ids, dates to the ms, money strings exact, note, timestamps). | Values lost on a new phone. | FinanceCore `BackupCodecTests` round-trip; app `BackupServiceTests` export → restore → compare every field. |
| PORT-GR-7 | **Old backups still load:** v1 and v2 files decode with `valuations = []` and `investmentKind = nil`; a v4 file is refused with "update the app". Golden files `backup-v1.json`, `backup-v2.json` (non-empty rules, owners, partner name — GR candidate 1) and `backup-v3.json` are committed and decoded in tests. | Restoring an old backup fails or mis-decodes. | `WireFormatGoldenTests` / codec tests on the golden files. |
| PORT-GR-8 | **Sample scope:** backups exclude `isSample` valuations; a sample account referenced by a user valuation is backed up as a normal account; "Clear sample data" deletes only `isSample` valuations and keeps (un-flags) a sample account referenced by a user valuation. | Clearing sample data deletes the user's values, or a backup points at a missing account. | `SampleDataServiceTests` + `BackupServiceTests` new cases, with a negative control (drop valuations from `accountsInUse` → test fails). |
| PORT-GR-9 | **No silent value fallbacks:** an unknown `investmentKindRaw` (from a newer build/backup) is shown as "Investment" but the stored raw value is **never rewritten** on read or on an unrelated edit (the editor writes the kind only if the user changed it). Same for the backup decoder: an unknown kind string is kept verbatim (decode `investmentKind` as `String` on the wire, map at the edge). | A downgrade-then-upgrade or an edit erases a kind. | App unit: record with `"futureKind"` → edit the name → raw still `"futureKind"`; codec: unknown kind round-trips. |
| PORT-GR-10 | **Pinned wire values:** `InvestmentKind` raw values, backup keys (`valuations`, `investmentKind`, valuation field names), and `AccountType` raw values unchanged (no new cases). Dashboard card id `investments` pinned with the DASH ids. | Renaming a raw value orphans stored data. | `WireFormatGoldenTests` asserts the exact arrays; `PinnedLocationsTests` (card id). |
| PORT-GR-11 | **One value per account per day, never auto-deleted:** the app writes through `ValueHistory.upsert` (update in place, id kept). If the store or a backup already holds two values for one account and day, both are kept and shown; the math picks the latest `updatedAt` then `id`. No code path deletes a valuation except the user's explicit delete (PORT-13), restore/erase (all records) and Clear sample data (flagged only). | Dedup logic deletes user data. | FinanceCore tie tests; G5 static check: `ValuationRecord` deletes only in `ValuationService`, `BackupService`, `SampleDataService` (allow-list with reasons). |
| PORT-GR-12 | **Precision:** values are normalized to 2 decimal places before every write and compare; a value up to 999,999,999,999.99 round-trips exactly through the store (REAL) and the backup. P2's quantities/prices are stored as canonical decimal strings, never `Decimal`. | REAL noise shows $50,000.000000001 or breaks same-day matching. | App unit: write/read extremes through an on-disk container; FinanceCore: normalize tests. |
| PORT-GR-13 | **Destructive paths cover the new record:** restore replaces valuations with the backup's (one save, rolled back on failure — nothing changed if it fails before the save); erase all removes them; the restore confirmation counts them ("N account values"). | Restore leaves stale values of the old data mixed with new accounts, or reports wrong counts. | `BackupServiceTests`: restore over a store with values → only the backup's; failure injection before save → original values intact. |
| PORT-GR-14 | **Account edits never delete values:** changing type away from Investment, archiving, renaming, changing owner keep every valuation; the editor's footer says "N values are kept but not used while the type isn't Investment". | A type change "cleans up" history. | App unit: change type → valuation count unchanged; change back → balance uses values again. |
| PORT-GR-15 | **Single deletion path for a value:** `ValuationService.delete(id:context:)` deletes exactly one record by id and saves; it refuses (no-op) if the id isn't found. | A swipe deletes the wrong record (stale index). | App unit: two accounts with values; delete one id → only that record gone. |
| PORT-GR-16 | **CSV import doesn't touch existing accounts or values:** the kind guess applies only to accounts the import creates; no valuation is created or changed by a transactions CSV import. | Import rewrites user settings. | `CSVImportCommitTests` new case. |
| PORT-GR-17 | **Downgrade decided and documented** (GR candidate 8): run the 0.3 build against a copy of the v0.4 fixture once and record what happens (refuses to open / opens and drops the table / opens and ignores). If anything other than "ignores and keeps the table", `HANDOFF.md` gets a pre-downgrade step: "Back up first; a 0.3 build can lose account values". | The developer-customer runs an older branch on his phone and loses values. | Guardrails PM records the result in `GUARDRAILS.md`. |
| PORT-GR-18 | **Gate can't shrink:** every new guardrail test above is added to `verify.sh`'s required-test list by name. | A renamed test silently stops running. | Negative control: rename one → gate fails. |

## 9. Later iterations (scoped, not specified)

**P2 — Holdings from files**: specified in §14 (lead PM decision: part of this request).

**P3 — Performance**
- Unrealized gain from P2 cost basis ("Gain +$12,400 · cost basis from your Oct 1 file").
- Allocation by user tag per symbol (Stocks / Bonds / Cash / Other), never fetched.
- Contributions: decide with real use whether to model payroll contributions/match (e.g. a
  recurring "contribution" that is excluded from income) so "Other" becomes "Market".
- "Investments over time" report.

## 10. Test plan

**FinanceCore unit (Linux, `swift test`)**
- `BalancesTests`: all existing cases with `valuations: []` unchanged; §4.2 examples 1–9; asOf
  before first value; archived; ties; type not investment ignores values; calendar day boundary
  (value Oct 1 noon vs transaction Oct 1 23:59 → included; Oct 2 00:01 → added).
- `ValueHistoryTests`: change/loggedFlows/otherChange; first entry; flows on the boundary days;
  upsert (same day → update, keeps id; other day → insert); normalize rounding.
- `ReportsTests`: net worth over time with values (month without value carries the previous value
  + flows); account series.
- `BackupCodecTests` / `WireFormatGoldenTests`: v3 round-trip; v1/v2/v3 golden files; v4 refused;
  unknown kind kept; pinned raw values and keys.
- `TransactionCSVTests`: kind guesses incl. "hsa", "Roth IRA", "Fidelity 401(k)"; existing
  guesses unchanged.
- `SampleDataTests`: deterministic values and rule; values ≥ 0.
- `DashboardLayoutTests` (Iteration B code): `investments` inserted after `accounts`.

**App unit (Mac)**
- Mapping `ValuationRecord` ↔ `Valuation`, `investmentKindRaw` ↔ kind, unknown raw preserved.
- `ValuationService` save (upsert) and delete (by id only).
- `BackupServiceTests`: export/restore every field; sample scope; restore failure; counts.
- `SampleDataServiceTests`: clear keeps user values; un-flags sample account in use by a value.
- `CSVImportCommitTests`: kind on new accounts only.
- Precision extremes through an on-disk container.

**Guardrail tests (gate, by name)** — PORT-GR-1…18: `SchemaTripwireTests`, `MigrationGuardrailTests`
(+ `testBalancesUnchangedAfterUpgrade`, v0.4 fixture), `PinnedLocationsTests`, the new backup /
sample / service tests, G5 allow-list check; each with a negative control on a temp copy.

**UI tests (`App/UITests`, with screenshots reviewed)** — new `PortfolioTests`:
1. Create investment account with kind 401(k) and current value → Accounts "Investments" section,
   "401(k)", value, "as of" today.
2. Update Values from the Dashboard card with two accounts, one left empty → only one changes.
3. Same-day re-entry shows "Replaces …" and keeps one history entry.
4. PORT-24 end-to-end (value, transfer, net worth unchanged, month spending unchanged).
5. Account detail: history row split text; delete newest → previous value shown.
6. Person filter: partner → card shows only partner's accounts; Joint hidden.
7. No investment accounts → no Investments card; Accounts footer line present.
8. Sample data → Investments card with 2 accounts; Reports net worth not flat.
9. Accessibility XL: Update Values sheet and detail (Save visible, labels wrap).
10. Navigation: Dashboard → investment row → detail → Add tab → Cancel → back → still works;
    More → Accounts → detail → Add → Cancel → back (the P0 bug class).
11. Existing tests that tapped an account row to open the editor now go through detail → Edit.
- Onboarding: Investment not offered as the first account type.

## 11. Edge cases

- **Value dated before transactions already logged**: e.g. value Sep 1 entered on Oct 12, with
  transfers Sep 5 and Oct 3 → both added on top (they are after Sep 1). Explained by the sheet
  footer.
- **Backdated transfer** to a day ≤ the latest value: does not change the investment balance
  (assumed included); the other account changes; net worth changes by that amount — correct when
  the value already reflected it. The detail header's "incl. +$500 logged since" makes it visible.
- **Value for a future date**: not allowed (date ≤ today).
- **Archived investment account**: excluded from net worth and Update Values; history kept and
  viewable from the archived row's detail.
- **Account deleted**: not possible (archive-only, unchanged).
- **Restore while Account detail is open in More**: detail looks up by id; if gone, it shows "This
  account is no longer here." and nothing else (no record read). Dashboard stack is rebuilt
  (existing).
- **Currency**: values are in the app currency (no FX in P1); changing the currency code relabels
  them like every amount today.
- **Crypto with many decimals**: P1 stores the account value only (2 dp); quantities are P2.
- **Zero value** (account closed/emptied): allowed; no prompt to archive (calm); the user archives
  when they want.
- **Joint 401(k)** doesn't exist in real life, but Joint is allowed (brokerage often joint).

## 12. Open questions (lead PM decides) — with recommendations

1. **Holdings in v1?** *Recommend: no.* Manual prices are high-friction without a feed; P2 brings
   holdings from the brokerage's own CSV.
2. **Sub-kind field vs new `AccountType` cases?** *Recommend: sub-kind* (`investmentKind`), so
   `AccountType` and every released reader stay unchanged; added in the same schema change as
   `ValuationRecord` (one migration, one fixture).
3. **Does a value "as of Oct 1" include transactions dated Oct 1?** *Recommend: yes* (end of day).
   Simple to explain; matches statements ("value at close of Oct 1").
4. **Which accounts are value-tracked?** *Recommend: `investment` only in P1.* Math is generic, so
   "other" assets (house, car) and loans can opt in later without a schema change.
5. **Payroll 401(k) contributions / employer match?** *Recommend: not recorded in P1*; shown as
   "Other" with honest wording (PORT-12). Revisit in P3 with real use.
6. **Cost basis / gains in v1?** *Recommend: no* (P3, from positions files). Wrong gains are worse
   than none.
7. **Account detail for every account (row tap no longer opens the editor)?** *Recommend: yes*, one
   behaviour for all rows; Edit in the toolbar. Detail shows the last 5 transactions + "Show all"
   pushed in the same stack (no cross-tab jump).
8. **Dashboard: own `investments` card or inside `accounts`?** *Recommend: own conditional card*,
   id `investments` reserved now in the Iteration B pinned id list (default after `accounts`).
   Net worth stays on the accounts card and includes investments.
9. **One batch "Update Values" sheet or per-account only?** *Recommend: one sheet used for both*
   (all accounts in view, or one); the monthly ritual for ~6 household accounts is one screen and
   one Save.
10. **Prefill the value field with the last value?** *Recommend: no*; empty field with "Last: $X on
    <date>" under it. A prefilled number on a decimal pad must be deleted first and invites saving
    an unchanged value as a new data point.
11. **Negative values?** *Recommend: not allowed in P1* (sign errors; margin debt is rare). Zero is
    allowed.
12. **Staleness signal?** *Recommend: the as-of date in text only* (year when not this year). No
    "old" colour, no badge, no reminder (calm).
13. **Valuations in CSV in P1?** *Recommend: no*; backup v3 carries them; own valuations CSV in P2.
14. **Investment in onboarding?** *Recommend: remove from onboarding's type picker* (first account
    is where you spend); add investments from Accounts.
15. **Order of work?** *Recommend:* finish Iteration A → P0 nav fix → Iteration B (with
    `investments` id reserved) → P1. P1 needs the value-based navigation and adds a Dashboard card.
16. **Downgrade policy** (PORT-GR-17)? *Recommend:* measure once on a copy, document it, and add
    "back up before running an older build" to `HANDOFF.md` if it is destructive. The user is the
    developer and can install older builds.

## 13. Lead PM review

Reviewed 2026-10-12 by the lead PM against the tenets. **Approved for build**, with these decisions:

- §12 Q1–Q14, Q16: **accepted as recommended.** No network means no quotes; values the user
  enters or a file they export are the only sources. Live quotes would be a tenet change (user's call).
- §12 Q15 (order): **changed.** The user asked for the portfolio as the next step, so the order is
  Iteration A → P0 (More navigation fix) → **P1 → P2** → Iteration B. P1 adds the conditional
  `investments` card to today's fixed Dashboard (after `accounts`); Iteration B's
  `DashboardLayout` then lists `investments` as a known id, and DASH-11 inserts it into layouts
  saved before B. PORT-19 moves to Iteration B's scope unchanged.
- **P2 is in this request, not "later".** The user named stocks and ETFs; P1 alone shows account
  totals only. P2 (positions CSV import → holdings; valuations CSV) is built directly after P1 is
  signed off. Before P2's build, the feature PM specifies it to P1's level (PORT-P2-n, GR set).
  P3 (gains, allocation, contributions) waits for real use.
- PORT-GR-4: the v0.4 fixture is written from the **committed P1 code** right after P1 commits
  (the user installs builds on their phone from `main`), not at App Store release time.
- PORT-GR-17: measure the downgrade during P1's Guardrails review.

## 14. P2 — Holdings from files

Status: **draft for lead PM review** · 2026-10-12 · built directly after P1 is signed off (§13).
Builds on P1 unchanged: an account's balance is still its latest **valuation** + later
transactions (§4.2). P2 adds *what the valuation is made of* (holdings), read from a file the
user exported from their brokerage, plus a CSV of values for backfill and export.

### 14.1 Problem and job

"I hold VTI, VXUS and a few stocks at Fidelity and Schwab; my partner's Roth is at Vanguard. Once a
month I want to see what we hold and what it's worth, without typing every position." With no
network the app can't price a ticker; the brokerage already has, in its own positions export.
Second job: "I have a year of month-end balances in a spreadsheet / in Monarch — let me load them
so net worth over time starts with history", and "let me take my values out of the app".

### 14.2 Scope

**In (P2)**
1. **Positions import** (FinanceCore parser + import plan; app preview + one save): presets
   Fidelity, Schwab, Vanguard, Generic. One file may hold several brokerage accounts; each maps to
   an app investment account. Per mapped account it writes **one valuation for the as-of day**
   (source `positionsFile`) whose value is the file's total, and its **holdings**.
2. **Holdings as of …** section in Account detail (sorted by value; symbol, name, shares, price,
   value; text only).
3. **Values CSV** `date,account,value,note`: export (all values) and import (backfill), with a
   Monarch balances preset; never overwrites an existing value without an explicit choice.
4. **Holdings CSV export** (read-only copy of every holding; the user owns the data).
5. Backup **schemaVersion 4** (holdings, `positionsImportKey`), sample holdings, fixture v0.5.
6. Cost basis **stored if the file has it, not shown** (decision and reason in §14.4).

**Out (P3 or never)**: gains/returns, allocation, % of account, per-lot data, dividends, price
history per symbol, symbol lookup/validation (needs network), manual entry or editing of holdings
(holdings come only from files — one way; values stay editable via Update Values), manual column
mapping UI (Generic matches header names, §14.6.5), OFX/QFX files (later candidate), PDF statements.

### 14.3 Research notes (author's knowledge — verify against real exports, OQ-P2-1)

- **Fidelity** "Download" on Positions → `Portfolio_Positions_Mon-DD-YYYY.csv`: all accounts in
  one file, one header row, rows grouped by account, money columns with `$`/`+`/`%`, `--` for
  empty, core money-market rows with `**` after the symbol, a "Pending Activity" row, then a blank
  line and quoted disclaimer paragraphs and a "Date downloaded …" line. NetBenefits (401(k))
  exports differ → Generic.
- **Schwab** "Export" on Positions: a title line ("Positions for account Individual ...123 as of
  10:15 AM ET, 10/12/2026"), a blank line, a header row (column names have changed over time,
  e.g. `Quantity` vs `Qty (Quantity)`, `Market Value` vs `Mkt Val (Market Value)`), position rows,
  then "Cash & Cash Investments" and "Account Total" rows. The "All accounts" export repeats
  title + header per account.
- **Vanguard** holdings download (`OfxDownload.csv`): a first block `Account Number, Investment
  Name, Symbol, Shares, Share Price, Total Value` (settlement fund as a row), blank lines, then a
  **transactions** block with its own header. Only the first block is positions.
- Other apps: Empower/Monarch import nothing like this (they use feeds). Sharesight/Kubera accept
  broker CSVs with per-broker templates and a generic template — the same split as ours.

### 14.4 Model

FinanceCore (Foundation only, Linux-tested):

```swift
public enum HoldingKind: String, Codable, Hashable, Sendable, CaseIterable {
    case security   // stock, ETF, fund, bond, crypto coin …
    case cash       // cash, core / sweep / settlement money market
    case pending    // "Pending Activity" (Fidelity): value only
}

public struct Holding: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var valuationId: UUID      // the valuation (account + as-of day) this holding belongs to
    public var accountId: UUID        // denormalized copy of the valuation's account (orphan safety, queries)
    public var symbol: String         // as in the file, trimmed, trailing "*" removed ("SPAXX**" → "SPAXX"); may be ""
    public var name: String           // description as in the file; may be ""
    public var quantityText: String   // canonical decimal string, "" if the file has none (cash/pending)
    public var priceText: String      // canonical decimal string, "" if none
    public var value: Decimal         // market value, 2 dp (normalized like Valuation.value); may be negative
    public var costBasisText: String  // canonical decimal string of TOTAL cost basis, "" if the file has none
    public var kindRaw: String        // HoldingKind raw value, kept verbatim
    public var sortOrder: Int         // row order in the file (stable display tie-break)
    public var createdAt: Date
}
```

- **Canonical decimal string** (`DecimalText.canonical(_:)`): parsed with POSIX rules from the
  cleaned cell, written with `.` separator, no grouping, no `+`, no trailing fractional zeros, no
  exponent, leading `-` for negatives, `0` for zero (`"1,234.5600"` → `"1234.56"`, `"0.12345678"`
  stays). Never through `Double`. Up to 38 significant digits are kept as written (Decimal's
  limit); more is a row error. Display rounds shares to at most 8 dp and price to at most 4 dp;
  the stored text is never rounded.
- **Holding value**: the file's value column when present; else `quantity × price` rounded to 2 dp
  (`.plain`); cash/pending rows need a value. If both exist and differ by more than
  max($0.05, 0.1 % of value), the preview shows a row warning; the file's value is still used.
- **Valuation total** for an imported account = Σ holding values (all kinds) = what the
  brokerage calls the account total. If the file has a total row and Σ differs by more than
  $0.01 × rows, the preview warns "Rows add up to $X; the file says $Y" and uses Σ (the parts the
  user sees must add up to the total shown). A negative total blocks that account (P1: values ≥ 0).
- **Account detail "holdings as of"** = the holdings of the account's **latest valuation that has
  holdings**. If a newer valuation without holdings exists, the section says so (§14.7.3).
- **Cost basis — decision: store, don't show.** Fidelity and Schwab files carry it; the user
  rarely keeps old files, so dropping it now makes P3 gains impossible for past months. Storing
  text costs one string column, shows no number that could be wrong (nothing displays it in P2),
  and is in backups and the holdings CSV export (the user's data either way). Only the **total**
  per position is stored (average cost is derivable, and Fidelity's per-share column is often `--`).

Stored (SwiftData; same conventions as §4.3):

```swift
@Model final class HoldingRecord {            // NEW entity
    var id: UUID = UUID()
    var valuationId: UUID = UUID()
    var accountId: UUID = UUID()
    var symbol: String = ""
    var name: String = ""
    var quantityText: String = ""
    var priceText: String = ""
    var value: Decimal = 0
    var costBasisText: String = ""
    var kindRaw: String = "security"
    var sortOrder: Int = 0
    var isSample: Bool = false
    var createdAt: Date = Date()
}

// AccountRecord — one new property:
var positionsImportKey: String = ""   // "<preset>:<last 4 chars of the file's account id>", e.g. "fidelity:5678"; "" = never mapped
```

`positionsImportKey` lets the next import of the same file pre-select the same app account (the
app fills, the user confirms). Only the **last 4 characters** are stored, never a full account
number (privacy, §14.10).

**Re-import of the same day** (same app account, same as-of day): the import **updates that day's
valuation in place** (P1's upsert: id kept, value = new total, `sourceRaw = positionsFile`, note
set to "Imported from <preset> file" only if the note was empty) and **replaces exactly that
valuation's holdings** (old ones deleted, new ones inserted, in the same save). If that day's
valuation was entered by hand, it becomes an imported one; the preview says "Replaces the value
$X you entered for Oct 1". Nothing of any other day changes.

**What an import never touches**: transactions, recurring rules, budgets, categories, other
accounts, other days' valuations and holdings, account name/type/kind/owner/archived/opening
balance. It writes only: the mapped accounts' valuation for the chosen day and its holdings;
`positionsImportKey` of an account the user mapped; and accounts the user chose to create in the
preview ("New investment account").

**Deleting a value** (P1 PORT-13) that has holdings deletes its holdings in the same save; the
confirmation names them ("Delete the value of Oct 1 and its 12 holdings?").

### 14.5 Backup — schemaVersion 4

- Bump reason: a P1 app (reader v3) would restore a v4 file without its holdings (silent loss).
- New top-level array `holdings` (optional on read; absent in v1–v3 = `[]`). Holding: `id`,
  `valuationId`, `accountId`, `symbol`, `name`, `quantity` (string, omitted when empty), `price`
  (string, omitted when empty), `value` (money string), `costBasis` (string, omitted when empty),
  `kind` (string, kept verbatim), `sortOrder`, `createdAt`. Quantity/price/costBasis are written
  **byte-for-byte as stored** (never re-formatted).
- Account: new optional `positionsImportKey` (omitted when empty).
- Sample holdings excluded (same scope as other sample records).

### 14.6 Positions CSV parsing (FinanceCore `PositionsCSV`)

Pure function: `PositionsCSV.parse(text: String, preset: PositionsPreset) -> PositionsFile`
(`accounts: [FileAccount]` each with `fileAccountId`, `fileAccountName`, `rows`, `fileTotal?`;
`asOfDate?`; `skipped: [(line, reason)]`; `warnings`). Never throws, never crashes; a file it
can't use returns zero accounts and one reason.

#### 14.6.1 Shared rules (every preset)

- Text decoding as the transactions import (UTF-8, BOM stripped, Latin-1 fallback); RFC 4180
  via `CSVCodec.decode`; CRLF/LF; trailing empty columns ignored (Fidelity lines end with `,`).
- **Header search**: scan up to the first 50 lines for a row whose cells (trimmed, case-folded,
  `_` = space, inner whitespace collapsed) contain the preset's required columns. Lines before it
  are preamble (titles, dates).
- **Block end**: a fully blank row ends a block. After it, the parser keeps scanning for another
  header of the same preset (Schwab "all accounts"); a header of another shape (Vanguard's
  transactions block) or prose (Fidelity disclaimer) ends the file.
- **Cell cleaning** for numbers: trim; strip `$`, `€`, `£`, `,`, spaces, a leading `+`, a trailing
  `%` (percent columns are never used for values anyway); `(12.50)` and trailing `-` → negative;
  `--`, `-`, `n/a`, `N/A`, empty → *none*. Anything else that isn't a number → row error.
- **Row classification** (in order):
  1. Total rows → `fileTotal`, not a holding: first non-empty cell or symbol/description equals
     (case-insensitive) "Account Total", "Total", "Totals", "Grand Total".
  2. Pending: symbol or description "Pending Activity" / "Pending" → kind `pending` (value only).
  3. Cash: Schwab "Cash & Cash Investments"; any symbol ending in `**` (Fidelity core position);
     description containing "HELD IN MONEY MARKET", "CASH", "Core Position", "Sweep",
     "Settlement Fund" (case-insensitive), or symbol in a small known list (`SPAXX`, `FDRXX`,
     `FCASH`, `SWVXX`, `VMFXX`, `CORE`, `CASH`) → kind `cash`. A cash row keeps its symbol/name.
  4. Otherwise `security`. A security row needs a symbol or a name, and a value or
     quantity + price; else skipped with a reason ("No value or quantity and price").
- Zero-value rows with zero quantity are skipped silently (counted as "empty lines").
- **As-of date**: from the preset's date source (below); else none → the preview asks (default
  today). Never from the file name alone (renamed files lie) — the file name is only a fallback
  suggestion when no date is in the content, marked "From the file name".
- Limits: files over 5 MB or 20,000 rows are refused with a message (P2-GR-15).

#### 14.6.2 Fidelity (`fidelity`)

Header (as best known; the column set has changed over the years — match by name, extra columns
ignored):

`Account Number,Account Name,Symbol,Description,Quantity,Last Price,Last Price Change,Current Value,Today's Gain/Loss Dollar,Today's Gain/Loss Percent,Total Gain/Loss Dollar,Total Gain/Loss Percent,Percent Of Account,Cost Basis Total,Average Cost Basis,Type`

| Field | Column |
|---|---|
| Required | `Account Number`, `Symbol`, `Current Value` |
| Account id / name | `Account Number` / `Account Name` (rows group by number) |
| Symbol / name | `Symbol` (strip trailing `*`) / `Description` |
| Quantity / price | `Quantity` / `Last Price` |
| Value | `Current Value` |
| Cost basis | `Cost Basis Total` |
| As-of date | a line `Date downloaded <Mon-DD-YYYY> …` anywhere after the data, else none |
| Ignored | gains, percents, `Type` (Cash/Margin: two rows of one symbol stay two holdings) |

#### 14.6.3 Schwab (`schwab`)

Title line `Positions for account <name> ...<digits> as of <time>, <MM/DD/YYYY>` (or
`"Positions for All-Accounts as of …"` then per-account title lines `<name> ...<digits>`), blank,
header, rows. Known header variants (both accepted per column):

`Symbol,Description,Quantity | Qty (Quantity),Price,Price Change %,Price Change $,Market Value | Mkt Val (Market Value),Day Change %,Day Change $,Cost Basis,Gain/Loss %,Gain/Loss $,Ratings,Reinvest Dividends?,Capital Gains?,% Of Account,Security Type`

| Field | Column |
|---|---|
| Required | `Symbol`, one of `Market Value` / `Mkt Val (Market Value)` |
| Account id / name | from the title line before the header: digits after `...` / text before them; no title → one unnamed account |
| Quantity / price / value | `Quantity` or `Qty (Quantity)` / `Price` / market value |
| Cost basis | `Cost Basis` |
| Cash / total | "Cash & Cash Investments" → cash; "Account Total" → total |
| As-of date | `MM/DD/YYYY` in the title line |

#### 14.6.4 Vanguard (`vanguard`)

First block header: `Account Number,Investment Name,Symbol,Shares,Share Price,Total Value`
(required: `Account Number`, `Total Value`, and `Symbol` or `Investment Name`). Rows group by
account number; the settlement fund row (e.g. `VMFXX`, "… Money Market …", "Settlement Fund")
→ cash. No account name in the file (name = "Vanguard …<last 4>"). No cost basis. No date in the
file → the preview asks (default today). The second (transactions) block is ignored.

#### 14.6.5 Generic (`generic`) — header matching like the transactions import

For NetBenefits/Empower 401(k) exports, HSA providers, crypto exchanges, spreadsheets. Column
names matched case-insensitively, `_` = space, any order, first match wins per field:

| Field | Accepted header names |
|---|---|
| Symbol | `Symbol`, `Ticker`, `Asset`, `Fund Symbol`, `Code` |
| Name | `Name`, `Description`, `Security`, `Security Name`, `Investment`, `Investment Name`, `Fund`, `Fund Name`, `Holding` |
| Quantity | `Quantity`, `Shares`, `Units`, `Qty`, `Share Balance`, `Shares Held` |
| Price | `Price`, `Last Price`, `Share Price`, `Unit Price`, `Closing Price`, `Price Per Share`, `NAV` |
| Value | `Value`, `Market Value`, `Current Value`, `Total Value`, `Balance`, `Ending Balance`, `Amount` |
| Cost basis | `Cost Basis`, `Cost Basis Total`, `Total Cost`, `Cost` |
| Account | `Account`, `Account Number`, `Account Name`, `Plan`, `Plan Name` (absent → one account) |
| Date | `Date`, `As Of`, `As Of Date` (first row's value; `yyyy-MM-dd` or `M/d/yyyy`) |

Required: Symbol or Name, and Value or (Quantity and Price). The preview **shows the mapping**
("Value ← Balance", "Quantity ← Units") so a wrong guess (e.g. a crypto file whose `Balance` is
coins) is visible before anything is written; the fix is to rename the column in the file (no
mapping UI in P2, OQ-P2-4).

### 14.7 UX

#### 14.7.1 Entry points (one flow)

- **Update Values sheet** (P1 §6.3) gets a first row **Import Positions File…** — the monthly
  ritual starts there. **More → Import / Export** lists **Import positions file…**, **Import
  values (CSV)…**, **Export values (CSV)**, **Export holdings (CSV)** next to the existing items
  (that screen is where every import/export lives). Both open the same import flow.
- Flow: choose preset (Fidelity / Schwab / Vanguard / Other (Generic)), then `fileImporter`
  (`.commaSeparatedText`, `.plainText`; security-scoped read; the file is not copied into the app).

#### 14.7.2 Import preview (sheet; writes nothing)

```
Cancel          Import Positions          Import
As of  [ Oct 12, 2026 ▾ ]   "From the file"          ← app fills; user can change; ≤ today
FIDELITY …5678 · "Individual"
  Import into  [ Fidelity Brokerage · Me ▾ ]          ← pre-selected via positionsImportKey / name
  14 holdings · $98,412.37 (file total $98,412.37)
  Replaces the value $97,000.00 you entered for Oct 12   ← only if the day has one
FIDELITY …9012 · "ROTH IRA"
  Import into  [ Choose… ▾ ]   (Skip · New investment account "ROTH IRA" (Roth IRA) · existing…)
  6 holdings · $41,580.00
SKIPPED LINES (3)                                       ← row number + reason, collapsed
  Line 22: "No value or quantity and price"
WARNINGS (1)
  …5678 VTI: shares × price differs from the value by $0.40 (file value used)
```
- Each file account: target menu = **Skip** (default when nothing matches), the non-archived
  investment accounts (owner shown), or **New investment account** (name from the file, kind
  guessed by §4.5's rules; owner Me — changeable later). A target can be chosen for only one file
  account (two file accounts → one app account would overwrite each other's day: blocked with a
  message).
- **Import** is enabled when at least one file account has a target. Tapping it saves everything
  in **one** save and closes; a result line in the Import/Export or Update Values screen says
  "Imported 20 holdings into 2 accounts for Oct 12." On failure nothing is written and the error is
  shown.
- A date older than the account's latest value: the row says "Older than the Oct 15 value; the
  account balance won't change" (P1 anchor rule), import still allowed (history backfill).
- Cancel at any time writes nothing.

#### 14.7.3 Account detail — Holdings as of …

Below the value history header block, for an account with any holdings:
```
HOLDINGS AS OF OCT 12, 2026                     $98,412.37
 VTI   Vanguard Total Stock Market ETF          $52,104.10
       212.5 sh × $245.20
 VXUS  Vanguard Total Intl Stock ETF            $20,310.55
       331.12345678 sh × $61.34
 AAPL  Apple Inc                                 $9,876.00
       …
 Cash  Fidelity Government Money Market (SPAXX)  $4,210.11
 Pending activity                                  −$120.00
footer: "From a Fidelity positions file. Values are from the file, not live prices."
```
- Sorted by value, largest first (ties: file order). Each row: symbol (headline weight) — or the
  name when there's no symbol — name (secondary, up to 2 lines), "<shares> sh × <price>" when
  both exist, value right-aligned. Cash/pending rows say "Cash"/"Pending activity" in text.
  Negative values have a minus sign (and the theme's negative colour as an extra, never only).
- Shares show up to 8 dp, trailing zeros trimmed, locale grouping; price up to 4 dp.
- If a newer valuation without holdings exists: header "Holdings as of Oct 12" and a line "The
  account value was updated on Oct 15; holdings are from Oct 12." (text, no colour).
- Header total = Σ holding values of that valuation; it equals that valuation's value unless the
  user later replaced the value by hand on the same day — then a line "Holdings add up to $X; the
  value you entered for Oct 12 is $Y."
- More than 25 holdings: the first 25 and "Show all N" (pushed list in the same stack).
- Value history rows (P1 PORT-11) carry "From file" for imported values.
- No editing of holdings (one way: files). To fix a wrong import: re-import the day, or delete
  that value (deletes its holdings).

#### 14.7.4 Values CSV

- **Export** `finance-values-yyyy-MM-dd.csv`: `date,account,value,note` — every non-sample
  valuation (archived accounts included), oldest first; `date` `yyyy-MM-dd` (local day), `value`
  plain decimal, RFC 4180 like the transactions export.
- **Holdings export** `finance-holdings-yyyy-MM-dd.csv`:
  `date,account,symbol,name,kind,quantity,price,value,cost_basis` — stored text exactly.
- **Import** presets: **This app** (`date, account, value[, note]`) and **Monarch balances**
  (`Date, Balance, Account` — as best known; verify, OQ-P2-1). Columns matched case-insensitively.
- Preview (writes nothing): "N values to add · M already there (same value) · K differ from a
  value you have · new investment accounts · skipped lines with reasons". Rows that **differ**
  are listed one by one, each showing "Yours: $X · File: $Y", default **Keep yours**; a "Use the
  file's value for all K" button and a per-row toggle. Same value (after 2-dp normalize) → no-op.
- Matching: account by name (case-insensitive, whitespace collapsed); an unknown name → listed
  as "New investment account" (kind guessed) with a toggle to skip it; an existing
  **non-investment** account → row skipped ("Checking is not an investment account"). Two rows
  for one account and day in the file → the later row is used, the earlier one listed as skipped.
- Validation per row: date parse (`yyyy-MM-dd`, `M/d/yyyy`), not in the future, value ≥ 0.
- Imported valuations: `sourceRaw = valuesFile`; note from the file (else ""). Replacing a value
  that has holdings is not offered (row says "Has holdings from a file; re-import positions
  instead") — so a values import never orphans or desyncs holdings.

### 14.8 Requirements — product (P2)

| ID | Requirement | Acceptance |
|---|---|---|
| PORT-P2-1 | FinanceCore `PositionsCSV.parse` with presets `fidelity`, `schwab`, `vanguard`, `generic` per §14.6; pure, never throws. | Unit tests per preset (§14.11). |
| PORT-P2-2 | Header search, block end and multi-block (Schwab) rules (§14.6.1). | Unit: preamble lines, disclaimer footer, Vanguard 2nd block ignored, Schwab 3 accounts. |
| PORT-P2-3 | Cell cleaning: `$ € £ , + %`, `(x)`, trailing `-`, `--`/`n/a`/empty → none; other text → row error with line number. | Unit table test. |
| PORT-P2-4 | Row classification: total, pending, cash, security (§14.6.1). | Unit with Fidelity `SPAXX**`, Schwab "Cash & Cash Investments", "Pending Activity", "Account Total". |
| PORT-P2-5 | Holding value = file value, else quantity × price (2 dp); mismatch warning threshold max($0.05, 0.1 %). | Unit. |
| PORT-P2-6 | Account total = Σ holdings; file-total mismatch > $0.01 × rows → warning; negative total → account blocked. | Unit. |
| PORT-P2-7 | Quantity, price, cost basis stored as canonical decimal text (§14.4), never via `Double`, never rounded; display rounds (8 dp shares, 4 dp price). | Unit: `"1,234.5600"` → `"1234.56"`; `"0.123456789012"` kept; display "0.12345679". |
| PORT-P2-8 | As-of date from content (Fidelity "Date downloaded", Schwab title); else the file-name date marked "From the file name"; else today; user can change; ≤ today. | Unit + UI. |
| PORT-P2-9 | Generic: synonyms table (§14.6.5); required fields; the preview shows the column mapping. | Unit; UI screenshot of mapping text. |
| PORT-P2-10 | Import plan in FinanceCore: `PositionsImportPlan.make(file:, mappings:, date:, existing accounts/valuations/holdings, calendar)` → exact list of inserts/updates/deletes. The app only applies the plan in one save. | Unit: plan for new day, same-day manual value, same-day re-import, older-than-latest date. |
| PORT-P2-11 | Preview sheet (§14.7.2): file accounts with target menus, counts, totals, "Replaces …", skipped lines, warnings; Import enabled with ≥ 1 target; one app account per file account. | UI. |
| PORT-P2-12 | Target pre-selection: by `positionsImportKey`, else by a unique case-insensitive name match among investment accounts, else Skip. The user's choice is final; Import saves `positionsImportKey` for each mapped account. | UI: second import of the same fixture pre-selects. |
| PORT-P2-13 | "New investment account" target creates the account (name from file, kind guessed, owner Me, sortOrder last) in the same save. | UI. |
| PORT-P2-14 | Same-day re-import updates the valuation in place and replaces only its holdings (§14.4); preview says what is replaced. | UI + app unit. |
| PORT-P2-15 | An import changes nothing outside §14.4's list. | App unit (P2-GR-5). |
| PORT-P2-16 | After Import: balances, net worth, Dashboard card, Reports reflect the new values immediately (`DataSignature` includes holdings and valuations). | UI. |
| PORT-P2-17 | Account detail "Holdings as of …" (§14.7.3): sort, row content, cash/pending text, footer, newer-value line, sum-mismatch line, 25 + "Show all". | UI screenshot; app unit for the view model ordering. |
| PORT-P2-18 | Holdings are read-only in the UI; the only ways to change them are re-import of that day and deleting that day's value (confirmation names the holdings count). | UI: no edit affordance; delete confirmation text. |
| PORT-P2-19 | Value history rows show "From file" for imported values. | UI. |
| PORT-P2-20 | Update Values sheet first row "Import Positions File…"; Import/Export lists the four new items; both open the same flow. | UI. |
| PORT-P2-21 | Values CSV export (§14.7.4), non-sample, oldest first, exact. | FinanceCore `ValuesCSV` unit; UI export sheet appears. |
| PORT-P2-22 | Holdings CSV export, stored text exact. | Unit. |
| PORT-P2-23 | Values CSV import presets This app / Monarch balances; preview counts; differing rows default Keep yours; bulk and per-row "use file"; equal → no-op; non-investment rows skipped; in-file duplicates → later row; rows replacing a value with holdings not offered. | FinanceCore `ValuesImportPlan` unit; UI conflict screenshot. |
| PORT-P2-24 | Export → import of the values CSV into a store with the same accounts and no values recreates every value (date, account, value, note). | FinanceCore round-trip unit. |
| PORT-P2-25 | Person filter: holdings follow their account (Dashboard, Reports as P1); the import flow and Import/Export are household-wide and show the owner on every target. | UI with partner account. |
| PORT-P2-26 | Sample data: the sample Brokerage's latest value has 5 holdings (2 ETFs, 1 stock with fractional shares to 8 dp, 1 bond fund, cash) summing exactly to that value; deterministic; flagged sample. | FinanceCore `SampleDataTests`; UI detail screenshot. |
| PORT-P2-27 | Accessibility: each holding row is one VoiceOver element ("VTI, Vanguard Total Stock Market ETF, 212.5 shares at 245 dollars 20, value 52,104 dollars 10"); preview and holdings at Accessibility XL (wrap, Import reachable). | UI at AX XL; label assertions. |
| PORT-P2-28 | Empty/failure states: file with no positions → "No positions found in this file for the <preset> format. Try Other (Generic)." with the first skipped reasons; too large → §14.6.1 message. | UI with a bad fixture. |
| PORT-P2-29 | Docs: `DATA_FORMAT.md` (positions presets, values/holdings CSV, backup v4), `ARCHITECTURE.md` (Holding, import plan), `PRIVACY.md` (files read once, last 4 of account ids), `AGENT_GUIDE.md` (`-UITestImportFile` hook), `PRODUCT.md` decisions. | Sign-off. |
| PORT-P2-30 | Real-file check before sign-off: the user exports one real file per broker he uses; the sign-off reviewer runs them through `PositionsCSV` (on a copy, never committed with real numbers); sanitized versions (numbers and ids changed, layout kept) become test fixtures. | Fixtures under `Packages/FinanceCore/Tests/FinanceCoreTests/Fixtures/positions/` (OQ-P2-1). |

### 14.9 Requirements — data safety (P2)

| ID | Requirement | Failure it prevents | Acceptance (test) |
|---|---|---|---|
| PORT-P2-GR-1 | Schema review: `HoldingRecord` (13 properties) and `AccountRecord.positionsImportKey` (default `""`) added to `schema.txt` with Guardrails review; nothing released renamed/retyped/removed. | Unreviewed drift. | `SchemaTripwireTests`; `testNothingReleasedWasRemoved` vs v0.2/v0.3/v0.4. |
| PORT-P2-GR-2 | Migration: v0.2, v0.3, v0.4 fixtures open; every record field for field (incl. every P1 valuation and `sourceRaw`); zero holdings; every `positionsImportKey == ""`; balances and net worth unchanged. | Upgrade loses P1 values. | `MigrationGuardrailTests` + `testBalancesUnchangedAfterUpgrade` on v0.4. |
| PORT-P2-GR-3 | Fixture **v0.5** from the committed P2 code right after P2 commits: holdings of every kind, a quantity with 12 dp, a 38-digit-safe long text, negative pending value, cost basis present/absent, same symbol twice in one valuation, holdings on a valuation of an archived account, an orphan holding (valuation id missing), sample holdings, unknown `kindRaw`, `positionsImportKey` set. | The next release breaks holdings unnoticed. | Fixture listed; manifest covers every field. |
| PORT-P2-GR-4 | **Preview writes nothing**: parsing, planning and showing the preview create, change or delete no record; Cancel leaves the store byte-identical (record-level compare). | A half-imported file. | App unit: parse + plan + dismiss → store snapshot equal. |
| PORT-P2-GR-5 | **Import scope**: applying a plan changes exactly the plan's records — the mapped accounts' valuation for the chosen day, that valuation's holdings, mapped accounts' `positionsImportKey`, confirmed new accounts — and nothing else (every other record compared field for field before/after). | An import rewrites unrelated data. | App unit with a populated store (all record types); negative control: plan that also touches another day → test fails. |
| PORT-P2-GR-6 | **One save, all or nothing**: the plan is applied in one `save()`; an injected failure leaves every record as before (no deleted old holdings without new ones). | Old holdings gone, new ones missing. | App unit with failure injection. |
| PORT-P2-GR-7 | **Re-import replaces only that valuation's holdings** and keeps the valuation id; the old holdings are deleted in the same save as the inserts. | Holdings duplicated or another day's deleted. | App unit: import twice same day → one valuation, holdings = second file's. |
| PORT-P2-GR-8 | **Exact text**: `quantityText`, `priceText`, `costBasisText` round-trip byte for byte through the store, backup v4 and the holdings CSV; never parsed to `Double`; display rounding never written back. | Fractional shares drift. | App unit through an on-disk container; codec golden. |
| PORT-P2-GR-9 | Holding `value` normalized to 2 dp on write; Σ holdings = valuation value exactly for imports. | Totals off by REAL noise. | App unit. |
| PORT-P2-GR-10 | **Backup v4**: holdings and `positionsImportKey` round-trip every field; v1–v3 load (holdings `[]`); v5 refused; golden `backup-v4.json`. | Holdings lost on a new phone. | Codec + `BackupServiceTests`. |
| PORT-P2-GR-11 | **Restore/erase cover holdings** (via `modelTypes`); restore confirmation counts them; restore failure before the save changes nothing. | Stale holdings after restore. | `BackupServiceTests`. |
| PORT-P2-GR-12 | **Deletion paths**: holdings are deleted only (a) with their valuation by `ValuationService.delete` (one save), (b) by a positions re-import of their valuation (plan), (c) restore/erase, (d) Clear sample data (flagged only). Orphan holdings (valuation missing) are kept, not shown, included in backups, never auto-deleted. G5 allow-list for `HoldingRecord` deletes. | A cleanup job deletes data. | G5 static check; app unit for orphans. |
| PORT-P2-GR-13 | **Sample scope**: sample holdings flagged; excluded from backups and CSV exports; Clear removes only them; a user import onto a sample account keeps the account (un-flagged) — accounts-in-use includes valuations and holdings. | Clear sample data deletes the user's import. | `SampleDataServiceTests` + negative control. |
| PORT-P2-GR-14 | **Values CSV import never overwrites silently**: a differing existing value changes only with the user's per-row or bulk choice; equal values untouched (no `updatedAt` change); values with holdings never replaced by it; one save, all or nothing. | Backfill file wipes real values. | `ValuesImportPlan` unit + app apply test; negative control: default "use file" → test fails. |
| PORT-P2-GR-15 | **Parser safety**: files > 5 MB or > 20,000 rows refused before parsing; any byte sequence parses without a crash or hang (fuzz: 1,000 random/mutated fixtures, time-bounded). | A crafted file crashes or freezes the app. | FinanceCore fuzz test (seeded, deterministic). |
| PORT-P2-GR-16 | **Privacy**: no full account number is stored (only `<preset>:<last 4>`); the imported file is not copied into the app container; nothing is sent anywhere (tenet check unchanged). | Sensitive ids at rest; network creep. | App unit on stored key; `verify.sh` tenet check. |
| PORT-P2-GR-17 | **Unknown raw values kept**: unknown `kindRaw` / `sourceRaw` shown as security / manual but never rewritten (also by re-import of *another* day). | Downgrade-upgrade loses meaning. | App unit. |
| PORT-P2-GR-18 | **Pinned**: `HoldingKind` raw values, `sourceRaw` values (`manual`, `positionsFile`, `valuesFile`), preset ids (`fidelity`, `schwab`, `vanguard`, `generic`, values `native`, `monarchBalances`), backup keys, `positionsImportKey` format. | Renames orphan data. | `WireFormatGoldenTests`, `PinnedLocationsTests`. |
| PORT-P2-GR-19 | **Downgrade**: measure what the P1 build does with a v0.5 store (copy) during P2's Guardrails review; document as PORT-GR-17. | Running a P1 build drops holdings. | Recorded in `GUARDRAILS.md`. |
| PORT-P2-GR-20 | Gate list: every new guardrail test required by name in `verify.sh`. | Silent shrink. | Negative control. |

### 14.10 Refactors for P2

| # | Where | Change |
|---|---|---|
| R2-1 | FinanceCore `ImportExport/PositionsCSV.swift`, `PositionsImportPlan.swift`, `ValuesCSV.swift`, `Support/DecimalText.swift`, `Domain/Holding.swift` | New, pure, Linux-tested. Cell cleaning shared with `TransactionCSV`'s amount parser where rules match (refactor the existing amount cleaner into `DecimalText` and keep `TransactionCSV` behaviour identical — its tests must pass unchanged). |
| R2-2 | `BackupCodec` | v4, `WireHolding`, account key. |
| R2-3 | `Records.swift`, `DomainMapping.swift`, `PersistenceController.modelTypes` | `HoldingRecord`, `positionsImportKey`. |
| R2-4 | New `Services/PositionsImportService.swift` | Applies a plan in one save (like `CSVImportService.commit`); the only writer of holdings besides backup/sample. `ValuationService.delete` extended to holdings. |
| R2-5 | `Features/ImportExport/` | Positions preview sheet, values import preview, four new rows; export documents for the two CSVs. |
| R2-6 | `AccountDetailView` | Holdings section + "Show all" list. |
| R2-7 | `ValueUpdateSheet` | "Import Positions File…" row. |
| R2-8 | `BackupService`, `SampleDataService`, `SampleData`, `DataSignature` | Holdings in scope, sample holdings, signature. |

### 14.11 Test plan (P2)

**FinanceCore (Linux)**
- `PositionsCSVTests` with fixture files per preset (hand-written from §14.6 now, replaced or
  joined by sanitized real exports, PORT-P2-30): Fidelity multi-account with `SPAXX**`, Pending
  Activity, `--` cells, trailing commas, disclaimer + "Date downloaded"; Fidelity older header
  (no `Average Cost Basis`); Schwab single account and all-accounts, both header variants, Cash &
  Cash Investments, Account Total, date in title; Vanguard with transactions block; Generic with
  synonyms, missing optional columns, no account column, a `Balance`-only file; BOM, Latin-1, CRLF,
  quoted commas in names ("Berkshire Hathaway, Inc."); negative and parenthesised values; total
  mismatch warning; shares×price mismatch warning.
- `DecimalTextTests`: canonical form table; > 38 digits → error; display rounding.
- `PositionsImportPlanTests`: new day; same-day manual value; same-day re-import; older date;
  two file accounts → one target refused; new-account target; skip.
- `ValuesCSVTests` / `ValuesImportPlanTests`: export format; round-trip; equal/different/
  holdings-protected rows; in-file duplicates; non-investment skip; future date; Monarch preset.
- Fuzz test (P2-GR-15). `BackupCodecTests` v4 + goldens v1–v4. `SampleDataTests` holdings sum.
- Existing `TransactionCSVTests` unchanged and green after the cleaner refactor.

**App unit**: mapping; plan apply (P2-GR-4…7, 9, 14 with failure injection); store text exactness;
backup round-trip; sample scope; orphan holdings; delete cascade; `positionsImportKey` content.

**Guardrail tests (gate)**: P2-GR-1…20 by name, each with a negative control on a temp copy.

**UI tests** (`PositionsImportTests`, test hook `-UITestImportFile <path>` DEBUG-only, like
`-UITestReceiptImage`, so `fileImporter` returns a fixture):
1. Fidelity fixture → preview (2 accounts, one pre-selected after a first import, one New) →
   Import → detail shows "Holdings as of …" sorted, cash row text, footer.
2. Same file again same day → preview "Replaces …" → holdings not duplicated.
3. Schwab all-accounts fixture; Vanguard fixture (date asked).
4. Bad file → empty state message.
5. Values CSV import with one differing row → default Keep yours → value unchanged; then "use
   file" → changed.
6. Values and holdings export sheets appear.
7. Sample data → Brokerage detail shows 5 holdings; fractional shares text.
8. Accessibility XL: preview and holdings rows.
9. Person filter partner: holdings of partner's account in Dashboard total only for the partner.

### 14.12 Edge cases (P2)

- **Same symbol twice in one account** (Fidelity Cash vs Margin type, Schwab lots view): two
  holdings, shown as two rows (no merge in P2).
- **File older than the latest value**: allowed; history only (P1 anchor rule).
- **File account mapped to an account of another owner**: allowed; the target menu shows owners.
- **Archived target**: not offered; history of an archived account keeps its holdings.
- **Changing an account's type away from Investment**: holdings and values kept, not used (as
  PORT-GR-14).
- **Mutual fund with no symbol** (401(k) collective trusts): name used as the row title.
- **Crypto with 8+ decimals**: stored exactly; shown to 8 dp.
- **Currency other than the app's**: not detected beyond symbol stripping; values are taken as
  the app currency (no FX). `DATA_FORMAT.md` says so.
- **A future file layout change by a broker**: header-name matching tolerates column order/extra
  columns; a renamed required column fails clearly ("No positions found… try Other (Generic)").
- **Huge holdings list** (> 500): fine for the parser; detail shows 25 + "Show all".
- **Restore while the preview is open**: the preview is a sheet in the More stack; on
  `.financeDataReplaced` it closes without writing (its plan referenced old records).

### 14.13 Open questions (P2) — with recommendations

- **OQ-P2-1 Real export layouts.** Our preset headers are from memory and brokers change them.
  *Recommend:* before sign-off the user exports one real file per broker he uses; the sign-off
  reviewer validates and turns sanitized copies into fixtures (PORT-P2-30). Presets he doesn't use
  ship with hand-written fixtures and are labelled in `DATA_FORMAT.md` as "best known layout".
- **OQ-P2-2 Store cost basis without showing it?** *Recommend: yes* (§14.4): no wrong number on
  screen, and P3 gets history the user can't recreate later.
- **OQ-P2-3 Pending activity in the total?** *Recommend: yes* (kind `pending`), so the total
  matches the brokerage's account total the user compares against.
- **OQ-P2-4 Manual column-mapping UI for Generic?** *Recommend: no in P2*; show the detected
  mapping in the preview; renaming a header is the fix. Revisit if real files need it.
- **OQ-P2-5 Manual holdings entry/edit?** *Recommend: no* — files are the one way; manual typing
  of prices is the friction P1 avoided.
- **OQ-P2-6 Remember file-account → app-account mapping?** *Recommend: yes, via
  `positionsImportKey` = preset + last 4 characters* (no full account numbers stored).
- **OQ-P2-7 Values import replacing a value that has holdings?** *Recommend: never* via values
  CSV; re-import positions for that day instead (keeps holdings and total consistent).
- **OQ-P2-8 Holdings CSV export in P2?** *Recommend: yes* (user owns the data; small).
- **OQ-P2-9 OFX/QFX positions?** *Recommend: later candidate*; CSV covers the three brokers. **Answered
  2026-11-08 (I4 part 2a): built** — an investment OFX goes through the same preview and plan (see the status note).
- **OQ-P2-10 Same symbol rows merged for display?** *Recommend: no in P2* (shows the file as is).

## 15. Corrections to P1 folded in (feature PM, 2026-10-12, after §13)

1. `Account.investmentKindRaw: String` is the stored domain field and `investmentKind` is computed
   (§4.1). The earlier `InvestmentKind?` field could not keep an unknown raw value, which
   PORT-GR-9 requires.
2. `Valuation.sourceRaw` / `ValuationRecord.sourceRaw` (default `"manual"`) is added **in P1**
   (§4.1, §4.3, backup v3 `source`), so P2 does not migrate the same entity twice; P1 writes only
   `manual`. PORT-GR-1 now counts 9 properties; the v0.4 fixture includes an unknown `sourceRaw`.
3. Delivery order and PORT-19 per §13 (card hard-coded after `accounts` in P1; layout id in B);
   PORT-GR-4's fixture is written from committed P1 code right after P1 commits.
4. §9's P2 sketch is superseded by §14 (quantity/price are no longer rounded to 8/6 dp on store —
   exact text, display rounding only).

## 16. Lead PM review — P2 and §15

Reviewed 2026-10-12. **§15 accepted** (raw-string kind, `Valuation.sourceRaw` in P1: one migration
instead of two). **P2 approved for build after P1**, OQ-P2-2…10 as recommended. OQ-P2-1 (real
broker layouts) is the user's input: asked which brokers they use; the presets for those are
checked against a real export (numbers changed) before P2's sign-off. Until then they are
"best known layout", and Generic is the safe path.
