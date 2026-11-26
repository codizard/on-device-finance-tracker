#!/bin/bash
# The full gate on a Mac. Run before every commit / sign-off.
#   scripts/verify.sh          # everything
#   scripts/verify.sh --fast   # skip UI tests
# Steps: tenet check (no network APIs) -> FinanceCore tests -> app build + unit tests -> UI tests.
# Logs: .build/verify-*.log. Exit code non-zero on the first failing step.
set -uo pipefail
cd "$(dirname "$0")/.."
SIM_NAME="${SIM_NAME:-iPhone 16}"
mkdir -p .build

step() { printf '\n== %s\n' "$1"; }

step "Tenets: no networking, analytics or third-party code"
# Any of these in app/core sources would break "no network calls / no SDKs" (PRIVACY.md).
# Comment lines are ignored (docs may mention what is deliberately NOT used). The one URL allowed
# below is a user-initiated link to the public privacy policy; the app itself makes no request.
if grep -rnE 'URLSession|URLRequest|import Network|NWConnection|https?://|import CloudKit|cloudKitDatabase: *\.(private|automatic)|import Firebase|import Alamofire' \
     App/Sources Packages/FinanceCore/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vF 'https://codizard.github.io/finance-tracker-privacy/'; then
  echo "FAIL: networking or third-party API found above"; exit 1
fi
if grep -nE '^\s*(url|github|exact|from):' project.yml Packages/FinanceCore/Package.swift 2>/dev/null; then
  echo "FAIL: remote package dependency"; exit 1
fi
echo "ok"

step "Guardrail G5: file deletion only where allow-listed"
# Deleting files loses receipts or backups (GR-7, GR-3). Only these files may call removeItem:
#   App/Sources/Services/ReceiptStore.swift  - the private delete behind deleteUnreferenced (GR-7)
#   App/Sources/Services/BackupService.swift - restore staging/swap and erase (GR-3)
#   App/Sources/Services/ImportInbox.swift   - the copy iOS put in Documents/Inbox for "Open in…" /
#     AirDrop / Mail, after it was read, and launch leftovers (IMP-3, IMP-GR-8): ONE removeItem, in
#     deleteCopy, only after isCopy (a regular file that is a direct child of the standardised Inbox)
# Anywhere else, go through ReceiptStore.deleteUnreferenced, or add the file here with a reason.
# Also trashing, replacing, C remove() and overwriting a file (writes belong to the same two files).
if grep -rnE 'trashItem|replaceItem|removeItem|removeFile|unlink\(|rmdir|[^.a-zA-Z]remove\([^)]|\.write\(to:' \
     App/Sources Packages/FinanceCore/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Services/(ReceiptStore|BackupService)\.swift:' \
     | grep -vE '^App/Sources/Services/ImportInbox\.swift:[0-9]+: +try FileManager\.default\.removeItem\(at: url\.standardizedFileURL\)$'; then
  echo "FAIL: file deletion outside the allow-list (see above)"; exit 1
fi
# IMP-GR-8 seatbelt: ImportInbox deletes in exactly one place, inside deleteCopy, behind the isCopy
# guard; nothing in it trashes, replaces, writes or deletes another way; isCopy never follows links
# (`attributesOfItem`, no `resolvingSymlinks` on the file).
INBOX=App/Sources/Services/ImportInbox.swift
[ -f "$INBOX" ] || { echo "FAIL: $INBOX missing (IMP-GR-8)"; exit 1; }
if [ "$(grep -vE '^[[:space:]]*//' "$INBOX" | grep -cE 'removeItem|trashItem|replaceItem|unlink|rmdir|\.write\(to:|moveItem')" -ne 1 ] \
   || ! awk '/static func deleteCopy\(/{f=1} f&&/guard let inbox = folder\(documents: documents\), isCopy\(url, inbox: inbox\) else \{ return false \}/{g=1} f&&/removeItem/{print (g?"ok":"bad"); exit}' "$INBOX" | grep -qx ok \
   || grep -vE '^[[:space:]]*//' "$INBOX" | grep -qE 'resolvingSymlinks|realpath|enumerator\(|subpathsOfDirectory|contentsOfDirectory\(at:'; then
  echo "FAIL: $INBOX may delete only a regular direct child of Documents/Inbox, once, in deleteCopy after isCopy (IMP-GR-8)"; exit 1
fi
# Recorded account values (portfolio P1, PORT-GR-11): only these files may delete records in a file
# that names ValuationRecord — ValuationService (the user's delete, by id), BackupService (restore /
# erase: every record) and SampleDataService (flagged sample values only). Any word "delete" counts
# (`ctx.delete(`, `.forEach(x.delete)`, a bare `delete(` in an extension), except the service call
# `ValuationService.delete(` and comments. Files that delete OTHER records must not name ValuationRecord.
for f in $(grep -rlE 'ValuationRecord' App/Sources); do
  case "$f" in
    App/Sources/Services/ValuationService.swift|App/Sources/Services/BackupService.swift|App/Sources/Services/SampleDataService.swift) ;;
    *) if grep -nwE 'delete' "$f" | grep -vE '^[0-9]+: *//' | sed -E 's/ValuationService\.delete\(//g' | grep -wE 'delete'; then
         echo "FAIL: $f names ValuationRecord and deletes (use ValuationService)"; exit 1; fi ;;
  esac
done
# Holdings (portfolio P2, P2-GR-12): the same rule for files that name HoldingRecord. Holdings are
# deleted only with their value (ValuationService.delete), by a positions re-import of their value's
# day (PositionsImportService, exactly the plan's ids), by restore / erase (BackupService) and by
# Clear sample data (SampleDataService, flagged only). Orphan holdings are never swept.
for f in $(grep -rlE 'HoldingRecord' App/Sources); do
  case "$f" in
    App/Sources/Services/ValuationService.swift|App/Sources/Services/PositionsImportService.swift|App/Sources/Services/BackupService.swift|App/Sources/Services/SampleDataService.swift) ;;
    *) if grep -nwE 'delete' "$f" | grep -vE '^[0-9]+: *//' | sed -E 's/ValuationService\.delete\(//g' | grep -wE 'delete'; then
         echo "FAIL: $f names HoldingRecord and deletes (holdings go only with their value or a re-import)"; exit 1; fi ;;
  esac
done
# Store generation marker (GR-13): only PersistenceController reads or writes the app's
# `storeGeneration` key; nothing may remove or reset it (an older build would then strip a newer store).
if grep -rnE 'storeGenerationKey|"storeGeneration"|removePersistentDomain|resetStandardUserDefaults' App/Sources \
     | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Persistence/PersistenceController\.swift:' \
     | grep -vE '^App/Sources/App/LaunchOptions\.swift:[0-9]+: *defaults\.set\(99, forKey: PersistenceController\.storeGenerationKey\)'; then
  # (allow-listed: the DEBUG -UITestNewerStore hook writes 99 into its OWN throwaway suite, never .standard)
  echo "FAIL: storeGeneration marker used outside PersistenceController (GR-13)"; exit 1
fi
# The DEBUG hook may only write into its own throwaway suite, never the app's own defaults.
HOOK=$(awk '/static var simulatedNewerStore/,/^    }$/' App/Sources/App/LaunchOptions.swift | grep -vE '^[[:space:]]*//')
if echo "$HOOK" | grep -nE 'UserDefaults\.standard|\.standard\b|UserDefaults[[:space:]]*(\.init)?[[:space:]]*\([[:space:]]*\)' \
   || ! echo "$HOOK" | grep -q 'UserDefaults(suiteName: "com.codizard.financetracker.UITestNewerStore")'; then
  echo "FAIL: the -UITestNewerStore hook must use only its own suite (GR-13)"; exit 1
fi
# Only PersistenceController opens a store (`shared` runs the GR-13 check); in-memory containers
# (`makeInMemoryContainer`) are fine anywhere.
if grep -rnE 'ModelContainer[[:space:]]*(\.init)?[[:space:]]*\(|openUncheckedForTests[[:space:]]*\(' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Persistence/PersistenceController\.swift:'; then
  echo "FAIL: a store opened outside PersistenceController (skips the GR-13 generation check)"; exit 1
fi
# Dashboard layout (DASH-11, GR-9): only the editor writes `dashboardLayout`, on a user action. Readers
# never assign or bind it (a value this build can't read must stay until the user chooses). The only
# other use is the in-memory test reset in LaunchOptions.prepareDefaults().
if grep -rnE 'layoutJSON[[:space:]]*=[^=]|\$layoutJSON|DashboardLayoutStore\.key|"dashboardLayout"' App/Sources \
     | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Features/Dashboard/DashboardEditView\.swift:' \
     | grep -vE '^App/Sources/Features/Dashboard/DashboardView\.swift:[0-9]+: *@AppStorage\(DashboardLayoutStore\.key\) private var layoutJSON: String\?$' \
     | grep -vE '^App/Sources/App/LaunchOptions\.swift:[0-9]+: *UserDefaults\.standard\.removeObject\(forKey: DashboardLayoutStore\.key\)$'; then
  echo "FAIL: dashboardLayout written outside DashboardEditView (DASH-11: never rewritten on read)"; exit 1
fi
# IMP-GR-15: every write to a stored transaction goes through TransactionRecord.apply(now:_:), which
# moves updatedAt (Undo of an import keeps every row whose updatedAt moved). Enforced by the compiler:
# every stored property is `private(set)`, so a direct `record.categoryId = …` anywhere else fails
# the build. Here: none of them may lose `private(set)`, and `apply` is the only writer function.
TRF=App/Sources/Persistence/TransactionRecord.swift
[ -f "$TRF" ] || { echo "FAIL: $TRF missing (IMP-GR-15: TransactionRecord lives alone in its file)"; exit 1; }
# The whole class body (not just up to the first init): every stored property is `private(set) var`.
TR_PROPS=$(awk '/^final class TransactionRecord/{f=1;next} f&&/^}/{exit} f' "$TRF" | grep -E '^    [^ /]')
if [ -z "$TR_PROPS" ] || echo "$TR_PROPS" | grep -E '^    (@[A-Za-z]+ +)*((public|internal|fileprivate|open|private) +)?(var|let) ' \
     | grep -vE '^    private\(set\) var '; then
  echo "FAIL: a TransactionRecord stored property is not private(set) (IMP-GR-15: writes go through apply(now:))"; exit 1
fi
if [ "$(echo "$TR_PROPS" | grep -cE '^    private\(set\) var ')" -lt 18 ]; then
  echo "FAIL: TransactionRecord's stored properties not found as private(set) (IMP-GR-15)"; exit 1
fi
# In that file, outside `init(` and `func apply(` (4-space blocks): no assignment to a stored property
# with ANY receiver (`amount =`, `self.amount =`, `$0.amount =`, `x.amount +=`), and none of the ways to
# reach a private(set) property indirectly: key-path literals (`\.x`, `\TransactionRecord.x`), `keyPath:`,
# `subscript`, `WritableKeyPath`, `static let`/`static var`, closure literals. `apply` is the only
# function; no other type shares the file. (A seatbelt against accidents — the per-path tests in
# TransactionEditingTests / ImportServiceTests are the proof.)
PROPS=$(echo "$TR_PROPS" | sed -nE 's/^    private\(set\) var ([A-Za-z]+).*/\1/p' | paste -sd'|' -)
if awk -v props="$PROPS" '
     /^    (convenience )?init\(/ || /^    func apply\(/ {inblock=1}
     inblock && /^    }$/ {inblock=0; next}
     inblock || /^[[:space:]]*\/\// {next}
     $0 ~ "(^|[^A-Za-z0-9_])(" props ")[[:space:]]*[-+*/]?=[^=]" ||
     /\\[A-Za-z_]*\./ || /keyPath:/ || /subscript/ || /WritableKeyPath/ || /static[[:space:]]+(let|var)/ ||
     /=[[:space:]]*\{/ || /\{[[:space:]]*\$[0-9]/ || /\{[^}]*[[:space:]]in([[:space:]]|$)/ {print FILENAME":"FNR": "$0; bad=1}
     END {exit !bad}' "$TRF" \
   || [ "$(grep -cE '^[[:space:]]*(static |mutating |private |fileprivate )*func ' "$TRF")" -ne 1 ] \
   || [ "$(grep -cE '^(final )?class |^struct |^enum ' "$TRF")" -ne 1 ]; then
  echo "FAIL: $TRF writes a stored property outside init/apply, or has another function, type or indirect writer (IMP-GR-15)"; exit 1
fi
# SwiftData's KVC-style writer and the backing data bypass private(set) and updatedAt: the bare words
# are banned anywhere in the app (any spacing, backticks, line breaks; comments excepted).
if grep -rnE '(^|[^A-Za-z0-9_])(setValue|persistentBackingData|_\$backingData)([^A-Za-z0-9_]|$)' App/Sources \
     | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: setValue / persistentBackingData / _\$backingData bypass the one write path (IMP-GR-15)"; exit 1
fi
if grep -rnE 'func apply\(now' App/Sources | grep -vE "^$TRF:" \
   || grep -rnE '(fileprivate|internal|public)\(set\)' "$TRF"; then
  echo "FAIL: a second transaction write path or a widened setter (IMP-GR-15)"; exit 1
fi
# IMP-GR-5 (G5 allow-list): an import deletes records only in ImportService.undo (IMP-30: exactly the
# unchanged rows of the last import, created accounts/categories nothing else uses). The import flow's
# views and the editing service delete nothing.
if awk '/static func undo\(/{u=1} /^    static func /&&!/static func undo\(/{u=0} !u&&/[.[:space:]]delete\(/&&!/^[[:space:]]*\/\//{print FILENAME":"FNR": "$0; bad=1} END{exit !bad}' \
     App/Sources/Services/ImportService.swift \
   || grep -nE '[.[:space:]]delete\(' App/Sources/Features/ImportExport/ImportFlow.swift App/Sources/Features/ImportExport/ImportPreviewView.swift \
        App/Sources/Features/ImportExport/IncomingImport.swift App/Sources/Services/ImportInbox.swift \
        App/Sources/Services/TransactionEditing.swift | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: import records deleted outside ImportService.undo (IMP-GR-5)"; exit 1
fi
echo "ok"

step "Theme: app-owned colours come from ThemePalette (THEME-5)"
# Views use Theme.positive/.negative/.warning/.info/.accent…, never system colour literals, so every
# colour meets the contrast targets in every appearance. Shared/Theme.swift is the mapping file.
# Banned: the accent colour, every hued system colour (named, `.x` shorthand, `systemX`), RGB/HSB
# and hex-string literals. Neutrals (.gray, .secondary, .primary, systemBackground) are allowed.
# Prominent buttons must use `.prominentButton()` (white label on the accent's FILL value).
HUES='green|red|orange|blue|yellow|purple|mint|teal|indigo|pink|cyan|brown'
if grep -rnE "Color\.accentColor|[^a-zA-Z_]\.accentColor\b|[^a-zA-Z_]\.($HUES)\b|Color\.($HUES)\b|\bsystem(Green|Red|Orange|Blue|Yellow|Purple|Mint|Teal|Indigo|Pink|Cyan|Brown)\b|\bColor\((red|hue):|UIColor\((red|hue):|financeHex: *\"|borderedProminent" App/Sources \
     | grep -vE '^[^:]+:[0-9]+: *///?' | grep -vE '^App/Sources/Shared/Theme\.swift:'; then
  echo "FAIL: colour literal or bare .borderedProminent outside Shared/Theme.swift (use Theme.* / .prominentButton())"; exit 1
fi
echo "ok"

step "FinanceCore: swift test"
(cd Packages/FinanceCore && swift test > ../../.build/verify-core.log 2>&1)
STATUS=$?
grep -E "Executed [0-9]+ tests" .build/verify-core.log | tail -1
[ $STATUS -eq 0 ] || { echo "FAIL (see .build/verify-core.log)"; exit 1; }

step "Guardrails gate (data safety: GR-1 migration, GR-2 schema tripwire, GR-8 wire formats, GR-9 pinned locations, GR-13 store generation)"
# Named step so a data-safety failure is never lost in the general test output. See docs/GUARDRAILS.md.
# Every guardrail test below must be seen PASSING: a renamed or deleted test fails the gate (an
# -only-testing filter that matches nothing runs 0 tests and exits 0).
GUARDRAIL_TESTS=(
  "MigrationGuardrailTests testEveryReleasedStoreOpensWithEveryRecordIntact"
  "MigrationGuardrailTests testEveryMigratedRecordDecodesWithoutFallbacks"
  "MigrationGuardrailTests testManifestCoversEveryStoredField"
  "MigrationGuardrailTests testLaunchPathOnAnOldStoreOnlyAddsTheDueItems"
  "MigrationGuardrailTests testHouseholdDataReadsAsWritten"
  "SchemaTripwireTests testStoredSchemaIsTheApprovedOne"
  "SchemaTripwireTests testEveryFixtureFolderIsTested"
  "SchemaTripwireTests testNothingReleasedWasRemoved"
  "SchemaTripwireTests testStoreGenerationMatchesTheApprovedSchema"
  "StoreGenerationTests testCurrentGenerationIsPinned"
  "StoreGenerationTests testNewerStoreIsRefusedAndLeftByteIdentical"
  "StoreGenerationTests testUnreadableMarkerIsRefusedAndKept"
  "StoreGenerationTests testMissingOrCurrentGenerationOpensAndRecordsCurrent"
  "StoreGenerationTests testOlderGenerationOpensAndIsRaised"
  "StoreGenerationTests testLogExpenseRefusesNewerStoreAndWritesNothing"
  "StoreGenerationTests testInMemoryStoreSkipsTheCheck"
  "PinnedLocationsTests testStoreFileIsPinned"
  "PinnedLocationsTests testReceiptsFolderIsPinned"
  "PinnedLocationsTests testUserDefaultsKeysArePinned"
  "PinnedLocationsTests testBackupSettingsKeysArePinned"
  "ReceiptFilesGuardrailTests testOnlyUnreferencedFilesAreDeleted"
  "ReceiptFilesGuardrailTests testDeletingATransactionKeepsAnImageAnotherOneUses"
  "ReceiptFilesGuardrailTests testDeletingTheLastUserDeletesTheImage"
  "ReceiptFilesGuardrailTests testEntryFormFlowsLeaveExactlyTheSavedImages"
  "ReceiptFilesGuardrailTests testNamesAreConfinedToTheReceiptsFolder"
  "ReceiptFilesGuardrailTests testClearSampleDataKeepsUserImages"
  "ReceiptFilesGuardrailTests testDeleteBeforeSaveKeepsTheFile"
  "ReceiptFilesGuardrailTests testUnsavedReferenceRemovalThenRollbackKeepsTheFile"
  "ReceiptFilesGuardrailTests testPendingInsertProtectsItsFile"
  "MigrationGuardrailTests testBalancesUnchangedAfterUpgrade"
  "MigrationGuardrailTests testPortfolioDataReadsAsWritten"
  "MigrationGuardrailTests testHoldingsDataReadsAsWritten"
  "PortfolioServiceTests testRecordUpsertsOnePerDayAndRounds"
  "PortfolioServiceTests testRecordRefusesNegativeAndFutureWritingNothing"
  "PortfolioServiceTests testDeleteRemovesExactlyOneById"
  "PortfolioServiceTests testEditRefusesAnotherValuesDay"
  "PortfolioServiceTests testAccountEditsKeepKindAndValues"
  "PortfolioServiceTests testBackupRoundTripsValuesAndReplacesOldOnes"
  "PortfolioServiceTests testSampleValuesScope"
  "PortfolioServiceTests testPrecisionThroughOnDiskStore"
  "PortfolioServiceTests testCreateWritesAccountAndFirstValueTogether"
  "PortfolioServiceTests testFailedRestoreKeepsValues"
  "PortfolioServiceTests testUserValueOnSampleDayIsTheUsers"
  "CSVImportCommitTests testImportLeavesExistingAccountsAndValuesAlone"
  "PositionsImportServiceTests testPreviewWritesNothing"
  "PositionsImportServiceTests testImportChangesOnlyThePlansRecords"
  "PositionsImportServiceTests testFailedSaveWritesNothing"
  "PositionsImportServiceTests testImportIsExactlyOneSave"
  "PositionsImportServiceTests testSameDayReimportReplacesOnlyThatValuesHoldings"
  "PositionsImportServiceTests testExactTextThroughOnDiskStore"
  "PositionsImportServiceTests testHoldingsAddUpToTheValue"
  "PositionsImportServiceTests testBackupRoundTripsHoldingsAndRestoreEraseCoverThem"
  "PositionsImportServiceTests testFailedRestoreKeepsHoldings"
  "PositionsImportServiceTests testDeleteValueTakesItsHoldingsAndOrphansStay"
  "PositionsImportServiceTests testSampleHoldingsScope"
  "PositionsImportServiceTests testStoredKeyIsPresetAndLastFour"
  "PositionsImportServiceTests testUnknownKindKeptThroughAnotherDaysImport"
  "PositionsImportServiceTests testTooLargeFileRefusedBeforeReading"
  "PositionsImportServiceTests testStoreChangedSincePlanIsRefused"
  "ValuesImportServiceTests testValuesPreviewWritesNothing"
  "ValuesImportServiceTests testDifferingValueKeptUnlessChosen"
  "ValuesImportServiceTests testValueWithHoldingsIsNeverReplaced"
  "ValuesImportServiceTests testValuesImportIsExactlyOneSave"
  "ValuesImportServiceTests testValuesFailedSaveWritesNothing"
  "ValuesImportServiceTests testValuesImportChangesOnlyItsRecords"
  "ValuesImportServiceTests testValuesExportImportRoundTripThroughTheStore"
  "ValuesImportServiceTests testCSVExportsLeaveOutSampleRecords"
  "ValuesImportServiceTests testHoldingsCSVKeepsStoredTextExactly"
  "ValuesImportServiceTests testValuesImportNeverChangesYourNote"
  "ValuesImportServiceTests testSkippedNewAccountWritesNothingOfIt"
  "ValuesImportServiceTests testNewAccountCreatedSinceThePreviewRefuses"
  # Preferences this build can't read are not rewritten until the user chooses (§6 rules, DASH-11).
  "PreferencesNotRewrittenTests testUnknownAccentAndAppearanceAreNotRewritten"
  "PreferencesNotRewrittenTests testUndecodableDashboardLayoutIsNotRewritten"
  "PreferencesNotRewrittenTests testLayoutFromANewerBuildIsNotRewrittenOnRead"
  # Import I1a (docs/requirements/IMPORT.md §8): IMP-GR-1…7, 10…12, 15…17 (IMP-GR-8 Inbox is I1b;
  # -9 fuzz, -11 parsing and -13/-14 are the core / existing tests below and above).
  "ImportServiceTests testImportPreviewWritesNothing"
  "ImportServiceTests testImportChangesOnlyThePlansRecords"
  "ImportServiceTests testImportFailedSaveWritesNothing"
  "ImportServiceTests testImportIsExactlyOneSave"
  "ImportServiceTests testSameFileTwiceAddsNothing"
  "ImportServiceTests testUndoRemovesExactlyTheImport"
  "ImportServiceTests testUndoKeepsRenamedAccountAndChangedOpeningBalance"
  "ImportServiceTests testUndoRefusesWhenRowsCantBeToldApart"
  "ImportServiceTests testUndoFailedSaveWritesNothing"
  "ImportServiceTests testKeepTodaysBalanceOffIsByteIdentical"
  "ImportServiceTests testSampleRowsAreNeverMatchedAndClearKeepsImports"
  "ImportServiceTests testImportedAmountsExactThroughOnDiskStore"
  "ImportServiceTests testStalePreviewIsRefused"
  "ImportServiceTests testUndoRecordLifecycle"
  "ImportServiceTests testLookAlikesNeverTouchSavedRows"
  "ImportServiceTests testStoredUndoRecordHoldsNoFileContents"
  "ImportServiceTests testUnreadableUndoRecordIsIgnored"
  "ImportServiceTests testLegacyTransferRowsAreNotAddedAgain"
  "ImportServiceTests testPartialUndoKeepsTodaysBalance"
  "ImportServiceTests testLegacyTransferWithOtherTextIsNotAddedAgain"
  "TransactionEditingTests testEntryFormSaveBumpsUpdatedAt"
  "TransactionEditingTests testReceiptAttachAndRemoveBumpUpdatedAt"
  "TransactionEditingTests testMarkReviewedOneAndAllBumpUpdatedAt"
  "TransactionEditingTests testReviewSwipeBumpsUpdatedAt"
  "TransactionEditingTests testInsertPathsStartUnchanged"
  "TransactionEditingTests testApplyIsTheOnlyWriterAndAlwaysSetsUpdatedAt"
  "CSVImportCommitTests testImportingTheSameFileTwiceReusesAccountsAndAddsNothingTwice"
  # Import I1b (IMP-3 / IMP-GR-8 Inbox files; IMP-45 several files = one import; IMP-38; IMP-18/19).
  "ImportInboxTests testInboxCopyIsDeletedAfterReadingAndInPlaceFileIsNeverDeleted"
  "ImportInboxTests testOnlyRegularDirectChildrenOfTheInboxAreEverDeleted"
  "ImportInboxTests testAnInboxThatIsALinkIsNeverEmptied"
  "ImportInboxTests testLaunchCleanupKeepsTheWaitingFileAndRemovesLeftovers"
  "ImportServiceTests testSeveralFilesAreOneImportOneSaveOneUndo"
  "ImportServiceTests testSeveralFilesRefuseWhatCantBeOneImport"
  "ImportServiceTests testBalancesFileSetsStartingBalancesOfCreatedAccounts"
  "ImportServiceTests testCategoryMappingThroughTheService"
  "ImportServiceTests testPlanOfAnotherSessionIsRefused"
  "ImportInboxTests testLaunchCleanupKeepsCopiesCreatedOrModifiedRecently"
)
xcodegen generate >/dev/null
xcodebuild -scheme FinanceTracker -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -derivedDataPath .build/dd -collect-test-diagnostics never \
  -only-testing:FinanceTrackerTests/MigrationGuardrailTests -only-testing:FinanceTrackerTests/SchemaTripwireTests \
  -only-testing:FinanceTrackerTests/PinnedLocationsTests -only-testing:FinanceTrackerTests/ReceiptFilesGuardrailTests \
  -only-testing:FinanceTrackerTests/PortfolioServiceTests -only-testing:FinanceTrackerTests/CSVImportCommitTests \
  -only-testing:FinanceTrackerTests/PositionsImportServiceTests -only-testing:FinanceTrackerTests/StoreGenerationTests \
  -only-testing:FinanceTrackerTests/ValuesImportServiceTests -only-testing:FinanceTrackerTests/PreferencesNotRewrittenTests \
  -only-testing:FinanceTrackerTests/ImportServiceTests -only-testing:FinanceTrackerTests/TransactionEditingTests \
  -only-testing:FinanceTrackerTests/ImportInboxTests \
  test > .build/verify-guardrails.log 2>&1
STATUS=$?
grep -E "error:" .build/verify-guardrails.log | sed 's|^.*/src/||' | sort -u | head -10
MISSING=0
for t in "${GUARDRAIL_TESTS[@]}"; do
  grep -q "Test Case '-\[FinanceTrackerTests.${t}\]' passed" .build/verify-guardrails.log || { echo "NOT PASSED: $t"; MISSING=1; }
done
(cd Packages/FinanceCore && swift test --filter WireFormatGoldenTests > ../../.build/verify-golden.log 2>&1)
GOLDEN=$?
grep -qE "Executed [1-9][0-9]* tests?, with 0 failures" .build/verify-golden.log || GOLDEN=1
# Portfolio P1 core guardrails, by name (PORT-GR-18): a rename or deletion fails the gate.
CORE_GUARDRAILS=(
  "BackupGoldenTests testV1Decodes" "BackupGoldenTests testV2Decodes" "BackupGoldenTests testV3DecodesEveryValuationField"
  "BackupGoldenTests testV3WithoutValuationsIsRefused"
  "BackupCodecTests testV3ValuationsAndKindsRoundTrip" "BackupCodecTests testV2FileLoadsWithoutValues"
  "BackupCodecTests testRejectsFutureSchemaVersionWithClearError"
  "PortfolioBalancesTests testSameDayTieIsDeterministic" "PortfolioBalancesTests testNonInvestmentIgnoresValues"
  "PortfolioBalancesTests testNoValuesNoChange" "ValueHistoryTests testUpsertUpdatesTheDayInPlace"
  # Portfolio P2a (P2-GR-8, -10, -15, -18, -20).
  "BackupGoldenTests testV3LoadsWithNoHoldings" "BackupGoldenTests testV4DecodesEveryHoldingField"
  "BackupGoldenTests testV4WithoutHoldingsIsRefused" "BackupCodecTests testV4HoldingsRoundTrip"
  "PositionsImportPlanTests testNothingOutsideThePlansScope" "PositionsImportPlanTests testSameDayReimportReplacesOnlyThatValuationsHoldings"
  "DecimalTextTests testDisplayRoundsButStoredTextNeverChanges" "DecimalTextTests testThirtyEightSignificantDigitsKeptMoreRefused"
  "PositionsCSVTests testSizeLimitsRefuse" "PositionsCSVTests testFuzzNeverCrashes"
  "WireFormatGoldenTests testPortfolioP2RawValuesAreStable"
  "PositionsImportPlanTests testOlderDateIsHistoryOnly" "PositionsImportPlanTests testTwoFileAccountsIntoOneTargetIsRefused"
  "PositionsImportPlanTests testNegativeTotalAccountIsRefused" "PositionsImportPlanTests testGenericNameIsNotAnImportKey"
  # Portfolio P2b (P2-GR-8, -14, PORT-P2-24).
  "ValuesCSVTests testPlanAddSameDifferProtectedSkipAndDuplicates" "ValuesCSVTests testExportImportRoundTrip"
  "ValuesCSVTests testHoldingsExportKeepsStoredTextExactly" "ValuesCSVTests testParseNativeAndValidation"
  "ValuesCSVTests testUserNotesAreNeverChanged" "ValuesCSVTests testAmbiguousAndArchivedNames"
  "ValuesCSVTests testPlanWithManyValuesMatchesThePerRowLookup" "ValuesCSVTests testBlankNoteIsNoNote"
  # Dashboard layout storage rules (DASH-11, PORT-19; GR-9 pinned ids).
  "DashboardLayoutTests testDefaultIsTodaysOrderAllShown" "DashboardLayoutTests testUndecodableDataReadsAsDefault"
  "DashboardLayoutTests testUnknownIdsAreIgnoredOnRead" "DashboardLayoutTests testWritingKeepsUnknownEntriesInPlace"
  "DashboardLayoutTests testWritingKeepsUnknownFieldsAndUnreadableElements"
  "DashboardLayoutTests testMissingKnownCardIsInsertedAtItsDefaultPositionShown"
  "DashboardLayoutTests testLayoutWithoutInvestmentsGetsItAfterAccountsShown"
  "DashboardLayoutTests testDuplicatesFirstWins" "DashboardLayoutTests testReviewIsForcedFirstAndShown"
  "DashboardLayoutTests testNonBooleanShownIsKeptUntilTheUserTogglesThatCard" "DashboardLayoutTests testDuplicateUnknownIdsAreKept"
  "DashboardLayoutTests testRoundTrip"
  # Import I1a (IMP-GR-4, -7, -9, -10, -11; IMP-15, -21, -24, -25, -29, -30).
  "ImportReaderTests testLimitsRefuseBeforeParsing" "ImportReaderTests testEncodingsReadTheSameText"
  "ImportReaderTests testRefusalsByKind" "ImportDetectorTests testEveryFixtureDetectsToItsFormat"
  "ImportDetectorTests testTiesAndWeakMatchesAsk" "ImportParserTests testAmountsAreExact" "ImportParserTests testDates"
  "ImportParserTests testSignAndTypePerFormat"
  "TransferMatcherTests testSameAccountIsNeverAPair" "TransferMatcherTests testNearTieStaysUnpaired"
  "TransferMatcherTests testFourDaysPairFiveDaysDont"
  "ImportPlanTests testSameFileTwiceAddsNothing" "ImportPlanTests testOverlappingFileAddsOnlyTheNewRows"
  "ImportPlanTests testMultisetDuplicates" "ImportPlanTests testSampleRowsAreNeverMatched"
  "ImportPlanTests testLookAlikesWithinThreeDaysOneToOneClosestFirst" "ImportPlanTests testLookAlikeTieMatchesOnlyOneSavedRow"
  "ImportPlanTests testOnlyAUniqueActiveNameMatches" "ImportPlanTests testNewAccountOpeningBalanceArithmetic"
  "ImportPlanTests testKeepTodaysBalanceSumsOnlyInsertedEarlierRows" "ImportPlanTests testKeepTodaysBalanceOffChangesNothing"
  "ImportPlanTests testKeepTodaysBalanceNeverForCreatedAccounts" "ImportPlanTests testReviewFlags"
  "ImportPlanTests testOpeningBalanceArithmeticIsExact"
  "ImportUndoPlanTests testUnchangedImportGoesBackExactly" "ImportUndoPlanTests testChangedRowsAreKeptWithWhatTheyUse"
  "ImportUndoPlanTests testCreatedRecordsKeptWhenUsedOrChanged" "ImportUndoPlanTests testOpeningBalanceRestoredOnlyIfUnchanged"
  "ImportUndoPlanTests testRefusesWhenRowsCantBeToldApart" "ImportUndoPlanTests testUnreadableRecordIsIgnored"
  "ImportFuzzAndPerformanceTests testFuzzNeverCrashesOrHangs" "ImportFuzzAndPerformanceTests testFiftyThousandRowsPlanInBoundedTime"
  "WireFormatGoldenTests testImportFormatIdsAreStable" "WireFormatGoldenTests testImportUndoRecordJSONIsStable"
  "ImportPlanTests testLegacyImportedTransferRowsAreAlreadyThere" "ImportPlanTests testReverseTransferIsNotADuplicate"
  "ImportPlanTests testKeepTodaysBalanceStartIgnoresSampleRows" "ImportPlanTests testMirroredChosenGroupsAddOneTransferEach"
  "TransferMatcherTests testIdenticalSameDayTransfersPairInFileOrder"
  "ImportPlanTests testLegacyTransferWithOtherTextIsALookAlike" "ImportPlanTests testLegacyPairsConsumedOneToOne"
  "ImportPlanTests testOtherTextIsNotAlreadyThereButALookAlike"
  "ImportUndoPlanTests testPartialUndoKeepsTodaysBalance" "ImportUndoPlanTests testSameTimeRowOutsideTheAccountSetRefuses"
  # Import I1b (IMP-18, -19, -38, -45; IMP-GR-4 across files).
  "CategoryMapperTests testOnlyAUniqueCategoryNameMatches" "CategoryMapperTests testBankSourcesNeverCreateCategories"
  "CategoryMapperTests testChangingAMappingChangesAllItsRows" "CategoryMapperTests testRuleOrderAndReviewFlags"
  "CategoryMapperTests testEverySynonymTargetResolvesInTheDefaultCategories"
  "ImportSeveralFilesTests testOverlappingFilesAddNoDoubles" "ImportSeveralFilesTests testCheckingAndCardFilesPairPaymentsAcrossFiles"
  "ImportSeveralFilesTests testRowsOfDifferentFilesKeepTheirIdentity" "ImportSeveralFilesTests testReviewFlagsFollowEachFilesFormat"
  "ImportBalancesTests testOldestBalanceRowSetsTheStartingBalanceOfCreatedAccounts"
  "ImportBalancesTests testBalancesOfOtherAccountsChangeNothing" "ImportBalancesTests testBalancesFileReadsNegativeBalancesAndListsBadRows"
  # I1b review fixes.
  "CategoryMapperTests testAmbiguousParentAddsNoNewParentOnReimport" "CategoryMapperTests testAmbiguousParentsAndChildrenAreNeverMatched"
  "ImportNotesTests testNotesRoundTripExactly" "ImportSeveralFilesTests testSamePurchaseOnTwoFileAccountsIntoOneAccountIsAddedTwice"
)
(cd Packages/FinanceCore && swift test --filter 'BackupGoldenTests|BackupCodecTests|PortfolioBalancesTests|ValueHistoryTests|PositionsImportPlanTests|DecimalTextTests|PositionsCSVTests|WireFormatGoldenTests|ValuesCSVTests|DashboardLayoutTests|ImportReaderTests|ImportDetectorTests|ImportParserTests|TransferMatcherTests|ImportPlanTests|ImportUndoPlanTests|ImportFuzzAndPerformanceTests|CategoryMapperTests|ImportSeveralFilesTests|ImportBalancesTests|ImportNotesTests' \
   > ../../.build/verify-portfolio-core.log 2>&1) || GOLDEN=1
for t in "${CORE_GUARDRAILS[@]}"; do
  grep -q "Test Case '-\[FinanceCoreTests.${t}\]' passed" .build/verify-portfolio-core.log \
    || grep -q "Test Case '${t%% *}.${t##* }' passed" .build/verify-portfolio-core.log \
    || { echo "NOT PASSED (core): $t"; GOLDEN=1; }
done
# GR-7 bookkeeping must be seen running by name too (a rename would drop it silently).
(cd Packages/FinanceCore && swift test --filter ReceiptFileOwnershipTests > ../../.build/verify-gr7-core.log 2>&1) || GOLDEN=1
grep -qE "Executed [1-9][0-9]* tests?, with 0 failures" .build/verify-gr7-core.log || GOLDEN=1
echo "${#GUARDRAIL_TESTS[@]} app guardrail tests required; golden wire-format + GR-7 core tests: $([ $GOLDEN -eq 0 ] && echo passed || echo FAILED)"
if [ $STATUS -ne 0 ] || [ $MISSING -ne 0 ] || [ $GOLDEN -ne 0 ]; then
  echo "FAIL: GUARDRAILS GATE (see .build/verify-guardrails.log, .build/verify-golden.log) — do not ship"; exit 1
fi
# Changes to data-safety files need the Guardrails PM (docs/GUARDRAILS.md): everything since the
# last Guardrails sign-off (git tag guardrails-signed-off), committed or not, tracked or not.
if git rev-parse --git-dir >/dev/null 2>&1; then
  BASE=$(git rev-parse -q --verify guardrails-signed-off 2>/dev/null || git rev-list --max-parents=0 HEAD)
  DATA_PATHS=(App/MigrationFixtures App/Sources/Persistence App/Sources/Services App/Tests/MigrationGuardrailTests.swift
              App/Tests/SchemaTripwireTests.swift App/Tests/PinnedLocationsTests.swift scripts/verify.sh project.yml
              Packages/FinanceCore/Sources/FinanceCore/Domain Packages/FinanceCore/Sources/FinanceCore/Recurrence/RecurringRule.swift
              Packages/FinanceCore/Sources/FinanceCore/ImportExport Packages/FinanceCore/Tests/FinanceCoreTests/WireFormatGoldenTests.swift
              Packages/FinanceCore/Sources/FinanceCore/Balances App/Tests/PortfolioServiceTests.swift
              Packages/FinanceCore/Tests/FinanceCoreTests/BackupCodecTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/BackupGoldenTests.swift
              App/Tests/PositionsImportServiceTests.swift App/Tests/ValuesImportServiceTests.swift App/Tests/StoreGenerationTests.swift App/Sources/App/FinanceTrackerApp.swift
              App/Sources/Features/Intents/LogExpenseIntent.swift Packages/FinanceCore/Sources/FinanceCore/Support/DecimalText.swift
              Packages/FinanceCore/Sources/FinanceCore/Dashboard Packages/FinanceCore/Tests/FinanceCoreTests/DashboardLayoutTests.swift
              App/Tests/PreferencesNotRewrittenTests.swift App/Sources/Features/Dashboard/DashboardEditView.swift
              Packages/FinanceCore/Tests/FinanceCoreTests/PositionsImportPlanTests.swift
              App/Tests/ImportServiceTests.swift App/Tests/TransactionEditingTests.swift App/Tests/CSVImportCommitTests.swift
              Packages/FinanceCore/Tests/FinanceCoreTests/ImportPlanTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/ImportUndoPlanTests.swift
              App/Tests/ImportInboxTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/ImportI1bTests.swift
              App/Sources/Features/ImportExport/IncomingImport.swift App/Sources/App/RootView.swift)
  CHANGED=$( { git diff --name-only "$BASE" -- "${DATA_PATHS[@]}"; git ls-files --others --exclude-standard -- "${DATA_PATHS[@]}"; } | sort -u)
  [ -n "$CHANGED" ] && printf 'NOTE: data-safety files changed since the last Guardrails sign-off (%s) — need Guardrails PM review:\n%s\n' \
    "$(git describe --always "$BASE")" "$CHANGED"
fi
echo "ok"

step "App: build + unit tests ($SIM_NAME)"
xcodegen generate >/dev/null
xcodebuild -scheme FinanceTracker -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -derivedDataPath .build/dd -collect-test-diagnostics never -only-testing:FinanceTrackerTests test \
  > .build/verify-app.log 2>&1
STATUS=$?
grep -E "error:|warning: .*(isolat|Sendable)|Executed [0-9]+ tests|Terminating app|^WARNING:" .build/verify-app.log | sed 's|^.*/src/||' | sort -u | tail -8
[ $STATUS -eq 0 ] || { echo "FAIL (see .build/verify-app.log)"; exit 1; }

step "Release build (test hooks must be compiled out)"
xcodebuild -scheme FinanceTracker -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/dd-release build > .build/verify-release.log 2>&1 \
  || { echo "FAIL (see .build/verify-release.log)"; exit 1; }
BIN=.build/dd-release/Build/Products/Release-iphonesimulator/FinanceTracker.app/FinanceTracker
[ -f "$BIN" ] || { echo "FAIL: release binary not found at $BIN"; exit 1; }
if strings "$BIN" | grep -q UITest; then echo "FAIL: test hooks found in the release binary"; exit 1; fi
echo "ok"

if [ "${1:-}" != "--fast" ]; then
  step "UI tests"
  scripts/ui-test.sh || { echo "FAIL (see .build/ui-test.log)"; exit 1; }
  # SwiftUI runtime issues ("Invalid frame dimension", …) are logged as test warnings. They have
  # crashed XCTest's log hook before (flaky "app crashed"), so any of them fails the gate.
  if grep -E "^<unknown>:0: warning: .*\] : " .build/ui-test.log | grep -v "XCTSkip"; then
    echo "FAIL: SwiftUI runtime warnings in UI tests (above)"; exit 1
  fi
fi
printf '\nALL GREEN\n'
