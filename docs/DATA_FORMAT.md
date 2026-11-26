# Data formats

Everything the app writes outside its own database: the transactions CSV, the backup folder, and
the receipt image files. Source of truth is the code named in each section; this document was
written from it.

## Transactions CSV

Code: `Packages/FinanceCore/Sources/FinanceCore/ImportExport/TransactionCSV.swift` (export; its old
`import` is kept for its tests only — the app imports through `Import/`), `CSVCodec.swift`.

### Export (this app's format)

RFC 4180, UTF-8, CRLF line endings, one header row. A field is quoted only when it contains a
comma, a double quote, a line break, or leading/trailing whitespace; quotes inside are doubled.
Every transaction is exported, oldest first. File name: `finance-transactions-yyyy-MM-dd.csv`.

| Column       | Content |
|--------------|---------|
| `date`       | `yyyy-MM-dd`, the transaction's calendar day in the device time zone |
| `type`       | `expense`, `income` or `transfer` |
| `amount`     | Positive decimal with `.` separator, no currency symbol or grouping (`24.82`, `2000`) |
| `merchant`   | Free text (the description for transfers) |
| `category`   | `Parent > Child` for a subcategory, `Parent` for a top-level one, empty for transfers or uncategorised |
| `account`    | Account name (the source account for transfers) |
| `to_account` | Destination account name, transfers only |
| `notes`      | Free text |
| `tags`       | Tags joined with `;`, without `#` |

Example:

```
date,type,amount,merchant,category,account,to_account,notes,tags
2026-09-21,expense,24.82,Costco,Food > Groceries,Chase Checking,,,family
```

Not in the CSV: receipt images and their OCR text, the link to a recurring rule, account opening
balances, budgets and rules, investment kinds and recorded account values. Use a backup for a
complete copy. (Import: an account the import creates gets a guessed type, and for investments a
kind — "401(k)", "Roth IRA", "HSA", … — from its name; existing accounts are never changed.)

### Import ("Import a file…", I1a + I1b — docs/requirements/IMPORT.md)

Code: `FinanceCore/ImportExport/Import/` (`ImportReader`, `ImportDetector`, `ImportParser`,
`ImportPlan`, `CategoryMapper`, `ImportUndo`), app `Services/ImportService.swift` and
`Services/ImportInbox.swift`. Entries: More → Import / Export → **Import a file…** (one or several
files), Update Values → "Import Positions File…", **"Open in…" / the share sheet / AirDrop / Mail**
(the app declares CSV, TSV and plain text as a viewer) and onboarding's **Bring my data**. There is
no format picker: the file says what it is. The app shows a preview that writes nothing; Import
writes exactly what the preview shows, in one save (a failed save adds nothing); Undo takes it back.
The old `TransactionCSV.import` is gone (I1b): every import goes through this one path.

**Files are not kept** (IMP-3, IMP-GR-8). A file opened in place (from Files) is read once through
its security scope (coordinated, so iCloud Drive downloads it first) and never copied or deleted.
A copy iOS puts in the app's `Documents/Inbox/` (Mail, AirDrop, Messages) is deleted right after
it is read — also when reading fails. Leftover copies (the app was killed while one waited) are
deleted at the next launch before any import starts, except a file that is about to be imported
and copies younger than two minutes. Only regular files that are direct children of the
standardised `Documents/Inbox` are ever deleted: no subfolder, no symlink (nor its target), no
`..` path, nothing else in the app.

**Several files at once** (IMP-45). Files picked (or shared) together are ONE import: one preview,
one plan, one save, one `createdAt`, one undo (`importUndo.fileNames` lists them all). Each file
keeps its own detected format (a file of a best known layout flags its own rows). Overlapping
downloads don't double: for each duplicate key (below) the import adds the **largest count found in
any one file** minus the count already in the app; the same rows in the other files are counted as
"also in another of these files". Transfers pair across the files (a checking file and a card file
together turn the card payment into one transfer). Positions and values files are imported one at a
time; a file whose layout isn't recognised is refused in a several-files import, naming it ("Import
it on its own to choose its format").

**Reading.** At most 20 MB and 200,000 lines (refused before parsing). Encodings: UTF-8 (BOM
stripped), UTF-16 LE/BE with a BOM, else valid UTF-8, else **Windows-1252** (so Excel's `’` and `€`
read right). Comma-separated; the header is the first non-blank line; trailing empty columns and
blank lines are ignored. Refused with a plain message: Excel (`.xlsx`/`.xls`, or zip content), Numbers,
PDF, a My Private Tally backup (`backup.json`), binary files, empty files.

**Detection** (case-, space- and `_`-insensitive header names, any order, extra columns allowed):

| Format (id) | Signature | Status |
|---|---|---|
| This app (`native`) | `date, type, amount, account` | verified (our own export) |
| Monarch (`monarch`) | `Date, Merchant, Account, Amount` + `Original Statement` or `Tags`, no type column | **best known layout** |
| Mint (`mint`) | `Date, Description, Amount, Transaction Type, Account Name` | **best known layout** |
| Values: this app / Monarch balances | `date, account, value` / `Date, Balance, Account` (no amount column) | → the values preview (P2b); a Monarch balances file picked **with** transactions files → starting balances (below) |
| Positions | a symbol / ticker or quantity / shares column within the first 50 lines | → the positions preview (P2a); Fidelity, Schwab, Vanguard by their fixed layouts, else "Which brokerage?" |

Exactly one full match is used ("Format: Monarch (best known layout) · Change" in the preview). A
partial match (`Date, Amount, Account` only), two matches that read the file differently, or
nothing → "Which app or bank is this file from?" with the candidates first (for nothing: the
first line of the file and "It needs at least a date, an amount and a description column").
Format ids are pinned: `native`, `monarch`, `mint` are the released `CSVPreset` raw values.

**Rows.** Per format (table below). Amounts are exact decimals from the text: `$ € £ ¥`, `USD`,
grouping commas **in thousands positions only** (`5,00` is refused, not read as 500), `-`/`+`,
trailing `-`, `(12.50)`. Zero amounts, rows with no date or amount, unreadable dates and dates
after today are not added and listed as "Row 14: the date '31/13/2024' isn't a date." (row = the
line a spreadsheet shows). Dates: `yyyy-MM-dd`, `yyyy/MM/dd`, `M/d/yyyy`, `M/d/yy` (two-digit
years up to this year's are 20xx, later ones 19xx: `12/31/99` = 1999), `d-MMM-yyyy`; a time after
the date is ignored; month-first only (day-first is I2). Stored at local noon. Splits stay
separate rows. The original statement text is never added to notes.

| Field    | This app (`native`)   | Monarch                               | Mint |
|----------|-----------------------|---------------------------------------|------|
| Required | `date, type, amount, account` | `Date, Amount, Account`       | `Date, Amount, Transaction Type, Account Name` |
| Type     | `type`: expense / income / transfer | sign of `Amount`: negative = expense, positive = income | `Transaction Type`: `debit` = expense, `credit` = income |
| Amount   | `amount` (sign ignored) | `Amount` (absolute value)           | `Amount` (sign ignored) |
| Merchant | `merchant`            | `Merchant`, else `Original Statement` | `Description`, else `Original Description` |
| Category | `category`            | `Category`                            | `Category` |
| Account  | `account`             | `Account`                             | `Account Name` |
| Transfer | `type = transfer` + `to_account` (≠ `account`) | category `Transfer` / `Credit Card Payment` (paired, below); `Balance Adjustments` left out and counted | category `Transfer` / `Credit Card Payment` (paired) |
| Notes    | `notes`               | `Notes`                               | `Notes` |
| Tags     | `tags`, `;`-separated | `Tags`, `,`-separated                 | `Labels`, separated by space, `,` or `;` |
| Owner    | —                     | `Owner` if present (unverified)       | — |

**Accounts** (one row per distinct file account name, IMP-7). Target = the one non-archived
account with that name (case-insensitive, whitespace collapsed); a name shared by more than one
account (archived or not), or only by an archived one, is not matched — a new account is proposed
with the reason. New accounts: name as in the file, type guessed from the name (as before: "card",
"visa", … → credit card; "saving"; "checking"; "cash"; "401k", "ira", "roth", "hsa", "529",
"brokerage" → investment with that kind), and a card if payments come into it. "Belongs to" only in
a household (default Me; Partner only when every owner value equals the partner's name). Optional
"Balance today" (cards: "What you owe today", entered positive, stored negative): opening balance =
today's balance − Σ the rows added to it; empty → opening balance 0. Never for investment accounts.
"Skip this account" leaves its rows out (counted). An account no added row uses is not created.

**Transfers** (IMP-21/22). Marked rows pair when they have opposite signs, the same amount to the
cent, different target accounts and dates ≤ 4 days apart, closest first; a row with two equally
good partners stays unpaired — unless the partners are interchangeable (same account, day and amount:
identical same-day transfers pair in file order). A marked row that equals a saved expense or income
(same account, day, type, cents, description — what the importer before I1a wrote for each side of
a transfer) is already in the app and isn't paired; one that matches a saved expense or income only
by account, type and amount within 3 days (other text) is a look-alike — not added unless "Add anyway". A pair becomes ONE transfer (money-out account → money-in account,
the earlier date, the money-out row's description). Unpaired ones are grouped by description and
**left out** by default (nothing counts twice); choosing the other account adds them as transfers. If
both sides' groups are chosen (each other's account), mirrored rows (same direction and cents,
≤ 7 days) become ONE transfer.

**Never twice** (IMP-24/25). Sample records are never compared.
- Already in the app: same target account, day, type, amount to the cent and description
  (case/whitespace-folded); transfers: same from/to accounts, amount, day. Counted as multisets: k
  identical file rows and m saved ones → max(0, k − m) added (two real coffees stay two). Same file
  again → 0; an overlapping file → only the new rows.
- Look like ones you entered: same account, type and amount to the cent, ≤ 3 days apart, any
  description, one-to-one, closest first → not added unless "Add anyway" (then flagged for review).
  Accepted limit: a purchase typed on the wrong account is not caught.

**Categories** (IMP-18/19, I1b; `CategoryMapper`). For each row, the first rule that applies:
1. transfer markers → no category;
2. the file's category matched to ONE of yours by folded name (case, spaces and punctuation
   ignored, `&` = "and", a trailing "s" of each word ignored; `Parent > Child` matches the child under
   the uniquely named top-level parent). A folded name — or parent name — shared by more than one
   category, active or archived, is never matched: unless the table below resolves it, its rows are
   left **uncategorised** with "More than one category is named …" (creating would add another one
   alike on every import). A unique match with an archived category is used and shown "(archived)";
3. a fixed per-source synonym table (only unambiguous pairs, all targets in the seeded categories) —
   **suggested**, and those rows are flagged for review until you choose the target yourself:

   | Source | File category → yours |
   |---|---|
   | Mint | Auto & Transport, Public Transportation → Transportation; Gas & Fuel → Transportation > Gas; Parking → Transportation > Parking; Service & Parts → Transportation > Car Maintenance; Food & Dining → Food; Coffee Shops → Food > Coffee; Fast Food, Restaurants → Food > Restaurants; Groceries → Food > Groceries; Home, Mortgage & Rent → Housing; Utilities → Housing > Utilities; Clothing, Books, Electronics & Software, Hobbies, Sporting Goods → Shopping; Amusement, Arts, Movies & DVDs, Music → Entertainment; Health & Fitness, Doctor, Dentist, Pharmacy, Eyecare → Healthcare; Air Travel, Hotel, Rental Car & Taxi, Vacation → Travel; Paycheck → Income > Salary; Bonus, Interest Income, Rental Income → Income > Other Income |
   | Monarch | Paychecks → Income > Salary; Interest, Business Income → Income > Other Income; Food & Dining → Food; Restaurants & Bars → Food > Restaurants; Coffee Shops → Food > Coffee; Groceries → Food > Groceries; Auto & Transport, Public Transit, Taxi & Ride Shares → Transportation; Gas → Transportation > Gas; Auto Maintenance → Transportation > Car Maintenance; Parking & Tolls → Transportation > Parking; Housing, Rent, Home Improvement → Housing; Mortgage → Housing > Mortgage; Gas & Electric, Water, Garbage → Housing > Utilities; Clothing, Electronics, Furniture & Housewares → Shopping; Travel & Vacation → Travel; Entertainment & Recreation → Entertainment; Health & Wellness, Medical, Dentist → Healthcare |

   A target you renamed or deleted doesn't resolve (then rule 4 applies);
4. an app's export (this app, Monarch, Mint): an unmatched category is **created** (it is your own
   curation) — as a child when the file gives a parent (`A > B > C` → child `B C` under `A`). A
   created child takes its parent's symbol and colour; a created top-level one the default tag/grey.
   Created categories used by income rows show for income (`CategoryScope`, from history);
5. bank and card downloads (I3): your own last category for that description (same type), else
   the keyword guess (expenses only), both suggested; **never created**.

The preview lists every file category with its row count and a menu: your categories, Create
"<name>", Leave uncategorised; changing one row moves all its transactions. Only categories that
an added row uses are created.

**Notes** are kept exactly as the file writes them (spaces, line breaks); a whitespace-only note is no
note. Other text columns are trimmed and descriptions whitespace-collapsed.

Across several files the duplicate key also includes the **file account** (two family cards mapped
into one app account, each with the same purchase that day, are two purchases).

**Starting balances from a Monarch balances file** (IMP-38). A `Date, Balance, Account` file picked
together with transactions files sets the starting balance of every **non-investment account the
import creates** (by the same folded account name): opening balance = the balance on its oldest row
− the imported rows of that account up to and including that day (exact decimals; liabilities stay
negative). The preview shows "Starting balance $X (from the balances file: $B on <date>)" instead of
the Balance today field (a typed one would be ignored, so it isn't offered). Rows for investment accounts (their values come from the values import —
import the balances file on its own; the preview also says so for an account not in the transactions
whose name looks like an investment account), for accounts you already have (an import never changes their
balance; I2 adds a check) and for accounts not in the transactions files are counted as "balance
rows not used" and change nothing. Negative balances are read; a bad row is skipped.

**Keep today's balance** (IMP-15). When rows go into an existing non-investment account and some
are dated before its first saved transaction (or its creation day if it has none), the preview's
Balances block shows the balance before → after and "Keep today's balance" (on): the opening
balance moves by −Σ of those earlier rows that are actually added, so today's balance doesn't
change. Off → the opening balance is untouched. This is the only change an import makes to
something you already have.

**Review flags** (IMP-29). Rows from a best known layout (Monarch, Mint) are all flagged for review
until a real export verifies the layout; this app's own format is not; "Add anyway" rows always are,
and so are rows whose category the app suggested (rule 3 or 5) unless you chose the target.

**Undo last import** (IMP-30). Every row of one import gets the same `createdAt` (unique in the
store, +1 ms until it is) and `updatedAt` = that time. UserDefaults `importUndo` (JSON, below) keeps
the last import; it is cleared before the import's save and written after it, and cleared by
restore, erase and Clear sample data before they change anything. Undo removes the import's rows
that are still unchanged (`updatedAt` = the import time — every edit, Mark reviewed included, moves
it), the accounts/categories it created if every field is as written and nothing uses them, and
puts back an opening balance it changed if that is still the value it set — minus the imported rows
from before the account's start that it keeps (changed by you), so today's balance doesn't move. It refuses (removes
nothing) if more rows carry the import's time than it added, or one of them is a sample, from a
rule, or older than its `createdAt`. One save; offered once.

`importUndo` (version 1, sorted keys; `WireFormatGoldenTests` pins it): `version`, `id`,
`importTime` (seconds since 2001), `fileNames`, `formatIds`, `insertedCount`, `accountIds`,
`createdAccounts` (every stored field as written, decimals as text), `createdCategories`,
`openingBalances` (`accountId`, `accountName`, `cutoff` — seconds since 2001 of the account's first day, `previous`, `set`), `firstDay`, `lastDay`. No row of
the file is kept. An unreadable or other-version value is ignored, never rewritten by reading.
`importAccountMap` and `importLayouts` (I2) are pinned names; I1a and I1b write neither. For a
several-files import `fileNames` lists every file (a balances file last) and `formatIds` their
formats (`monarchBalances` for the balances file).

## Backup folder

Code: `FinanceCore/ImportExport/BackupCodec.swift` (JSON), `App/Sources/Services/BackupService.swift`
(folder, restore), `App/Sources/Features/ImportExport/ExportDocuments.swift` (folder writer).

"Back up everything…" saves a folder (via the iOS Files save sheet) laid out as:

```
FinanceTrackerBackup-yyyy-MM-dd/      date = local day of export
    backup.json
    receipts/
        <uuid>.jpg                    one file per receipt referenced by a transaction
```

A receipt that is referenced but missing on disk is left out; its transaction is still backed up.

Sample data is not backed up. Records loaded with "Explore with sample data" (`isSample`), and
transactions later created from a sample recurring rule, are left out, together with receipts only
they reference. Exception: a sample account that one of your own transactions or rules uses is
included as a normal account, so the backup never points at a missing account. This is the same
scope "Clear sample data" removes.
No compression, no encryption: the folder is plain files that you control (see `PRIVACY.md`).

### `backup.json` (schemaVersion 4; versions 1–3 still load)

UTF-8 JSON, pretty-printed with sorted keys. Conventions:

- Money (`amount`, `openingBalance`, `monthlyLimit`, `value`) is a **string** holding a plain decimal
  (`"24.82"`, `"-150"`, `"2000"`) so values round-trip exactly. Trailing zeros are not kept.
- Dates are ISO 8601 strings in UTC with milliseconds (`"2026-09-21T14:13:20.000Z"`); reading also
  accepts them without fractional seconds.
- Ids are UUID strings. References between records are by id.
- Optional fields are omitted when empty (`null` is also accepted on read).

Top level:

| Key              | Type | Notes |
|------------------|------|-------|
| `schemaVersion`  | int  | `4` (portfolio P2a: `holdings`, account `positionsImportKey`; 3 = 0.4 portfolio: account `investmentKind`, `valuations`; 2 = 0.3: account `owner`, `partnerName`, `semiMonthly`). Read first; a higher version is refused with "update the app" |
| `exportedAt`     | date | |
| `accounts`       | array of Account | |
| `categories`     | array of Category | |
| `transactions`   | array of Transaction | |
| `recurringRules` | array of RecurringRule | |
| `budgets`        | array of Budget | |
| `valuations`     | array of Valuation | 3; absent in older files (= none) |
| `holdings`       | array of Holding | 4 (required from 4: a v4 file without it is refused); absent in v1–v3 (= none) |
| `settings`       | object, string → string | `currencyCode` (ISO 4217, e.g. `"USD"`), `appLockEnabled` (`"true"`/`"false"`), `partnerName` (0.3, may be empty) |

Account: `id`, `name`, `type` (`checking` | `savings` | `creditCard` | `cash` | `investment` |
`other`), `openingBalance` (money, may be negative), `isArchived` (bool), `sortOrder` (int),
`createdAt` (date).
`owner` (0.3, optional): `me`, `partner` or `joint` — whose account it is; absent means `me`.
`investmentKind` (3, optional): for `investment` accounts, `brokerage` | `retirement401k` | `ira` |
`rothIRA` | `hsa` | `plan529` | `crypto` | `other`; absent = none. An unknown value (from a newer
app) is kept as written.
`positionsImportKey` (4, optional): `"<preset>:<last 4 characters of the brokerage account id>"`,
e.g. `"fidelity:5678"` — lets the next positions import pre-select the account; absent = never
mapped. Never a full account number.

Category: `id`, `name`, `parentId` (optional; absent = top level, exactly two levels),
`symbolName` (SF Symbol name), `colorHex` (`"#RRGGBB"`), `isArchived`, `sortOrder`.

Transaction: `id`, `date`, `amount` (money, always positive), `type` (`expense` | `income` |
`transfer`), `categoryId` (optional; absent for transfers), `merchant`, `accountId`, `toAccountId`
(present only for transfers), `notes`, `tags` (array of strings), `receipt` (optional object:
`id`, `fileName` — name inside `receipts/`, `createdAt`, `ocrText` optional), `recurringRuleId`
(optional; set on transactions a rule created), `needsReview` (bool; true while the transaction is in
the review queue; absent in backups made before 0.2.0 and read as `false`), `createdAt`, `updatedAt`.

RecurringRule: `id`, `name`, `amount` (money), `type`, `categoryId` (optional), `accountId`,
`toAccountId` (optional), `merchant`, `frequency` (see below), `startDate`, `endDate` (optional,
inclusive by day), `mode` (`autoCreate` | `remind`), `lastProcessedDate` (optional; occurrences on or
before it are treated as handled), `isActive` (bool).

`frequency` is an object with exactly one key: `{"weekly":{}}`, `{"biweekly":{}}`,
`{"monthly":{}}`, `{"quarterly":{}}`, `{"yearly":{}}`, or
`{"custom":{"every":2,"unit":"week"}}` with `unit` one of `day`, `week`, `month`, or (0.3)
`{"semiMonthly":{"firstDay":15,"secondDay":31}}` — twice a month on two days 1–31, where a day past
the month's end means its last day (31 = "last day"). Older app versions can't read a backup that
contains a `semiMonthly` rule; that is why 0.3 writes schemaVersion 2 (a 0.2 app refuses it clearly).

Budget: `id`, `categoryId`, `monthlyLimit` (money).

Valuation (3): "this account was worth `value` on `date`" — `id`, `accountId`, `date` (the as-of
day, stored at local noon), `value` (money, ≥ 0, cents), `note` (omitted when empty), `source`
(omitted when `manual`; later versions add file sources; unknown values kept), `createdAt`,
`updatedAt`. An investment account's balance is its latest value on or before a day plus the
transactions dated after that value's day. Why version 3: a 0.3 app would restore such a file and
silently drop the values; with 3 it refuses it.

Abridged example:

```json
{
  "accounts" : [ { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "…", "isArchived" : false,
                   "name" : "Chase Checking", "openingBalance" : "1250", "sortOrder" : 0, "type" : "checking" } ],
  "budgets" : [ { "categoryId" : "…", "id" : "…", "monthlyLimit" : "600" } ],
  "categories" : [ { "colorHex" : "#34C759", "id" : "…", "isArchived" : false, "name" : "Groceries",
                     "parentId" : "…", "sortOrder" : 0, "symbolName" : "cart.fill" } ],
  "exportedAt" : "2026-09-21T14:13:20.000Z",
  "recurringRules" : [ { "accountId" : "…", "amount" : "2000", "frequency" : { "monthly" : { } }, "id" : "…",
                         "isActive" : true, "merchant" : "", "mode" : "autoCreate", "name" : "Rent",
                         "startDate" : "2026-09-21T14:13:20.000Z", "type" : "expense" } ],
  "schemaVersion" : 2,
  "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD" },
  "transactions" : [ { "accountId" : "…", "amount" : "24.82", "categoryId" : "…",
                       "createdAt" : "2026-09-21T14:13:20.000Z", "date" : "2026-09-21T14:13:20.000Z", "id" : "…",
                       "merchant" : "Costco", "notes" : "",
                       "receipt" : { "createdAt" : "2026-09-21T14:13:20.000Z",
                                     "fileName" : "5F0C…E1.jpg", "id" : "…", "ocrText" : "COSTCO\nTOTAL 24.82" },
                       "tags" : [ "family" ], "type" : "expense", "updatedAt" : "2026-09-21T14:13:20.000Z" } ]
}
```

### Restore

"Restore from backup…" asks you to pick the backup **folder** (not `backup.json`). The whole
folder is read and decoded first; a missing `backup.json`, a damaged file, an invalid amount or a
newer schema version is reported and nothing is changed. You then see the record counts and
confirm "Replace all data". Restore then, in this order:

1. builds every record from the backup (an unreadable recurring rule stops here);
2. writes the backup's receipt files into a staging folder next to the app's Receipts folder
   (`Application Support/Receipts-restore-<uuid>`);
3. deletes every record, inserts the backup's records and settings, and saves once (rolled back on
   failure); a transaction whose image is not in `receipts/` loses its receipt reference (you are
   warned about these before confirming); the currency is restored, the app lock is turned back on
   only if this device can authenticate (otherwise you could be locked out), and default categories
   are not re-seeded;
4. swaps folders: the current Receipts folder is moved aside, the staging folder becomes Receipts,
   and the old one is deleted. If the swap fails the old folder is moved back.

A failure in steps 1-3 changes nothing and says so. Only a failure in step 4 leaves the records
restored without their photos; the message says exactly that, and restoring again retries.

Receipt file names containing `/`, `\`, or equal to `.`/`..` are ignored on both export and
restore, so a crafted backup cannot write outside the Receipts directory.

## Receipt images

Code: `App/Sources/Services/ReceiptStore.swift`, `OCRService.swift`.

- Location: `Library/Application Support/Receipts/` inside the app sandbox.
- Name: `<uuid>.jpg`; the transaction stores this file name (never a path).
- Content: JPEG, quality 0.8, longest edge at most 2000 px, orientation baked into the pixels
  (always "up"), white background.
- Protection: written with `NSFileProtectionComplete` (unreadable while the device is locked); the
  directory is created with the same protection class.
- The recognised text is stored on the transaction (`receipt.ocrText`), not in a side file.
- Deleting a transaction, replacing or removing its receipt, or cancelling a new entry deletes the
  image file. Erase all data empties the directory.

## Holdings (portfolio P2a)

Holding (in `backup.json` from schemaVersion 4): `id`, `valuationId` (the value it is part of),
`accountId`, `symbol` (as in the file, trailing `*` removed; may be ""), `name`, `quantity`,
`price`, `costBasis` (canonical decimal **strings** written byte for byte as stored — `.` separator,
no grouping, no exponent, no trailing fractional zeros, up to 38 significant digits — omitted when
the file had none), `value` (money string, cents, may be negative for pending activity), `kind`
(`security` | `cash` | `pending`; an unknown value is kept as written and shown as a security),
`sortOrder` (row order in the file), `createdAt`. Holdings whose value is gone (orphans) are kept
and backed up. Sample holdings are not backed up. The cost basis is the position's total; it is
stored, not shown (P2).

## Positions files (import)

More → Import / Export → "Import a file…", or the first row of Update Values ("Import Positions
File…", the same flow): the file is recognised as a positions file (above) and the brokerage is
taken from its layout, else asked ("Which brokerage?"). The file is read once where it is
(security-scoped) and never copied into the app; files over 5 MB or 20,000 rows are refused. Code: `FinanceCore/ImportExport/PositionsCSV.swift` (parser),
`PositionsImportPlan.swift` (what changes), `App/Sources/Services/PositionsImportService.swift`.

Presets — each a **best known layout** (written from documentation and memory, not yet checked
against a real export; PORTFOLIO.md OQ-P2-1). Header names are matched case-insensitively, `_` =
space, any order, extra columns ignored; the header may be anywhere in the first 50 lines.

| Preset | Required columns | Account | Date |
|---|---|---|---|
| Fidelity | `Account Number`, `Symbol`, `Current Value` (+ `Account Name`, `Description`, `Quantity`, `Last Price`, `Cost Basis Total`) | `Account Number` per row | `Date downloaded Mon-DD-YYYY` line |
| Schwab | `Symbol`, `Market Value` or `Mkt Val (Market Value)` (+ `Quantity`/`Qty (Quantity)`, `Price`, `Cost Basis`) | title line `<name> ...<digits>` before each header ("All accounts" repeats it) | `MM/DD/YYYY` in the title |
| Vanguard | `Account Number`, `Total Value`, `Symbol` or `Investment Name` (+ `Shares`, `Share Price`) | `Account Number`; named "Vanguard …1234" | none: the preview asks |
| Other (and Wells Fargo, Chase for now) | a symbol or name column and a value column (or quantity and price); synonyms in PORTFOLIO.md §14.6.5 | `Account`, `Account Number`, `Plan`, … (absent → one account) | `Date` / `As Of` column |

Generic: an account column other than `Account Number` whose cell is a name (has spaces or no
digit, e.g. "Acme 401k Plan") is used as the account's name only — never masked or stored as an
import key. Rows: "Account Total"/"Total" rows give the file total (not a holding); "Pending Activity" is a
pending holding (value only); core/sweep/settlement money market rows (`SPAXX**`, known cash symbols, "Cash & Cash
Investments") are cash, and a description with cash words ("… CASH …", "Sweep", "Core Position")
only when the row has no share price or a $1 price; others are securities. Numbers: `$ € £ , + %` stripped, `(12.50)` and a
trailing `-` are negative, `--`/`n/a`/empty are none; anything else skips the line with its number.
A value is the file's value column, else quantity × price (cents). The imported account value is
the sum of its holdings (a mismatch with the file's total is a warning). Currency is taken as the
app's currency (no conversion). If the content has no date, a date in the file name is offered
("From the file name"), else today; the date can be changed and is never after today.

What an import writes: for each file account given a target, ONE value for the as-of day (source
`positionsFile`, note "Imported from <broker> file" when the day's note was empty) and its
holdings; the same day imported again updates that value in place and replaces exactly its
holdings; `positionsImportKey` on the mapped account; and the accounts chosen as "New investment
account" (kind guessed from the name, else Brokerage; owner Me). Nothing else.

## Values CSV (portfolio P2b)

Code: `FinanceCore/ImportExport/ValuesCSV.swift` (export, parser, `ValuesImportPlan`),
`App/Sources/Services/ValuesImportService.swift`.

**Export** — More → Import / Export → "Export values (CSV)" → `finance-values-yyyy-MM-dd.csv`.
RFC 4180 like the transactions export (CRLF, header row, quotes only where needed):

```
date,account,value,note
2026-09-30,Brokerage,98412.37,Q3 statement
```

Every value you recorded (sample values left out), archived accounts included, oldest first (then
account name). `date` = the local day (`yyyy-MM-dd`), `value` = plain decimal (`.`, no grouping, no
trailing zeros), `note` as entered.

**Import** — "Import a file…" (the header says which preset; no question), presets:

| Preset | Columns (any order, case-insensitive, extra columns ignored) |
|---|---|
| This app | `date`, `account`, `value`, optional `note` |
| Monarch balances (**best known layout**, not yet checked against a real export) | `Date`, `Balance`, `Account` |

Per line: date `yyyy-MM-dd` or `M/d/yyyy`, not after today; an account name; a value ≥ 0 (`$`,
`,`, `+` and spaces allowed). Other lines are skipped with their line number and reason. Matching:
account by name (case-insensitive, spaces collapsed); an unknown name → a new investment account
(kind guessed from the name, else Brokerage; owner Me) that the preview can skip; a non-investment
account → skipped; more than one investment account of that name, archived or not → skipped
("More than one account is named …": an active account must not silently take an archived
account's history). An archived account that is the only match may be backfilled — unlike a
positions import, which refuses archived targets, a values file is history, and this app's own
export includes archived accounts, so export → import stays lossless. For one account and day the later line
wins. A day that already has your value: the same value (to the cent) → nothing changes; a
different value → kept unless you choose the file's for that row; a value with holdings (from a
positions file) → never replaced. Imported values have source `valuesFile`. Notes are read exactly as
written (not trimmed: spaces and line breaks inside the quotes are kept, so export → import gives
back the same note); a note that is empty or only spaces counts as no note. A new value gets the
file's note; a replaced value keeps your note whenever it has one (the file's note is used only
when yours is empty — a values import never changes or wipes your text). Skipped lines are
numbered as a text editor shows them (blank lines and multi-line quoted notes counted). One save, all or nothing; if an account with a new account's
name (case-insensitive, spaces collapsed) was created after the preview opened, Import refuses and
writes nothing ("The data changed while the preview was open … Open the file again."). Export →
import into a store with the same accounts recreates every value.

## Holdings CSV (export, portfolio P2b)

"Export holdings (CSV)" → `finance-holdings-yyyy-MM-dd.csv`:

```
date,account,symbol,name,kind,quantity,price,value,cost_basis
2026-10-12,Fidelity Brokerage,VXUS,VANGUARD TOTAL INTL STOCK ETF,security,331.12345678,61.34,20311.11,20000
```

Every holding you imported (sample holdings left out), `quantity`, `price`, `cost_basis` and
`kind` **exactly as stored** (never rounded or re-formatted; empty when the file had none). `date`
= the day of the value it belongs to; a holding whose value was deleted elsewhere (an orphan) has
an empty date and comes last. Read-only: there is no holdings CSV import (holdings come only from
positions files).

