# PM plan — My Private Tally hands-off experiment

Goal: build the full app (spec Phase 1 + 2, Phase 3 internal parts) hands-off as PM; workers do the
code. User is evaluating autonomy + reliability. Decide on user's behalf; tenets win; Monarch = UX tiebreaker.
Repo: /home/shashaas/workplace/PersonalFinanceTracker (local git, branch main). Contract: docs/ARCHITECTURE.md.

## Decisions log
- 2026-10-05 Amazon project but no Brazil package yet (creating one = shared write, needs user). Local git repo; promote later.
- Scope: Phase 1+2 fully; Phase 3 = docs/tests/verify script only. Open-source publish + TestFlight = human gates.
- No test env (user said OK). Verification = swift test on Linux core + swiftc -parse on app files + independent API review.
- XcodeGen project.yml (globbed sources) instead of hand-written pbxproj.
- iOS 17, Swift 5 mode, zero deps, Decimal money, backup = folder (no zip).
- Swift Linux toolchain installed under ~/tools/swift (durable, outside scratch).

## Backlog / batches (max 3 parallel; disjoint file ownership)
- B1: [W1] toolchain + core Domain/Balances/Budgets/Recurrence + tests · [W2] project.yml + Persistence + App shell + Accounts + Categories + seeding
- B2: [W3] core Search/Reports/ImportExport/Receipts parser + tests · [W4] Entry + Transactions list/edit/delete + Dashboard · [W5] Recurring + Budgets screens
- B3: [W6] Reports (Swift Charts) + Search UI · [W7] Receipts capture/OCR/confirm flow + ReceiptStore · [W8] Import/Export/Backup UI + Settings + AppLock
- B4: [R1] independent fresh-context API review of all App/ files vs Apple docs → fixes · [W9] docs (README, DATA_FORMAT, PRIVACY, HANDOFF checklist) + scripts/verify-linux.sh full pass
- Done = verify-linux.sh green, review findings closed, HANDOFF.md ready, report to user.

## Integration notes (carry into every app worker brief)
- NAME CLASH: SwiftUI has its own `Transaction` type. Any app file importing SwiftUI + FinanceCore must
  write `FinanceCore.Transaction` and `FinanceCore.Category` fully qualified (ObjectiveC also has Category). FinanceCore must never declare a type named FinanceCore.
- Recurrence: engine never mutates rules; app must set rule.lastProcessedDate = asOf after saving generated txns (W5).
- Core API (W1): `Balances.balance/balances/netWorth/monthSummary`, `BudgetCalculator(calendar:)` + `BudgetStatus`,
  `RecurrenceEngine(calendar:)` .occurrences(of:in:) .dueItems(_:asOf:) .transactionsToGenerate(_:existing:asOf:) .upcoming(_:from:days:),
  `Validation.errors/isValid`.

## Status
- B1 dispatched 2026-10-05 23:2x UTC.
- W1 DONE 23:2x: Swift 6.3.3 at ~/tools/swift; FinanceCore 46/46 tests green (PM re-ran). W2 still running.
- W2 DONE 23:30: project.yml, SwiftData records (UUID FKs, frequency stored as JSON, receipt as 4 cols, CloudKit-ready defaults), seeder (+Income parent), tabs/More, Accounts + Categories CRUD (archive-only). 24 app files parse clean.
- W2 rules for later app workers: RootView owns each tab's NavigationStack (tab screens must NOT add one; sheets do); TransactionEntryView keeps a no-arg init; new @Model types only via PersistenceController.modelTypes; AppSettingsRecord holds seeded flag, currency, app-lock, last-used account/category.
- PM: added scripts/verify-linux.sh (sets TMPDIR to .build/tmp because session scratch can vanish). B1 committed. B2 dispatched.
- B2 DONE 23:47: W3 core Search/Reports/ImportExport(CSV native/Monarch/Mint, BackupCodec)/ReceiptParser/MerchantSuggester (101 tests green). W4 Entry (EntryPrefill hook) + Transactions list/detail + Dashboard. W5 Recurring list/editor + RecurringProcessor (launch+foreground hook; remind items advance oldest-first) + Budgets. verify GREEN, 36 app files. W4/W5 suggester calls match W3 API.
- Open hooks: TransactionListView searchText (B3 W6); receipt preview + receipt-file delete TODOs in Transactions list/detail (B3 W7 / PM).
- Mac risk list for review (B4): sheet autofocus via asyncAfter, keyboard toolbar in sheet, Picker UUID? tags, dismiss()+delete in detail, Scene.onChange scenePhase in App, sheet(item:) on @Model, ContentUnavailableView builders.
- B3 DONE 23:57: W6 Reports (5 charts) + search wiring/help; W7 ReceiptStore/OCRService/capture->confirm flow, thumbnails, receipt-file deletes; W8 CSV import(preview)/export, folder backup/restore (BackupService), Settings, AppLock overlay. 48 app files, 7.5k lines, verify GREEN, no TODOs left, no duplicate type names. Committed 20763c4.
- B4a dispatched: 3 independent fresh-context compile reviewers (R1 infra/persistence/services/settings/import, R2 entry/transactions/dashboard/recurring/budgets, R3 reports/search/receipts/tests/project.yml) — review AND fix own disjoint sets, report cross-set issues. Then B4b: PM applies cross-set fixes; W9 docs (README, DATA_FORMAT, PRIVACY, HANDOFF).
- B4a DONE 00:08: 3 reviewers fixed ~10 compile errors (all actor-isolation under Xcode 15/iOS 17 SDK: @MainActor services called from nonisolated view helpers -> services de-isolated, views @MainActor), 4 runtime crashes (deleted-model reads after sheet dismiss/restore/erase -> captured ids + RootView .id(dataGeneration) reset on financeDataReplaced; tests without container), 3 behavior bugs. No FinanceCore access gaps. Remaining known: detail views should guard record.isDeleted for deletes made elsewhere; AppIcon artwork missing; minor picker/AmountField cosmetics.
- Decision: R1 and R2 approaches combine safely (views main-actor, services nonisolated; Swift 5 mode).
- B4b DONE 00:20: W9 isGone deleted-model guard on all record-holding screens; README, DATA_FORMAT, PRIVACY (network grep: zero URLSession/URLRequest/Network/http in App+Packages, PM re-checked), HANDOFF (14-item Mac risk list + 12-step smoke test), ARCHITECTURE as-built notes. verify GREEN.
- PROJECT COMPLETE (Linux-verifiable scope) 00:20 UTC. Elapsed ~67 min, 12 subagents, 0 user inputs. Next = human with a Mac follows docs/HANDOFF.md.

## Phase 2 of the experiment (2026-10-06 00:32): keep building on v0.1.0 until user is satisfied
User: v0.1.0 tagged + shared (zip/bundle in /home/shashaas/workplace/pft-share) for a human tester. Keep building autonomously.
Stopping rule (PM decision): finish this backlog + a clean second review, then pause until tester feedback arrives (that is the
only signal I cannot generate). Tester build errors pre-empt everything.
Priorities (tenets first, Monarch for UX): tester-readiness > Monarch signature features that fit local-only > quality passes.
- B5: [W10] core RecurringDetector (detect likely subscriptions/bills from history, Monarch signature), SampleData generator (realistic 6 months),
      MonthComparison (vs last month / vs avg) + tests · [W11] app: first-run onboarding (currency, first account+opening balance, optional sample data),
      Settings 'Load sample data / clear sample data', recurring suggestions UI ('We found N likely recurring'), bill calendar (month grid) in Recurring ·
      [W12] app: transaction 'needs review' flag for OCR/auto-created/imported txns + Review queue + dashboard card + list filter (Monarch review flow)
- B6: [W13] accessibility (VoiceOver labels, Dynamic Type, contrast, reduce motion) + perf (cached snapshots instead of remapping per render) across all features — serialized alone (touches everything)
- B7: [W14] App Intents 'Add expense' shortcut + Spotlight-free quick add; [W15] app unit tests for BackupService round-trip, CSV import commit, AppLock gating logic
- B8: second independent compile review (3 reviewers, fresh) + docs refresh (HANDOFF risk list, README features) -> tag v0.2.0, report.
- B5 DONE 00:45: W10 RecurringDetector/SampleData/MonthComparison (+v0.1 backup back-compat test), 131 tests. W11 onboarding (@AppStorage gate), SampleDataService load/clear (isSample), recurring Suggested section + dismiss, bill calendar. W12 review queue, needsReview on recurring auto-create + CSV import, list dot/swipe/filter, dashboard review + vs-last-month cards. 55 app files GREEN; W11/W12 calls match W10 API (PM checked).
- Risk list additions for HANDOFF: unverified SF Symbols (checkmark.circle.badge.questionmark etc.; missing symbol = blank, not crash), leading+trailing swipeActions, segmented Picker in List section with .searchable, Decimal.formatted(.percent).
- W14 DONE 00:51: LogExpenseIntent + FinanceShortcuts (QuickExpenseLogger testable). Gap: intent makes its own ModelContainer, so a running app's @Query won't see the row. PM FIX after W13 lands (W13 owns App struct now): add `PersistenceController.shared` single container used by both FinanceTrackerApp and the intent; intent inserts via shared.mainContext on @MainActor so @Query updates live. Do NOT rebuild stacks on every foreground (loses nav state).
- W15 DONE 00:54: BackupService/CSV commit/SampleData/RecurringProcessor tests. Bugs found -> FIX WAVE after W13 (decisions):
  (a) restore not atomic: stage receipts into a temp dir + validate BEFORE replacing records; swap dirs last; message must be truthful.
  (b) sample flag lost in backups -> DECISION: backups EXCLUDE isSample records (sample data is not user data); document in DATA_FORMAT.
  (c) duplicate "Cash" account with sample data -> SampleDataService reuses an existing non-sample account with same name+type (remap ids).
  (d) extract CSV commit into Services/CSVImportService.commit(_:context:) and point the test at it (remove copied logic).
  (e) PersistenceController.shared container for App + LogExpenseIntent (see W14 note).
  (f) minor, accepted: budget createdAt not in backup.
- W13 DONE 00:57: VoiceOver/Dynamic Type/non-color status across screens; snapshot caching in Dashboard/Transactions/Reports/Budgets. 61 files GREEN.
  (g) WITHDRAWN after PM read RenderCache.swift: it is a reference-type memo held in @State, mutating its internals does not modify state during update - valid. Remaining nit: cache keys for time-relative views (dashboard "this month", upcoming bills, budgets current month) must include the current day, else stale across midnight.
- W16 fix wave DONE 01:04: (a) staged restore (Receipts-restore-<uuid>, records built first, truthful errors) (b) backup excludes sample (DATA_FORMAT updated) (c) sample reuses user's same-name account (d) Services/CSVImportService + tests use it (e) PersistenceController.shared for App + intent (g) day-keyed caches. 62 files GREEN. Committed. Next: B8 fresh review.
- B8 review DONE 01:16: R4 3 behavior bugs (app lock overlay now a separate window covering sheets = security fix; shared container no longer caches a failed open; shortcut no longer rolls back app's unsaved edits). R5 5 compile errors (nonisolated helpers building @MainActor views; asyncAfter writing FocusState), 2 runtime bugs (delete dialogs read state cleared before action -> confirmationDialog presenting:), review-flag logic, 2 unverified SF Symbols replaced. R6 receipts/reports/tests/project.yml clean; removed type-level @MainActor on receipt views. GREEN.
- Pattern: actor isolation is the #1 recurring compile-risk class (found in both review rounds). Keep it top of HANDOFF risk list.
- W17 docs refresh DONE 01:29 (README What's new, HANDOFF actor-isolation-first risk list + extended smoke test, As-built notes, PRIVACY network grep = no matches). Tagged v0.2.0; zip + bundle in /home/shashaas/workplace/pft-share. ITERATION 2 COMPLETE. Paused for tester feedback (only signal PM cannot generate).
