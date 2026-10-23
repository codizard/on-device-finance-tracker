# Migration fixtures (Guardrails GR-1)

One folder per released schema: a real on-disk SwiftData store **written by that release's code**
plus `manifest.json` (every stored field of every record, as written). `App/Tests/MigrationGuardrailTests`
opens each store with the CURRENT build and requires every record, field for field.

Never edit a fixture by hand and never regenerate an old one from new code: it must be what the
old app really wrote. To add one for a new release (do this whenever the stored schema changes —
the GR-2 tripwire will fail until you do):

1. `git worktree add /tmp/ft-<version> <release commit>`
2. Copy `v0.2/StoreFixtureGenerator.swift.txt` to `/tmp/ft-<version>/App/Tests/StoreFixtureGenerator.swift`,
   adapt it to that release's models (set every stored field), and change its output folder.
3. In the worktree: `xcodegen generate && xcodebuild -scheme FinanceTracker -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath /tmp/ft-<version>-dd -only-testing:FinanceTrackerTests/StoreFixtureGenerator test`
4. Copy `FinanceTracker.store` (WAL must be empty) and `manifest.json` into `App/MigrationFixtures/<version>/`.
5. Write `<version>/schema.txt` (identity part of the approved `schema.txt`, header "written by …
   Never edit."), keep the generator as `StoreFixtureGenerator.swift.txt`, and add the version to
   `MigrationGuardrailTests.versions` and `fixtureDates`.

Manifest formats: v0.2 is format 1 (every value a string, arrays joined with "|", nil as "nil").
From v0.3 the manifest is **format 2** — `{"format": 2, "entities": {…}}` with typed JSON values
(UUID string, Date as seconds since the reference date, Decimal as its exact string, bool, int,
null, string arrays), and it is built from a **fresh container reopened on the file**, so it
records what is on disk, not what the writing context held in memory. Use the v0.3 generator as
the template.

| Folder | Written by | Records |
|---|---|---|
| `v0.2/` | commit 12aa17d (v0.2.0 + Mac bring-up fixes) | 282 transactions, 20 categories, 6 accounts, 6 budgets, 3 rules, 1 settings |
| `v0.3/` | commit 1070dcd (0.3: household, twice-a-month, income default, duplicate warning) | 286 transactions, 23 categories, 8 accounts (me/partner/joint), 7 budgets, 13 rules (every frequency, a transfer rule), 1 settings (partner "Zoë", app lock on, EUR) |
| `v0.4/` | commit f00add5 (portfolio P1: investment kinds, recorded values) | 300 transactions, 23 categories, 22 accounts (12 investment: every kind, "futureKind", a pre-P1 "", joint, partner, archived, 2 sample; one changed to checking keeps its values; an `other` one), 46 values (12 sample-flagged; a same-day pair, a past-year value, unknown source "brokerFeedV9", 123456789012.34), 7 budgets, 18 rules (+ semiMonthly (31, 15) / (0, 40), a rule ended in the past), 1 settings Written by f00add5; schema.txt checked against the real columns (73/73). |
| `v0.5/` | commit 704edc1 (portfolio P2a: holdings from positions files, `positionsImportKey`) | Everything of v0.4 (same generator data) plus: 300 transactions, 23 categories, 25 accounts (+ a new account created by a Fidelity import, a mapped partner Roth, a joint Schwab; keys "fidelity:5678", "fidelity:9012", "schwab:4321"), 52 values (12 sample-flagged; 4 imported through `PositionsImportService.apply` on 2 days), 24 holdings (security/cash/pending + unknown kind "futureHoldingKind"; 12-dp shares, a 38-digit cost basis, cost basis present/absent, pending −120.00, VOO twice in one value, 2 on the archived account's value, 1 orphan, 5 sample-flagged), 7 budgets, 18 rules, 1 settings. Written by 704edc1; schema.txt checked against the real columns (87/87). |
