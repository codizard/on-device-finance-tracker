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
