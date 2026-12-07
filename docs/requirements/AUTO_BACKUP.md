# Requirements — Automatic backup (a verified copy every day, in a folder the user picked)

Status: **approved by lead PM 2026-11-03 (after one revision)** · Author: feature PM (requirements
only, no code) · Lead PM decisions and the Guardrails pre-build findings B1–B12, N1–N11 are in §15.
Builds on: `GUARDRAILS.md` (prime directive, G3, G4/GR-6, G5, GR-3, GR-7, GR-9, GR-10, GR-13),
`DATA_FORMAT.md` (backup folder, `backup.json`, CSV exports), `PRIVACY.md`, `PRODUCT.md` (tenets,
principles), `SESSION_HANDOFF.md` §5 (learnings). Code read at `main` = 131880d (backup
`schemaVersion` 4); A3 (backup v5, store generation 7) is in flight on `wip/a3` — this feature
changes neither number and works with whichever `BackupCodec.currentSchemaVersion` is current.

User request (verbatim, 2026-11-03):

> "the data is local and I don't want us to lose it under any circumstance. Think about a periodic
> save to Excel or something. Figure out the best way and implement it."

User decision, same day: **skip iCloud sync for now** (no CloudKit, no sync).

Reading of the request (feature PM). The user has real data on one iPhone and one copy of it. Today
a copy exists only when they remember to tap "Back up everything…" and choose a place. The job is
**"if my phone, the app or an update fails, I lose at most a day — and I don't have to think about
it."** "Excel" is the user's word for "a file I can open without this app"; it is a second need
(readability), not the safety net. The safety net is the full restorable backup; the spreadsheets
ride along in the same folder.

**Delivery (§6):** AB1 "A verified backup every day" (write + verify + upload status + lineage +
cleanup of its own unfinished temp folders only; Restore made streaming and refusing incomplete
folders) → AB2 "Keep it tidy, safely" (retention, pins, before-restore/erase backups, list of backups)
→ AB3 "Accounts sheet and size". Later / maybe: background tasks, smaller backups.

Contents: §1 problem · §2 today's facts · §3 research · §4 decisions · §5 design · §6 scope and
iteration plan · §7 requirements AB-n · §8 data safety AB-GR-n · §9 storage impact · §10 test plan ·
§11 edge cases · §12 open questions · §13 sources · §14 decisions summary · §15 lead PM review.

---

## 1. Problem and customer job

| Situation | What happens today | What the user needs |
|---|---|---|
| Phone lost, broken, stolen | Data is gone unless the user made a manual backup recently, or has iCloud device backup on (Apple's, all-or-nothing, restore only onto a whole phone) | A recent copy off the phone, restorable into the app |
| A bad build / an agent mistake / a migration bug | GR-1/GR-13 protect against most; a backup is the last line | Yesterday's state, restorable in one flow |
| "Erase all data" or a wrong Restore by mistake | Replaced data is gone (restore and erase have no undo) | A copy of the state just before |
| Wants to look at the numbers in Excel / Numbers | Three separate CSV exports, each through the save sheet | The spreadsheets next to every backup |
| Never remembers to back up | No reminder, no "last backup" date anywhere | It happens by itself, and the app says when it last worked — or calmly says when it didn't |

## 2. Today's facts (code at `main` 131880d)

### 2.1 Manual backup — exactly what it does

- **Where:** More → Import / Export → section "Backup": **Back up everything…** and **Restore from
  backup…** (`ImportExportView.swift` ~L141–158). Footer: "A backup is a folder with all your data and
  receipt photos. Save it to Files or iCloud Drive. Restoring replaces everything currently in the
  app." Settings has a link "Import / Export / Backup" and the Erase footer says "Make a backup first
  if you might want it back." `HANDOFF.md` asks for a backup before every new build.
- **Build** (`exportBackup()` → `BackupService.makeBackupContents(context:)`): synchronous **on the main
  thread** with the main context: fetches every record type, applies the sample scope (`makeDocument`:
  `isSample` records and transactions of sample rules left out; a sample account kept if a user record
  uses it), encodes `backup.json` with `BackupCodec` (sorted keys, pretty-printed), then **reads every
  referenced receipt into memory** (`[String: Data]`). A receipt that is missing **or unreadable** is
  skipped silently (`if let data = try? Data(contentsOf:)`) — no message, no count. `makeDocument`
  calls `AppSettingsRecord.fetchOrCreate(in:)`, which **inserts** a settings row when there is none.
- **Write:** `fileExporter` with `BackupFolderDocument` (a directory `FileWrapper`: `backup.json` +
  `receipts/<name>`), default name `FinanceTrackerBackup-yyyy-MM-dd` (local day). iOS's save sheet
  writes it wherever the user chooses. **Nothing is verified**, nothing is recorded (no "last backup"
  date anywhere), and on success **nothing is shown** (the completion handler only reports failures).
- **Restore** (`prepareRestore` → `BackupService.readBackup(at:)`): the user picks the **folder**; the
  read is security-scoped and coordinated (`NSFileCoordinator`, so an iCloud Drive placeholder is
  downloaded first); the whole folder is decoded and validated before anything changes —
  **including every receipt read into memory** (`BackupPackage.receipts: [String: Data]`), then
  written into the staging folder (`ReceiptFileOperations.write`); preview with counts and missing
  receipts; confirm "Replace all data"; staged restore (GR-3, `DATA_FORMAT.md` "Restore"). Restore
  reads only `backup.json` and the referenced files in `receipts/`; **other files in the folder are
  ignored**, and **nothing checks that the folder is complete** (a half-uploaded folder restores
  with "missing receipts"). It clears `importUndo` first (IMP-GR-16). There is **no backup of the
  current data before a restore or an erase.**
- `ReceiptStore` header comment: "Backups are manual (export), so the directory is NOT excluded from
  anything." Receipts: JPEG q0.8, ≤ 2000 px, `NSFileProtectionComplete` (unreadable while the device is
  locked, from ~10 s after lock).

### 2.2 CSV exports today

| Export | Code | File name | Sample rows |
|---|---|---|---|
| Transactions | `ImportExportView.exportCSV()` → `TransactionCSV.export` | `finance-transactions-yyyy-MM-dd.csv` | **Included** (fetches every `TransactionRecord`; the domain `Transaction` has no sample flag). `PRIVACY.md` says "Like every export they … leave sample data out" — true for values/holdings, **not** for transactions. |
| Values | `ValuesImportService.valuesExport` | `finance-values-yyyy-MM-dd.csv` | Left out; balance updates left out (ACC-18) |
| Holdings | `ValuesImportService.holdingsCSV` | `finance-holdings-yyyy-MM-dd.csv` | Left out |
| Accounts | — none — | — | — |

All are RFC 4180 UTF-8, plain numbers (no `$`, no grouping — F1 decision: spreadsheets read them as
numbers). Numbers and Excel open them directly.

### 2.3 App lifecycle today (`FinanceTrackerApp.swift`)

One Scene-level `onChange(of: scenePhase, initial: true)`: on `.active` it runs
`RecurringProcessor.run(context: container.mainContext)`; then `handleAppLock` (`.background` → lock if
App Lock is on; `.inactive` → privacy cover). **Nothing runs without an opened store** (`container ==
nil` after the GR-13 refusal). No `UIApplicationDelegate`, no `beginBackgroundTask`, no
`BGTaskScheduler`, no `UIBackgroundModes` in `project.yml`. Learning (§5): side effects of scene-phase
changes are called directly from the Scene modifier, not via view `onChange`.

### 2.4 Constraints that shape the design

- **G5 static check (verify.sh):** `removeItem`, `trashItem`, `replaceItem`, `unlink`, `rmdir`,
  `remove(…)` and **`.write(to:`** are allowed only in `ReceiptStore.swift`, `BackupService.swift`
  (both blanket) and **one exact line** in `ImportInbox.swift` (IMP-GR-8). (The brief said only
  ReceiptStore/BackupService delete files — today it is three files.) An automatic backup writer must
  be added to this list either way (it writes files).
- **Tenet check:** no `URLSession`, `Network`, CloudKit, `http(s)://` in sources. `PRIVACY.md` also
  claims no `openURL` (manually checked) — so "Show backups" cannot jump to the Files app with a
  `shareddocuments://` URL; it must be an in-app list.
- **GR-9:** every UserDefaults key is pinned (`PinnedLocationsTests`); a stored value this build can't
  read is never rewritten.
- **GR-13:** only `PersistenceController` opens a store; a background launch would also go through
  it.
- **Settings privacy row** "Stays on this iPhone — Your data and receipts are stored only on this
  device." becomes untrue once backups go to iCloud Drive (§5.5).

### 2.5 Gaps, ranked by harm

1. No copy unless the user remembers → a lost phone loses everything since the last manual backup.
2. A manual backup is never verified and can silently lack receipts (unreadable file → skipped).
3. Restore and Erase replace everything with no copy of what was there.
4. No "last backup" information → the user cannot tell whether they are protected, nor whether a
   copy has actually left the phone.
5. Main-thread build and an in-memory Restore, both holding every receipt in memory → a large store
   (thousands of receipts) can freeze the UI or be killed for memory — **a backup that can't be
   restored at real size is no backup.**
6. Restore accepts an incomplete (still uploading, half-written) folder.
7. Spreadsheets need three separate exports; the transactions one includes sample rows.

## 3. Research summary

Author's knowledge (no web fetch in this session); items marked **(U)** must be confirmed on the
user's iPhone (`HANDOFF.md` device checks) before the requirement depending on them is signed off.
Sources: §13.

### 3.1 Background execution — there is no reliable timer

- An app gets **no CPU after it is suspended**. When it moves to the background it can ask for extra
  time with `UIApplication.beginBackgroundTask(withName:expirationHandler:)`; iOS grants a limited,
  unspecified amount (observed ≈ 30 s on recent iOS, **(U)**), readable as `backgroundTimeRemaining`.
  The expiration handler must end the task or the app is killed. `ProcessInfo.performExpiringActivity`
  is the same idea.
- Nothing runs at a fixed time of day. "Daily" can only mean "the first good opportunity of the day".
- The data only changes when the app runs (foreground use, the recurring processor on `.active`, the
  Log Expense intent in the app's process). **A backup at the moment the user leaves the app captures
  every change made in that session** — this is the natural trigger, not a timer.

### 3.2 BGTaskScheduler (`BackgroundTasks` framework)

- `BGAppRefreshTask` (~30 s, scheduled by iOS from usage patterns) and `BGProcessingTask` (minutes,
  usually at night, on power and idle). Requires `BGTaskSchedulerPermittedIdentifiers` and
  `UIBackgroundModes` in Info.plist and registration before launch finishes (app delegate). SwiftUI
  has `.backgroundTask(.appRefresh(…))` (iOS 16+).
- iOS decides **whether and when**; tasks don't run after the user force-quits the app, are deferred
  in Low Power Mode, and may run **while the device is locked** — then receipts are unreadable.
- iOS 26 adds `BGContinuedProcessingTask` (user-started, continues with a system progress UI) — iOS 26
  only; this app targets iOS 17. **(U)**
- Conclusion: a bonus at best; not used (D-3).

### 3.3 Folder access and security-scoped bookmarks

- The Files picker for a folder (`UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`,
  or SwiftUI `fileImporter` with `[.folder]`, which the app already uses for Restore) returns a
  security-scoped URL that grants access to **the folder and everything inside it**. Access is
  bracketed by `startAccessingSecurityScopedResource()` / `stop…`.
- To keep access across launches: create **bookmark data** while access is active
  (`url.bookmarkData(options: .minimalBookmark, …)` in Apple's "Providing access to directories"
  sample; on iOS the security scope is implicit), store it, and later
  `URL(resolvingBookmarkData:options:relativeTo:bookmarkDataIsStale:)`. Stale → access usually still
  works: make a new bookmark. Resolve failure (folder deleted, provider removed, reinstall, data
  restored to another phone) → the user must pick again. `fileImporter` URLs bookmark as well as
  document-picker URLs: **(U)**.
- A folder's identity across renames/moves: `URLResourceKey.fileResourceIdentifierKey` /
  `documentIdentifierKey` **(U)** for File Provider items.

### 3.4 File coordination

- Files in iCloud Drive and other File Provider locations can be changed by the provider at any time.
  Read and write them with `NSFileCoordinator` (`.forMoving`, `.forDeleting`; reads with
  `coordinate(readingItemAt:…)`, which also makes the provider materialise a placeholder). The app's
  Restore already coordinates its read.
- A rename within one folder is one coordinated move (`moveItem` fails if the destination exists —
  the "never overwrite" property). A folder is not atomic as a whole: other devices can see a
  half-uploaded folder; only the **name** change is atomic locally.

### 3.5 iCloud Drive specifics

- **Placeholders / eviction:** older files may be evicted (dataless); they still list, with size and
  dates in their metadata **(U)**; reading the content needs a download (done by iOS). Resource keys:
  `ubiquitousItemDownloadingStatusKey`, `ubiquitousItemIsUploadedKey`, `ubiquitousItemIsUploadingKey`,
  `ubiquitousItemUploadingErrorKey` (e.g. quota) — local attribute reads, not network code. Whether
  they report for a folder picked through the Files picker (outside the app's own ubiquity container):
  **(U)** — hence the rule "no report → no off-phone claim" (B10).
- **Until it is uploaded, a file in iCloud Drive is only on the phone**, and takes phone storage.
- **Quota:** the free tier is 5 GB, shared with device backups and Photos. When full, files stay local
  and "waiting to upload".
- **Deletion syncs:** a deletion reaches every device. `FileManager.trashItem` on iCloud Drive moves
  the item to Recently Deleted (≈ 30 days) where the provider supports it **(U)**; `removeItem` does
  not offer that. Not a guarantee to rely on, but strictly better (N3).
- **Shared folders:** everything written into a shared folder is visible to its participants
  (`ubiquitousItemIsSharedKey`, **(U)**).
- **Encryption:** iCloud Drive is encrypted by Apple; with Advanced Data Protection end-to-end. The
  app adds none (as today).

### 3.6 Other destinations

| Destination | Protects against | Caveats |
|---|---|---|
| **iCloud Drive folder** (recommended) | App problems **and** phone loss, once uploaded | Quota; upload needs network (done by iOS); shared folders |
| On My iPhone folder | App problems, a bad update, Erase/Restore by mistake | **Not** phone loss, theft or breakage |
| USB drive / SD card | Phone loss, if the drive is kept elsewhere | Reachable only while plugged in; FAT/exFAT attributes **(U)** |
| Network share (SMB) | Phone loss | Reachable only on the home network; bookmarks **(U)** |
| Other cloud providers | Phone loss | File Provider support varies **(U)**; test before recommending |

### 3.7 Data protection and the device lock

- The SwiftData store has iOS default protection (readable after first unlock). Receipts are
  `NSFileProtectionComplete`: **unreadable from ~10 s after the device locks**.
  `UIApplication.isProtectedDataAvailable` and `protectedDataWillBecomeUnavailableNotification` tell
  the app. A read error while protected data **is** available is a different case (damaged file,
  I/O error) — B4.
- App Lock (Face ID) is the app's own UI gate; it does not change file access.
- Files written to a File Provider location take the provider's protection.

### 3.8 "Excel"

- Writing real `.xlsx` needs a ZIP writer; Foundation has none on iOS and the app has zero
  dependencies. **CSV opens directly in Excel, Numbers and Google Sheets** (Excel for iPhone **(U)**).
  Tell the user: "Excel opens these files."
  (Superseded 2026-11-08 by XLSX1: the app now has its own minimal stored-zip `.xlsx` writer,
  `FinanceCore/ImportExport/XLSXWriter.swift`, and every folder also holds `finance-<day>.xlsx`.)
- A CSV is for reading; importing one back is not a full restore. The restorable copy is
  `backup.json` + `receipts/`.

### 3.9 Sizes (estimates, measure on the user's phone)

| Item | Size |
|---|---|
| `backup.json` | ~0.5 KB per transaction → 10,000 ≈ 5 MB; 50,000 ≈ 25 MB |
| A receipt JPEG (≤ 2000 px, q0.8) | ≈ 0.3–0.7 MB **(U)** |
| A year of 2 receipts/day | ≈ 730 files ≈ 250–500 MB **per backup** |
| The B3 test size: 2,000 receipts × 0.7 MB | ≈ 1.4 GB per backup |
| 11 retained backups at a year's size | ≈ 3–5 GB — the whole free iCloud tier |

## 4. Decisions (approved, §15)

- **D-1 Trigger = leaving the app; catch-up = coming back.** `.background` (inside a
  `beginBackgroundTask`, started only if the estimated work fits `backgroundTimeRemaining`, N2) and
  `.active` after the recurring processor.
- **D-2 "Due" = data changed since the last good backup AND no good backup today (local day)** —
  not "older than 24 h" (which skips days and doesn't match daily retention). "Up to date" requires
  the last good folder to still be there and pass its manifest size check, in the same chosen folder
  (B12). "Back up now" ignores the due rule.
- **D-3 No BGTaskScheduler** (AB1–AB3): data changes only while the app runs; background tasks often
  run locked (receipts unreadable); a background launch path adds risk.
- **D-4 Claim → write → verify → rename.** Every run writes into a fresh temp folder whose **first
  file is the claim `inprogress.json`** (B1); the manifest `backup-info.json` is written last inside
  the temp folder; then the rename. A final-named folder is always complete and self-describing.
  **One fresh temp folder per run, not one resumable temp folder per install** — chosen because it
  never reuses bytes written by an interrupted run (a resumable folder would need its partial files
  re-trusted and re-verified, with more states to get wrong), and its cleanup is a single, simple
  rule: a temp folder whose claim names this install and whose run is over (B1, AB-23).
- **D-5 Ownership by identity and content** (B5): name pattern with the install's short id, a
  readable claim or manifest of a known version with this install's current `installId`, folder name
  = the manifest's, **every file's size = the manifest's and its modification date ≤ `createdAt` +
  1 h, nothing else in it**; re-checked inside the coordinated `.forDeleting` block. Anything else is
  not the app's: never deleted.
- **D-6 Receipts in every backup, as files, self-contained**; size shown (AB3).
- **D-7 Verification proves "restorable at real size"** (B2, B3, N9): stream-read every written file
  and compare SHA-256 with the hash taken **from the source bytes as they were read**; decode
  `backup.json` and compare the decoded document **equal to the snapshot**; store counts minus the
  sample exclusions = document counts; every reference resolves (or was already dangling in the
  store); then run the same streaming read Restore uses.
- **D-8 Receipts: locked → interrupted; damaged → listed** (B4). Protected data unavailable at the
  start or during the run → `interrupted`, retry next time. A read error while unlocked, for the same
  file on 2 consecutive runs → the backup is written anyway, the file is listed `unreadable` in the
  manifest, and Settings names it by the transaction's date and payee. Never silently fewer receipts.
- **D-9 A new backup before every Restore and Erase, always** (B8), pinned `beforeRestore` /
  `beforeErase`, written under Restore's gate token (N7).
- **D-10 Shrink guard per record type, by missing ids** (B7), pin for 60 days.
- **D-11 AB1's only delete path = this install's own unfinished temp folders** (B1); every other
  deletion (retention) waits for AB2 and its own Guardrails review.
- **D-12 One new service file with a narrow allow-list** (`AutoBackupService.swift`, seatbelt like
  `ImportInbox`'s); `BackupService` gains only a context-parameterised, insert-free build and the
  streaming Restore read/stage (B3 — a Restore change, own GR-3 review).
- **D-13 Device id in the Keychain, this device only, add-only** (N4): random UUID,
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, `kSecAttrSynchronizable = false`, written with
  `SecItemAdd` only; a new lineage adds a new item (`installId.<n+1>`), the current id is the highest
  `n`; nothing is ever updated or deleted. Its first 4 hex characters are in folder names (N5).
- **D-14 Lineage** (B6): `sequence` = max(own folders' sequence in the destination, stored) + 1. An own
  folder newer than `lastGood` that is not this device's interrupted run, or own folders but no status
  → **new `installId`** and the old lineage is never pruned. A newer backup in the folder (any
  lineage, any device) → "A newer backup from <date> is in this folder" with Restore.
- **D-15 CSVs: same formats and names as today's exports**, sample rows left out — the manual
  transactions export gets the same scope.
- **D-16 Settings is the home**; Import/Export's Backup footer shows the status line.
- **D-17 No off-phone claim without evidence** (B10): until every file of the newest backup reports
  uploaded, the status says "Saved on this iPhone, waiting to upload"; if the keys don't report,
  the app never says the copy is off the phone.

## 5. Design

### 5.1 Triggers and the due rule

```
scenePhase → .background:  if due ∧ estimated work fits backgroundTimeRemaining (N2)
                           → run (inside beginBackgroundTask "AutoBackup"); else leave it for .active
scenePhase → .active:      RecurringProcessor.run (as today) → if due → run (utility priority)
Settings "Back up now":    run (ignores "due", still respects the gate and the checks)
due = enabled
      ∧ store opened (container != nil, GR-13)
      ∧ no data operation running (gate, AB-16)
      ∧ protected data available (device unlocked)
      ∧ no run already in progress
      ∧ ¬(a good or up-to-date result recorded today for this chosen folder)
inside the run: snapshot → contentHash;
  up to date = contentHash == lastGood.contentHash
             ∧ lastGood.folderIdentity == the chosen folder's identity (B12)
             ∧ lastGood's folder still exists and passes the manifest size check (B12)
  up to date → record "up to date today", write nothing; else → write anew.
```

`contentHash` = SHA-256 of the `backup.json` bytes encoded with a fixed `exportedAt` plus the sorted
receipt file names and their sizes. Work estimate (N2) = Σ file sizes ÷ the throughput measured by the
last run (first run: a conservative constant), plus a fixed margin.

### 5.2 One run, step by step

1. **Resolve the folder** from the bookmark; start access; stale → re-bookmark; failure →
   `folderUnreachable` (nothing written).
2. **Lineage check** (B6, D-14): list the folder's direct children (names and resource values only —
   no download, N3); coordinated read of `backup-info.json` only. Compute `sequence`; detect a newer
   backup (notice) and lineage conflicts (new `installId`).
3. **Snapshot** (B2, N1) on a background `ModelContext` made from the app's container, **autosave
   off, never saved**, using an insert-free variant of `makeDocument` (a missing settings row is read
   as defaults, never created). Record the **store-save counter** (incremented by every
   `ModelContext.didSave` in the process) before the fetch and after the receipts are copied (step
   5); any save between → discard the run and retry (at most 3 times, then `interrupted`).
4. **Space check** (B10): estimated size × 1.2 must fit **and** after the write the volume must still
   have ≥ max(1 GB, 10 % of its capacity) free (`volumeAvailableCapacityForImportantUsageKey`); else
   `noSpace`.
5. **Write** into `<chosen>/.FinanceTrackerBackup-inprogress-<runId>/` (coordinated). **First file:
   `inprogress.json`** {format, installId, runId, createdAt} (B1). Then `backup.json`, `receipts/<name>`
   copied **one file at a time, streamed** from `ReceiptStore`, hashing the source bytes as they are
   read (B3), then the CSVs, then `backup-info.json` (§5.3). Before each file: check expiration, the
   gate and protected-data availability → abort.
6. **Verify** (D-7) from the temp folder, streaming every file (never a whole receipt set in memory):
   each SHA-256 = the source hash in the manifest; `BackupCodec.decode` → document == snapshot; store
   counts − sample exclusions = document counts (N9); referential check (B2): every `accountId`,
   `toAccountId`, `categoryId`, `parentId`, `recurringRuleId`, holding `valuationId` and
   `accountId` resolves inside the document, or was equally dangling in the store's own records at
   the snapshot (pre-existing dangling references — e.g. a deleted category, F1's "Uncategorized" —
   are counted in the manifest, not failed); the streaming Restore read (B3, AB-34) of the folder
   succeeds with the expected missing/unreadable lists. Any difference → `verifyFailed`.
7. **Rename** (coordinated move) to `FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>` (local time, N5).
   Destination exists → `-2`, `-3`, … (never replace). Before the move, `pendingRun` {runId, sequence,
   folderName} is stored in the status, so a run killed after the rename is recognised (§11).
8. **Record** `lastGood` (folder name, folder identity, sequence, time, counts, size, contentHash) —
   only now is it "good"; clear `pendingRun`.
9. **Cleanup** (AB1, B1): this install's own unfinished temp folders (§8 AB-GR-21).
10. **(AB2) Prune** (§5.4), only after 8, only within this run.
11. **Upload status** (B10): read the upload keys of the newest backup's files at each run and when
    Settings opens.
12. On any failure in 2–7: `lastAttempt` records the outcome; `lastGood` and every earlier backup
    untouched; the temp folder is removed by step 9 of a later run once its run is over.

### 5.3 Folder layout

```
<folder the user picked>/                                e.g. iCloud Drive › Finance Tracker Backups
    FinanceTrackerBackup-2026-11-03-0914-a1b2/           an automatic backup (restorable as is)
        backup.json                                      byte-identical to a manual backup of the same store and time
        receipts/<uuid>.jpg
        finance-transactions-2026-11-03.csv              the manual export's format, sample rows left out
        finance-values-2026-11-03.csv
        finance-balances-2026-11-03.csv                  (2026-11-08) the Export balances format
        finance-2026-11-03.xlsx                          (XLSX1, 2026-11-08) the Excel workbook; Restore never reads it
        finance-holdings-2026-11-03.csv
        (AB3) finance-accounts-2026-11-03.csv
        inprogress.json                                  the run's claim (kept; listed in the manifest)
        backup-info.json                                 manifest: who wrote it, what is in it
    FinanceTrackerBackup-2026-10-28/                     a manual backup the user saved here — never touched
    .FinanceTrackerBackup-inprogress-<runId>/            only while a run is writing (hidden)
```

`inprogress.json` (first file of every run): `format` `"financetracker.autobackup.claim"`,
`version` 1, `installId`, `runId` (UUID, also in the temp folder's name), `createdAt`.

`backup-info.json` (pinned by a golden test, documented in `DATA_FORMAT.md`):

| Key | Meaning |
|---|---|
| `format` | `"financetracker.autobackup"` |
| `version` | `1`. A higher version → this build treats the folder as **not its own** (never deletes it) |
| `installId`, `runId` | the device lineage (D-13) and this run (= the claim's) |
| `sequence` | per-lineage counter (D-14; orders backups when the clock is wrong) |
| `folderName` | the final folder name (a renamed copy no longer matches) |
| `createdAt` | ISO 8601 UTC |
| `reason` | `daily` · `manual` ("Back up now") · `beforeRestore` · `beforeErase` |
| `shrinkPin` | optional {`folderName`, `until`}: the previous backup this one pins (B7) |
| `appVersion`, `backupSchemaVersion` | for the list and support |
| `counts` | per record type; receipts; `missingReceipts`; `danglingReferences` per kind |
| `unreadable` | receipt file names copied as unreadable (B4) |
| `files` | `[{path, size, sha256}]` for every file except itself; hash of the **source bytes as read** |

It holds no amounts, names or merchant text — only counts, file names and hashes.

### 5.4 Retention (AB2)

Candidates = the chosen folder's folders that pass the **ownership check** (D-5, B5) for the
**current** `installId` (guards per installId, N5; older lineages and other devices are never
candidates). Metadata only — sizes and dates from resource values, the manifest by coordinated read;
**never download a backup in order to delete it** (N3): a folder whose manifest can't be read
without a download that fails is not a candidate. **Only backups created at or after the folder was
picked** (`autoBackupStatus.folder.chosenAt`, GR-19 B-1, 2026-11-09): own backups the user moved into
a folder (e.g. "to keep forever") before choosing it pass the ownership check by content but are
never candidates; the delete re-checks the manifest's `createdAt` inside `.forDeleting` too. A status
without `chosenAt` (written by an older build) gets it at its first good run, which prunes nothing —
so an existing user's backups from before the update are kept (they can delete them by hand).
"Nothing else in it" ignores exactly Finder's `.DS_Store` (a regular file, top level or `receipts/`;
GR-19 N-4) — for own backups and own temp folders alike; any other extra file keeps the folder.

Keep:
1. **The newest verified backup** (highest `sequence`) — always.
2. **Daily:** the newest backup of each of the 7 most recent local days that have one.
3. **Weekly:** the newest backup of each of the 4 most recent calendar weeks (user's locale) that have
   one, not counting backups kept by 2.
4. **Pinned:** `reason` `beforeRestore` / `beforeErase` — until the user deletes them; **shrink pins**
   (B7) — until their `until` date.
5. **Floor** (B9): never fewer than 7 verified own folders after pruning.

**Shrink guard (B7)**, decided when backup B is written, against A = the previous `lastGood`: decode
A's `backup.json` (coordinated read; usually local); for each record type, the ids present in A and
missing from B; pin A for **60 days** (B's manifest `shrinkPin`) if, for any type, missing ≥ 10 % of
A's count of that type or (transactions) ≥ 20 — or **any type goes from > 0 to 0** (always) — or A
can't be read or decoded (always). The list shows "Kept until <date>".

Delete the rest (`trashItem` where the provider supports it, else `removeItem`, N3) — **but** only when
this run produced a new verified backup; at most **5 deletions per run and per local day** (B9); and
never when the newest backup's `createdAt` is more than 1 day ahead of the device clock — then pruning
is suspended and Settings says "Old backups aren't being removed: the date looks wrong." (B9).

### 5.5 Destination, the off-phone message, and the network tenet

Turning it on (one sheet, then the picker):

> **Choose where to keep your backups**
> Finance Tracker will save a full backup and spreadsheets there once a day, when you leave the app.
> Pick a folder in **iCloud Drive** so a copy can leave this iPhone: it protects you if the phone is
> lost or broken. A folder **on this iPhone** only protects you from problems with the app.
> [Choose Folder…]

After the pick, by location (classification **(U)**; unknown → no claim):

| Location | Footer under the folder row |
|---|---|
| iCloud Drive | "iOS uploads this folder to iCloud. Until a backup is uploaded, it is only on this iPhone." |
| On this iPhone | "This folder is on this iPhone. It protects you from app problems, not from losing the phone. Choose a folder in iCloud Drive for that." |
| Removable drive / server | "Backups are saved only while this drive or server is connected." |
| Shared folder | "This folder is shared. People you shared it with can see your backups." |

**Upload status (B10, AB1):** for the newest backup: all files report uploaded → "Uploaded to
iCloud"; otherwise "Saved on this iPhone, waiting to upload"; the keys don't report (any provider) →
no upload words at all, and nowhere does the app say the copy is off the phone.

**Tenets check.** "Local by default (no sync)": off until the user picks a folder; one-way copies, no
merge, nothing read back automatically — not sync. "No network": the app writes files to a folder; if
that folder is in iCloud Drive (or another provider), **iOS** uploads them, exactly as for a file
saved there with the save sheet today. No network API, no entitlement, no CloudKit; verify.sh's
tenet check unchanged. Wording (N8):

- `PRIVACY.md`, new subsection **"Automatic backup"**: "Off until you choose a folder. Once a day,
  when you leave the app, Finance Tracker writes a backup folder (the same as Back up everything…) and
  spreadsheets of your transactions, values and holdings into that folder, and checks that it can be
  read back. If the folder is in iCloud Drive or another cloud service, iOS and that service upload it,
  as with any file you save there; Finance Tracker itself never connects to the internet, and it says
  a backup has been uploaded only when iOS reports it. Backups are not encrypted by the app. The app
  keeps the last 7 days and 4 weeks, and backups made before a restore or an erase; it deletes only
  backup folders it wrote itself, and never anything else in that folder. To keep a backup forever,
  rename it or move it to another folder. The app remembers the folder (a bookmark that only works on
  this iPhone), the time and result of the last backup, and a random id stored in this iPhone's
  keychain that tells its own backups apart from others; the id never leaves this iPhone except inside
  the backup's info file."
- `PRIVACY.md` "Where it lives" table: rows for the three keys and the Keychain id; "Getting your data
  out": the automatic backup line; the transactions-export sentence now true (AB-8).
- Settings → Privacy row "Stays on this iPhone": feature on → "Stored on this iPhone, and backed up to
  the folder you chose." (off: unchanged). "No network" stays "The app never connects to the
  internet."; with an iCloud Drive folder, + "iOS uploads the files you keep in iCloud Drive."
- `ReceiptStore` comment "Backups are manual" → updated.
- Frameworks list: + CryptoKit (hashes), + Security (Keychain id).

### 5.6 UX

**Settings → section "Automatic Backup"** (above "Your data"):

| State | Rows |
|---|---|
| Off | Toggle **Back up every day** (off). Footer: "A full backup and spreadsheets, saved once a day to a folder you choose. Excel and Numbers open the spreadsheets." |
| On, good | Toggle · **Folder** "Finance Tracker Backups" + location → Change Folder… · **Last backup** "Today 9:14" + upload line (§5.5) · **Back up now** · (AB2) **Show backups (9)** · footer per §5.5 + "To keep a backup forever, rename it or move it out of this folder." (N11) |
| On, problem | The Last backup row states the problem in words with an icon **and** text; a fix button where there is one |
| Running | "Backing up… 120 of 412 receipt photos"; Back up now disabled |
| Newer backup found (B6) | "A newer backup from Nov 2 is in this folder." [Restore…] (opens the Restore preview for it) |
| Unreadable receipts (B4) | "1 receipt photo couldn't be read and isn't in the backup: Oct 12 · Costco." (each, up to 5 then "and 3 more") |

Outcome copy (says what is safe first):

| Outcome | Text |
|---|---|
| success | "Last backup: today 9:14 · Finance Tracker Backups" + upload line |
| upToDate | "Up to date · last backup Oct 30, 9:14. Nothing changed since." |
| folderUnreachable | "Can't reach the backup folder. Your earlier backups are kept. Choose the folder again." [Choose Folder Again…] |
| noSpace | "Not enough space on this iPhone for today's backup (it needs 340 MB and 1 GB left free). Your earlier backups are kept." |
| verifyFailed | "Today's backup didn't check out, so it isn't counted. Your earlier backups are kept. The app will try again." |
| interrupted (expired / app closed / device locked / data changed during the backup) | "The last backup didn't finish. The app will try again next time you use it." |
| pruningSuspended (AB2) | "Old backups aren't being removed: the date looks wrong." |
| newerSettings | "Automatic backup was set up by a newer version of Finance Tracker." (nothing runs, nothing rewritten) |

**Dashboard:** one calm line at the top (not a card; `dashboardLayout` untouched), only when on and
(no good or up-to-date result for 3 days **and** data changed since the last good backup) or the
folder must be chosen again: "No backup since Oct 30. Tap to see why." → Settings. Not dismissible;
VoiceOver reads the sentence. Nothing when off.

**Import / Export → Backup footer:** + "Automatic backup: last today 9:14." or "Automatic backup is
off — turn it on in Settings."

**Show backups (AB2):** in-app list of the chosen folder's backup folders, newest first: date and
time, "Automatic" / "Before restore" / "Before erase" / "Kept until Jan 2 (before a big change)" /
"Saved by you" / "From another iPhone or an earlier setup" / "Incomplete" (B11), counts, size, upload
state. Footer: "To keep a backup forever, rename it or move it out of this folder." Tap → the existing
Restore preview. The list writes nothing.

### 5.7 Restore and Erase

- **Restore rules unchanged**; two Restore changes (own GR-3 review, B3/B11):
  - **Streaming** (B3): the read validates `backup.json` and checks receipt files by metadata and
    streaming hash, without holding their contents; staging copies receipts **file to file**
    (`BackupPackage` carries file URLs instead of `Data`). The staged order (validate → stage →
    replace → swap) is unchanged.
  - **Refuses incomplete folders** (B11): with `backup-info.json` present, every listed file must exist
    with the listed size, else "This backup is incomplete (it may still be uploading)." Folders named
    `.FinanceTrackerBackup-inprogress-*`, and folders with `inprogress.json` but no
    `backup-info.json`, are refused with the same message. Manual backups (no info file) restore as
    today. When the manifest lists `backup.json`, its sha256 must match too, else "The backup could
    not be read: backup.json is damaged." (GR-19 N-2, 2026-11-09). A folder with an automatic final
    name but no manifest (and no claim) is incomplete too (GR-19 N-3).
- **Before-restore / before-erase backup (B8, AB2):** after the user confirms "Replace all data" (or
  the Erase confirmations), **always** "Saving a backup of your current data first…" — a new backup,
  pinned, even when nothing changed since the last one — run under Restore's/Erase's own gate token
  (N7), then the replace. On failure: "Couldn't back up your current data first: <reason>. Restore
  anyway?" with **[Cancel] as the default** and [Restore Anyway]. With automatic backup **off**, the
  confirmation offers "Back up everything… first" (the manual save sheet) before continuing (N7).

## 6. Scope and iteration plan (ranked: smallest safe slice first)

**In:** daily backup to one user-picked folder; verification at real size; status and upload state;
Back up now; calm warning; spreadsheets; lineage; retention with ownership checks; before-restore/
erase backups; list of backups. **Out:** sync (user decision), CloudKit, network code, encryption
(Q-5), `.xlsx`, restoring from CSV (that is Import), two destinations, a time of day.

| # | Name | Delivers (user words) | Requirements | Data risk | Why this rank |
|---|---|---|---|---|---|
| **AB1** | A verified backup every day | "I picked my iCloud Drive folder once; every day I use the app, a backup and spreadsheets appear there; Settings says 'Last backup: today 9:14 · Saved on this iPhone, waiting to upload' and later 'Uploaded to iCloud'. If it fails, the app tells me calmly. A big store still restores." | AB-1…AB-20, AB-23, AB-28, AB-32…AB-36 | Writes outside the store; **one delete path: this install's own unfinished temp folders** (B1); streaming Restore + incomplete-folder refusal (Restore change, GR-3 review); no schema change | The safety value, restorable at real size, with no off-phone claim it can't prove. Retention (the risky delete) waits. |
| **AB2** | Keep it tidy, safely | "Old backups go away by themselves (7 days + 4 weeks), never the newest, never mine, never another phone's; before a restore or an erase the app saves my current data first; I can see my backups and restore one by tapping it." | AB-21, AB-22, AB-24…AB-27, AB-37 | Retention deletes outside the sandbox: ownership by content, caps, floor, shrink pins; Guardrails review | Needed within ~2 weeks of AB1 (size); built and reviewed alone. |
| **AB3** | Accounts sheet and size | "An accounts sheet too, and how much space the backups use." | AB-29…AB-31 | One new CSV with a pinned header | Small; after real sizes are known. |
| Later / maybe | Background tasks; smaller backups | BGTask (D-3); a shared receipt pool (Restore change) | — | — | Only with evidence. |

Order: **AB1 right after A3 and the v0.7 fixture are committed, before A4 and I3** (§15). No stored
schema change: no generation bump, no fixture.

## 7. Requirements — product

Tags: [AB1] … [AB3] = iteration.

| ID | Requirement | Acceptance |
|---|---|---|
| AB-1 [AB1] | Settings section **Automatic Backup** as §5.6 (all states); status by text and symbol; AX XL without truncation. | UI per state via DEBUG hook; screenshots default and AX XL. |
| AB-2 [AB1] | **Turn on:** toggle → §5.5 sheet → folder picker; cancel leaves it off and writes nothing. After a pick: bookmark stored, folder + location shown, lineage check (AB-32), **first backup at once** in the foreground with progress. | UI with `-UITestAutoBackupFolder <temp path>`: toggle → Choose → folder appears, status "today"; cancel → off, defaults unchanged. |
| AB-3 [AB1] | **Location wording** (§5.5 table); unknown → folder name only. | App unit from injected resource values; UI screenshot; device check. |
| AB-4 [AB1] | **Bookmark:** resolved each run; stale → re-bookmarked; failure → `folderUnreachable`; never another location. Change Folder… replaces it; the old folder is forgotten, untouched. Off keeps it (on again reuses it after one confirmation). | App unit with temp folders: move/delete → unreachable, nothing written anywhere; stale → re-bookmarked. |
| AB-5 [AB1] | **Triggers and due rule** (§5.1, D-1, D-2, B12, N2), called directly from the Scene's `onChange(of: scenePhase)`; never without an opened store; background run only if the estimate fits `backgroundTimeRemaining`. | App unit `AutoBackupDue` (fixed clock): done today → not due; changed + not today → due; unchanged + last folder present and size-valid + same folder identity → up to date, destination byte-identical; last folder gone / a file size changed / another folder chosen → writes anew; estimate > remaining → deferred to active. |
| AB-6 [AB1] | **Snapshot** (B2, N1): background context, autosave off, never saved, insert-free build with the `makeDocument` scope; save counter before/after → retry ≤ 3. | App unit: automatic `backup.json` bytes = manual for the same `now`; a save injected mid-run → retry, final backup = post-save state; 3 saves → `interrupted`. |
| AB-7 [AB1] | **Contents** (§5.3): `backup.json`, `receipts/`, four CSVs (balances added 2026-11-08), the Excel workbook `finance-<day>.xlsx` (XLSX1, 2026-11-08), `inprogress.json`, `backup-info.json`. | App unit: exact file list; each CSV = the export function's output, sample rows left out; the workbook = the Import / Export one, listed with its hash; Restore the same with / without / garbled workbook (`testRestoreIgnoresTheWorkbook`). |
| AB-8 [AB1] | **One export scope:** transactions CSV (automatic **and** manual) leaves out sample transactions with the backup's scope. | App unit: sample + user rows → user rows only, both paths. |
| AB-9 [AB1] | **Claim → write → verify → rename** (§5.2, D-4, D-7); name `FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>`, collision suffix. | App unit: final folder only after verify; one byte of a receipt changed between write and verify → `verifyFailed`. |
| AB-10 [AB1] | **Receipts** (D-8, B4): locked → `interrupted`; read error unlocked, same file, 2 consecutive runs → written as `unreadable` and shown in Settings by date and payee; already-missing references counted. | App unit: lock injection → interrupted; error injection run 1 → failure, run 2 → success with `unreadable` listed; UI line text. |
| AB-11 [AB1] | **Status:** `lastGood` after rename only; `lastAttempt` always; `pendingRun` before rename; relative day words. | App unit per outcome. |
| AB-12 [AB1] | **Back up now** (ignores due; progress; result "Backed up · 1,204 transactions, 37 receipt photos"); disabled while running or a data operation runs. | UI with the hook. |
| AB-13 [AB1] | **Outcome copy** exactly §5.6. | UI/unit per outcome. |
| AB-14 [AB1] | **Dashboard line** (§5.6); not a card; `dashboardLayout` untouched. | UI: 4 days + changed → line; up to date → none; off → none. |
| AB-15 [AB1] | Off / change folder never deletes or moves anything. | App unit: destination tree byte-identical. |
| AB-16 [AB1] | **One data-operation gate** (Restore, Erase, every import apply, Undo import, Clear sample data); a backup never starts while held; a running backup is cancelled when one starts; Restore/Erase's own before-backup runs under their token (N7). | App unit: running backup + restore → `interrupted`, restore result identical to restore alone. |
| AB-17 [AB1] | **Never blocks the UI**; utility priority; background inside `beginBackgroundTask`, expiration → abort. | App unit: API not main-actor bound; expiration injection → `interrupted`. |
| AB-18 [AB1] | **Space floor** (B10): fits, and after the write ≥ max(1 GB, 10 %) free; else `noSpace` with sizes. | App unit with injected capacity at the boundary (1 byte under → `noSpace`). |
| AB-19 [AB1] | **Privacy copy** (§5.5, N8). | Doc review; UI privacy row on/off. |
| AB-20 [AB1] | **Docs:** `DATA_FORMAT.md` (automatic folder, `inprogress.json`, `backup-info.json`, transactions CSV scope, Restore's incomplete-folder refusal), `ARCHITECTURE.md`, `HANDOFF.md` device checks (§10), `PRODUCT.md`, `GUARDRAILS.md` GR-18. | Sign-off checks docs. |
| AB-21 [AB2] | **Retention** exactly §5.4 (newest, 7 daily, 4 weekly, pins, floor of 7, ≤ 5 per run and per day, clock suspension with its line, metadata only). | FinanceCore `AutoBackupRetention` table tests (30/60/400 days, gaps, DST, clock past/future, two per day, floor, daily cap across runs). |
| AB-22 [AB2] | **Ownership check** (D-5, B5) before any retention deletion, re-checked inside the `.forDeleting` coordination. | App unit (AB-GR-6 list). |
| AB-23 [AB1] | **Cleanup of own unfinished temp folders** (B1): `.FinanceTrackerBackup-inprogress-<runId>` whose claim holds this `installId`, whose run is not the current one and older than 1 hour, containing only files a run writes. The only delete path in AB1. | App unit (AB-GR-21 list). |
| AB-24 [AB2] | **Before-restore / before-erase backup, always** (B8, N7, §5.7): pinned; failure → "Restore anyway?" with Cancel default; auto backup off → "Back up everything… first" offered. | UI: restore → `beforeRestore` folder with the pre-restore records exists before the data changes (also when unchanged since the last backup); failure → choice, default Cancel → nothing changed. |
| AB-25 [AB2] | **Show backups** (§5.6); tap → existing Restore preview; writes nothing. | UI: automatic, manual, foreign, incomplete folders; destination byte-identical after browsing. |
| AB-26 [AB2] | Settings: number of kept backups; pinned ones say why and until when. | UI. |
| AB-27 [AB2] | After a restore of older data, the next daily is normal; the before-restore one stays pinned. | App unit, two runs. |
| AB-28 [AB1] | **Upload status** (B10, D-17, §5.5); a newest backup not uploaded after 2 days → "Your latest backups haven't reached iCloud yet. iCloud storage may be full." (Dashboard line at 3 days). | App unit with injected keys incl. "keys don't report" → no upload words; device check. |
| AB-29 [AB3] | **Accounts sheet** `finance-accounts-yyyy-MM-dd.csv` (name, institution, type, kind, owner, archived, current balance, as-of) — pinned header, `DATA_FORMAT.md`; also "Export accounts (CSV)" in Import/Export. | FinanceCore golden; app: balances = `Balances`. |
| AB-30 [AB3] | **Size:** "Each backup ≈ 312 MB · 11 kept ≈ 3.4 GB"; > 2 GB in iCloud Drive → information line. | App unit; UI. |
| AB-31 [AB3] | Revisit D-3 and D-6 with the recorded status history; log in `PRODUCT.md`. | Lead review. |
| AB-32 [AB1] | **Lineage** (B6, D-14) at pick and each run: sequence = max(own, stored) + 1; conflict → new `installId` (Keychain add, N4), old lineage never pruned; newer backup in the folder → the §5.6 notice with Restore. | App unit (AB-GR-17 list); UI notice. |
| AB-33 [AB1] | **Restore refuses incomplete folders** (B11, §5.7). | App unit: a listed file missing / size differs / inprogress name / claim without manifest → refused with the message, store byte-identical; manual backup without info file → restores as today. |
| AB-34 [AB1] | **Streaming Restore** (B3, §5.7): receipts validated and staged file to file. | App unit: 2,000 × 0.7 MB receipts restore with peak memory ≤ baseline + 150 MB (measured with `task_info` resident size in the test) and every receipt byte-identical; GR-3 order unchanged (existing restore tests pass unmodified). |
| AB-35 [AB1] | **Verify at real size** (B3): the same 2,000 × 0.7 MB store backs up and verifies within the same memory limit. | App unit (perf class, by name). |
| AB-36 [AB1] | **Keep forever** (N11): Settings footer and (AB2) Show backups footer say how (rename or move out); a renamed folder is listed "Saved by you". | UI text; app unit: renamed own folder → not own. |
| AB-37 [AB2] | **Shrink pins** (B7, §5.4): per type by missing ids; > 0 → 0 always; A unreadable → pin; 60 days; "Kept until <date>". | FinanceCore tables + app unit. |

## 8. Requirements — data safety (for the Guardrails PM)

Umbrella row **GR-18 "Automatic backups"** in `GUARDRAILS.md`. Every test below is required by name in
`verify.sh` and has a **negative control** (a deliberate break on a temp copy that makes it fail,
recorded in "Proven negative controls", GR-10).

| ID | Requirement | Failure it prevents | Maps to | Acceptance (test by name) · negative control |
|---|---|---|---|---|
| AB-GR-1 [AB1] | **The backup only reads the user's data** (N1): no record, store file, receipt file or UserDefaults key changes except its own keys; the background context has autosave off and is never saved; a store **with no settings row** stays without one. | A backup that touches data (autosave of a pending edit, a settings row inserted by `fetchOrCreate`). | Prime directive, G3, GR-7 | `AutoBackupTests.testRunChangesNothingButItsOwnKeys` (every record type + receipts; success, verify failure, abort) and `testStoreWithoutSettingsRowStaysWithout`. Controls: a `context.save()` in the run; `fetchOrCreate` in the build → each fails. |
| AB-GR-2 [AB1] | **Never overwrites**: writes only in its own new temp folder; the rename never replaces. | Today's backup replacing yesterday's or a manual one. | Prime directive | `testNeverOverwritesExistingFolders`. Control: `.forReplacing` move → fails. |
| AB-GR-3 [AB1] | **Never reported good unless verified**; failures keep `lastGood` and every earlier backup. | A broken backup counted as the safety net. | GR-6 | `testOnlyVerifiedBackupsAreReportedGood` (byte changed, truncated JSON, count off, decoded document ≠ snapshot, Restore read failure, abort before rename). Control: skip verify → fails. |
| AB-GR-4 [AB1] | **Every automatic backup restores**: `backup.json` byte-identical to the manual one; restore (with CSVs, claim and info file present) → same StoreSnapshot, byte-identical receipts; on every migration fixture. | A drifting second backup path; extra files breaking Restore. | GR-3, GR-6 | `testEveryAutomaticBackupRestores`, `testAutomaticJSONEqualsManualJSON`, `MigrationGuardrailTests.testAutomaticBackupOfEveryFixtureRestores`. Control: drop `holdings` from the automatic build → fails. |
| AB-GR-5 [AB1] | **No silent loss of receipts** (B4): locked → interrupted; damaged → written only on the 2nd consecutive run, listed `unreadable`, shown; never fewer than the manual set otherwise. | Locked-phone backups with no photos; a damaged photo blocking every backup forever. | GR-7 | `testLockedDeviceInterrupts`, `testUnreadableReceiptIsListedOnTheSecondRun`. Controls: `try?` skip → fails; listing on the 1st run → fails. |
| AB-GR-6 [AB2] | **Retention deletion allow-list (G5) and ownership by content** (B5, N3, N5): in `AutoBackupService.swift` exactly one deleting function, `deleteOwnFolder`, with one `trashItem` and one fallback `removeItem`, inside a coordinated `.forDeleting` block that **re-runs** `isOwnBackupFolder` on the coordinated URL: direct child of the resolved destination, real directory (`isSymbolicLinkKey` false, links never resolved), name `^FinanceTrackerBackup-\d{4}-\d{2}-\d{2}-\d{4}-[0-9a-f]{4}(-\d+)?$` with the current `installId`'s 4 hex, readable `backup-info.json` (version known, `installId` = current, `folderName` = name), every file's size = manifest and `contentModificationDate` ≤ `createdAt` + 1 h, no other item. verify.sh: no other delete in the file; no `resolvingSymlinksInPath`, `realpath`, `enumerator(` there; no delete in other AB files. | Deleting the user's files, a manual backup, another phone's or another lineage's backups, a folder the user added to, following a link. | G5, IMP-GR-8 pattern | `testOnlyOwnFoldersAreEverDeleted`: manual backup, renamed copy, own folder + extra file, own folder with a file replaced (same size, newer date), another installId / older lineage, version 2, unreadable manifest, symlink to an own folder (and target), folder outside, a file named like a backup, the chosen folder itself, a placeholder whose manifest can't download → all byte-identical; `testOwnershipRecheckedInsideCoordination` (folder changed between check and delete → kept). Static controls: a second delete, the guard or the re-check removed, `resolvingSymlinksInPath()` → verify.sh fails. |
| AB-GR-7 [AB2] | **Retention never deletes the wrong thing** (B7, B9): never the newest verified; nothing when this run didn't verify; ≤ 5 per run and per local day; never below 7 verified own folders; nothing when the clock looks wrong (suspended + line); pins and shrink pins (per type by missing ids, > 0 → 0, unreadable A) kept; nothing before the new backup is verified. | A pruning bug or bad clock wiping history; a mass delete rotating out every good copy. | Prime directive | FinanceCore `AutoBackupRetentionTests`, `ShrinkGuardTests`; app `testPruneOnlyAfterAVerifiedBackup`, `testDailyDeleteCap`. Controls: prune before verify; cap per run only; floor removed; shrink by counts instead of ids (equal counts, different ids → must pin) → each fails. |
| AB-GR-8 [AB1] | **Never during a data operation**; a cancelled run leaves only its temp folder, never good. | Mixed pre/post-restore receipts. | GR-3 | `testRestoreCancelsARunningBackup`, `testBackupNeverStartsWhileTheGateIsHeld`. Control: gate check removed → fails. |
| AB-GR-9 [AB1] | **Pinned locations** (N4): keys `autoBackupEnabled`, `autoBackupFolderBookmark`, `autoBackupStatus`; Keychain service `com.codizard.financetracker.autobackup`, accounts `installId.<n>`, this-device-only, `kSecAttrSynchronizable` false, written only with `SecItemAdd`; verify.sh bans `SecItemDelete` and `SecItemUpdate` in App/Sources; none in `backup.json`; only `AutoBackupService` names them; a newer `autoBackupStatus.version` is never rewritten (feature stops with the line); Restore and Erase leave them unchanged. | A renamed key turning backups off; a synced or rewritten id merging lineages. | GR-9 | `PinnedLocationsTests` (keys + Keychain attributes), `testNewerStatusIsNotRewritten`, `testRestoreAndEraseKeepAutoBackupSettings`. Controls: `SecItemUpdate` added → verify.sh fails; synchronizable true → test fails. |
| AB-GR-10 [AB1] | **No network, no new store opener**: tenet check green; no entitlements, no `UIBackgroundModes`, no `openURL`; background context from `PersistenceController`'s container; never runs without an opened store. | The feature quietly becoming sync or opening the store a second way. | Tenets, GR-13 | verify.sh as is; `testNoRunWithoutAnOpenedStore`. Control: run when `container == nil` → fails. |
| AB-GR-11 [AB1] | **No stored-schema change**; `inprogress.json` and `backup-info.json` are new wire formats with golden files. | AB sneaking a field into the store or backup. | GR-2, GR-8 | `SchemaTripwireTests` unchanged; `WireFormatGoldenTests.testAutoBackupInfoV1`, `testAutoBackupClaimV1`. Control: rename a manifest key → fails. |
| AB-GR-12 [AB1] | **Nothing left in the app's sandbox** (receipts stream from `ReceiptStore`; no copy in Documents, tmp, Caches). | Unprotected receipt copies; Inbox cleanup meeting new files. | GR-7, IMP-GR-8 | `testRunLeavesTheSandboxUnchanged`. Control: stage via `FileManager.default.temporaryDirectory` → fails. |
| AB-GR-13 [AB1, AB2] | **Two devices, a restored phone, an old app**: other devices' and older lineages' folders never deleted; a new phone gets a new id; an older build leaves the keys alone; a newer-schema backup is listed, not counted good, never deleted. | One phone pruning the other's history. | Prime directive, GR-13 | `testOtherInstallsFoldersAreKeptAndListed`, `testNewerSchemaBackupIsListedNotCounted`. Control: ownership by name only → fails. |
| AB-GR-14 [AB2] | **Before-restore / before-erase backup always, before any change** (B8, N7): written even when unchanged, pinned, under the operation's gate token; failure changes nothing unless Restore Anyway (Cancel default). | The pre-restore copy written after the replace, or skipped as "up to date". | GR-3 | `testBeforeRestoreBackupPrecedesTheReplace`, `testBeforeRestoreBackupIsWrittenWhenUnchanged`. Controls: the up-to-date rule applied → fails; backup after the replace → fails. |
| AB-GR-15 [all] | Every AB guardrail test required by name; each with a recorded negative control. | Gate shrinks. | GR-10 | Rename one → gate fails. |
| AB-GR-16 [AB1] | **Snapshot consistency** (B2): store-save counter before/after; any save between → discard and retry; verify checks every reference resolves inside the document or was equally dangling in the store. | A backup whose transactions point at an account saved a moment later (or not at all) — restorable but wrong. | GR-3, GR-6 | `testSaveDuringSnapshotIsRetried`, `testEveryReferenceResolvesOrWasAlreadyDangling` (a deleted category referenced in the store → counted, passes; a reference broken only in the document → `verifyFailed`). Controls: counter check removed; resolution check removed → each fails. |
| AB-GR-17 [AB1] | **Lineage** (B6): sequence = max(own folders, stored) + 1; an own folder newer than `lastGood` (not this device's `pendingRun`) or own folders with no status → new `installId`, old lineage never pruned; a newer backup in the folder → notice with Restore; `pendingRun` folder → **full hash re-check** (N6) before it is accepted. | A copied/cloned id or lost status making the app prune or out-rank a newer history; a half-trusted folder from a killed run. | Prime directive | `testNewerOwnFolderStartsANewLineage`, `testOwnFoldersWithoutStatusStartANewLineage`, `testNewerBackupNoticeIsShown`, `testKilledAfterRenameIsFullyReverified` (one receipt byte changed → not accepted). Controls: sequence from stored only; skip the re-check → each fails. |
| AB-GR-18 [AB1] | **Restorable at real size** (B3): verify streams every file; Restore validates and stages receipts file to file; manifest SHA-256 taken from the source bytes as read; 2,000 × 0.7 MB within baseline + 150 MB, both backup+verify and restore. | A backup that can only be restored on a phone with spare gigabytes of memory; a source change masked by hashing the copy. | GR-3, GR-6 | `AutoBackupScaleTests.testTwoThousandReceiptsBackUpAndRestoreWithinMemory`, `testManifestHashIsOfTheSourceBytes` (source changed after read → verify fails). Controls: load all receipts into `[String: Data]`; hash the written copy → each fails. GR-3 review of the Restore change. |
| AB-GR-19 [AB1] | **Space floor and honest upload state** (B10): after the write ≥ max(1 GB, 10 %) free, else `noSpace`; "off this iPhone" / "Uploaded" only when every file of the newest backup reports uploaded; no report → no claim. | Filling the phone; telling the user a copy left the phone when it didn't. | Prime directive | `testSpaceFloor` (boundary), `testNoUploadClaimWithoutReport`. Controls: floor removed; "uploaded" on `isUploading` → each fails. |
| AB-GR-20 [AB1] | **Restore refuses incomplete folders** (B11): listed file missing or size differs, inprogress name, claim without manifest → refused with "This backup is incomplete (it may still be uploading).", nothing changed. | Restoring a half-uploaded backup (missing receipts, or a truncated file decoding to less). | GR-3 | `BackupServiceTests.testIncompleteAutomaticFolderIsRefused` (each case, store byte-identical), `testManualBackupWithoutInfoStillRestores`. Control: size check removed → fails. |
| AB-GR-21 [AB1] | **Temp-folder claim** (B1): the first file of every run is `inprogress.json`; a temp folder is the app's only if its name holds the claim's `runId`, the claim holds this `installId`, its run is over (not the current run, older than 1 h) and it contains only files a run writes; that cleanup is AB1's **only** delete path (same G5 seatbelt as AB-GR-6, one function). | Deleting a user's folder that looks like a temp folder, another device's running backup, or the current run. | G5, IMP-GR-8 pattern | `testOnlyOwnFinishedTempFoldersAreRemoved`: another installId's, the current run's, a < 1 h one, a mismatched runId, an extra user file inside, a symlink, no claim → byte-identical; own leftover → gone. Controls: runId match removed; age check removed → each fails. |

## 9. Data and storage impact

- **SwiftData store:** none. No generation bump, no fixture.
- **`backup.json`:** none (same codec, same scope). Restore: streaming staging (B3) and the
  incomplete-folder refusal (B11) — behaviour for complete backups unchanged.
- **UserDefaults (new, pinned, device-only, not in backups):**

| Key | Type | Content | Written when |
|---|---|---|---|
| `autoBackupEnabled` | Bool | on/off | the toggle |
| `autoBackupFolderBookmark` | Data | bookmark of the chosen folder (≈ 0.5–2 KB; folder identity, no data) | a pick; a stale-refresh |
| `autoBackupStatus` | JSON (`version` 1) | `lastGood` {at, folderName, folderIdentity, sequence, contentHash, sizeBytes, counts}, `lastAttempt` {at, outcome}, `pendingRun` {runId, sequence, folderName}, `lastResultDay`, `nextSequence`, unreadable-receipt run counts (B4), throughput (N2), folder display name and location class | each run |

  Why UserDefaults: covered by GR-9 pinning and the static checks; small; device-specific (a bookmark
  is meaningless on another phone) — not the store, not `backup.json`.
- **Keychain (new):** generic-password items, service `com.codizard.financetracker.autobackup`, accounts
  `installId.<n>`, random UUIDs, this-device-only, not synchronizable, add-only (D-13, N4).
- **Destination:** ≈ 11 folders + pins (§3.9). Nothing in the sandbox grows.
- **Info.plist / entitlements:** none.
- **Wire formats:** `inprogress.json` v1, `backup-info.json` v1 (golden); `finance-accounts` CSV (AB3).

## 10. Test plan (summary)

- **FinanceCore (Linux):** `AutoBackupRetentionTests`, `ShrinkGuardTests` (ids, > 0 → 0, unreadable,
  60 days), `AutoBackupInfoTests` + claim (golden; unknown version → not ours), `AutoBackupDue`
  (fixed clock/calendar, B12 cases), lineage/sequence computation, `contentHash` stable across
  `exportedAt`.
- **App unit (temp folders as destinations, on-disk temp stores):** every AB-GR test; bookmark cases;
  location classification; outcomes and copy; the gate; expiration; space floor; save-during-snapshot;
  references; scale (2,000 × 0.7 MB, memory); streaming Restore; incomplete-folder refusal; equality
  with the manual backup and exports; restore of every automatic backup incl. each migration fixture.
- **UI (DEBUG hooks `-UITestAutoBackupFolder <path>`, `-UITestAutoBackupOutcome <name>`, absent in
  Release):** turn on/cancel; first backup; each state at default and AX XL; Back up now; Dashboard
  line; newer-backup notice; unreadable receipt line; (AB2) Show backups → Restore preview;
  before-restore backup and "Restore anyway?" default.
- **Device (`HANDOFF.md`):** iCloud Drive folder (pick, first backup, Files shows it, "waiting to
  upload" → "Uploaded to iCloud" — or no upload words if the keys don't report), On My iPhone
  wording, lock right after leaving the app ("didn't finish", then success), kill during a big
  backup, reboot (bookmark), airplane mode, restore one automatic backup end to end, try to restore
  while a backup is still uploading on a second device (refused as incomplete).

## 11. Edge cases

| Case | Behaviour |
|---|---|
| App killed / time expired mid-write | Temp folder remains; never counted; removed by a later run's cleanup (own claim, > 1 h). |
| Killed after rename, before the status was saved | `pendingRun` matches the folder's `runId` → full hash re-check (N6) → accepted as `lastGood` if it passes; else listed, not counted. |
| An own-id folder newer than `lastGood` that is not the pending run | Lineage conflict (B6) → new `installId`; the old lineage is never pruned; notice if it is newer. |
| Phone locked during the run | `interrupted`; retry next use. |
| A receipt damaged on disk | Run 1 fails; run 2 writes it as `unreadable`; Settings names it (date · payee). |
| User saves an entry while a background-trigger run snapshots | Save counter moved → discard, retry. |
| Folder deleted / renamed in Files, provider signed out | `folderUnreachable`; nothing written elsewhere. |
| Another folder chosen | B12: not "up to date" there → writes anew; the old folder is forgotten, untouched. |
| User picks the iCloud Drive root or a busy folder | Allowed; only own folders are touched; the sheet suggests "Finance Tracker Backups". |
| Shared iCloud folder | Warning line; not blocked. |
| iCloud quota full | Writes succeed locally; "Saved on this iPhone, waiting to upload"; after 2 days the quota line. |
| Evicted (placeholder) old backups | Listed by metadata; never downloaded to delete; a manifest that can't be read → not a candidate. |
| Restore of a folder still uploading / half-downloaded | Refused as incomplete (B11). |
| Disk nearly full | Space floor → `noSpace`; earlier backups untouched. |
| Two backups the same minute | `-2` suffix; the newest of the day is the daily. |
| Clock set back / travel | Order by `sequence`; clock > 1 day behind the newest → pruning suspended with its line. |
| Nothing changed for weeks | "Up to date" each day of use (if the last folder still passes); no new folders; no pruning. |
| Erase / Restore (AB2) | A new pinned backup first, always; afterwards normal; the shrink guard also pins the last full one (types → 0). |
| Clear sample data / sample loaded | Never in backups or CSVs; no new backup for sample-only changes. |
| Log Expense intent while the app is not on screen | Captured at the next leave/return. |
| Store refused (GR-13) | No run. |
| Older build installed over | No runs; keys left alone. |
| Restored onto a new phone | Keychain id not restored → new id; bookmark likely needs re-picking; old folders "From another iPhone or an earlier setup"; newer-backup notice if they are newer than the restored data. |
| Two phones writing to one folder | Separate ids and 4-hex name tags; each prunes only its own current lineage. |
| User wants to keep one backup forever | Rename it or move it out (N11) → no longer the app's; listed "Saved by you". |
| USB drive unplugged most days | `folderUnreachable`; Dashboard line after 3 days. |
| A symlink or a file named like a backup | Never deleted, never followed. |
| CSV cell beginning with `=`, `+`, `-`, `@` | As today's export (Q-14, revisit trigger there). |

## 12. Open questions — resolved (decisions in §15)

1. **Q-1 Due rule** — calendar day + changed + B12 up-to-date check. **Decided** (D-2).
2. **Q-2 BGTaskScheduler** — not in AB1–AB3. **Decided** (D-3); revisit in AB-31.
3. **Q-3 Receipts in every backup** — yes, self-contained. **Decided** (D-6); ask the user for their
   receipt count after a month; past ~300 MB per backup, specify a receipt pool (Restore change) or a
   "keep fewer" choice.
4. **Q-4 Retention + shrink guard** — 7 + 4, pins, floor of 7, shrink per type by missing ids (≥ 10 %
   of a type, ≥ 20 transactions, > 0 → 0 always, unreadable A), 60-day pin. **Decided** (B7, B9).
5. **Q-5 Encryption** — no (a forgotten password is the loss we prevent); `PRIVACY.md` mentions
   Apple's encryption and Advanced Data Protection. **Decided** (recommendation).
6. **Q-6 Accounts CSV also in Import/Export** — yes, AB3. **Decided** (recommendation).
7. **Q-7 `.xlsx`** — no; CSV opens in Excel. **Decided**.
8. **Q-8 Backup before Restore / Erase** — yes, **always**, pinned, with B8/N7. **Decided**.
9. **Q-9 Device id** — Keychain, this device only, add-only (N4) + lineage rules (B6). **Decided**.
10. **Q-10 Dashboard line dismissible** — no. **Decided** (recommendation).
11. **Q-11 USB / server** — allowed with the line, not recommended. **Decided** (recommendation).
12. **Q-12 Home of the section** — Settings + Import/Export footer line. **Decided** (recommendation).
13. **Q-13 HANDOFF "back up before every new build"** — keep, worded "Check Settings → Automatic
    Backup says 'today'; if not, tap Back up now." **Decided** (recommendation).
14. **Q-14 CSV formula injection** — no change now (export → import must stay exact; the data is the
    user's own). **Revisit (N10)** when a real file the user imports has a description starting with
    `=`, `+`, `-` or `@`, or before any App Store release — whichever comes first; the decision then
    is whether exports quote such cells with a leading `'` and the importer strips it (a pinned
    format change). **Decided** (recommendation + revisit trigger).
15. **Q-15 Manual transactions export sample rows** — yes, one export scope (AB-8); `PRIVACY.md`
    becomes true. **Decided**.
16. **Q-16 Order** — AB1 right after A3 + fixture v0.7, before A4/I3; AB1 includes B1, B3, B6, B10.
    **Decided**.

## 13. Sources (author's knowledge; not fetched in this session — verify the (U) items on device)

- Apple, `UIApplication.beginBackgroundTask(withName:expirationHandler:)`,
  `backgroundTimeRemaining`, `isProtectedDataAvailable` — developer.apple.com/documentation/uikit
- Apple, Background Tasks framework (`BGTaskScheduler`, `BGAppRefreshTaskRequest`,
  `BGProcessingTaskRequest`, iOS 26 `BGContinuedProcessingTask`); WWDC 2019 "Advances in App
  Background Execution"
- Apple, "Providing access to directories" (folder picker, bookmarks, security scope)
- Apple, `URL.bookmarkData(…)`, `URL(resolvingBookmarkData:…)`, `NSFileCoordinator` / "The Role of
  File Coordinators and Presenters", `FileManager.trashItem(at:resultingItemURL:)`
- Apple, `URLResourceKey` (`ubiquitousItemIsUploadedKey`, `…IsUploadingKey`, `…UploadingErrorKey`,
  `…DownloadingStatusKey`, `…IsSharedKey`, `fileResourceIdentifierKey`, `documentIdentifierKey`,
  `contentModificationDateKey`, `volumeAvailableCapacityForImportantUsageKey`)
- Apple, Keychain Services (`SecItemAdd`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`,
  `kSecAttrSynchronizable`)
- Apple Platform Security guide, "Data Protection classes"; Apple Support, "iCloud data security
  overview", "Advanced Data Protection for iCloud"
- Repo: `BackupService.swift`, `ExportDocuments.swift`, `ImportExportView.swift`, `SettingsView.swift`,
  `FinanceTrackerApp.swift`, `ReceiptStore.swift`, `Records.swift` (`fetchOrCreate`),
  `ValuesImportService.swift`, `scripts/verify.sh`, `project.yml`, `GUARDRAILS.md`, `DATA_FORMAT.md`,
  `PRIVACY.md`.

ARCC was not queried (MCP server unavailable in this session); standard practice applied: least
privilege (one folder, chosen by the user), deny-by-default deletion, no data leaves except by the
user's own folder choice, no claims the app can't verify.

## 14. Decisions summary (log in `PRODUCT.md` when AB1 is built)

D-1…D-17 (§4), the retention rules (§5.4), the Restore changes (§5.7), the copy (§5.5–5.6), and the
resolved questions (§12). AB1 = AB-1…AB-20, AB-23, AB-28, AB-32…AB-36 with AB-GR-1…5, 8…12, 15…21;
AB2 = AB-21, -22, -24…-27, -37 with AB-GR-6, -7, -13, -14; AB3 = AB-29…-31.

## 15. Lead PM review — 2026-11-03 (one revision round)

**Accepted disagreements with the brief, with reasons:**
- Due = data changed + no good backup today (calendar day), not 24 h: 24 h skips days and doesn't
  match daily retention or "today 9:14".
- No BGTaskScheduler: data changes only while the app runs; background tasks often run locked
  (receipts unreadable); a background launch path is new risk for little value.
- Strict ownership (identity and content), not name + marker: a renamed copy, a manual backup, a
  folder the user added to, or another phone's backup must never be deleted.
- Device id in the Keychain, this device only: UserDefaults migrates with a device restore and would
  merge two phones' lineages.
- Receipts in every backup: every folder restores on its own with the existing Restore.
- CSV, not `.xlsx`: Excel opens CSV; `.xlsx` needs a ZIP writer the app doesn't have.

**Open questions:** Q-8 yes, with B8 (always a new pinned backup). Q-9 Keychain, with N4 and B6. Q-4
per Guardrails B7. Q-15 yes — one export scope, `PRIVACY.md` becomes true. Q-16 yes — AB1 right
after A3 + fixture v0.7, before A4/I3, and AB1 includes B1, B3, B6, B10. Other questions: the feature
PM's recommendations.

**Guardrails pre-build findings — all accepted, written in:**

| # | Finding | Where |
|---|---|---|
| B1 | Temp-folder claim `inprogress.json` {format, installId, runId, createdAt}, first write; a temp folder is ours only if its name holds the runId, the claim holds this installId and it holds only run files; cleanup of our leftovers moves into AB1 as its only delete path. **Chosen: one fresh temp folder per run** (not one resumable folder per install) — never reuses bytes of an interrupted run and has a single cleanup rule. | D-4, D-11, §5.2 (5, 9), §5.3, AB-23, AB-GR-21 |
| B2 | Snapshot consistency: save counter before/after, any save → discard and retry; verify checks every reference resolves (tightened: or was equally dangling in the store, since real data has deleted-category references). | §5.2 (3, 6), AB-6, AB-GR-16 |
| B3 | Restorable at real size: streaming verify; Restore stages receipts file to file (Restore change, own GR-3 review); 2,000 × 0.7 MB within baseline + 150 MB; manifest hash from the source bytes as read. In AB1. | D-7, §5.2, §5.7, AB-34, AB-35, AB-GR-18 |
| B4 | Locked → interrupted, retry; read error while unlocked on 2 runs → write anyway, list `unreadable`, show date and payee. | D-8, AB-10, AB-GR-5, §5.6 |
| B5 | Ownership by content: sizes = manifest, modification date ≤ createdAt + 1 h; re-check inside `.forDeleting`; §5.4 aligned. | D-5, §5.4, AB-22, AB-GR-6 |
| B6 | Lineage: sequence = max(own, stored) + 1; conflicts → new installId, old lineage never pruned; newer backup notice with Restore. In AB1. | D-14, §5.2 (2), AB-32, AB-GR-17 |
| B7 | Shrink guard per type by missing ids; unreadable A → pin; > 0 → 0 always; 60-day pin, "Kept until <date>". | D-10, §5.4, AB-37, AB-GR-7 |
| B8 | Before Restore/Erase always a new pinned backup. | D-9, §5.7, AB-24, AB-GR-14 |
| B9 | ≤ 5 deletes per run and per local day; floor of 7 verified own folders; suspended pruning line. | §5.4, AB-21, AB-GR-7 |
| B10 | Space floor max(1 GB, 10 %) after the write; upload status in AB1; "Saved on this iPhone, waiting to upload" until uploaded; no report → no off-phone claim. | D-17, §5.2 (4, 11), §5.5, AB-18, AB-28, AB-GR-19 |
| B11 | Restore refuses incomplete folders (listed files and sizes; inprogress names; claim without manifest). | §5.7, AB-33, AB-GR-20 |
| B12 | "Up to date" only if the last good folder still passes the size check in the same chosen folder (identity in `lastGood`). | D-2, §5.1, AB-5, §9 |
| N1 | Background context autosave off, never saved; insert-free build; case with no settings row. | §5.2 (3), AB-GR-1 |
| N2 | Start in the background only if the estimate fits `backgroundTimeRemaining`. | D-1, §5.1, AB-5 |
| N3 | Placeholders: coordinated read of `backup-info.json` only; never download to delete; prefer `trashItem`. | §5.2 (2), §5.4, AB-GR-6 |
| N4 | Keychain `SecItemAdd` only, synchronizable false; verify.sh bans `SecItemDelete`/`SecItemUpdate`. | D-13, §9, AB-GR-9 |
| N5 | 4 hex of installId in folder names; guards per installId. | §5.2 (7), §5.3, §5.4, AB-GR-6 |
| N6 | Full hash re-check after "killed after rename". | §11, AB-GR-17 |
| N7 | Before-restore backup under Restore's gate token; Cancel default in "Restore anyway?"; with auto backup off offer "Back up everything… first". | §5.7, AB-16, AB-24, AB-GR-14 |
| N8 | Privacy wording lines (no off-phone claim without a report; the id; keep forever). | §5.5 |
| N9 | Store counts − sample exclusions = document counts, and the decoded document equals the snapshot. | D-7, §5.2 (6), AB-GR-3 |
| N10 | Q-14 revisit with a trigger. | §12 Q-14 |
| N11 | Tell the user how to keep a backup forever: rename it or move it out. | §5.5, §5.6, AB-36 |

Every new AB-GR (16–21) has its negative control in §8.
