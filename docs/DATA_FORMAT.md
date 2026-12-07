# Data formats

Everything the app writes outside its own database or reads from files: the transactions CSV, the
files it imports, positions and values files, the backup folder, and the receipt image files.
Source of truth is the code named in each section; this document was written from it.

## Transactions CSV

Code: `Packages/FinanceCore/Sources/FinanceCore/ImportExport/TransactionCSV.swift` (export; every
import goes through `Import/`, below), `CSVCodec.swift`.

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

### Import ("Import a file…", I1a + I1b + I2 + I3 + I4 part 1 — docs/requirements/IMPORT.md)

Code: `FinanceCore/ImportExport/Import/` (`ImportReader`, `ImportDetector`, `ImportParser`,
`ImportPlan`, `CategoryMapper`, `ImportUndo`), app `Services/ImportService.swift` and
`Services/ImportInbox.swift`. Entries: More → Import / Export → **Import a file…** (one or several
files), Update Values → "Import Positions File…", **"Open in…" / the share sheet / AirDrop / Mail**
(the app declares CSV, TSV, plain text, from I3 `.xlsx` and from I4 OFX / QFX / QIF as a viewer) and onboarding's **Bring my data**. There is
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
read right). Comma-, semicolon- or tab-separated (I2, below; decided from the first line that has a delimiter, so a title
line doesn't decide it). **Header below a title or preamble** (I3, IMP-5): the header is the first non-blank
line, unless that line isn't a header and one of the first 50 non-blank lines is — a line of at least two
cells with a date column (`Date`, `Posted Date`, `Trans. Date`, … any name ending in "date"), no number and
no date in it, **proved by the next line** having a date in that column. The lines above it (Bank of
America's `Beginning balance … / Total credits …` summary, a spreadsheet's title rows) are dropped without
a message; rows keep the line number a text editor shows. A headerless file (Wells Fargo) and a header
without a date column (positions files: their own search below) keep line 1. Trailing empty columns and
blank lines are ignored. Refused with a plain message: an old binary Excel file (`.xls`) or a password-protected
workbook (OLE content), an `.xlsx` that can't be read (below), Numbers, PDF, a Finance Tracker backup
(`backup.json`), binary files, empty files.

**Excel workbooks** (`.xlsx` / `.xlsm`, I3 — IMP-36, IMP-2). Read by FinanceCore's own code, no dependency:
`ZipArchive` reads the zip central directory (stored or raw DEFLATE entries; DEFLATE inflated with Apple's
Compression framework `COMPRESSION_ZLIB`; on Linux only stored entries), `XLSXReader` parses
`xl/workbook.xml` + `xl/_rels/workbook.xml.rels`, `xl/sharedStrings.xml`, `xl/styles.xml` and the sheet with
`XMLParser`. The **visible sheet with data** (a header and a row) is read; several such sheets → "Which
sheet?" (workbook order; hidden sheets are ignored; in a several-files import: "import it on its own").
Cells: cached values only (never a formula), shared and inline strings (phonetic runs left out), booleans
`TRUE`/`FALSE`; a number in a date-formatted cell (built-in formats 14–17, 22, 27–36, 50–58, or a custom
code with `d`/`y` outside quotes and brackets) becomes `yyyy-MM-dd` (1900 system, its fictional 1900-02-29
is no day; the workbook's `date1904` flag honoured); other numbers keep their text, rounded to Excel's 15
significant digits (`0.30000000000000004` → `0.3`), never through floating point. Rows keep Excel's row
numbers ("Row 14: …"); the header search, detection, presets, mapping and the positions / values readers
(which get the sheet as CSV text) then work as for a CSV. **Limits** (refused before anything is
inflated; nothing is written): file 20 MB; declared uncompressed sizes 100 MB in total ("too large");
an entry over 1 MB compressed more than 100:1, a wrong CRC-32, an encrypted entry, ZIP64, a damaged
directory or local header, an unknown method, a part with a DTD (`<!DOCTYPE`/`<!ENTITY`), a target or
entry name with `..`, a leading `/` or `\`, or a drive letter (ignored) → "This Excel workbook can't
be read. It may be damaged. Open it in Numbers or Excel, choose Export → CSV, then import the CSV.";
over 200,000 rows in a sheet; over 5,000,000 cells. The app declares `org.openxmlformats.spreadsheetml.sheet`
(viewer, alternate) for "Open in…".

**Bank downloads: OFX / QFX / QIF** (I4 part 1 — IMP-44). Read by FinanceCore's own code (`OFXReader`, `QIFReader`
→ `BankFile` → `BankFileParser`), recognised by content: OFX when the text starts with `OFXHEADER` (1.x), an XML
declaration with `<?OFX` (2.x) or `<OFX>`; QIF when the first line is `!Type:…`, `!Account` or `!Option:…`. A file
named `.ofx` / `.qfx` / `.qif` that is neither is refused. Encodings as for CSV (OFX 1.x's `CHARSET:1252` reads
right). The same limits (20 MB; 200,000 transactions); "Format: Bank download (OFX / QFX)" / "Quicken (QIF)"; no
Change; every row flagged for review until a real file confirms the readers (IMP-40).
- **OFX** (1.x SGML — leaf tags not closed — and 2.x XML in one tag reader; no DTD or entity expansion beyond `&amp;
  &lt; &gt; &quot; &apos; &#n;`): every `STMTRS` (bank) and `CCSTMTRS` (card) is one account. `STMTTRN`: `DTPOSTED`
  → the day as written (`YYYYMMDD`, time and `[±h:TZ]` read past), `TRNAMT` exact (a lone decimal comma `-12,50` is
  read), `NAME` (or `PAYEE/NAME`) → description, `MEMO` → notes (description when there is no name), `CHECKNUM` →
  "Check 1043" in notes. Signs as given (from the account's view: − = money out / a charge). `TRNTYPE XFER` →
  transfer; on a card, money in with `TRNTYPE PAYMENT` or the word PAYMENT → card payment; else the bank markers
  below. `FITID`: a repeat within one account of the file is added once and listed (not kept after the import: no
  stored field until IMPORT.md §9.2). `BANKACCTFROM`/`CCACCTFROM` `ACCTID` → its **last 4 only** (the reader drops the
  rest), `ACCTTYPE` → checking / savings (SAVINGS, MONEYMRKT, CD) / other (CREDITLINE); `FI/ORG` → the new account's
  name ("Citi card …5678"). `LEDGERBAL` (`BALAMT`, `DTASOF`) → the balance at the end of the newest row's day (when
  `DTASOF` is that day or later; else at `DTASOF`): a created account's starting balance "from the file" (IMP-10a),
  an existing account's balance check (IMP-11). `CURDEF` other than the app's currency → refused ("This bank file is
  in EUR, and Finance Tracker keeps your money in USD…"), nothing converted. Investment statements (`INVSTMTRS`)
  with positions or cash → the positions import (below, I4 part 2a); without either → refused ("This investment
  file has no positions (holdings) in it, only trades…"). A mixed file (bank + investment): Import / Export, Open
  in… and onboarding import its bank part and say "This file also has investment positions — import it again from
  Update Values to add them."; Update Values → Import Positions File… reads its positions. Refused as damaged: no
  `<OFX>`, a tag without `>`, an aggregate left open at the end (a cut-off download), nesting over 64, no bank or
  card statement and no investment positions.
- **Investment OFX → positions** (I4 part 2a, `PositionsOFX`; the positions preview, plan and one save of
  "Positions files" below, preset id `ofx`): one file account per `INVSTMTRS`, keyed by `INVACCTFROM/ACCTID`'s
  **last 4 only** (`positionsImportKey` `ofx:<last 4>`, the bank downloads' source key), named "<FI ORG> …5678".
  Holdings from `INVPOSLIST` (`POSSTOCK`, `POSMF`, `POSDEBT`, `POSOPT`, `POSOTHER` → `INVPOS`): symbol = the
  `SECLIST` `TICKER`, name = `SECNAME`, matched by `SECID` (`UNIQUEID` + `UNIQUEIDTYPE`, else `UNIQUEID`); a
  security not in `SECLIST` → no symbol, name = its `UNIQUEID` (CUSIP), flagged. Quantity / price = `UNITS` /
  `UNITPRICE` as canonical decimal text (a lone decimal comma is a decimal point; a comma with a point is refused
  for that position). Value = `MKTVAL` (2 dp); without it `UNITS × UNITPRICE` (options × `SHPERCTRCT`, else 100;
  bonds face value × price % of par / 100); a `MKTVAL` off from that by more than max($0.05, 0.1 %) is used and
  flagged. Cost basis: none (empty; `AVGCOSTBASIS` not read). Kind: cash for a known cash symbol (SPAXX, FDRXX,
  FCASH, SWVXX, VMFXX, CORE, CASH) or a money-market fund at $1, else security. `INVBAL/AVAILCASH` → a "Cash" line,
  unless 0 or a cash holding of exactly that amount (the same money). As-of day `DTASOF` (else the latest
  `DTPRICEASOF`). Positions with no value nor units and price → skipped with their line; zero units and value →
  left out silently. `INVTRANLIST` is not imported (counted in a footnote). The investment part in another currency
  (`CURDEF`, or a position's `CURRENCY/CURSYM`) → refused, not converted. Over 20,000 positions → refused.
- **QIF**: `!Type:Bank` / `CCard` / `Cash` / `Oth A` / `Oth L` sections; `!Account` (`N` name, `T` type) names the
  account of the sections that follow (Quicken's all-accounts export; the `!Option:AutoSwitch` list and `!Type:Cat`
  / `Class` / `Memorized` lists are skipped). Records end with `^`: `D` date, `T` (else `U`) amount, `P` payee, `M`
  memo, `L` category (`Category:Sub/Class` → "Category > Sub"; the user's own: created or matched as from a money
  app) or `[Account]` (a transfer; money in on a card → card payment), `N` check number; `S`/`E`/`$` splits → one row
  per split (its memo `E`, its category `S`). Dates: `'` years are 2000+ (`1/15'26` = 2026-01-15), decided over the
  whole file (IMP-13); an order it doesn't prove is asked in the preview (prefill month first). Rows keep the line
  their record (or split) starts on. A last record without `^` (a cut-off file) refuses the file; investment
  sections only → refused.
- **Accounts** ("Which account?", IMP-9): one question per account in the file, keyed `ofx:<last 4>`, `qif:<account
  name>` or, without either, the format id with the file name's last 4 (`qif:1234`, `ofx`). The answer is remembered
  in `importAccountMap` after the save.

**Detection** (case-, space- and `_`-insensitive header names, any order, extra columns allowed):

| Format (id) | Signature | Status |
|---|---|---|
| This app (`native`) | `date, type, amount, account` | verified (our own export) |
| Monarch (`monarch`) | `Date, Merchant, Account, Amount` + `Original Statement` or `Tags`, no type column | **best known layout** |
| Mint (`mint`) | `Date, Description, Amount, Transaction Type, Account Name` | **best known layout** |
| Values: this app / Monarch balances | `date, account, value` / `Date, Balance, Account` (no amount column) | → the values preview (P2b); a Monarch balances file picked **with** transactions files → starting balances (below) |
| Positions | a symbol / ticker or quantity / shares column within the first 50 lines | → the positions preview (P2a); Fidelity, Schwab, Vanguard by their fixed layouts, else "Which brokerage?" |
| **I3 presets** (all **best known layout**: every row flagged for review) | see "Bank, card and app presets" below | single-account bank/card files ask "Which account?" |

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
the date is ignored; month-first for these formats (day-first for mapped layouts and values sheets, I2 below). Stored at local noon. Splits stay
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

**Bank, card and app presets** (I3 — IMPORT.md §3, IMP-4, -12, -14, -16, -17, -20, -23). Written from §3's
sources, not yet checked against a real file (IMP-40): every imported row goes to the review queue.
Ids are pinned (undo record, `importAccountMap` source keys).

| Preset (id) | Signature (folded header) | Amount / sign | Date | Also read |
|---|---|---|---|---|
| Chase credit card (`chaseCard`) | `Transaction Date, Post Date, Description, Type, Amount` | signed, negative = purchase | `Transaction Date` | `Category` (bank's, ✨ only), `Memo` → notes, `Type = Payment` → card payment; older `Card` column → last 4 |
| Chase checking (`chaseChecking`) | `Details, Posting Date, Description, Amount, Type` | signed | `Posting Date` | `Balance` (running balance), `Type` `LOAN_PAY` → card payment, `ACCT_XFER` → transfer |
| Wells Fargo (`wellsFargo`) | **no header**: 5 columns date (`M/D/YYYY`), signed amount, `*`, empty or check number, description — on ≥ 90 % of the first 1,000 rows | signed | col 1 | — |
| American Express (`amex`) | `Date, Description, Amount` + one of `Extended Details`, `Appears On Your Statement As`, `Card Member`, `Account #` (only Amex columns). The plain three columns: weak, and only when the file name says amex / is `activity.csv` (→ asks) | signed, **positive = charge** | `Date` | `Category` (✨), `Card Member` → owner (IMP-8), `Account #` → last 4 |
| Citi (`citi`) | `Status, Date, Description, Debit, Credit` | Debit = purchase, Credit = payment (its sign ignored) | `Date` | `Status = Pending` → pending (IMP-14), `Member Name` → owner |
| Bank of America checking (`bofaChecking`) | `Date, Description, Amount, Running Bal.` (below the summary preamble) | signed | `Date` | `Running Bal.`; its `Beginning balance as of …` / `Ending balance as of …` rows (no amount) are skipped silently |
| Bank of America credit card (`bofaCard`) | `Posted Date, Reference Number, Payee, Amount` | signed, negative = purchase | `Posted Date` | `Payee` = description |
| Capital One card (`capitalOne`) | `Transaction Date, Posted Date, Card No., Description, Debit, Credit` | two positive columns | `Transaction Date` | `Category` (✨), `Card No.` → last 4 (when one card) |
| Discover (`discover`) | `Trans. Date, Post Date, Description, Amount` | **positive = purchase (unverified: sign check)** | `Trans. Date` | `Category` (✨) |
| YNAB (`ynab`) | `Account, Date, Payee, Outflow, Inflow` | two positive columns (`$`, decimal comma decided over the file) | per the user's YNAB setting, decided over the column; both readings possible → read with the prefill (`.` dates day first, else month first) and asked in the preview | `Category Group > Category` (YNAB4 `Master/Sub Category`), `Inflow: Ready to Assign` = no category, payee `Transfer : <Account>` → transfer, `Memo` → notes (split memos kept), `Flag` → tag `flag-<colour>`, **`Starting Balance` → the created account's starting balance (as an IMP-38 balance row the day before), never income** |
| Copilot (`copilot`) | `date, name, amount, account, type` + `excluded` / `parent category` / `account mask` | **positive = spend (unverified: sign check)** | `date` | `parent category > category`, `type = internal transfer` → transfer, `status = pending` → pending, `excluded = true` → left out (listable, "Add anyway"), `tags`, `note` |
| Rocket Money (`rocketMoney`) | `Date, Account Name, Name, Amount` + `Custom Name` / `Ignored From` / `Institution Name` / `Original Date` | **positive = spend (unverified: sign check)** | `Date` | `Custom Name` (else `Name`), `Category` `Internal Transfers` / `Credit Card Payment` → markers, `Ignored From` non-empty → left out ("Add anyway"), `Note` |
| Empower (`empower`) | `Date, Account, Description, Category, Tags, Amount` (no Merchant / type) | **negative = spend (unverified: sign check)** | `Date` | `Category` `Transfers` / `Credit Card Payments` → markers, `Tags` |

- **Single-account files** (every bank / card preset): "Which account?" (IMP-9) with source key
  `<preset id>[:<last 4>]` (last 4 from the file's card-number column when every row has the same one,
  else from the file name); "New account…" is prefilled "<bank> card …1234" (credit card) or "<bank>
  checking" (checking). Nothing is preselected except the remembered answer or a unique last-4 match.
- **Sign check** (IMP-12): Discover, Copilot, Rocket Money and Empower show "Purchases are: Negative /
  Positive" in the preview, prefilled with the best known rule, with a row of the file as an example;
  an answer reads the file again.
- **Bank markers** (IMP-20): descriptions with `ONLINE TRANSFER` / `ONLINE BANKING TRANSFER` → transfer;
  on a card file money **in** with `AUTOPAY` / `PAYMENT THANK YOU` → card payment (a purchase "NETFLIX
  AUTOPAY" stays a purchase); on a checking file money **out** with `AUTOPAY` / `PAYMENT THANK YOU` only
  next to a card word (`CARD`, `CRD`, `CREDIT`, `AMEX`, …) — "COMCAST AUTOPAY" is a bill.
- **Bank categories** are never created; the user's own history for the description comes before the
  bank's category through the reviewed table (✨), then the keyword guess (IMP-18 rule 5).
- **The other side already saved** (IMP-23): an unpaired marked row whose counterpart is already a
  saved **transfer** on the same account in the same direction (amount to the cent, ≤ 4 days; the chosen
  other account when one is chosen) is "already in the app"; one saved as expense / income is a
  look-alike (IMP-25). A saved row is never converted or changed.
- A header the user mapped themselves (`importLayouts`) is read with that mapping before a preset.
- Footers: only Bank of America's balance rows are known; any other line that isn't a row is listed
  ("Row 30: …"), never skipped silently.
- Excel serial day numbers (`45931` = 2025-10-01, 1900 system) are dates in any date column (IMP-13),
  from 18264 (1950) to 73050 (2099) only.

**Accounts** (one row per distinct file account name, IMP-7). Target = the one non-archived
account with that name (case-insensitive, whitespace collapsed); a name shared by more than one
account (archived or not), or only by an archived one, is not matched — a new account is proposed
with the reason. New accounts: name as in the file, type guessed from the name (as before: "card",
"visa", … → credit card; "saving"; "checking"; "cash"; "401k", "ira", "roth", "hsa", "529",
"brokerage" → investment with that kind), and a card if payments come into it. "Belongs to" only in
a household (default Me; Partner only when every owner value equals the partner's name). Optional
"Balance today" (cards: "What you owe today": stored as −owe exactly, so a typed negative is a
credit — A2, ACC-37; before A2 it was −abs): opening balance =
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

**Readable names** (MERCH1, IMPORT.md IMP-47). With **Clean up names** on (the default for bank and
card downloads, OFX/QFX and QIF; off for this app's own file and other money apps' exports; a mapped
layout starts on when most of its descriptions look like bank text), an expense or income row is
written with the readable name `MerchantCleaner` makes from the file's text ("AMZN Mktp US*2K3AB1" →
"Amazon", "SQ *BLUE BOTTLE COFFEE" → "Blue Bottle Coffee"); transfers keep the file's text. The
file's text itself is **not stored** (no new field; IMP-17 still keeps statement text out of notes).
The duplicate key, the overlap between files and the unpaired-transfer groups use the **file's text**;
a saved row matches either by that text or by its cleaned form, so the same file imported again —
switch on or off, or after Clean Names… — adds nothing.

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
something you already have. **Never for an account with a balance update** (A2, ACC-17): its balance
follows its latest update (rows dated on or before the update are inside it), so moving the opening
balance would only rewrite the past; the preview instead says "Chase Checking follows your update on
Oct 22; 140 rows before it don't change today's balance." No import creates, compares or changes a
balance update; the balance check (I2) starts from the latest update on or before its day.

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
`createdAccounts` (every stored field as written, decimals as text — from A3 also `institution`;
a record written before A3 has none and reads as `""`, so a created account whose bank name was set
after the import counts as changed and Undo keeps it; the golden JSON changed in place under version 1 — backward-compatible: older records still decode, and store generation 7 stops an older build from reading the new ones), `createdCategories`,
`openingBalances` (`accountId`, `accountName`, `cutoff` — seconds since 2001 of the account's first day, `previous`, `set`), `firstDay`, `lastDay`. No row of
the file is kept. An unreadable or other-version value is ignored, never rewritten by reading.
For a several-files import `fileNames` lists every file (a balances file last) and `formatIds` their
formats (`monarchBalances` for the balances file; `layout` for a file read with a column mapping).

### Any file (I2 — IMPORT.md IMP-5, -9, -11, -13, -14, -33…-35, -46)

Code: `Import/ImportLayout.swift` (mapping, remembered layouts and accounts), `ImportDates.swift`,
`ImportNumbers.swift`, `WideSheet.swift`, `ImportParser.parse(_:layout:…)`; app
`Features/ImportExport/ImportMappingView.swift`.

**Delimiters.** `,`, `;` or tab — whichever appears most often outside quotes in the first non-blank
line (ties: `,`). **Decimal comma**: for a mapped layout or a values sheet, decided over all amount
cells: comma only when some cell can only be a decimal comma (`5,00`, `1.234,56`) and none can only
be a decimal point; otherwise the US reading, where a comma outside thousands positions is refused
(`5,00` is never 500). The known formats (this app, Monarch, Mint) keep the US reading.

**Dates (day first).** Known formats: as before (`/` dates month first). Mapped layouts and values
sheets: `/`, `.` and `-` numeric dates in an order decided over the whole column — a first part
above 12 → day first, a second part above 12 → month first; every date reading both ways (and the
readings differ), or the column contradicting itself → the mapping screen asks once ("Is 03/04/2025
March 4, 2025 or 3 April 2025?"); never guessed. Everywhere: month names `31-Jan-25`, `31 Jan 2025`,
`Jan 31, 2025` (English, short or long; two-digit years by the century rule).

**Months only** ("Jan 2026", "January 2026", "2026-01"): when every filled date of the column (or
of a by-date sheet's header) is a month, the mapping screen asks once, without a default: "These are
months. Use each month's last day or first day?" — stored in the layout (`monthDay`: `lastDay` |
`firstDay`). The "last day" of the current month is today, never a future date (a later month stays
in the future and is skipped). **An ambiguous decimal mark**: `1,234` or `1.234` alone are no evidence; in a
`;`-separated file whose every number reads both ways (`1.234`, `12.500`) the screen asks "Is 1.234
one thousand two hundred thirty-four or one point two three four?" (no default; the answer is the
layout's `decimalMark`). `1.234,56` read the US way is refused, never 1.23456. Until the date order
(or the month's day) is chosen, the live sample shows dates as the file writes them.

**Column mapping** ("None of these — tell the app which column is which" in the format list, or
straight away for a wide values sheet). The screen shows the first rows and one menu per field:
Date, Amount — or Money out + Money in — and Description (required); Category, Account, Notes, Tags,
Balance, Status (optional). Fields are prefilled from header names (e.g. "Posted Date", "Payee",
"Debit", "Running Balance") and each prefilled one says "Guessed from the column name — check it";
**while any column is still a guess, every imported row is flagged for review** (picking the column,
or "The guessed columns are right", confirms it). One amount column needs the user's sign choice —
"Purchases are: Negative (−4.50) / Positive (4.50)" with the file's own first negative and positive
rows — never prefilled. A live sample shows how the first rows read. Both Money out and Money in
filled on one row → that row can't be read. A mapped layout's categories are treated like a bank's:
matched or suggested, never created unless the user chooses Create for that category.

**Pending rows** (Status column starting with "pending") are not added: "1 pending — it'll be added
when you import after it posts." **Balance column** (a running balance): the balance at the end of
each day is the day's last row in file order (its first when the file runs newest first). A new
account's starting balance = the balance at the end of its oldest day − the rows imported up to that
day ("from the file's balance column"). For an existing account the preview's **Balance check**
shows "After import: $Y · the file's balance: $X (end of <day>)" and the difference in words —
information only, nothing changes because of it.

**Which account?** A mapped file without an Account column is one account's file. Source key:
`layout-<16 hex of FNV-1a 64 of the header signature>[:<last 4>]`; the last 4 come from the file name
(one run of exactly four digits that isn't a year 1900–2099). The question preselects only the
remembered account (if it still exists and isn't archived: "Last time this file went into this
account.") or the one account whose name contains the last 4; otherwise nothing, and Continue waits
for a choice. "New account…" is prefilled from the file's name without digit runs, dates and download
words, plus the last 4 ("Chase1234_Activity_20261001.csv" → "Chase …1234"); type only from clear words.
A remembered layout whose header has only generic names (Date, Description, Amount, Payee, Memo,
Notes, Category, Balance, Type, Account, Name, Details) asks the sign again with the new file's rows,
unless the file's last 4 match a remembered source. The Categories list of a mapped file has one
"Create all N as new categories" action (never the default).

**Remembered** (written only after the import's save; the preview writes nothing):
- `importLayouts` (JSON, sorted keys, golden-pinned): `{"layouts":[…],"version":1}`, at most 50,
  oldest dropped. Each layout: `signature` (delimiter + folded header names: `,|posteddate|payee|amount`;
  a by-date values sheet `by-date|,|<non-date headers>` so next month's column is the same sheet),
  `kind` (`transactions` | `valuesByAccount` | `valuesByDate`), `savedAt` (seconds since 2001, the
  last import with it), `columns` (field → column index; fields `date`, `amount`, `moneyOut`,
  `moneyIn`, `description`, `category`, `account`, `notes`, `tags`, `balance`, `status`), `purchases`
  (`negative` | `positive`, single amount column only), `dateOrder` (`monthFirst` | `dayFirst`,
  absent when not needed), `decimalMark` (`point` | `comma`), `guessed` (fields still guessed),
  `labelColumn` and `skipped` (values sheets: the date / account-name column and the account names
  switched off). The same header next time is read with it without asking ("Format: Your layout from
  Oct 16 · Change"; sign and date order still shown); the file's own evidence about dates or a
  decimal comma wins, and a date order the file needs but the layout doesn't know asks again.
- `importAccountMap` (JSON, golden-pinned): `{"entries":{"<source key>":"<account id>"},"version":1}`.
  Undo removes the entries of accounts it removed.
- Holds header names, layout ids, last 4 characters and account ids — never rows. A stored value this
  build can't read is ignored and kept; a damaged one is replaced at the next import that remembers
  something, one written by a newer build (higher `version`) is never rewritten.

**Paste** (Import / Export's Paste, the format list and the mapping screen — the system paste control;
the pasteboard is never read otherwise): the text is read exactly like a file named "Pasted rows"
(copied cells are tab-separated).

**Wide values sheets** (IMP-46). A sheet whose header is a date column plus account names (or an
account-name column plus one date per column), with numbers in the other cells, goes straight to the
mapping screen with its shape prefilled ("From the file's shape — check it"). Every non-empty cell
becomes one `date, account, value` row; **empty cells (and `-`, `n/a`) are skipped, never read as
0**; a column or row named like a total ("Total…", "Totals", "Subtotal", "Sum", "Net worth", "Grand
total") is listed and off by default; unreadable cells are listed with their line and account,
negative ones once per account ("Visa: 12 values can't be negative (the first: -300) — left out", at the
first one's line); future dates are skipped. Then the values preview and its rules apply unchanged (keep yours
by default, values with holdings never replaced, non-investment accounts skipped, unknown names →
new investment accounts you can switch off, one save, the values import's 5 MB / 20,000-value
limits).

## Budget files (import, BUDIMP1)

Code: `FinanceCore/ImportExport/Import/BudgetImport.swift` (detection, reading, plan, Undo rules), app
`Services/BudgetImportService.swift` (the only writer of a budget import) and `Services/BudgetEditing.swift` (the
one budget write path, also the Budgets screen's editor). Entries: Import / Export → **Import a file…** (and
paste, "Open in…", onboarding's Bring my data) when the header is a budget file and no transactions layout fits;
the format list's **"Budgets — a category and a monthly amount per row"**; **Budgets → Import budgets…** (and
its paste), where every file is read as budgets. Read like any import file (CSV / TSV / `;`, `.xlsx`, pasted
cells; same size limits; nothing kept). Several files picked together with a budget file: refused naming it.

| Source | Header (case-, space-, `_`-insensitive) | Amount used | Left out (listed with the reason) |
|---|---|---|---|
| YNAB `Plan.csv` (best known layout) | `Month`, `Category Group/Category`, `Category Group`, `Category`, `Assigned` (older: `Budgeted`), `Activity`, `Available`; YNAB 4: `Month`, `Category`, `Master Category`, `Sub Category`, `Budgeted`, `Outflows`, `Category Balance` | Assigned of the **latest full month** | Group "Hidden Categories" or a name ending "(Hidden)"; group "Credit Card Payments"; Inflow / Ready to Assign / To be Budgeted; "Internal Master Category" |
| Monarch budget (best known layout) | `Category` + `Budget` / `Budgeted` / `Planned` + `Actual` / `Remaining`; optional `Month` or `Date`, `Group` / `Category Group` | Planned of the latest full month | Groups "Income" and "Transfers" |
| Any sheet | A category column + a monthly amount column (prefilled from headers like `Category` / `Envelope` and `Budget` / `Monthly Budget` / `Limit` / `Amount` when the header has no date, payee, account, … column); the user confirms the columns; optional month column | That column (of the latest full month when a month column is chosen) | — |

Every source: blank rows are skipped; **left out with the reason**: no category name, a total ("Total…",
"… total", "Subtotal", "Sum", also a total group), no amount ("a group heading?"), not a number, 0, a negative
amount, the same (folded) category twice in the file, a month that can't be read or is missing (with a month
column). **Latest full month** = the latest month in the file before the current month; a file with only this
or later months uses its first month; rows of other months are not listed. Months read: `Jan 2026`,
`January 2026`, `2026-01`, `2026-01-01`, `1/2026`, `1/1/2026` (month first), `01-Jan-2026`, an Excel serial.
Amounts: currency symbols and grouping as in the transactions import; the decimal mark is decided over the
month's amount cells (`1.234,50 €` reads as 1234.5).

Category matching: the file's category name folded (`MerchantSuggester.normalize` — case, spaces,
apostrophes, accents — then `CategoryMapper.fold` — `&` = "and", a trailing "s" per word) against every one
of the user's categories, any level: a unique match is used; several alike → the one under the parent the
file's group names, else left out ("More than one of your categories is named …"); a match that is archived →
left out; no match → **New category** (top-level, default icon and colour, created with the import). Two rows
on one of the user's categories → the second left out.

Existing budgets: a different amount → **"Keep yours ($400)"** (default, nothing written) or **"Use file's
($450)"** per row; the same amount → nothing to do. Nothing else is ever changed. Import: the store must be as
the preview read it (else "Your budgets or categories changed…"); exactly the new categories, the new budgets
(`createdAt` = the import time) and the chosen "Use file's" amounts, in **one save** (a failed save writes
nothing). **Undo** (the result line's "Undo budget import (file)", on Import / Export and the Budgets screen):
removes the budgets it added that still have the imported amount, puts back the old amount where it changed one
and nobody changed it again, removes the categories it created when unchanged and nothing uses them (a
transaction, a recurring rule, a budget, a subcategory) — one save; the rest is kept and listed. The Undo is
kept **in memory for the session only** (no stored record: no schema change), so it is gone when the app quits;
the result line says "Undo is available until you close the app." No new stored field, key or backup change.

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

### Automatic backup folder (AB1)

Settings → Automatic Backup writes, once a day when you leave the app (or come back), into the folder
you chose (`AutoBackupService`):

```
<chosen folder>/
    FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>/   local time; 4 hex = this iPhone's install id; -2, -3 … on a clash
        backup.json                                 byte-identical to "Back up everything…" for the same data and time
        receipts/<uuid>.jpg
        finance-transactions-yyyy-MM-dd.csv         the Export transactions (CSV) format, sample rows left out
        finance-values-yyyy-MM-dd.csv               the Export values format
        finance-balances-yyyy-MM-dd.csv             the Export balances format (`date,account,balance_update,source,note`)
        finance-holdings-yyyy-MM-dd.csv             the Export holdings format
        finance-yyyy-MM-dd.xlsx                     the Excel workbook (XLSX1, below), the same document
        inprogress.json                             the run's claim (first file written; kept)
        backup-info.json                            the manifest (last file written)
    .FinanceTrackerBackup-inprogress-<runId>/       only while a run writes (hidden)
```

The four spreadsheets are listed in the manifest with their size and SHA-256 like every other file
and checked by the verify step; a folder missing one of them is incomplete. The balances spreadsheet
(since 2026-11-08) has every balance update you entered or read from a screenshot, sample data left
out; an older folder without it is still complete (its manifest doesn't list it). The Excel workbook
(since XLSX1, 2026-11-08) is written the same way (a new file in the run's temp folder, listed with
size and SHA-256, verified); an older folder without it is complete too. Restore never reads it
(`backup.json` is the only source): a folder restores the same with it, without it, or with its bytes
replaced — but a LISTED workbook that is missing makes the folder incomplete, like a missing CSV.

Every run writes a fresh hidden temp folder, verifies it by reading every file back (SHA-256 of each
file = the hash of the source bytes as read; `backup.json` decodes to exactly the snapshot; counts
= the store's minus the sample scope; every reference resolves or was already dangling; the
streaming Restore read succeeds), and only then renames it. A final-named folder is always complete.
Files are created new (never written over an existing file); the rename never replaces a folder.

`inprogress.json` v1 (sorted keys; golden `WireFormatGoldenTests.testAutoBackupClaimV1`):
`format` = `"financetracker.autobackup.claim"`, `version` 1, `installId`, `runId` (also in the temp
folder's name), `createdAt` (ISO 8601 UTC).

`backup-info.json` v1 (golden `testAutoBackupInfoV1`): `format` = `"financetracker.autobackup"`,
`version` 1 (a higher version is another build's: never treated as this build's own), `installId`,
`runId`, `sequence` (per install lineage), `folderName` (a renamed copy no longer matches),
`createdAt`, `reason` (`daily` · `manual` · `beforeRestore` · `beforeErase`), optional `shrinkPin`
{`folderName`, `until`} (AB2), `appVersion`, `backupSchemaVersion`, `counts` (per record type,
`receipts`, `missingReceipts`, `danglingReferences` per kind such as `transaction.categoryId`),
`unreadable` (receipt file names that couldn't be read on two consecutive runs and are not in the
folder), `files` [{`path`, `size`, `sha256`}] for every file but itself. No amounts, names or merchant
text.

The app deletes two things in the chosen folder. (AB1) Its own unfinished temp folder: named
`.FinanceTrackerBackup-inprogress-<runId>`, a direct child, a real folder (no link), with a claim of
this install and the same run id, claimed over an hour ago and unchanged for an hour, holding only
files a run writes. (AB2, retention) Its own finished automatic backups the retention plan lets go
(newest, 7 days, 4 weeks, before-restore / before-erase and shrink-pinned ones always kept, never
fewer than 7, ≤ 5 a day): only a direct child, a real folder, named with this install's tag, whose
`backup-info.json` (read without a download) is version 1 with this `installId` and its own
`folderName`, whose every listed file has its listed size and a modification date no later than
`createdAt` + 1 hour, and which holds nothing else — checked again inside the coordinated delete; it
goes to the provider's trash where there is one. Everything else in the folder — manual backups,
renamed copies, folders you added a file to, other phones' and earlier setups' backups, newer
versions' backups, your own files — is never touched. To keep a backup forever, rename it or move it out of
the folder. Temp leftovers of an earlier install id (after a lineage switch) are never cleaned up:
they are not this install's any more; delete them in Files if you want the space. A folder of this
install's own killed run that fails the full re-check is kept, never counted, and its run id is
remembered (`rejectedRunIds`) so it is never mistaken for another device's newer backup.
Automatic tries wait 3 hours after a run that didn't check out or didn't finish (Back up now never
waits). A destination that doesn't report its free space is checked against this iPhone's own
volume; if neither reports, nothing is written ("Not enough space…").

UserDefaults (device-only, not in backups): `autoBackupEnabled`, `autoBackupFolderBookmark` (the
folder's bookmark), `autoBackupStatus` (JSON v1, golden `testAutoBackupStatusV1`: the last good
backup, the last attempt and its outcome, the pending rename, the last result's day, the lineage's
last sequence, unreadable-receipt run counts, throughput, the folder's name, path and location, the
newer-backup notice, the upload state; optional `folder.chosenAt` — when the folder was picked,
retention deletes only own backups created at or after it, absent = nil, set at the first good run
then, additive (GR-19 B-1); AB2's optional `retention` {`day`, `deletedToday`,
`suspended`, `shrinkPins` folder name → until}; a higher `version` is never rewritten). Keychain: generic
passwords `installId.<n>` in service `com.codizard.financetracker.autobackup`, this device only, not
synchronisable, only ever added.

Sample data is not backed up. Records loaded with "Explore with sample data" (`isSample`), and
transactions later created from a sample recurring rule, are left out, together with receipts only
they reference. Exception: a sample account that one of your own transactions or rules uses is
included as a normal account, so the backup never points at a missing account. This is the same
scope "Clear sample data" removes.
No compression, no encryption: the folder is plain files that you control (see `PRIVACY.md`).

### `backup.json` (schemaVersion 5; versions 1–4 still load)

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
| `schemaVersion`  | int  | `5` (accounts & net worth A3: account `institution`, `type` written verbatim incl. `loan` / `property`; 4 = portfolio P2a: `holdings`, account `positionsImportKey`; 3 = 0.4 portfolio: account `investmentKind`, `valuations`; 2 = 0.3: account `owner`, `partnerName`, `semiMonthly`). Read first; a higher version is refused with "update the app" |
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
`other`; from 5 also `loan` | `property`), `openingBalance` (money, may be negative), `isArchived`
(bool), `sortOrder` (int), `createdAt` (date).
From 5 `type` is written **verbatim** as stored: a type written by a newer app is kept as it is and
shown as Other (the restore summary says "1 account of a type this version doesn't know is shown as
Other."); a v1–v4 file may hold only the six types above (anything else is refused as damaged).
`institution` (5, **always written**, `""` = none): the bank, card issuer or brokerage that holds the
account ("Chase", "Wells Fargo", free text). A v5 file whose account has no `institution` key is
refused as damaged (never restored as "no bank"); in v1–v4 files it is absent and reads as `""`.
`owner` (0.3, optional): `me`, `partner` or `joint` — whose account it is; absent means `me`.
`investmentKind` (3, optional): for `investment` accounts, `brokerage` | `retirement401k` | `ira` |
`rothIRA` | `hsa` | `plan529` | `crypto` | `other`; from 5 also the kind of a `loan` (`mortgage` |
`auto` | `student` | `heloc` | `personal` | `other`) or a `property` (`home` | `vehicle` | `other`)
— the key keeps its released name. Absent = none ("Not set"). An unknown value (from a newer app)
is kept as written. (The editor's label "Taxable brokerage" is the raw value `brokerage`.)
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
day, stored at local noon), `value` (money, cents), `note` (omitted when empty), `source`
(omitted when `manual`; later versions add file sources; unknown values kept), `createdAt`,
`updatedAt`. An investment account's balance is its latest value on or before a day plus the
transactions dated after that value's day. Why version 3: a 0.3 app would restore such a file and
silently drop the values; with 3 it refuses it.

**Screenshot sources (Accounts & net worth A4, still schemaVersion 5 — no new key; store generation 8):**
a number read from a screenshot and saved unchanged carries `source` **`balanceScreenshot`** (a
balance update) or **`valueScreenshot`** (an investment value); edited before Save, it is a typed
`balance` / `manual` point. The family rule is unchanged (prefix `balance`), so older readers give both
the same family; the image and its text are never in a backup (they are never stored).

**Balance updates (Accounts & net worth A2, still schemaVersion 4 — no new key):** the same
`valuations` entries carry the bank's balance of a checking, savings, card, cash or other account
with `source` **`balance`** (typed in Update Balances). The **family** is in `source`: every source
starting with `balance` (`balance`; `balanceScreenshot` from A4; later `balancesFile`) is a balance update;
every other source — also an unknown one — is an investment value. A balance update's `value` is the
balance with its sign (a card owing $803.10 is `"-803.1"`; a $25.00 credit is `"25"`; money strings
keep 12 integer digits exactly); values stay ≥ 0. One point per account per day **per family**: an
account whose type changed may have a value and a balance update on the same day. Balance rule: an
account uses only the points of its own family — an investment its values, every other type its
balance updates — the latest one on or before a day plus the transactions dated after that day;
without one, opening balance + transactions. The other family's points are kept and unused (a type
change re-uses them when it goes back). Restoring such a v4 file in a build before A2 keeps every
balance update verbatim and ignores it (old-formula balances); A2 also raises the store generation to
6, so those builds refuse an A2 store (GR-13).

**Loans and property (A3, schemaVersion 5):** a `loan` account's balance is what is owed, negative
(its balance updates — `source` `balance` — store "What you owe" as −owe exactly, so a typed −25 is a
+25 credit; not forced ≤ 0); a `property` account's balance is the user's estimate (its balance
updates are ≥ 0). Both follow balance updates exactly like checking (the balance family); no import
writes them. Writing an older version (v1–v4) of a document that holds a loan, a property, a type
from a newer app or a non-empty `institution` is refused ("A version-4 backup can't hold …") —
never a v4 file without the bank names or with a `loan` a v4 reader fails on. A v4 reader (A2 and
older) refuses a v5 file with "update the app".

**Imports and loans / property (A3, ACC-38):** an import never pairs a marked transfer row (Mint, Monarch, a
bank file) with a row on a loan or property account — existing or created by the import — by default;
such groups start as Leave out with "Log your monthly payment as an expense; extra principal as a
transfer." **Exception:** a transfer in this app's own CSV format names both accounts (`to_account`)
and is imported as written, also into or out of a loan or property. A loan the import creates is
guessed from whole words of its name (`mortgage`, `heloc`, `loan(s)`; kind from `auto`/`car`,
`student`, `personal`) and its "What you owe today" is stored −owe.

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

"Restore from backup…" asks you to pick the backup **folder** (not `backup.json`). A folder an
automatic backup wrote must be complete: with `backup-info.json`, every listed file exists with the
listed size (and every receipt photo has its listed hash); a `.FinanceTrackerBackup-inprogress-*`
folder, or one with `inprogress.json` but no `backup-info.json`, is refused with "This backup is
incomplete (it may still be uploading)." and nothing changes. Manual backups (no info file) restore
as before; other files in the folder are ignored. The whole
folder is read and decoded first (receipt photos are read through once, never held in memory); a missing `backup.json`, a damaged file, an invalid amount or a
newer schema version is reported and nothing is changed. You then see the record counts and
confirm "Replace all data". Restore then, in this order:

1. builds every record from the backup (an unreadable recurring rule stops here);
2. copies the backup's receipt files, one at a time, into a staging folder next to the app's
   Receipts folder (`Application Support/Receipts-restore-<uuid>`); a photo that changed since the
   preview stops the restore with nothing changed;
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
| OFX download (I4 part 2a; an OFX / QFX file, not a CSV — never in "Which brokerage?") | `INVSTMTRS` with `INVPOSLIST` positions or `AVAILCASH` (details under "Bank downloads") | `INVACCTFROM/ACCTID`, last 4; key `ofx:<last 4>` | `DTASOF` |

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

Every investment value you recorded (sample values left out), archived accounts included, oldest
first (then account name). `date` = the local day (`yyyy-MM-dd`), `value` = plain decimal (`.`, no
grouping, no trailing zeros), `note` as entered. **Balance updates are not in it** (A2, ACC-18): they
would come back as investment values (or be refused for their sign). The screen says so after the
export: "Exported 120 values. 14 balance updates are in Export balances." They are in the balances
CSV (below) and in backups.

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
positions file) → never replaced. A balance update of that account and day is never compared,
counted or replaced (it isn't a value; the file's value is added next to it). Imported values have
source `valuesFile`. Notes are read exactly as
written (not trimmed: spaces and line breaks inside the quotes are kept, so export → import gives
back the same note); a note that is empty or only spaces counts as no note. A new value gets the
file's note; a replaced value keeps your note whenever it has one (the file's note is used only
when yours is empty — a values import never changes or wipes your text). Skipped lines are
numbered as a text editor shows them (blank lines and multi-line quoted notes counted). One save, all or nothing; if an account with a new account's
name (case-insensitive, spaces collapsed) was created after the preview opened, Import refuses and
writes nothing ("The data changed while the preview was open … Open the file again."). Export →
import into a store with the same accounts recreates every value.

## Balances CSV (export, A2 follow-up)

Code: `FinanceCore/ImportExport/BalancesCSV.swift`, `ValuesImportService.balancesExport`.
More → Import / Export → "Export balances (CSV)" → `finance-balances-yyyy-MM-dd.csv`. RFC 4180 like
the transactions export (CRLF, header row, quotes only where needed). Header pinned
(`WireFormatGoldenTests.testBalancesCSVHeaderAndRowAreStable`):

```
date,account,balance_update,source,note
2026-10-22,Chase Checking,4512.2,balanceScreenshot,
2026-10-22,Chase Sapphire,-803.1,balance,Oct statement
```

Every balance update — the valuation points of the balance family (`source` starting with
`balance`) — of every account, archived ones included; sample points left out. Oldest first, then
account name. `date` = the local day (`yyyy-MM-dd`); `balance_update` = the balance as stored, plain
decimal (`.`, no grouping, no trailing zeros), any sign: **what you owe on a card or loan is
negative** (owing $803.10 = `-803.1`; a card credit is positive); `source` = the stored source
verbatim (`balance` typed, `balanceScreenshot` read from a screenshot and saved unchanged; a newer
build's `balance…` source as it is); `note` as entered. Investment values are never in it (they are
in the values CSV). Read-only: exporting writes nothing, and there is no balances import yet. The
amount column is named `balance_update` on purpose: `date,account,balance` is the Monarch balances
layout and `date,account,value` this app's values file, so either name would let "Import a file…"
read these rows back as investment values; with this header the file is an unknown layout.
The "Exported 14 balance updates." line shows after the save.

## Holdings CSV (export, portfolio P2b)

"Export holdings (CSV)" → `finance-holdings-yyyy-MM-dd.csv`:

```
date,account,symbol,name,kind,quantity,price,value,cost_basis
2026-10-12,Fidelity Brokerage,VXUS,VANGUARD TOTAL INTL STOCK ETF,security,331.12345678,61.34,20311.11,20000
```

Every holding you imported (sample holdings left out; a holding only ever belongs to a value), `quantity`, `price`, `cost_basis` and
`kind` **exactly as stored** (never rounded or re-formatted; empty when the file had none). `date`
= the day of the value it belongs to; a holding whose value was deleted elsewhere (an orphan) has
an empty date and comes last. Read-only: there is no holdings CSV import (holdings come only from
positions files).


## Year exports (YEAR1, tax time)

Code: `FinanceCore/ImportExport/YearCSV.swift`, app `Features/Reports/YearView.swift` (`YearExport`).
More → Reports → Year at a glance → "Tax time". RFC 4180 like the transactions export (CRLF, header
row, quotes only where needed), saved through the system file dialog (`fileExporter`); building a file
writes nothing to the store. Both files: the accounts in view (person filter) and **no sample
transactions** (`isSample`, or made by a sample recurring rule — AB-8's one export scope).

**Category totals per month** → `finance-<year>-category-totals.csv`. Header pinned
(`WireFormatGoldenTests.testYearExportsHeaderAndRowAreStable`); always twelve month columns:

```
type,category,jan,feb,mar,apr,may,jun,jul,aug,sep,oct,nov,dec,total
expense,Health > Doctor,120.5,0,0,0,0,0,0,0,0,0,0,80,200.5
expense,Uncategorized,0,0,45,0,0,0,0,0,0,0,0,0,45
income,Salary,3000,0,3000,0,0,0,0,0,0,0,0,0,6000
```

One row per (type, category) with any amount in the calendar year (local days, Jan 1 – Dec 31).
`type` = `expense` or `income` (transfers are neither and are left out); `category` = the path the
transactions export writes (`Parent > Child`, a parent's own transactions as `Parent`; no category or
a deleted one = `Uncategorized`), children **not** rolled up. Amounts are the sums of the stored
positive amounts, plain decimal (`.`, no grouping, no trailing zeros; `0` for a month without any),
`total` = the row's twelve months. Expense rows first, then income rows; each by total (largest first),
then category A–Z. The expense rows add up to the year's spending on the Year screen (Σ of Reports →
Cash Flow's months). A refund recorded as income under an expense category is an `income` row. No
import reads this layout (an unknown layout for "Import a file…").

**Transactions with a tag** → `finance-<year>-tag-<tag>.csv` (the tag lowercased, other characters
as `-`, e.g. `finance-2026-tag-medical.csv`): the year's transactions carrying the chosen tag (case
and surrounding spaces ignored; any type, transfers too), oldest first, in **this app's transactions
format** (header and columns as "Transactions CSV → Export" above), so "Import a file…" reads it back
like any export.
## Excel workbook (XLSX1, export)

Code: `FinanceCore/ImportExport/XLSXWriter.swift` (the `.xlsx` package), `FinanceWorkbook.swift` (the
sheets), app `Services/WorkbookExport.swift`. More → Import / Export → **"Export everything (Excel
workbook)"** → `finance-yyyy-MM-dd.xlsx` (system save dialog, `fileExporter`); the automatic backup
folder has the same file. Building it writes nothing to the store. Scope: the backup's document —
sample data left out (AB-8), like every export. Never a restore source.

Sheets, in this order; row 1 is the header (bold, frozen); a sheet with no records has only its header:

| Sheet | Columns | Rows |
|---|---|---|
| Transactions | the transactions CSV's (`date,type,amount,merchant,category,account,to_account,notes,tags`) | the transactions CSV's rows |
| Accounts | `name,type,kind,institution,owner,balance,archived` | every exported account in app order; `type` / `kind` / `owner` the stored raw values (`creditCard`, `retirement401k`, `joint`; a newer build's type verbatim; `kind` = investment / loan / property kind, else empty); `balance` = the app's balance (`Balances`) as of the export from the exported records; `archived` TRUE / FALSE |
| Balances | the balances CSV's (`date,account,balance_update,source,note`) | the balances CSV's rows |
| Values | the values CSV's (`date,account,value,note`) | the values CSV's rows |
| Holdings | the holdings CSV's (`date,account,symbol,name,kind,quantity,price,value,cost_basis`) | the holdings CSV's rows |
| Budgets | `category,monthly_amount` | in the Categories sheet's order; `category` the transactions export's path; a budget whose category is gone last with an empty category |
| Categories | `category,parent,archived` | parents in app order, each followed by its subcategories; `category` = `Parent > Child` or `Parent` |

The sheets with a CSV are built from the same rows (same header, order and text). Cells: dates
(`date` columns) are Excel dates (1900 date system serials, shown `yyyy-mm-dd`; an empty date — an
orphan holding — is an empty cell); `amount`, `balance`, `balance_update`, `value`, `cost_basis`,
`monthly_amount` are numbers shown with 2 decimals (`#,##0.00`), `quantity` and `price` plain numbers.
A number is written as its stored decimal text exactly (never through floating point), and only when
Excel can hold it exactly — a canonical plain decimal with at most 15 significant digits; otherwise
(e.g. a 38-digit cost basis) the cell is text with the exact digits. Everything else is text as an
**inline string**: never a formula, so a merchant or note starting with `=`, `+`, `-` or `@` stays text
(no formula injection). Text is XML-escaped; CR is kept (`&#13;`); characters XML can't hold
(control characters other than tab / LF / CR) are Excel's `_xHHHH_` escape and a literal `_xHHHH_`
gets `_x005F_` (Excel shows the text as typed). A text over Excel's cell limit of 32,767 characters is
cut there in the workbook only (the CSVs and `backup.json` keep all of it).

Package: a zip of STORED entries (no compression) with CRC-32 and a central directory, fixed
timestamps (the same data gives the same bytes); parts `[Content_Types].xml`, `_rels/.rels`,
`xl/workbook.xml`, `xl/_rels/workbook.xml.rels`, `xl/styles.xml` (a `yyyy-mm-dd` date style and a
2-decimal number style), `xl/worksheets/sheet1.xml` … `sheet7.xml`; no shared strings, no macros, no
external links. "Import a file…" reads it like any workbook ("Which sheet?" lists the sheets that have
rows; the Transactions sheet reads back as this app's transactions format). The reader decodes
`_xHHHH_` escapes (in inline and shared strings) since XLSX1. Tests: `XLSXWriterTests` (every sheet read
back by `XLSXReader` = the CSV rows, formula-like text, golden sheet XML, numbers / dates, 32k text,
the zip), app `WorkbookExportTests`, `AutoBackupTests.testRestoreIgnoresTheWorkbook`.

## Open on Desktop JSON (DESKTOP1) — INTERNAL, UNSTABLE

Only this app's own page (`App/Sources/Desktop/Web/desktop.js`, served by the same build) reads and
writes these; nothing stores them and any build may change them. Not an API. Built by FinanceCore
`DesktopViews` / decoded by `DesktopAddTransaction.decode`; JSON with sorted keys, UTF-8.

Common: **Money** = `{"value": "<decimal text, e.g. -12.5>", "text": "<formatted in the user's currency>"}`
(never a JSON number). Days `yyyy-MM-dd` and months `yyyy-MM` in the user's calendar. Errors:
`{"error": "<sentence the page shows>"}` with the status.

| Request | Answer (200 unless noted) |
|---|---|
| `GET /`, `/desktop.css`, `/desktop.js`, `/reports.js` | the page files (no session needed; no data in them) |
| `POST /api/pair` `{"code": "12345678"}` | `{"csrf": "<64 hex>", "client": "Safari on Mac"}` + `Set-Cookie: __Host-ftsession=<64 hex>; HttpOnly; Secure; SameSite=Strict; Path=/`; 403 wrong (tries left) / 5th wrong; 410 expired / used / none; 409 another browser connected |
| `GET /api/session` | `{"csrf", "client"}` (lets a reloaded page recover the CSRF token) |
| `GET /api/dashboard` | `{"month", "monthTitle", "spentThisMonth": Money, "spentLastMonthToDate": Money, "comparisonText", "budgets": [BudgetLine ≤ 3], "netWorth": Money, "reviewCount", "isSample"}` |
| `GET /api/transactions?month=&account=&category=&q=` | `{"month", "monthTitle", "rows": [{"id", "date", "type": expense\|income\|transfer, "amount": "<decimal>", "amountText": "-$12.00", "merchant", "category"?, "account", "toAccount"?, "notes", "tags", "needsReview"}], "matching", "truncated", "spent": Money, "received": Money}` — newest first, at most 1000 rows; a category id includes its child categories; an unparseable id matches nothing |
| `GET /api/accounts` | `{"accounts": [{"id", "name", "type": "<stored raw>", "typeName", "owner", "institution", "balance": Money}], "netWorth": Money}` (active accounts) |
| `GET /api/budgets?month=` | `{"month", "monthTitle", "budgets": [BudgetLine], "totalLimit": Money, "totalSpent": Money}` |
| `GET /api/form` | `{"accounts": [{"id", "name", "fits": []}], "categories": [{"id", "name", "group"?, "fits": ["expense"?, "income"?]}], "today", "currencyCode", "months": ["2026-11", …]}` (active only) |
| `POST /api/transactions` | body `{"date": "2026-11-08", "amount": "12.50", "type": "expense"\|"income", "merchant", "categoryId"?, "accountId", "notes", "confirmDuplicate": false}` → 201 `{"id", "message"}`; 409 `{"duplicate": "Already saved on Nov 8 in Checking.", "error": …}` (nothing saved; post again with `confirmDuplicate: true`); 422 invalid (the phone form's words); 423 App Lock engaged; 503 a restore / import is running |
| `POST /api/signout` `{}` | `{"signedOut": "true"}` + an expiring cookie; the token stops working |

BudgetLine = `{"category", "limit": Money, "spent": Money, "remaining": Money, "remainingText": "$42.10 left" / "$12.00 over", "fraction": 0…1, "status": under\|approaching\|over}`.
Every POST needs `Content-Type: application/json`, and every `/api/` POST except pairing the
`X-CSRF-Token` header; every `/api/` request except pairing needs the cookie (401 otherwise).
Amount text: digits with an optional `.` and up to 2 decimals (commas ignored), > 0, < 10^9. Merchant
≤ 200 characters (spaces collapsed), notes ≤ 2000. A day other than today is saved at 12:00.

### Reports (DESKTOP1.1) — read-only, INTERNAL, UNSTABLE

All `GET`, all need the session cookie (401 otherwise), none writes anything. Built by FinanceCore
`DesktopReports` from the phone's own report functions; for everyone (no person filter). Read by
`App/Sources/Desktop/Web/reports.js`. Money / days / months as above.

| Request | Answer (200 unless noted) |
|---|---|
| `GET /api/reports` | `{"reports": [{"id", "title"}]}` — `household` only when a partner name is set ("Me & Sam") |
| `GET /api/reports/net-worth` | `{"points": [{"month", "label": "Oct 2026"\|"Now", "day", "balance": Money, "isNow"}], "changeText"?, "current": Money?}` (`Reports.netWorthOverTime`, last 12 month ends + now) |
| `GET /api/reports/spending?month=&parents=1\|0` | `{"month", "monthTitle", "previousMonth", "previousMonthTitle", "parents", "total": Money, "previousTotal": Money, "totalChangeText", "rows": [{"name", "colorHex", "amount": Money, "previous": Money, "change": Money, "changeText", "fraction"}]}` (`Reports.spendingByCategory` for the month and the one before; default this month, grouped into parents) |
| `GET /api/reports/cash?days=30\|60\|90` | `{"available", "horizon", "accounts": [name], "startBalance": Money?, "days": [{"day", "balance": Money, "withTypical": Money?}], "events": [{"day", "name", "type", "amount": Money, "isOverdue", "balanceAfter": Money}], "lowestText", "lowest": Money?, "lowestDay"?, "lowestWithTypicalText"?, "warnings": [{"text", "belowZero"}], "typicalWarnings": […], "typicalPerDay": Money?, "floor": Money?}` (`CashForecast.make`, the phone's floor; another `days` is 30) |
| `GET /api/reports/subscriptions` | `{"items": [{"id", "name", "amount": Money, "frequency", "monthly": Money, "yearly": Money, "category"?, "account", "lastCharged"?, "nextExpected"?, "isRule", "priceChangeText"?, "looksCancelled"}], "monthlyTotal": Money, "yearlyTotal": Money, "cancelledCount", "hiddenCount"}` (`SubscriptionFinder.find`, the phone's hidden list applied) |
| `GET /api/reports/changes` | `{"month", "monthTitle", "lines": [{"kind": above\|below\|onTrack\|newMerchant, "name", "text", "current": Money, "usual": Money}]}` (`Insights.whatChanged`, month to date) |
| `GET /api/reports/month?month=` | `{"month", "monthTitle", "hasActivity", "income", "spending", "saved": Money, "savingRateText"?, "categories": [{"name", "colorHex", "spent": Money, "budget": Money?, "status"?}], "categoryTotal", "biggestExpenses": [{"day", "merchant", "category"?, "account", "amount": Money}], "netWorthStart"?, "netWorthEnd"?, "netWorthChange"?: Money}` (`MonthReview.make`; default the last finished month) |
| `GET /api/reports/year?year=` | `{"year", "years": [Int], "months": [{"month", "title", "income", "spending", "net": Money}], "income", "spending", "saved": Money, "categories": [{"name", "amount": Money, "fraction"}]}` (`YearSummary.make`; a year without data → the newest). No CSV here |
| `GET /api/reports/household?period=yyyy-MM\|3m\|year` | `{"period", "periodTitle", "partnerName", "hasActivity", "columns": [{"owner": me\|partner\|joint, "title", "income", "spending", "saved": Money, "categories": [{"name", "amount"}]}], "totalIncome", "totalSpending", "totalSaved", "jointHalfMe", "jointHalfPartner", "sharedFromJoint": Money, "moves": [{"from", "to", "amount": Money, "count"}], "shared": [{"month", "me", "partner": Money, "text"}]}` (`HouseholdReport.make`); **404** without a partner name |
| `GET /api/reports/investments` | `{"hasHoldings", "value", "costBasis", "gain": Money, "hasGain", "gainPercentText"?, "coverageText", "slices": [{"assetClass", "title", "value": Money, "shareText"?, "fraction", "holdings"}], "allocationTotal": Money, "oldestDay"?, "newestDay"?, "accountsCovered", "accountsWithoutHoldings"}` (`Performance.summary` / `allocation`) |

An unknown `/api/reports/<name>` is 404 (after the session check); a POST to a report path is refused
(403 without the CSRF header, else 405); other methods 405.
