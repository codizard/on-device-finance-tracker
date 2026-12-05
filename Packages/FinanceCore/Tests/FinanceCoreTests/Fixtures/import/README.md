# Import fixtures (IMP-40)

Hand-written ("best known layout") from the sources in `docs/requirements/IMPORT.md` §3 — not real
exports. When a real export arrives, run it through the parsers on a copy, fix the format if
needed, and add a sanitised copy here (never real numbers or names). Dates are in 2025, so tests
pass a fixed "now" and never depend on today's date.

| File | Layout |
|---|---|
| `mint.csv` | Mint export (CRLF, quoted): coffee twice, paycheck, a card payment pair, a transfer pair, an unpaired Venmo transfer, a split, two unreadable rows |
| `monarch.csv` | Monarch transactions: tags, a card payment pair, Balance Adjustments, a purchase and its refund |
| `monarch-owner.csv` | Monarch with an `Owner` column (unverified, IMP-8) |
| `native.csv` | This app's export, with a transfer |
| `monarch-utf8-bom.csv`, `-utf16le`, `-utf16be`, `-cp1252` | The same two rows in each encoding (`é`, `’`, `€`, `ï`) |
| `monarch-balances.csv`, `values-native.csv` | Values files (routed to the values preview) |
| `positions-*.csv` | Copies of `App/TestFixtures` positions files (routed to the positions preview) |
| `non-financial.csv` | Not a financial file (detects as nothing) |
| `credit-union.csv`, `credit-union-debit-credit.csv` | Unknown bank layouts for the column mapping (I2): signed amount + running balance + Status (one Pending); Debit / Credit |
| `semicolon-decimal-comma.csv` | `;`-separated, day-first `dd.MM.yyyy`, decimal comma (`-1.234,56`) |
| `day-first-ambiguous.csv` | Every date reads both ways (`03/04/2025`): the mapping asks |
| `values-wide-by-account.csv`, `values-wide-by-date.csv`, `values-wide-long.csv` | IMP-46 wide portfolio sheets (empty cells, a Total / Net worth) and their long form |
| `bofa-checking.csv` | I3: Bank of America `stmt.csv` — summary preamble, a "Beginning balance" row, running balance, a transfer and a card payment |
| `chase-card.csv`, `chase-checking.csv`, `wells-fargo.csv`, `amex.csv`, `citi.csv`, `bofa-card.csv`, `capital-one.csv`, `discover.csv` | I3 bank/card presets: a purchase, a refund, a payment and a fee each (Chase checking: trailing commas, LOAN_PAY / ACCT_XFER, "COMCAST AUTOPAY" bill; Wells Fargo headerless; Citi Pending) |
| `ynab.csv`, `copilot.csv`, `rocket-money.csv`, `empower.csv` | I3 app presets: YNAB starting balance, splits, flag, transfer pair; Copilot pending + excluded; Rocket Money Custom Name + Ignored From |
| `ofx1-checking.ofx` | I4: OFX 1.02 SGML (CRLF, Windows-1252), Wells Fargo checking: payroll, a check, an XFER, `&amp;`, a FITID repeat, LEDGERBAL |
| `ofx2-card.ofx` | I4: OFX 2.11 XML, Citi card: purchase −, refund +, PAYMENT, a fee with `PAYEE/NAME` and memo, LEDGERBAL after the last row |
| `chase-card.qfx` | I4: QFX (OFX 1.x, `INTU.BID`, the body on one line), Chase card with "AUTOMATIC PAYMENT - THANK" as CREDIT |
| `ofx1-two-accounts.ofx` | I4: checking + savings in one OFX, the transfer on both sides |
| `ofx-eur.ofx`, `ofx-investment.ofx` | I4 refusals: `CURDEF EUR` (decimal comma), investment statement only |
| `qif-bank.qif`, `qif-card.qif`, `qif-splits.qif` | I4 QIF: `'` years, categories with sub and transfer `[Savings]`; a card with `U` and `[Checking]`; splits |
| `qif-all-accounts.qif` | I4 Quicken all-accounts export: AutoSwitch list, category list, Checking + Visa with the payment on both sides |
| `qif-day-first.qif`, `qif-ambiguous.qif` | I4 QIF dates: day first proved by 13/09; every date reads both ways |
