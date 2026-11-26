# Guardrails — data safety gate

Prime directive: **the app never loses or silently overwrites a user's data on their device.**
Code is written by AI agents that can make mistakes or take destructive actions, so data safety is
not left to review: it is enforced by a gate of tests that every change must pass.

## Role: Guardrails PM

An independent agent role (not the feature PM, not the sign-off reviewer). Its only job is data
safety. It does not build features.

Mandate:
1. **Evaluate** the app: every place that deletes, replaces, migrates, imports, restores or
   rewrites user data (SwiftData store, receipt files, UserDefaults, backups, exports).
2. **Find failure cases**: for each place, how it could lose or corrupt data — bad code, a crash
   half-way, a schema change, a wrong default, a destructive agent command, a newer/older app
   version, low disk, a killed process.
3. **Write requirements** (numbered `GR-n`, below), each with the failure it prevents.
4. **Build the tests** that enforce each requirement, and add them to the gate.
5. **Own the gate**: a change that fails it does not ship. The feature PM can't waive a GR
   requirement; only the user can.

The Guardrails PM reviews every change that touches: `App/Sources/Persistence/`, `Services/`
(Backup, CSV import, sample data, receipts, recurring processor), any `@Model` or `Codable` type in
`FinanceCore` that is stored or backed up, `project.yml` data settings, and anything that runs a
delete.

## The gate

`scripts/verify.sh` runs it as its own named step ("Guardrails gate"), before the other app tests.
Every guardrail test must be seen passing by name. It lists every data-safety file changed since
the last Guardrails sign-off (git tag `guardrails-signed-off`, moved only after a sign-off). Both guardrails were proven with negative
controls (a tampered manifest and an added model property each fail it). Target shape:

- **G1 Migration**: the current build opens stores from every released schema (fixtures of real
  stores with data) and keeps every record, field for field.
- **G2 Schema tripwire**: a snapshot of the stored schema; any change fails until a migration test
  for it exists.
- **G3 Destructive paths**: restore, erase-all, clear-sample-data, CSV import, recurring
  auto-create, receipt cleanup — each with tests for "nothing else is touched", "nothing is lost if
  it fails half-way", and "never twice".
- **G4 Backup round-trip**: every field of every record survives export → restore; old backups load;
  newer backups are refused clearly.
- **G5 Agent guard**: static checks for dangerous code patterns in app code (unscoped
  `delete(model:)`, `removeItem` outside the receipt store, store-file deletion, `try?` around
  saves of user data) — each must be allow-listed with a reason.

## Requirements (GR) — initial, to be completed by the Guardrails PM

| ID | Requirement | Status |
|---|---|---|
| GR-1 | A new build opens a store written by every released build, keeps every record field for field, and can READ every record (maps through `toDomain()`, no raw-value fallback, schedules decode as written). The launch path (fixed clock) adds exactly the due recurring items, no duplicates. | **Enforced** — `MigrationGuardrailTests` on `App/MigrationFixtures/v0.2` (real v0.2 store, 282 transactions) and `v0.3` (real 0.3 store: owners, partner name, app lock, every frequency, transfer rule, archived categories, non-ASCII, long decimals; typed manifest from a reopened store; `testHouseholdDataReadsAsWritten`). v0.1 never ran on a device (it was never compiled on a Mac), so v0.2 is the oldest real store. |
| GR-2 | A change to any stored model fails the gate until reviewed and migration-tested. | **Enforced** — `SchemaTripwireTests` vs `App/MigrationFixtures/schema.txt`; released properties can't be removed/retyped (vs every fixture's `schema.txt`, so 0.3's `ownerRaw`/`partnerName` are protected too); every fixture folder is tested |
| GR-3 | Restore never deletes anything before the new data is fully read and staged. | Exists (BackupService staged restore + tests) — to be audited |
| GR-4 | "Clear sample data" never removes a user record. | Exists (SampleDataService tests) — to be audited |
| GR-5 | Recurring auto-create never creates a duplicate. | Exists (engine idempotence tests) — to be audited |
| GR-6 | Backups carry every stored field; old backups load; newer ones are refused clearly. | Partly (codec + service tests); since P1: golden v1/v2/v3 backup files (`BackupGoldenTests`: v3 `valuations` with every field, `investmentKind` incl. an unknown one; a v3 file without `valuations` is refused; v4 refused) |
| GR-7 | Receipt image files are deleted only when no saved record references them. | **Enforced** — every app delete goes through `ReceiptStore.deleteUnreferenced` (raw `delete` is private; nothing is deleted if the store can't be read); entry-form bookkeeping is `FinanceCore.ReceiptFileOwnership` (tests); `ReceiptFilesGuardrailTests` with real files (shared image kept, form flows leave exactly the saved images, `../` names, clear sample data, delete-before-save / unsaved edit + rollback / pending insert). "Referenced" = the context's view ∪ the saved store's (a fresh context), so a too-early call or a rolled-back change can't lose an image. G5 static check: file deletion, trashing, replacing or overwriting (`removeItem`, `trashItem`, `replaceItem`, `unlink`, `remove(path)`, `.write(to:`) only in `ReceiptStore`/`BackupService`. The entry form's wiring is protected by the helper, not by a test that drives the view. Restore's folder swap and erase-all empty the folder as a whole after the records are saved (GR-3); an unsaved capture in an open form is lost then (never saved). |
| GR-8 | Stored and backed-up wire formats never change shape (`Frequency` JSON, raw values). | **Enforced** — `WireFormatGoldenTests` (FinanceCore) |
| GR-9 | Where data lives never moves: store name/URL, receipts folder, UserDefaults and backup settings keys. | **Enforced** — `PinnedLocationsTests` (incl. `appearance` / `accentColor` and their stored values, 2026-10-12; `dashboardLayout` and the card ids `review`, `scanReceipt`, `month`, `comparison`, `upcoming`, `topCategories`, `accounts`, `investments`, 2026-10-16); one configuration builder for app and tests. A stored preference this build can't read is never rewritten on read: `PreferencesNotRewrittenTests` (accent `"orange"`, appearance `"sepia"`, an undecodable and a newer-build `dashboardLayout`, by name in verify.sh) and FinanceCore `DashboardLayoutTests` (DASH-11 rules, by name) |
| GR-10 | The gate can't silently shrink: every guardrail test must be seen passing; every fixture folder is tested; manifests cover every stored field. | **Enforced** — `verify.sh` required-test list, `SchemaTripwireTests`, `testManifestCoversEveryStoredField` |
| GR-11 | Recorded account values (portfolio P1) are never lost or silently changed: one per account per day (update in place; a user write on a sample value's day makes it the user's), deleted only by the user (by id), restore/erase and Clear sample data (flagged only); account edits keep kinds and values; an upgrade changes no balance; the launch path never touches values; backup v3 carries every field and a v3 file without `valuations` is refused; older backups load with none. | **Enforced** (after the 2026-10-12 Guardrails review) — `PortfolioServiceTests` (11, by name: upsert/dedupe, refuse invalid, delete exactly one, edit, real editor path `AccountEditing`, create atomically, backup vs literals, failed restore keeps values, sample scope, user value on a sample day, raw on-disk precision), `MigrationGuardrailTests.testBalancesUnchangedAfterUpgrade` + launch-path values/kinds check + no-fallback kinds, `CSVImportCommitTests.testImportLeavesExistingAccountsAndValuesAlone`; FinanceCore `BackupGoldenTests` (v1/v2/v3 golden files, renamed keys refused), `BackupCodecTests` v3/v2, `PortfolioBalancesTests`, `ValueHistoryTests` — required by name; `WireFormatGoldenTests` pins `InvestmentKind`; G5: files naming `ValuationRecord` may not use the word `delete` outside ValuationService/BackupService/SampleDataService. Downgrade: candidate 8. v0.4 fixture written from f00add5 (PORT-GR-4: every kind, unknown kind/source, same-day pair, sample flags, 12-digit value; schema.txt checked against the real columns, 73/73; `testPortfolioDataReadsAsWritten`). |
| GR-12 | Holdings (portfolio P2a) are never lost, duplicated or silently changed: a positions import previews without writing, changes exactly its plan's records in ONE save (rollback on failure), replaces only that day's holdings (same value id), keeps quantity/price/cost basis text byte for byte, Σ holdings = the imported value; holdings are deleted only with their value, by a re-import of that day, by restore/erase and by Clear sample data (flagged only); orphans are kept and backed up; backup v4 carries every field, v1–v3 load with none, a v4 file without `holdings` is refused; only the last 4 characters of an account number are stored; unknown `kindRaw` kept. | **Enforced** (P2a, awaiting Guardrails review) — `PositionsImportServiceTests` (13, by name: preview writes nothing P2-GR-4; import scope on a store with every record type incl. a tampered-plan negative control P2-GR-5; failed save P2-GR-6; same-day re-import P2-GR-7; exact text through an on-disk store + backup JSON P2-GR-8; Σ = value P2-GR-9; backup v4 round-trip vs literals, restore replaces, counts, erase P2-GR-10/11; failed restore keeps holdings; delete cascade + orphans kept P2-GR-12; sample scope incl. a user import on a sample account and on a sample value's day P2-GR-13; stored key + no copy of the file P2-GR-16; unknown kind through another day's import P2-GR-17; >5 MB refused by size P2-GR-15), `MigrationGuardrailTests` (v0.2–v0.4: zero holdings, every `positionsImportKey` "", P2-GR-2), `SchemaTripwireTests` (HoldingRecord + positionsImportKey in schema.txt, P2-GR-1); FinanceCore by name: `BackupGoldenTests` v3-without-holdings / v4 every field / v4 without holdings refused, `BackupCodecTests.testV4HoldingsRoundTrip`, `PositionsImportPlanTests` scope + same-day, `DecimalTextTests`, `PositionsCSVTests` size limits + fuzz, `WireFormatGoldenTests.testPortfolioP2RawValuesAreStable`; G5: files naming `HoldingRecord` may not use the word `delete` outside ValuationService/PositionsImportService/BackupService/SampleDataService. Fixture v0.5 (P2-GR-3) and downgrade measurement (P2-GR-19) v0.5 fixture after the P2a commit; downgrade measured (candidate 8). |
| GR-13 | An older build never opens a newer store. SwiftData opens a store written by a newer schema WITHOUT an error and permanently drops the tables/columns it doesn't know (candidate 8: 0.3 over 0.4, P1 over P2a). Every build has a store generation (`PersistenceController.storeGeneration`: 0.2 = 2, 0.3 = 3, P1 = 4, P2a = 5; builds before 5 wrote no marker); the highest one that opened the store is kept in UserDefaults under the pinned key `storeGeneration`. Before SwiftData opens the ON-DISK store (`openOnDiskStore`, the only on-disk path of `PersistenceController.shared`, so the app scene AND the Log Expense intent are covered), a recorded generation above this build's is refused with `StoreOpenError.writtenByNewerVersion(found:supported:)` — the file is not opened, not migrated. After a successful open the marker is raised to max(recorded, current), never lowered. The app shows only a calm full-screen message ("Nothing has been changed. Your data was saved by a newer version of My Private Tally. Install that version to open it.") with no action at all; the intent returns a clear message and writes nothing. Every other open error stays `fatalError` (candidate 7: never delete/replace a store that fails to open). In-memory/test stores skip the check. The generation is tied to the schema: `schema.txt`'s header `# storeGeneration: n` must equal the constant, and the tripwire's "STORED SCHEMA CHANGED" message says to bump both. | **Enforced** (2026-10-15, Guardrails review approved) — `StoreGenerationTests` (by name: on-disk temp store with generation 6 refused + every file byte-identical + marker stays 6; missing / 5 open and record 5 (also a fresh install); 4 opens and is raised to 5; the intent's path (`QuickExpenseLogger.log(…opening:)`) refuses with the message, store byte-identical, plus a control that logs on 5; in-memory skips the check and never writes the marker; constant = 5), `SchemaTripwireTests.testStoreGenerationMatchesTheApprovedSchema` (negative controls on a temp copy, 2026-10-15: header 6 → fails; constant 6 → fails; the check disabled → the refusal and intent tests fail, incl. the byte-identical comparison: SwiftData rewrote the -wal/-shm files), `PinnedLocationsTests` (key `storeGeneration`, GR-9); verify.sh static check: the key appears only in `PersistenceController` (plus the DEBUG hook's own suite); UI `NewerStoreTests` (`-UITestNewerStore`: the real check on a throwaway "generation 99" suite and a temp store path — never the real marker or store). Protects only from this build on: 0.3 / 0.4 (P1) / P2a builds have no check and still drop newer data (`HANDOFF.md`: back up first). Since the 2026-10-15 Guardrails review: only `PersistenceController` may open a store (`ModelContainer(` / `openUncheckedForTests(` anywhere else in `App/Sources` fails verify.sh; `makeInMemoryContainer()` is in-memory only), nothing may remove the app's defaults domain, the DEBUG hook may use only its own suite, and a marker that is not a whole number refuses (never overwritten, `testUnreadableMarkerIsRefusedAndKept`). Known limit: before the first unlock after a reboot UserDefaults may read as empty (the check passes), but the store file is data-protected then and fails to open anyway. |
| GR-14 | Values CSV import (portfolio P2b) never overwrites silently: a differing value of yours changes only with your per-row or bulk choice (the preview starts with Keep yours); equal values are untouched (no `updatedAt` change); a value with holdings is never replaced; a non-empty note of yours is never changed (the file's note fills only an empty one); a name shared by more than one investment account (archived or not) is skipped; one save, all or nothing; nothing else changes. Values / holdings CSV exports leave sample records out and keep holdings text byte for byte. | **Enforced** (P2b, Guardrails re-review approved 2026-10-16) — `ValuesImportServiceTests` (12, by name: your note never changed `testValuesImportNeverChangesYourNote`; a skipped new account writes nothing of it `testSkippedNewAccountWritesNothingOfIt`; an account created with a new account's name since the preview refuses the import and writes nothing `testNewAccountCreatedSinceThePreviewRefuses`; preview writes nothing via `ValuesImportFlow.prepare`; default Keep yours field for field + equal untouched, then the chosen row replaced in place; a forged update of a value with holdings refused; exactly one save; failed save writes nothing; only the plan's records change (every record of every type compared); export → import round trip through the store; both exports exclude sample records; holdings CSV exact text from an on-disk store); FinanceCore `ValuesCSVTests` by name (`testUserNotesAreNeverChanged`, `testAmbiguousAndArchivedNames`, plan statuses + `changes` default none; round trip; holdings export exact; parse validation); `WireFormatGoldenTests` pins `ValuesPreset` raw values and both CSV headers. Negative control (2026-10-15, temp edit): `changes` using every difference regardless of the choice fails `ValuesCSVTests.testPlanAddSameDifferProtectedSkipAndDuplicates`. Re-review negative controls (2026-10-16, temp copy, `ValuesCSVTests`): the file's note always / a non-empty file note replacing yours → `testUserNotesAreNeverChanged` fails; the active account winning over an archived twin, or the first of several picked → `testAmbiguousAndArchivedNames` fails; an archived-only match refused → that test and `testExportImportRoundTrip` fail; the holdings guard removed, equal values treated as differing, the earlier duplicate winning, every difference used, a non-investment target allowed → `testPlanAddSameDifferProtectedSkipAndDuplicates` fails. Follow-up negative controls (2026-10-16/18, temp copies): notes trimmed again → `testExportImportRoundTrip` fails; a whitespace-only note kept → `testBlankNoteIsNoNote` fails; the day's first value instead of its winner → `testPlanWithManyValuesMatchesThePerRowLookup` fails; the day key without `startOfDay` → `testPlanAddSameDifferProtectedSkipAndDuplicates` and `testNothingToChangeHintByCause` fail; switched-off new accounts counted → `testAdditionGroupsAndSwitchedOffNewAccounts` fails; the apply-time name check reverted to id only → `testNewAccountCreatedSinceThePreviewRefuses` fails (reasoned). Looking up all of an account's values regardless of day changes only speed (no test can catch it). No stored-schema change. |
| GR-15 | Imports (IMP I1a, docs/requirements/IMPORT.md §8) never lose, double or silently change data: the preview writes nothing (records and UserDefaults); applying a plan inserts exactly its accounts, categories and transactions and changes nothing else except the opening balances the user kept on ("Keep today's balance", never for investment or created accounts; off = byte-identical); one save, all or nothing (a failed save also leaves the previous undo record as it was); the same / an overlapping file adds nothing twice (multiset duplicates; look-alikes of saved rows not added by default and never touched); sample rows are never matched and Clear sample data keeps imported rows; amounts are exact `Decimal`; a store changed since the preview refuses (stale); every transaction write goes through ONE function that moves `updatedAt` (IMP-GR-15); undo removes only the import's unchanged rows (unique `createdAt`, recorded account set, field check, refuses when it can't tell) and created accounts/categories that are as written and unused, restores an opening balance only if still the set value, in one save; `importUndo` is cleared before the import's save, written after it, and cleared by restore / erase / Clear sample data before they change anything; pinned ids and keys; parsers survive fuzzing; no stored-schema change. | **Enforced** (I1a, sign-off and Guardrails reviews approved 2026-10-19 after three rounds; reviewer controls D1–D8 (static-check dodges), B2b, OI1–OI4, ML1–ML3 and U1–U11 / P1–P8 each fail a test or the check; known limit: a deliberate edit of `TransactionRecord.swift` (an `init` that writes another record) passes the static check — a seatbelt, not proof; negative controls below) — app `ImportServiceTests` (18 incl. the 50,000-row timing; 17 required, by name: preview writes nothing IMP-GR-1; only the plan's records IMP-GR-2; failed save + exactly one save IMP-GR-3; same file twice / overlap IMP-GR-4; undo removes exactly the import, keeps a renamed account and a changed balance, refuses when rows can't be told apart, failed undo save IMP-GR-5; Keep today's balance off byte-identical / on = the set value IMP-GR-6; sample scope IMP-GR-10; exact amounts through an on-disk store IMP-GR-11; stale preview IMP-GR-12; undo record lifecycle (write failure, kill after save, restore of a later backup, erase) IMP-GR-16; look-alikes never touch saved rows + Add anyway adds exactly one IMP-GR-17; the undo record holds no file rows IMP-42; unreadable record ignored IMP-GR-7), `TransactionEditingTests` (6, one per write path IMP-GR-15), `CSVImportCommitTests` (the GR-11 test and same-file-twice), `PinnedLocationsTests` (`importUndo`, `importAccountMap`, `importLayouts`); FinanceCore by name: `ImportReaderTests` (limits before parsing, encodings, refusals), `ImportDetectorTests`, `ImportParserTests` (signs, dates, exact amounts), `TransferMatcherTests`, `ImportPlanTests` (multisets, overlap, sample, look-alikes, unique names, opening-balance and Keep-today's-balance arithmetic, review flags), `ImportUndoPlanTests`, `ImportFuzzAndPerformanceTests` (1,000 seeded inputs IMP-GR-9; 50,000 rows), `WireFormatGoldenTests` (format ids, `importUndo` JSON). Static (verify.sh): `TransactionRecord` alone in `Persistence/TransactionRecord.swift`, every stored property in the whole class body `private(set)`, no assignment to one outside `init` / `apply(now:_:)`, `apply` the only function there and the only writer anywhere, no `setValue(forKey:` in App/Sources (a direct `record.x =` elsewhere fails the build); in import code only `ImportService.undo` deletes (G5). `SchemaTripwireTests` unchanged (IMP-GR-13); GR-11/12/14 tests unchanged (IMP-GR-14). **I1b "Make it easy" (2026-10-20, sign-off and Guardrails reviews approved after one fix round):** IMP-GR-8 — files are deleted only by `ImportInbox` (G5 allow-list: ONE `removeItem`, in `deleteCopy`, behind `isCopy` = a regular file (`attributesOfItem`, no link followed) that is a direct child of the standardised `Documents/Inbox`, itself a real folder; verify.sh also bans `resolvingSymlinks`/`realpath`/enumerators there): after every read (also refused / failed) and the launch cleanup, which runs before any import flow and keeps every file handed over in this run and copies younger than 2 minutes — app `ImportInboxTests` (4, by name: read → gone, refused and failed → gone, an in-place file untouched; a receipt file, a `Documents/` file, an Inbox subfolder and its file, a symlink and its target, a `..` path all byte-identical; an Inbox that is a link never emptied; the waiting file survives the launch cleanup, a leftover goes). IMP-45 / IMP-GR-4 across files — several files = one plan, one save, one `createdAt`, one undo; per duplicate key the largest count in any one file − the app's (`ImportServiceTests.testSeveralFilesAreOneImportOneSaveOneUndo`, `testSeveralFilesRefuseWhatCantBeOneImport`; core `ImportSeveralFilesTests`, 4). IMP-38 — a balances file sets only the starting balance of non-investment accounts the import creates; never an existing account, never a value (`testBalancesFileSetsStartingBalancesOfCreatedAccounts`; core `ImportBalancesTests`, 3). IMP-18 — a category is matched only by a unique folded name, bank categories are never created, a chosen mapping moves exactly its rows, suggestions are flagged (`testCategoryMappingThroughTheService`; core `CategoryMapperTests`, 5 by name). IMP-GR-1 now also covers every category choice and a several-files + balances session. Review fixes: a plan applies only to its own session (`PlannedImport.sessionId`, else stale — `testPlanOfAnotherSessionIsRefused`); the launch cleanup keeps a copy created OR modified within 2 minutes (`testLaunchCleanupKeepsCopiesCreatedOrModifiedRecently`); across files the duplicate key includes the file account (`testSamePurchaseOnTwoFileAccountsIntoOneAccountIsAddedTwice`); a name or parent name shared by more than one category is left uncategorised, never created again (`testAmbiguousParentAddsNoNewParentOnReimport`, `testAmbiguousParentsAndChildrenAreNeverMatched`); notes are kept exactly (`ImportNotesTests.testNotesRoundTripExactly`). No stored-schema change. |

## Proven negative controls

Each guardrail was shown to fail on a deliberate break (on a temp copy, never the repo):
tampered manifest (GR-1), added model property (GR-2), `Frequency` case key renamed (GR-1, GR-8),
store renamed (GR-9), guardrail test renamed so the filter ran 0 tests (GR-10); v0.3: an owner and a
tag array (`"a|b"` split in two — format 1 could not tell) tampered in the manifest (GR-1); a field
dropped from a manifest record other than the first, in v0.2 and v0.3 (a hole the Guardrails review
found: such a field was never compared — now every record's field set must match the schema);
NFC vs NFD text (values compare byte for byte). The Guardrails review's adversarial table (26
controls: null vs "nil", number vs string, bool vs int, date ±1 ms, Decimal spelling, format
missing/3/"2", entity renamed, `toDomain` partner → me, semiMonthly mis-mapped, `ownerRaw` made
computed, Decimal stored as Double, …) all fail the gate. GR-7: references ignored (4 tests fail),
`safeName` dropped, raw delete in clear-sample-data, reference set from the context only (the
delete-before-save and rollback tests fail), a raw `removeItem` in a view (G5 fails).

Import I1a (2026-10-18, temp copy `/tmp/ft-imp1a-neg`, one break per run; app classes ImportServiceTests,
TransactionEditingTests, CSVImportCommitTests): the preview writes a UserDefaults key → `testImportPreviewWritesNothing`
fails (IMP-GR-1); apply also changes another account's opening balance → `testImportChangesOnlyThePlansRecords` and
`testImportLeavesExistingAccountsAndValuesAlone` fail (IMP-GR-2); no rollback on a failed save →
`testImportFailedSaveWritesNothing` (IMP-GR-3); duplicate matching off → `testSameFileTwiceAddsNothing` (IMP-GR-4);
undo deletes every row of the import's accounts → `testUndoRemovesExactlyTheImport`, undo's field check skipped →
`testUndoRefusesWhenRowsCantBeToldApart` and 3 `ImportUndoPlanTests` (IMP-GR-5); Keep today's balance always on →
`testKeepTodaysBalanceOffIsByteIdentical` (IMP-GR-6); sample rows matched → `testSampleRowsAreNeverMatchedAndClearKeepsImports`
(IMP-GR-10); no stale check → `testStalePreviewIsRefused` (IMP-GR-12); `apply` not setting `updatedAt` → all 5 editing-path
tests + `testUndoRemovesExactlyTheImport` (IMP-GR-15); `importUndo` not cleared before the save → `testUndoRecordLifecycle`
(IMP-GR-16); the import flags a look-alike's saved row → `testLookAlikesNeverTouchSavedRows` (IMP-GR-17). Static: a
stored property without `private(set)`, a second `apply`, a `delete(` in the preview or in `apply` → verify.sh G5 fails; a
direct `record.categoryId = nil` in `TransactionListView` → the build fails.
Review fixes (2026-10-18, same copy): legacy expense/income transfer rows not matched → `testLegacyTransferRowsAreNotAddedAgain`
and core `testLegacyImportedTransferRowsAreAlreadyThere` fail; undo restoring the previous opening balance while keeping
earlier rows → `testPartialUndoKeepsTodaysBalance` (app and core) fail; static (verify.sh G5): `r.setValue(forKey:
\TransactionRecord.notes, to:)` in a view (SwiftData's KVC writer, which bypasses `private(set)` — found by the Guardrails
review) → fails; a `func touch() { updatedAt = Date() }`, a computed setter `set { notes = "" }` in TransactionRecord.swift,
and a stored `var` after `init` → each fails.
Round 3 (2026-10-18, Guardrails review's dodges, each compiles and writes without `updatedAt`; each now fails verify.sh
G5): D1 `` r.`setValue`(forKey:…) ``, D2 `setValue(` with `forKey:` on the next line, D7 `setValue (forKey:`, D5
`r.persistentBackingData = o.persistentBackingData` (bare words `setValue` / `persistentBackingData` / `_$backingData`
banned in App/Sources); in TransactionRecord.swift D3 a `static let …: ReferenceWritableKeyPath<TransactionRecord, Decimal> = \.amount`,
D4 `static let set: (TransactionRecord, Decimal) -> Void = { $0.amount = $1 }`, D6 a `subscript` setter writing
`self[keyPath: \.amount]` (key paths, `keyPath:`, `subscript`, `WritableKeyPath`, `static let/var`, closure literals and
any-receiver assignments are banned there outside `init`/`apply`). A transfer the old importer saved under other text
not matched as a look-alike → `testLegacyTransferWithOtherTextIsNotAddedAgain` (app) and core
`testLegacyTransferWithOtherTextIsALookAlike` / `testOtherTextIsNotAlreadyThereButALookAlike` fail.
Import I1b (2026-10-19, temp edits in `/tmp/ft-imp1b`, each restored and `cmp`-checked; one break per run): `isCopy` without the
parent-folder check → `testInboxCopyIsDeletedAfterReadingAndInPlaceFileIsNeverDeleted` and `testOnlyRegularDirectChildrenOfTheInboxAreEverDeleted`
fail (an in-place file / a `Documents/` file deleted); the type read through `resolvingSymlinksInPath` → `testOnlyRegularDirectChildrenOfTheInboxAreEverDeleted`
fails (a symlink deleted); the launch cleanup ignoring the waiting files → `testLaunchCleanupKeepsTheWaitingFileAndRemovesLeftovers` fails; static (verify.sh
G5): a `removeItem` in `IncomingImport.swift`, a second (`trashItem`) delete in `ImportInbox.swift`, `deleteCopy` without its `isCopy` guard, and
`resolvingSymlinksInPath()` in `isCopy` → each fails. Core: the cross-file duplicate rule off → `ImportSeveralFilesTests.testOverlappingFilesAddNoDoubles`
fails; bank sources creating categories → `CategoryMapperTests.testBankSourcesNeverCreateCategories`; an ambiguous name picking the first match →
`testOnlyAUniqueCategoryNameMatches`; balances applied to an existing account's opening balance → `ImportBalancesTests.testBalancesOfOtherAccountsChangeNothing`.
I1b review fixes (2026-10-19, same method): the launch cleanup looking at the modification date only →
`ImportInboxTests.testLaunchCleanupKeepsCopiesCreatedOrModifiedRecently` fails; `apply` without the `PlannedImport.sessionId` check →
`ImportServiceTests.testPlanOfAnotherSessionIsRefused` fails (a plan of another session of the same file was written); the cross-file duplicate key
without the file account → `ImportSeveralFilesTests.testSamePurchaseOnTwoFileAccountsIntoOneAccountIsAddedTwice` fails; the first of two parents
folding alike picked (C3) → `CategoryMapperTests.testAmbiguousParentsAndChildrenAreNeverMatched` and `testAmbiguousParentAddsNoNewParentOnReimport`
fail; the first of two children folding alike picked (C4) → `testAmbiguousParentsAndChildrenAreNeverMatched` fails.
**The IMP-GR-15 static checks are a seatbelt against accidents, not a proof:** Swift has more ways to reach a setter than a
grep can list. The proof is the per-path tests (`TransactionEditingTests`, one per write path, and the undo tests that keep
every row whose `updatedAt` moved).

Notes for readers: the launch-path test takes its expected additions from the same
`RecurrenceEngine` the app uses — it proves the processor writes exactly that and nothing else; the
engine's own correctness is covered by the engine/processor tests. A gate run where the test runner
crashes before any test runs fails the gate (all required tests "NOT PASSED") — rerun it; never
retry a run where a test actually failed.

Signed off: 2026-10-09 (GR-1/GR-2), again 2026-10-09 (v0.3 fixture, every-record manifest check, byte-exact values); tag `guardrails-signed-off` (move it only after a Guardrails sign-off).

Portfolio P1 (2026-10-12, Guardrails review, temp copies): caught — schemaVersion left at 2,
unknown kind → other, codec drops valuations / source, checking accounts using values, same-day tie
ignored, upsert without rounding / always inserting, `retirement401k` renamed, mapping drops the kind,
editor deletes values (`context.delete`, `delete(model:)`), Clear deletes every value, sample values on
the user's account, backup/restore omit values, `deleteAllRecords` skips values, `investmentKindRaw`
without a default (proves the real v0.2/v0.3 migration runs), a required test renamed. Not caught
then, covered since: backup keys renamed (golden v3, refused), record init without rounding, delete
bypasses (`ctx.delete`, `forEach`, bare `delete(`), restore deleting before staging, `toDomain` dropping
`note`, editor rewriting an unknown kind, delete removing a whole account's values, launch path
inserting a value, a user value merged into a sample one. Known limit (static check): a generic delete
helper in a file that does not name `ValuationRecord`, called with values, passes G5 — the tests
(values kept on account edits, delete exactly one) are the backstop.

## GR candidates (Guardrails PM backlog, from the 2026-10-09 review)

1. Golden `backup.json` v1/v2 fixtures with non-empty rules, owners, partnerName; old ones load (GR-6).
2. Durability: open → migrate → save → close → reopen keeps everything; reopening a migrated store changes nothing.
3. "Clear sample data" on a migrated store removes only `isSample` records.
4. Schema snapshot also captures the inner shape of composite Codable attributes.
5. ~~A v0.3 fixture before 0.3 ships~~ — done 2026-10-09 (`v0.3/`, manifest format 2). For the
   NEXT fixture's generator (never regenerate v0.3): a rule whose `endDate` is in the past,
   `semiMonthly` with reversed/out-of-range days (31, 15) / (0, 40), `investment` and `other`
   account types, a Decimal with 16+ significant digits (candidate 6), a budget read via `toDomain()`.
12. Orphan sweeper (a crash between save and delete, a capture finishing after the form closed, a
    failed save then Cancel leave orphan images — safe, but space). Must use the same union
    reference set as `ReceiptStore.referencedFileNames`.
13. Cancel after a failed save leaves the form's changes pending in the shared main context;
    autosave could later save an edit the user cancelled (pre-existing; images stay referenced).
    Note for tests: SwiftData `rollback()` did not restore an in-memory model value in a probe;
    don't use it to model "the record is back in memory".
11. Check each fixture's `schema.txt` against the real columns of its store (today it is trusted;
    v0.3 was checked by hand: all 63 columns; v0.4: 73/73).
6. Decimal precision: SQLite stores `Decimal` as REAL — round-trip at currency precision, cap input digits.
7. G5 static check: no code path deletes/replaces/resets the store when it fails to open (today `fatalError`, safe — keep it). Since GR-13 the one non-fatal case (a newer store) opens nothing and offers no action.
8. Downgrade — **measured 2026-10-12** (Guardrails review of portfolio P1): a 0.3 build opens a 0.4
   store without error and drops `ValuationRecord` and `AccountRecord.investmentKindRaw` from the
   file ("Persistent History has to be truncated … entities being removed"); the loss is permanent.
   Documented as a pre-downgrade step in `HANDOFF.md` (back up first; restore with 0.4+).
   **Measured again 2026-10-13** (P2a review): a P1 build (94dc739) opens a P2a store without error
   and drops `HoldingRecord` and `AccountRecord.positionsImportKey` from the file; reopened by P2a,
   holdings = 0 — permanent and silent (the imported value stays, without its parts). A P1 app
   refuses the v4 backup clearly. ~~**Next guardrail:** a store version marker checked before
   SwiftData opens the store~~ — **done 2026-10-15 as GR-13** (store generation 5). It protects
   from THIS build on only: a future build with generation 6+ will be refused by this build and every
   later one, but 0.3, 0.4 (P1) and P2a builds already shipped without the check and can't be
   protected retroactively — they still open a newer store and drop its new data (back up first,
   `HANDOFF.md`). Known limits: the marker lives in UserDefaults, not in the store file (an iCloud/
   device restore restores both together; a store file copied alone onto another install carries no
   marker and opens as "older"); the check trusts the schema author to bump the generation (the
   tripwire forces the decision, it can't judge it).
9. Restore / erase / CSV import: "nothing else touched", "nothing lost if it fails half-way" (GR-3).
10. ~~Receipt-file ownership extracted and file-count tested (GR-7)~~ — done 2026-10-09.

## Release checklist (data safety)

- Before shipping a version whose stored schema changed: write its store fixture with that
  version's code (`App/MigrationFixtures/README.md`), add it to `MigrationGuardrailTests.versions`.
- Never edit or regenerate an existing fixture from new code.

## Priority

The full Guardrails program is the **last** item on the product backlog (user decision,
2026-10-09: features first while the app is young). Exception, PM decision: GR-1 and GR-2 are
done **next**, before the user puts real data on their phone, because the first upgrade over real
data is the highest-risk moment and agents edit models often.
