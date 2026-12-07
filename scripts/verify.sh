#!/bin/bash
# The gate on a Mac. Which one when: docs/AGENT_GUIDE.md "Which gate when".
#   scripts/verify.sh                 # FULL gate: everything, every UI test (before review / sign-off)
#   scripts/verify.sh --quick         # every check and every non-UI test + the smoke UI subset
#                                     # (scripts/ui-smoke.txt) — per change while developing
#   scripts/verify.sh --fast          # every check and every non-UI test, no UI tests
#   scripts/verify.sh --reuse-build   # (with any mode) no recompiling: test the existing test build
#                                     # of this copy; refused if any source changed since it was built
# Steps: tenet check (no network APIs) -> static data-safety checks -> FinanceCore tests -> test build
# (once) -> Guardrails gate -> app unit tests -> Release build -> UI tests (all, smoke or none).
# --quick and --fast skip ONLY UI tests; every guardrail test runs by name in every mode.
# Logs: .build/verify-*.log, .build/test-build.log. Exit code non-zero on the first failing step.
set -uo pipefail
cd "$(dirname "$0")/.."
export SIM_NAME="${SIM_NAME:-iPhone 16}"
MODE=full
REUSE=0
for arg in "$@"; do
  case "$arg" in
    --fast) [ "$MODE" = quick ] && { echo "--fast and --quick: choose one"; exit 2; }; MODE=fast ;;
    --quick) [ "$MODE" = fast ] && { echo "--fast and --quick: choose one"; exit 2; }; MODE=quick ;;
    --reuse-build) REUSE=1 ;;
    *) echo "unknown option $arg (--quick | --fast | --reuse-build)"; exit 2 ;;
  esac
done
mkdir -p .build
GATE_START=$(date +%s)
echo "Gate: $MODE$([ $REUSE -eq 1 ] && echo ', reusing the test build') on $SIM_NAME"

elapsed() { local t=$(( $(date +%s) - GATE_START )); printf '%d:%02d' $((t / 60)) $((t % 60)); }
step() { printf '\n== %s  [%s]\n' "$1" "$(elapsed)"; }

step "Tenets: no networking, analytics or third-party code"
# Any of these in app/core sources would break "no network calls / no SDKs" (PRIVACY.md).
# Comment lines are ignored (docs may mention what is deliberately NOT used).
# WIDGET1: the widget extension's sources and the folder it shares with the app are checked too.
# DESKTOP1 (PRODUCT.md tenet change 2026-11-08): the ONE exception is App/Sources/Desktop/ — the paired,
# Wi-Fi-only, foreground-only HTTPS server ("Open on Desktop"). Everything else stays banned, and the
# folder itself may use only the listener side of Network.framework (checks below).
NET_BANNED='URLSession|URLRequest|import Network|NWConnection|NWListener|NWBrowser|NWPathMonitor|NWParameters|NWEndpoint|NWProtocol|sec_protocol|NetService|CFStream|CFSocket|getifaddrs|import Darwin|MultipeerConnectivity|WKWebView|SFSafariViewController|https?://|import CloudKit|cloudKitDatabase: *\.(private|automatic)|import Firebase|import Alamofire'
if grep -rnE "$NET_BANNED" \
     App/Sources App/Widget/Sources App/SharedWithWidget Packages/FinanceCore/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | sed -E -e 's#"https://codizard\.github\.io/finance-tracker-privacy/"#"<privacy-policy-url>"#g' -e 's#\\?"http://schemas\.openxmlformats\.org/[A-Za-z0-9/._-]*\\?"#"<ooxml-ns>"#g' | grep -E "$NET_BANNED" \
     | grep -vE '^App/Sources/Desktop/'; then
  # XLSX1: the OOXML namespace names ("http://schemas.openxmlformats.org/…") are XML identifiers written
  # into the workbook, never fetched; they alone are blanked before the re-match above.
  # PRIVACY1: the Settings privacy-policy Link URL (App Review 5.1.1(i)) is blanked the same way; Link
  # hands it to Safari, the app never fetches it. Only this exact URL is allowed.
  echo "FAIL: networking or third-party API found above (only App/Sources/Desktop/ may listen, DESKTOP1)"; exit 1
fi
# DESKTOP1 seatbelt: the Desktop folder listens and never connects out — no URLSession / URLRequest /
# outgoing NWConnection(to:/host:) / browsing / Bonjour advertising (`.service`) / NetService / CloudKit /
# third-party / web views / plain http:// / background execution. Its listener is TLS 1.2+, requires
# the Wi-Fi interface and binds the Wi-Fi address; the loopback interface exists only inside #if DEBUG.
DESK=App/Sources/Desktop
[ -f "$DESK/DesktopServer.swift" ] || { echo "FAIL: $DESK/DesktopServer.swift missing (DESKTOP1)"; exit 1; }
DESK_SRV="$DESK/DesktopServer.swift"
if grep -rnE 'URLSession|URLRequest|NWConnection\((to|host|endpoint):|NWBrowser|NetService|\.service[[:space:]]*=|NWListener\.Service|import CloudKit|import Firebase|import Alamofire|WKWebView|SFSafariViewController|http://|beginBackgroundTask|BGTaskScheduler|isIdleTimerDisabled|UIBackgroundModes|\.cellular[^]]|requiredInterfaceType[[:space:]]*=[[:space:]]*\.' \
     "$DESK" | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: $DESK may only listen (TLS, Wi-Fi, foreground): outgoing networking, Bonjour or background API above (DESKTOP1)"; exit 1
fi
if [ "$(grep -cE '^[[:space:]]*params\.requiredInterfaceType = interface\.interfaceType$' "$DESK_SRV")" -ne 1 ] \
   || [ "$(grep -cE '^[[:space:]]*params\.requiredLocalEndpoint = \.hostPort\(host: \.ipv4\(address\), port: nwPort\)$' "$DESK_SRV")" -ne 1 ] \
   || [ "$(grep -cE 'sec_protocol_options_set_min_tls_protocol_version\(options, \.TLSv12\)' "$DESK_SRV")" -ne 1 ] \
   || [ "$(grep -cE 'sec_protocol_options_set_local_identity\(' "$DESK_SRV")" -ne 1 ] \
   || [ "$(grep -rcE 'NWListener\(' "$DESK" | awk -F: '{s+=$2} END {print s}')" -ne 1 ] \
   || ! grep -qE '^[[:space:]]*case \.wifi: return \.wifi$' "$DESK/DesktopNetwork.swift" \
   || awk '/^[[:space:]]*#if DEBUG/{d++} /^[[:space:]]*#endif/{if(d>0)d--} /loopback|desktopLoopbackForTestsOnly/ && !/^[[:space:]]*\/\// {if(d==0){print FILENAME":"FNR": "$0; bad=1}} END{exit !bad}' "$DESK"/*.swift; then
  echo "FAIL: the Desktop listener must be TLS 1.2+ with the install identity, on the Wi-Fi interface and address; loopback only inside #if DEBUG (DESKTOP1)"; exit 1
fi
# The page's files: no external URL, no inline script or style, no third-party code.
if grep -rnE 'https?:|src="//|href="//|url\(|@import|<script>|<script [^>]*>[^<]|style="|on(click|load|error|submit)=|eval\(|new Function|innerHTML|outerHTML|insertAdjacentHTML|document\.write' "$DESK/Web"; then
  echo "FAIL: the desktop page must be self-contained, with no inline script/style or HTML injection (DESKTOP1)"; exit 1
fi
# The desktop server writes only through DesktopAddService's one TransactionEditing.addNew + save;
# no edit, delete, export, backup, restore, receipts or sample data. DESKTOP2 "Send a file to the
# phone" adds an UPLOAD path, but the Desktop folder still writes NOTHING itself: it hands the bytes
# to the app's import flow OUTSIDE this folder (the sink), which drives the existing import preview
# and only the user's confirm there writes, through ImportService. So the folder must STILL contain
# exactly one TransactionEditing.addNew + one .save, and must never name ImportService / ImportFlowModel
# / an import write (the preview + PickedFile building live outside App/Sources/Desktop/).
DESK_CODE=$(grep -rhvE '^[[:space:]]*//' "$DESK"/*.swift)
if [ "$(echo "$DESK_CODE" | grep -oE 'TransactionEditing\.addNew\(' | wc -l | tr -d ' ')" -ne 1 ] \
   || [ "$(echo "$DESK_CODE" | grep -oE '\.save\(' | wc -l | tr -d ' ')" -ne 1 ] \
   || echo "$DESK_CODE" | grep -nE 'TransactionRecord[[:space:]]*(\.init)?[[:space:]]*\(|\.apply[[:space:]]*\(|\.delete\(|\.insert\(|TransactionEditing\.(saveForm|markReviewed|toggleReview)|BackupService|ImportService|ImportFlowModel|AutoBackupService|PositionsImportService|ValuesImportService|ValuationService|ReceiptStore|SampleDataService\.(load|clear)|fetchOrCreate|fileExporter|ShareLink|UIActivityViewController|UserDefaults\.standard\.set|removeObject|\.write\(to:'; then
  echo "FAIL: Open on Desktop writes only one new transaction through TransactionEditing.addNew; the upload hands off outside the folder (DESKTOP1/DESKTOP2)"; exit 1
fi
if grep -nE 'UIBackgroundModes|NSBonjourServices' project.yml | grep -vE '^[0-9]+: *#'; then
  echo "FAIL: no background modes and no Bonjour services (DESKTOP1)"; exit 1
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
#   App/Sources/Services/AutoBackupService.swift - automatic backup AB1 (AB-23, AB-GR-21): ONE removeItem,
#     in removeOwnTempFolder, only after isOwnFinishedTempFolder and again on the coordinated URL inside
#     `.forDeleting` (this install's claimed temp folder whose run is over). Its files are created new
#     through BackupService.createNewFile / copyStreaming (O_EXCL, never over a file).
#     AB2 retention (AB-22, AB-GR-6): ONE trashItem and its ONE fallback removeItem, in deleteOwnFolder,
#     only after isOwnBackupFolder (this install's own finished automatic backup, by content) and again
#     on the coordinated URL inside `.forDeleting`.
#   App/Sources/Services/WidgetSnapshotService.swift - WIDGET1: ONE atomic write of its own single file
#     (WidgetSnapshotFile.url(in:), the App Group's widget-snapshot.json); it deletes nothing.
# Anywhere else, go through ReceiptStore.deleteUnreferenced, or add the file here with a reason.
# Also trashing, replacing, C remove() and overwriting a file (writes belong to the same two files).
if grep -rnE 'trashItem|replaceItem|removeItem|(^|[^a-zA-Z])moveItem|removeFile|unlink\(|rmdir|[^.a-zA-Z]remove\([^)]|\.write[[:space:]]*\([[:space:]]*to(File)?:|createFile\(atPath:|FileHandle\(forWritingTo:|forUpdating|O_TRUNC' \
     App/Sources App/Widget/Sources App/SharedWithWidget Packages/FinanceCore/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Services/(ReceiptStore|BackupService)\.swift:' \
     | grep -vE '^App/Sources/Services/WidgetSnapshotService\.swift:[0-9]+: +try data\.write\(to: WidgetSnapshotFile\.url\(in: directory\), options: \[\.atomic, \.completeFileProtectionUntilFirstUserAuthentication\]\)$' \
     | grep -vE '^App/Sources/Services/ImportInbox\.swift:[0-9]+: +try FileManager\.default\.removeItem\(at: url\.standardizedFileURL\)$' \
     | grep -vE '^App/Sources/Services/AutoBackupService\.swift:[0-9]+: +removed = \(try\? FileManager\.default\.removeItem\(at: coordinated\)\) != nil$' \
     | grep -vE '^App/Sources/Services/AutoBackupService\.swift:[0-9]+: +try FileManager\.default\.trashItem\(at: coordinated, resultingItemURL: nil\)$' \
     | grep -vE '^App/Sources/Services/AutoBackupService\.swift:[0-9]+: +deleted = \(try\? FileManager\.default\.removeItem\(at: coordinated\)\) != nil$' \
     | grep -vE '^App/Sources/Services/AutoBackupService\.swift:[0-9]+: +moved = \(try\? FileManager\.default\.moveItem\(at: from, to: to\)\) != nil$'; then
  echo "FAIL: file deletion outside the allow-list (see above)"; exit 1
fi
# GR-19 N-7 seatbelt: the two allow-listed files may not grow a delete, move or write unnoticed —
# their uses are counted (code lines, comments excluded) and pinned. A new one is a reviewed change
# here. BackupService: removeItem 3 (staging cleanup, the old Receipts after the swap, one staged
# photo's leftover), moveItem 1 (ReceiptFileOperations.live), write 2 (ReceiptFileOperations.live,
# one receipt). ReceiptStore: removeItem 1 (deleteUnreferenced), moveItem 0, write 1 (save).
g5count() { grep -vE '^[[:space:]]*//' "$1" | grep -oE "$2" | wc -l | tr -d ' '; }
G5_WRITE='\.write[[:space:]]*\([[:space:]]*to(File)?:'
G5_MOVE='(^|[^a-zA-Z])moveItem'
while read -r f nrm nmv nwr; do
  [ -f "$f" ] || { echo "FAIL: $f missing (G5 seatbelt)"; exit 1; }
  if [ "$(g5count "$f" 'removeItem')" -ne "$nrm" ] || [ "$(g5count "$f" "$G5_MOVE")" -ne "$nmv" ] \
     || [ "$(g5count "$f" "$G5_WRITE")" -ne "$nwr" ]; then
    echo "FAIL: $f must use exactly $nrm removeItem, $nmv moveItem, $nwr .write(to:) (found $(g5count "$f" 'removeItem'), $(g5count "$f" "$G5_MOVE"), $(g5count "$f" "$G5_WRITE")) — G5 seatbelt, GR-19 N-7"; exit 1
  fi
done <<'G5'
App/Sources/Services/BackupService.swift 3 1 2
App/Sources/Services/ReceiptStore.swift 1 0 1
G5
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
# AB-GR-21 / AB-GR-2 / AB-GR-6 seatbelt (automatic backup AB1 + AB2): AutoBackupService deletes in
# exactly two places — AB1's removeOwnTempFolder (one removeItem, behind isOwnFinishedTempFolder) and
# AB2's retention delete deleteOwnFolder (one trashItem + one fallback removeItem, behind
# isOwnBackupFolder) — each with its check run again on the coordinated URL inside a `.forDeleting`
# block; no delete outside those two functions; nothing in it replaces, writes over or deletes another
# way; it never follows links (no resolvingSymlinks / realpath / enumerators); it moves exactly once
# (the rename, a coordinated `.forMoving` move that fails on an existing target — never `.forReplacing`).
# The other automatic-backup files delete and move nothing.
ABS=App/Sources/Services/AutoBackupService.swift
[ -f "$ABS" ] || { echo "FAIL: $ABS missing (AB-GR-21)"; exit 1; }
ABS_CODE=$(grep -vE '^[[:space:]]*//' "$ABS")
if [ "$(echo "$ABS_CODE" | grep -cE 'removeItem|trashItem|replaceItem|removeFile|unlink|rmdir|\.write\(to:')" -ne 3 ] \
   || [ "$(echo "$ABS_CODE" | grep -cE 'removeItem')" -ne 2 ] \
   || [ "$(echo "$ABS_CODE" | grep -cE 'trashItem')" -ne 1 ] \
   || [ "$(echo "$ABS_CODE" | grep -cE 'static func deleteOwnFolder\(')" -ne 1 ] \
   || ! awk '/static func removeOwnTempFolder\(/{f=1} f&&/guard isOwnFinishedTempFolder\(url, destination: destination/{g=1} f&&g&&/options: \.forDeleting/{c=1} f&&g&&c&&/guard isOwnFinishedTempFolder\(coordinated, destination: destination/{r=1} f&&/removeItem/{print (g&&c&&r?"ok":"bad"); exit}' "$ABS" | grep -qx ok \
   || ! awk '/static func deleteOwnFolder\(/{f=1} f&&/guard isOwnBackupFolder\(url, destination: destination/{g=1} f&&g&&/options: \.forDeleting/{c=1} f&&g&&c&&/guard isOwnBackupFolder\(coordinated, destination: destination/{r=1} f&&/trashItem/{t=1} f&&/removeItem/{print (g&&c&&r&&t?"ok":"bad"); exit}' "$ABS" | grep -qx ok \
   || [ "$(grep -vE '^[[:space:]]*//' "$ABS" | awk '/static func [A-Za-z]+/{match($0, /static func [A-Za-z]+/); fn=substr($0, RSTART+12, RLENGTH-12)} /removeItem|trashItem/{print fn}' | sort -u | tr '\n' ' ')" != "deleteOwnFolder removeOwnTempFolder " ] \
   || echo "$ABS_CODE" | grep -qE 'resolvingSymlinks|realpath|enumerator\(|subpathsOfDirectory|forReplacing|replaceItemAt|fileExists\(atPath:[^)]*isDirectory|(^|[^A-Za-z])l?stat\(' \
   || [ "$(echo "$ABS_CODE" | grep -cE '(^|[^A-Za-z])moveItem')" -ne 1 ] \
   || ! awk '/static func rename\(/{f=1} f&&/options: \.forMoving/{m=1} f&&/[^A-Za-z]moveItem/{print (m?"ok":"bad"); exit}' "$ABS" | grep -qx ok; then
  echo "FAIL: $ABS may delete only its own finished temp folder (one removeItem in removeOwnTempFolder, checked twice), its own finished backups (one trashItem + one removeItem in deleteOwnFolder, checked twice) and move only in rename (AB-GR-21, AB-GR-6, AB-GR-2)"; exit 1
fi
if grep -nE 'removeItem|trashItem|replaceItem|moveItem|unlink\(|rmdir|\.write\(to:' App/Sources/Features/Settings/AutoBackupModel.swift \
     App/Sources/Features/Settings/AutoBackupSection.swift App/Sources/Services/DataOperationGate.swift \
     App/Sources/Services/AutoBackupListing.swift App/Sources/Features/Settings/AutoBackupListView.swift \
     App/Sources/Features/Settings/BeforeChangeBackup.swift | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: an automatic-backup file other than AutoBackupService deletes, moves or writes a file (AB-GR-21, AB-GR-6)"; exit 1
fi
# AB-25: the backups list reads only — no file, defaults, status or Keychain write of any kind.
if grep -nE 'createDirectory|copyItem|setAttributes|createSymbolicLink|createFile|writeNew|copyStreaming|createNewFile|FileHandle\(forWritingTo|\.update \{|\.update\(|setEnabled|setBookmark|addNext|choose\(folder|deleteOwnFolder|removeOwnTempFolder|cleanUpOwnTempFolders|AutoBackupService\.run' \
     App/Sources/Services/AutoBackupListing.swift App/Sources/Features/Settings/AutoBackupListView.swift | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: the backups list (AutoBackupListing / AutoBackupListView) must write nothing (AB-25)"; exit 1
fi
# AB-GR-9 / N4: the install id is only ever ADDED to the Keychain; nothing updates or deletes an item.
# DESKTOP1: the one exception — DesktopIdentity replaces ITS OWN certificate (class certificate, its own
# label) when the Wi-Fi address changes or it nears expiry; exactly this one line, nothing else.
if grep -rnE 'SecItemDelete|SecItemUpdate' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Desktop/DesktopIdentity\.swift:[0-9]+: +let status = SecItemDelete\(\[kSecClass: kSecClassCertificate, kSecAttrLabel: names\.certificateLabel\] as CFDictionary\)$' \
   || [ "$(grep -vE '^[[:space:]]*//' App/Sources/Desktop/DesktopIdentity.swift | grep -cE 'SecItemDelete')" -ne 1 ] \
   || grep -nE 'com\.shash\.financetracker\.autobackup|AutoBackupService' App/Sources/Desktop/DesktopIdentity.swift; then
  echo "FAIL: SecItemDelete / SecItemUpdate in App/Sources (AB-GR-9: the Keychain install id is add-only; DESKTOP1 deletes only its own certificate)"; exit 1
fi
# AB-GR-9: only AutoBackupService names the feature's keys and Keychain service (literals and constants).
if grep -rnE '"autoBackup(Enabled|FolderBookmark|Status)"|"com\.shash\.financetracker\.autobackup"|AutoBackupService\.(enabledKey|bookmarkKey|statusKey|keychainService)' App/Sources \
     | grep -vE '^[^:]+:[0-9]+: *///?' | grep -vE '^App/Sources/Services/AutoBackupService\.swift:'; then
  echo "FAIL: automatic-backup keys used outside AutoBackupService (AB-GR-9)"; exit 1
fi
# B3: app code never reads a restore package's photos into memory (`receipts` is a test convenience).
if grep -rnE 'package\.receipts([^A-Za-z]|$)|\.receipts\[' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?' | grep -vE '^App/Sources/Services/BackupService\.swift:'; then
  echo "FAIL: a restore package's photos read into memory in app code (B3: use receiptSources / receiptCount)"; exit 1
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
# Dashboard layout (DASH-11, GR-9): only the editor writes `dashboardLayout`, on a user action. An
# allowlist: every line naming the stored value (`layoutJSON`, `_layoutJSON`, `$layoutJSON`,
# `DashboardLayoutStore.key`, "dashboardLayout"; comments excepted) must be one of these, exactly:
# the key, the two read-only @AppStorage declarations, the two decode reads, the in-memory test reset
# in LaunchOptions.prepareDefaults(), and ONE write `layoutJSON = updated.encoded()` inside
# DashboardEditView's `edit(_:)`. A value this build can't read stays until the user chooses.
DL_VIEW='App/Sources/Features/Dashboard/DashboardView.swift'
DL_EDIT='App/Sources/Features/Dashboard/DashboardEditView.swift'
DL_STORAGE='@AppStorage\(DashboardLayoutStore\.key\) private var layoutJSON: String\?'
if grep -rnE '(^|[^A-Za-z0-9_])[_$]?layoutJSON([^A-Za-z0-9_]|$)|DashboardLayoutStore\.key|"dashboardLayout"' App/Sources \
     | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE "^($DL_VIEW|$DL_EDIT):[0-9]+: *$DL_STORAGE\$" \
     | grep -vE "^$DL_VIEW:[0-9]+: *let layout = DashboardLayout\.decode\(layoutJSON\)\$" \
     | grep -vE "^$DL_EDIT:[0-9]+: *private var layout: DashboardLayout \{ DashboardLayout\.decode\(layoutJSON\) \}\$" \
     | grep -vE "^$DL_EDIT:[0-9]+: *static let key = \"dashboardLayout\"\$" \
     | grep -vE "^$DL_EDIT:[0-9]+: *layoutJSON = updated\.encoded\(\)\$" \
     | grep -vE '^App/Sources/App/LaunchOptions\.swift:[0-9]+: *UserDefaults\.standard\.removeObject\(forKey: DashboardLayoutStore\.key\)$' \
   || [ "$(grep -cE '(^|[^A-Za-z0-9_])[_$]?layoutJSON[[:space:]]*=[^=]' "$DL_EDIT")" -ne 1 ] \
   || ! awk '/^    private func edit\(/{e=1} e&&/^    }$/{e=0} /^ *layoutJSON = updated\.encoded\(\)$/{if(e)ok=1; else bad=1} END{exit !(ok&&!bad)}' "$DL_EDIT"; then
  echo "FAIL: dashboardLayout used outside the allowlist, or not written exactly once in DashboardEditView.edit(_:) (DASH-11)"; exit 1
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
     # Inside init/apply only this record is written: `self.x =` or a bare `x =`. Another receiver
     # (`other.amount =`, `$0.amount =`, `record.self.amount =`) is a write to ANOTHER record (e.g. a
     # convenience init copying from one) and bypasses its updatedAt.
     inblock && !/^[[:space:]]*\/\// {line=$0; gsub(/(^|[^A-Za-z0-9_$.])self\./, " ", line)
       if (line ~ "[^[:space:]]\\.(" props ")[[:space:]]*[-+*/]?=[^=]") {print FILENAME":"FNR": "$0; bad=1}}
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
# BULK1 / SORT1 (IMP-GR-15, narrowly): the bulk-change code (incl. SORT1's Sort uncategorized screen)
# never writes a transaction itself. Its screens
# change rows only through TransactionEditing.applyBatch / undoBatch (one save, all or nothing) and
# delete only through TransactionBulkDelete.delete; none of them constructs or inserts a record, calls
# `.apply(`, another TransactionEditing writer, `.delete(` or `.save(`. TransactionBulkDelete deletes
# (its one `context.delete`) but writes no field. In TransactionEditing the batch functions write only
# through its private `write(_:to:now:)` (one `apply` for the four bulk fields).
BULK_UI="App/Sources/Features/Transactions/BulkEditing.swift App/Sources/Features/Transactions/SimilarCategorySheet.swift App/Sources/Features/Review/ReviewSelectView.swift App/Sources/Features/Transactions/SortUncategorizedView.swift App/Sources/Features/Transactions/CleanNamesSheet.swift"
# Every BULK_UI file must exist (a merge once kept a second assignment that dropped SortUncategorizedView).
for f in $BULK_UI; do [ -f "$f" ] || { echo "FAIL: $f missing from the tree (BULK1 static check list)"; exit 1; }; done
[ "$(grep -c '^BULK_UI=' scripts/verify.sh)" -eq 1 ] || { echo "FAIL: BULK_UI is assigned more than once (BULK1)"; exit 1; }
BULK_DEL=App/Sources/Services/TransactionBulkDelete.swift
for f in $BULK_UI $BULK_DEL; do [ -f "$f" ] || { echo "FAIL: $f missing (BULK1)"; exit 1; }; done
if grep -nE 'TransactionRecord[[:space:]]*(\.init)?[[:space:]]*\(|\.apply[[:space:]]*[({]|[Cc]ontext[[:space:]]*\.insert\(|\.delete\(|\.save\(|\.rollback\(|TransactionEditing\.(saveForm|addNew|markReviewed|toggleReview)|setValue|\.(categoryId|accountId|toAccountId|tags|needsReview|isSample|amount|merchant|notes|date|typeRaw|updatedAt|createdAt|receiptFileName|receiptId)[[:space:]]*[-+*/]?=[^=]' \
     $BULK_UI | grep -vE '^[^:]+:[0-9]+: *///?' | sed -E 's/TransactionBulkDelete\.delete\(//' | grep -E 'TransactionRecord[[:space:]]*(\.init)?[[:space:]]*\(|\.apply[[:space:]]*[({]|[Cc]ontext[[:space:]]*\.insert\(|\.delete\(|\.save\(|\.rollback\(|TransactionEditing\.(saveForm|addNew|markReviewed|toggleReview)|setValue|\.[a-zA-Z]+[[:space:]]*[-+*/]?=[^=]' \
   || grep -vE '^[[:space:]]*//' "$BULK_DEL" | grep -nE 'TransactionRecord[[:space:]]*(\.init)?[[:space:]]*\(|\.apply[[:space:]]*[({]|\.insert\(|TransactionEditing|setValue|\.[a-zA-Z]+[[:space:]]*[-+*/]?=[^=]' \
   || [ "$(grep -vE '^[[:space:]]*//' "$BULK_DEL" | grep -cE '\.delete\(')" -ne 1 ] \
   || [ "$(awk '/static func applyBatch\(/{f=1} /static func write\(/{f=0} f' App/Sources/Services/TransactionEditing.swift | grep -cE '\.apply[[:space:]]*[({]')" -ne 0 ] \
   || [ "$(awk '/private static func write\(/{f=1} f&&/^    }$/{f=0} f' App/Sources/Services/TransactionEditing.swift | grep -cE 'record\.apply\(now: now\)')" -ne 1 ]; then
  echo "FAIL: bulk-change code writes a transaction outside TransactionEditing.applyBatch / undoBatch or deletes outside TransactionBulkDelete (BULK1, IMP-GR-15)"; exit 1
fi
# IMP-GR-5 (G5 allow-list): an import deletes records only in ImportService.undo (IMP-30: exactly the
# unchanged rows of the last import, created accounts/categories nothing else uses). The import flow's
# views and the editing service delete nothing.
if awk '/static func undo\(/{u=1} /^    static func /&&!/static func undo\(/{u=0} !u&&/[.[:space:]]delete\(/&&!/^[[:space:]]*\/\//{print FILENAME":"FNR": "$0; bad=1} END{exit !bad}' \
     App/Sources/Services/ImportService.swift \
   || grep -nE '[.[:space:]]delete\(' App/Sources/Features/ImportExport/ImportFlow.swift App/Sources/Features/ImportExport/ImportPreviewView.swift \
        App/Sources/Features/ImportExport/IncomingImport.swift App/Sources/Services/ImportInbox.swift \
        App/Sources/Features/ImportExport/ImportMappingView.swift \
        App/Sources/Services/TransactionEditing.swift | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: import records deleted outside ImportService.undo (IMP-GR-5)"; exit 1
fi
# BUDIMP1: budgets are written only through BudgetEditing (the editor and the import); a budget import deletes
# only in BudgetImportService.undo (what it wrote and nobody changed since); the preview and the Budgets
# screen write no record themselves.
if awk '/static func undo\(/{u=1} /^    static func /&&!/static func undo\(/{u=0} !u&&/[.[:space:]]delete\(/&&!/^[[:space:]]*\/\//{print FILENAME":"FNR": "$0; bad=1} END{exit !bad}' \
     App/Sources/Services/BudgetImportService.swift \
   || grep -nE '[Cc]ontext\.(delete|insert)\(|\.monthlyLimit[[:space:]]*=[^=]|BudgetRecord[[:space:]]*\(' \
        App/Sources/Features/Budgets/BudgetsView.swift App/Sources/Features/Budgets/BudgetImportPreviewView.swift \
        App/Sources/Features/Budgets/BudgetSuggestionsView.swift \
        | grep -vE '^[^:]+:[0-9]+: *///?' \
   || grep -rnE 'BudgetRecord[[:space:]]*\(|\.monthlyLimit[[:space:]]*=[^=]' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
        | grep -vE '^App/Sources/(Services/(BudgetEditing|BackupService|SampleDataService)|Persistence/(DomainMapping|Records))\.swift:'; then
  echo "FAIL: a budget written outside BudgetEditing, or a budget import deleting outside BudgetImportService.undo (BUDIMP1)"; exit 1
fi
# BUDSUG1: suggested budgets are written through BudgetEditing only (insert / setLimit) and never delete or create
# anything themselves: their Undo goes through BudgetImportService.undo(_:context:save:). The sheet writes nothing.
if grep -nE '[.[:space:]](delete|insert)\(|CategoryRecord[[:space:]]*\(' App/Sources/Services/BudgetSuggestionService.swift \
        | grep -vE '^[0-9]+: *///?' | grep -v 'BudgetEditing\.insert('; then
  echo "FAIL: BudgetSuggestionService deletes or inserts outside BudgetEditing (BUDSUG1)"; exit 1
fi
# IMP-GR-7 / IMP-GR-1 (I2): the remembered choices `importAccountMap` / `importLayouts` are read and
# written only by ImportService (after an import's save; Undo prunes the map). The only other use is the
# in-memory test reset in LaunchOptions.prepareDefaults(). Screens never touch the keys.
if grep -rnE 'accountMapKey|layoutsKey|"importAccountMap"|"importLayouts"' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
     | grep -vE '^App/Sources/Services/ImportService\.swift:' \
     | grep -vE '^App/Sources/App/LaunchOptions\.swift:[0-9]+: *UserDefaults\.standard\.removeObject\(forKey: ImportService\.(accountMapKey|layoutsKey)\)$'; then
  echo "FAIL: importAccountMap / importLayouts used outside ImportService (IMP-GR-7: written only after an import's save)"; exit 1
fi
# Every import UserDefaults key by its literal, anywhere but ImportService (I2 review).
if grep -rnE 'forKey: *"import' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?' | grep -vE '^App/Sources/Services/ImportService\.swift:'; then
  echo "FAIL: an import UserDefaults key written by literal outside ImportService (IMP-GR-7)"; exit 1
fi
# ALERT1: a bank alert creates a transaction only in BankAlertService, and only `needsReview: true`; the
# intents, the paste sheet and the Bank alerts screen construct none and use no other writer.
BAS=App/Sources/Services/BankAlertService.swift
if [ "$(grep -vE '^[[:space:]]*//' "$BAS" | grep -cE 'TransactionRecord[[:space:]]*\(')" -ne 1 ] \
   || [ "$(grep -vE '^[[:space:]]*//' "$BAS" | grep -cE '^[[:space:]]*needsReview: true,$')" -ne 1 ] \
   || grep -vE '^[[:space:]]*//' "$BAS" | grep -nE '\.apply[[:space:]]*\(|TransactionEditing|needsReview[[:space:]]*=[^=]|RecurringProcessor\.' \
   || grep -nE 'TransactionRecord[[:space:]]*(\.init)?[[:space:]]*\(|TransactionEditing|\.apply[[:space:]]*\(|context\.insert|\.save\(\)' \
        App/Sources/Features/Intents/BankAlertIntents.swift App/Sources/Features/Review/BankAlertPasteView.swift \
        App/Sources/Features/Settings/BankAlertsView.swift | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: a bank alert writes outside BankAlertService's one needsReview insert (ALERT1)"; exit 1
fi
# WIDGET1: WidgetSnapshotService writes exactly once (its own file, atomically) and moves, copies or
# deletes nothing; the widget extension and the shared folder never open the store, use SwiftData or
# UserDefaults, or write any file (they only read the snapshot); only these two files name the file.
WSS=App/Sources/Services/WidgetSnapshotService.swift
[ -f "$WSS" ] || { echo "FAIL: $WSS missing (WIDGET1)"; exit 1; }
if [ "$(grep -vE '^[[:space:]]*//' "$WSS" | grep -cE '\.write[[:space:]]*\([[:space:]]*to(File)?:|createFile|FileHandle|copyItem|moveItem|removeItem|trashItem|replaceItem|createDirectory|setAttributes|UserDefaults|\.save\(\)|\.insert\(|\.delete\(')" -ne 1 ] \
   || grep -rnE 'import SwiftData|ModelContainer|ModelContext|UserDefaults|AppStorage|\.write[[:space:]]*\(|createFile|FileHandle|copyItem|moveItem|removeItem|trashItem|replaceItem|createDirectory|setAttributes|WidgetCenter' \
        App/Widget/Sources App/SharedWithWidget | grep -vE '^[^:]+:[0-9]+: *///?' \
   || grep -rnE 'widget-snapshot\.json|WidgetSnapshotFile\.url\(' App/Sources App/Widget/Sources | grep -vE '^[^:]+:[0-9]+: *///?' \
        | grep -vE '^App/Sources/Services/WidgetSnapshotService\.swift:'; then
  echo "FAIL: the widget snapshot is written only by WidgetSnapshotService (one atomic write of its own file); the widget only reads it (WIDGET1)"; exit 1
fi
# NOTIFY1: local notifications are scheduled, removed and answered only by the Reminders service (one
# writer of pending requests, removing only its own identifier prefix); no other file names the center.
RMS=App/Sources/Services/ReminderService.swift
[ -f "$RMS" ] || { echo "FAIL: $RMS missing (NOTIFY1)"; exit 1; }
if grep -rnE 'UNUserNotificationCenter|UNNotificationRequest|registerForRemoteNotifications' App/Sources App/Widget/Sources App/SharedWithWidget \
     | grep -vE '^[^:]+:[0-9]+: *///?' | grep -vE '^App/Sources/Services/ReminderService\.swift:' \
   || grep -nE 'registerForRemoteNotifications|aps-environment' "$RMS" App/Sources/App/*.swift App/*.entitlements 2>/dev/null | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: UNUserNotificationCenter only in ReminderService.swift, and never push (NOTIFY1)"; exit 1
fi
# ASK1: the "Ask Finance Tracker" intents only read: no insert / save / delete / apply / rollback, no
# writer service, no UserDefaults write and no file write in their file (fresh context, fetches only).
ASK=App/Sources/Features/Intents/AskIntents.swift
[ -f "$ASK" ] || { echo "FAIL: $ASK missing (ASK1)"; exit 1; }
if grep -vE '^[[:space:]]*//' "$ASK" | grep -nE '\.insert[[:space:]]*\(|\.save[[:space:]]*\(|\.delete[[:space:]]*\(|\.apply[[:space:]]*\(|\.rollback[[:space:]]*\(|fetchOrCreate|TransactionEditing|BudgetEditing|AccountEditing|RecurringProcessor|BankAlertService|QuickExpenseLogger|UserDefaults|AppStorage|\.write[[:space:]]*\(|FileManager|Record[[:space:]]*\(|\.(appLockEnabled|partnerName|currencyCode|needsReview|isArchived)[[:space:]]*=[^=]'; then
  echo "FAIL: AskIntents.swift writes (ASK1: the Ask intents are read-only)"; exit 1
fi
# IMP-35: the pasteboard is read only through the system paste control (PasteButton), never directly.
if grep -rnE 'UIPasteboard' App/Sources | grep -vE '^[^:]+:[0-9]+: *///?'; then
  echo "FAIL: UIPasteboard in App/Sources (IMP-35: paste only through PasteButton)"; exit 1
fi
echo "ok"

# ACC-GR-4 (Accounts & net worth A2): a balance update, or its difference, never creates a transaction or
# changes an opening balance (no "helpful" adjustment). The files of the update flow (the Update sheet, the
# one writer of points, the account detail with its history / edit / delete) may not construct a
# TransactionRecord, use the transaction writers (TransactionEditing, `.apply(now:`, the recurring
# processor's writes) or assign `openingBalance`.
for f in App/Sources/Features/Accounts/ValueUpdateSheet.swift App/Sources/Services/ValuationService.swift \
         App/Sources/Features/Accounts/AccountDetailView.swift; do
  [ -f "$f" ] || { echo "FAIL: $f missing (ACC-GR-4)"; exit 1; }
  if grep -nE 'TransactionRecord[[:space:]]*(\.init)?[[:space:]]*\(|TransactionEditing|\.apply[[:space:]]*\([[:space:]]*now:|openingBalance[[:space:]]*[-+*/]?=[^=]|RecurringProcessor\.(markPaid|run|skip)' "$f" \
       | grep -vE '^[0-9]+: *///?'; then
    echo "FAIL: $f writes a transaction or an opening balance (ACC-GR-4: a balance update writes one point and nothing else)"; exit 1
  fi
done

# ACC-GR-12 (Accounts & net worth A4): a screenshot is read on this iPhone and never stored or passed on.
# The files of the screenshot flow (the read row and its service, OCR, the Update sheet, the new-account
# form and its editor) may not write a file, touch the receipt store, the pasteboard or UserDefaults,
# export or share anything, keep OCR text, or hold an image / its bytes / text lines in view state.
for f in App/Sources/Features/Accounts/ScreenshotRead.swift App/Sources/Services/BalanceScreenshotService.swift \
         App/Sources/Services/OCRService.swift App/Sources/Features/Accounts/ValueUpdateSheet.swift \
         App/Sources/Features/Accounts/AccountFormSections.swift App/Sources/Features/Accounts/AccountEditorView.swift; do
  [ -f "$f" ] || { echo "FAIL: $f missing (ACC-GR-12)"; exit 1; }
  if grep -nE '\.write[[:space:]]*\(|writeToFile|createFile|FileManager|FileHandle|temporaryDirectory|NSTemporaryDirectory|ReceiptStore|UIPasteboard|fileExporter|ShareLink|UIActivityViewController|UIDocumentInteractionController|ocrText|NSKeyedArchiver|UserDefaults|AppStorage|UIImageWriteToSavedPhotosAlbum|PHPhotoLibrary|@State[^=]*(UIImage|CGImage|Data[^a-zA-Z]|\[String\])' "$f" \
       | grep -vE '^[0-9]+: *///?'; then
    echo "FAIL: $f stores or passes on a screenshot (ACC-GR-12: read on this iPhone, never kept)"; exit 1
  fi
done

step "Theme: app-owned colours come from ThemePalette (THEME-5)"
# Views use Theme.positive/.negative/.warning/.info/.accent…, never system colour literals, so every
# colour meets the contrast targets in every appearance. Shared/Theme.swift is the mapping file.
# Banned: the accent colour, every hued system colour (named, `.x` shorthand, `systemX`), RGB/HSB
# and hex-string literals. Neutrals (.gray, .secondary, .primary, systemBackground) are allowed.
# Prominent buttons must use `.prominentButton()` (white label on the accent's FILL value).
HUES='green|red|orange|blue|yellow|purple|mint|teal|indigo|pink|cyan|brown'
# WIDGET1: the widget extension too; App/SharedWithWidget/ThemeColors.swift is the hex → colour mapping
# both targets compile (the extension can't compile Theme.swift).
if grep -rnE "Color\.accentColor|[^a-zA-Z_]\.accentColor\b|[^a-zA-Z_]\.($HUES)\b|Color\.($HUES)\b|\bsystem(Green|Red|Orange|Blue|Yellow|Purple|Mint|Teal|Indigo|Pink|Cyan|Brown)\b|\bColor\((red|hue):|UIColor\((red|hue):|financeHex: *\"|borderedProminent|init\((red|hue):" App/Sources App/Widget/Sources App/SharedWithWidget \
     | grep -vE '^[^:]+:[0-9]+: *///?' | grep -vE '^App/Sources/Shared/Theme\.swift:' \
     | grep -vE '^App/SharedWithWidget/ThemeColors\.swift:[0-9]+: +self\.init\(red: r, green: g, blue: b, alpha: 1\)$'; then
  echo "FAIL: colour literal or bare .borderedProminent outside Shared/Theme.swift (use Theme.* / .prominentButton())"; exit 1
fi
echo "ok"

step "FinanceCore: swift test"
# FT_SWIFT_TEST_FLAGS: optional extra `swift test` flags (default none). Set it to --disable-sandbox
# ONLY inside a restricted agent/CI sandbox that blocks nested sandbox-exec; a normal host leaves it
# unset so swift test keeps its own process sandbox.
(cd Packages/FinanceCore && swift test ${FT_SWIFT_TEST_FLAGS:-} > ../../.build/verify-core.log 2>&1)
STATUS=$?
grep -E "Executed [0-9]+ tests" .build/verify-core.log | tail -1
[ $STATUS -eq 0 ] || { echo "FAIL (see .build/verify-core.log)"; exit 1; }

step "Test build: app + both test bundles, once for every test step below"
# build-for-testing once; the Guardrails, unit and UI steps run on it with test-without-building.
if [ $REUSE -eq 1 ]; then
  scripts/test-build.sh --check || exit 1
else
  scripts/test-build.sh || exit 1
fi
# Compiler diagnostics that used to show in the app step's log (actor isolation / Sendable).
grep -E "warning: .*(isolat|Sendable)" .build/test-build.log | sed 's|^.*/src/||' | sort -u | tail -8
echo "ok"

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
  # ALERT1 bank alerts → To review: only needsReview rows, a re-delivery / off / non-transaction writes nothing.
  "BankAlertServiceTests testAlertsWriteOnlyNeedsReviewTransactions"
  "BankAlertServiceTests testDuplicateDeliveryWritesNothing"
  "BankAlertServiceTests testOffWritesNothing"
  "BankAlertServiceTests testNonTransactionAlertsWriteNothing"
  "BankAlertServiceTests testHeldGateAndNewerStoreWriteNothing"
  "BankAlertServiceTests testBulkAccountChangeTeachesAlertAccounts"
  "BankAlertServiceTests testAlertCreatesNoSettingsRowAndSavesNoUnrelatedEdits"
  "BankAlertServiceTests testUndoOfBulkAccountChangeRestoresTheLearnedAccount"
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
  # Accounts & net worth A2 fixture v0.6 (ACC-GR-19): balance updates read as written.
  "MigrationGuardrailTests testBalanceUpdatesReadAsWritten"
  # Accounts & net worth A3 fixture v0.7 (GR-18, ACC-GR-9/-10): institutions, loans, property and an unknown type read as written.
  "MigrationGuardrailTests testBanksLoansAndPropertyReadAsWritten"
  # Accounts & net worth A4 fixture v0.8 (GR-20, ACC-33): points saved from a screenshot read with their source and family.
  "MigrationGuardrailTests testScreenshotSourcesReadAsWritten"
  # Accounts & net worth A1 (ACC-GR-1, ACC-GR-2 A1 part, ACC-GR-18, ACC-8a's pinned flag).
  "MigrationGuardrailTests testTrendChartsMatchBalancesOnEveryFixture"
  "NetWorthTrendAppTests testEveryChartIsTheReportsSeriesAndEndsAtTheHeadline"
  "NetWorthTrendAppTests testChartsWriteNothing"
  "NetWorthTrendAppTests testNetWorthNoticeFlagIsWrittenOnlyWhenAbsent"
  # Portfolio P3 (performance, read-only): the gain / allocation / change screens write nothing.
  "PerformanceAppTests testPerformanceScreensWriteNothing"
  # FORECAST1 Cash ahead (read-only): the screen, the Recurring row and the Dashboard card write nothing.
  "CashAheadAppTests testCashAheadWritesNothing"
  # SUBS1 Subscriptions (read-only but for the user's actions): the screens and the card write nothing.
  "SubscriptionsAppTests testSubscriptionsWriteNothing"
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
  "ValuesImportServiceTests testEqualSampleValueBecomesYoursByItsFlagOnly"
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
  # BULK1 "Change many at once": exactly the chosen field of exactly the selected rows in one save,
  # all or nothing, transfers refused, sample flag kept, undo exact, bulk delete exact (+ receipt files).
  "BulkEditGuardrailTests testBatchChangeWritesOnlyTheChosenFieldOfTheSelectedRecordsInOneSave"
  "BulkEditGuardrailTests testSampleRowsAreEditedLikeAnyOtherAndStaySample"
  "BulkEditGuardrailTests testBatchFailedSaveRollsBackEverything"
  "BulkEditGuardrailTests testStaleRowRefusesTheWholeChangeBeforeWriting"
  "BulkEditGuardrailTests testTransferRowsAreRefusedForAccountAndCategory"
  "BulkEditGuardrailTests testUndoRestoresExactlyThePreviousValues"
  "BulkEditGuardrailTests testUndoFailedSaveRollsBack"
  "BulkEditGuardrailTests testBulkDeleteRemovesExactlyTheSelectedRecordsAndTheirReceiptFiles"
  "BulkEditGuardrailTests testBulkDeleteFailedSaveKeepsEveryRecordAndFile"
  # SORT1 "Sort uncategorized": a group writes only categoryId of exactly its ticked rows (one save);
  # transfers never listed nor written; Undo restores exactly; the screen and its entry points write nothing.
  "SortUncategorizedTests testApplyingAGroupWritesOnlyTheCategoryOfExactlyTheTickedRows"
  "SortUncategorizedTests testTransfersAreNeverListedNorWritten"
  "SortUncategorizedTests testUndoRestoresExactly"
  "SortUncategorizedTests testNothingLeftToSortWritesNothing"
  "SortUncategorizedTests testSortScreenDashboardLineAndTransactionsRowWriteNothing"
  # MERCH1 "Readable merchant names": an import with Clean up names writes cleaned names and the same
  # file again adds nothing (keys = the file's text); Clean Names… writes only the merchant of the
  # chosen rows in one save, refuses a stale plan, and Undo restores exactly.
  "MerchantCleanGuardrailTests testImportWithCleaningWritesCleanedNamesAndReimportAddsNothing"
  "MerchantCleanGuardrailTests testCleanNamesWritesOnlyTheMerchantOfTheSelectedRowsInOneSave"
  "MerchantCleanGuardrailTests testCleanNamesUndoRestoresExactly"
  "MerchantCleanGuardrailTests testCleanNamesStaleRowWritesNothing"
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
  # Import I2 (IMP-9, -11, -14, -33, -34, -35, -46; IMP-GR-1, -2, -3, -7, IMP-30e, GR-14 through a wide sheet).
  "ImportI2ServiceTests testMappingAndWhichAccountWriteNothingUntilImport"
  "ImportI2ServiceTests testMappedImportRemembersLayoutAndAccountOnlyAfterTheSave"
  "ImportI2ServiceTests testRememberedAccountArchivedOrGoneIsAskedAgain"
  "ImportI2ServiceTests testUnreadableRememberedChoicesAreIgnoredAndKept"
  "ImportI2ServiceTests testUndoPrunesRememberedAccount"
  "ImportI2ServiceTests testWideSheetGoesThroughTheValuesRules"
  "ImportI2ServiceTests testPendingRowsAndBalanceCheckChangeNothing"
  "ImportI2ServiceTests testPastedRowsReadLikeAFile"
  "ImportI2ServiceTests testGenericRememberedLayoutAsksTheSignAgain"
  # Import I3 (IMP-9 for bank presets, IMP-23, IMP-38 via YNAB, IMP-GR-1…5 through a preset; remembered mapping first).
  "ImportI3ServiceTests testBankPresetAsksWhichAccountAndImportsOnceWithUndo"
  "ImportI3ServiceTests testOtherSideAlreadySavedAddsNothingAndChangesNothing"
  "ImportI3ServiceTests testRememberedLayoutWinsOverAPreset"
  "ImportI3ServiceTests testYNABStartingBalanceIsNotIncome"
  # Import I3 .xlsx (IMP-36): the same preview / one save / undo; several sheets ask; damaged workbooks write nothing.
  "ImportXLSXServiceTests testWorkbookImportsLikeACSVWithUndo"
  "ImportXLSXServiceTests testSeveralSheetsAskAndDamagedWorkbooksWriteNothing"
  "ImportXLSXServiceTests testPositionsWorkbookIsHandedOnAsText"
  # Import I4 part 1 bank downloads (IMP-44): "Which account?" per account, the plan exactly, one save, undo; refusals write nothing.
  "ImportBankFileServiceTests testOFXImportWritesExactlyItsPlanAndUndoTakesItBack"
  "ImportBankFileServiceTests testQIFAllAccountsAsksPerAccountPairsTheTransferAndUndoes"
  "ImportBankFileServiceTests testDamagedInvestmentAndOtherCurrencyFilesWriteNothing"
  # BUDIMP1 budgets (YNAB plan, Monarch, a sheet): the preview writes nothing; Import writes exactly the plan in one
  # save; "Keep yours" never changes a budget; a failed save or a changed store writes nothing; Undo restores and
  # keeps what changed since; only budget files go to the budget preview.
  "BudgetImportServiceTests testBudgetPreviewWritesNothing"
  "BudgetImportServiceTests testBudgetImportWritesExactlyThePlanInOneSave"
  "BudgetImportServiceTests testKeepYoursNeverChangesAnExistingBudget"
  "BudgetImportServiceTests testBudgetFailedSaveWritesNothing"
  "BudgetImportServiceTests testStaleBudgetPreviewIsRefused"
  "BudgetImportServiceTests testBudgetUndoRestoresTheStoreAsBefore"
  "BudgetImportServiceTests testBudgetUndoKeepsWhatChangedSince"
  "BudgetImportServiceTests testBudgetUndoClearedByRestoreEraseAndClearSample"
  "BudgetImportServiceTests testImportAFileRoutesBudgetFilesAndOnlyThem"
  # BUDSUG1 suggested budgets: the preview writes nothing; Save writes exactly the plan in one save; Keep yours never
  # changes a budget; a failed save / changed store writes nothing; Undo restores and is cleared by restore / erase / clear sample.
  "BudgetSuggestionServiceTests testSuggestionPreviewWritesNothing"
  "BudgetSuggestionServiceTests testSuggestionApplyWritesExactlyThePlanInOneSave"
  "BudgetSuggestionServiceTests testSuggestionKeepYoursNeverChangesAnExistingBudget"
  "BudgetSuggestionServiceTests testSuggestionFailedSaveWritesNothing"
  "BudgetSuggestionServiceTests testStaleSuggestionPreviewIsRefused"
  "BudgetSuggestionServiceTests testSuggestionUndoRestoresTheStoreAsBefore"
  "BudgetSuggestionServiceTests testSuggestionUndoKeepsWhatChangedSince"
  "BudgetSuggestionServiceTests testSuggestionUndoClearedByRestoreEraseAndClearSample"
  # Import I4 part 2a investment OFX → the positions pipeline (IMP-44; P2-GR-4, -5, -7, -8, -9): exactly the plan; routing writes nothing.
  "PositionsImportServiceTests testInvestmentOFXImportChangesOnlyThePlansRecords"
  "PositionsImportServiceTests testMixedAndOtherCurrencyInvestmentOFXRoute"
  "BalanceUpdateServiceTests testBalanceUpdateSaveWritesOnlyItsPointsInOneSave"
  "BalanceUpdateServiceTests testBothFamiliesSameDayEachWriteLeavesTheOtherByteIdentical"
  "BalanceUpdateServiceTests testBalanceUpdateDeleteRemovesExactlyOne"
  "BalanceUpdateServiceTests testNegativeBalanceUpdatesExactThroughOnDiskStoreAndBackup"
  "BalanceUpdateServiceTests testTypeChangeKeepsBothFamiliesAndCountsThem"
  "BalanceUpdateServiceTests testLaunchPathWritesNoPoint"
  "ImportServiceTests testKeepTodaysBalanceNeverAppliesToAnAnchoredAccount"
  "ValuesImportServiceTests testValuesImportNeverTouchesBalanceUpdates"
  "ValuesImportServiceTests testValuesExportLeavesOutBalanceUpdatesAndRoundTrips"
  "PositionsImportServiceTests testPositionsImportNeverTouchesABalanceUpdate"
  # Accounts & net worth A3 (ACC-GR-9…11, -13; ACC-19, -23, -25, -38; Guardrails review: Undo + institution).
  "MigrationGuardrailTests testOlderStoresReadWithNoInstitutionAndNoNewTypes"
  "AccountsA3ServiceTests testUnknownTypeIsKeptVerbatimThroughEveryEdit"
  "AccountsA3ServiceTests testInstitutionWrittenOnlyWhenEditedAndKeptAcrossTypeChanges"
  "AccountsA3ServiceTests testOpeningTheEditorWritesNothing"
  "AccountsA3ServiceTests testNewLoanAndPropertyAreCreatedWithTheirFirstUpdate"
  "AccountsA3ServiceTests testExistingLoanKindStaysUntilPicked"
  "AccountsA3ServiceTests testBackupRoundTripsInstitutionLoansAndProperty"
  "ImportServiceTests testUndoKeepsACreatedAccountWhoseBankNameWasSet"
  "ImportServiceTests testLoanPaymentGroupIsLeftOutByDefault"
  # Automatic backup AB1 (AUTO_BACKUP.md §8, GR-18): AB-GR-1…5, 8…12, 16…21 (AB-GR-15: every one by name).
  "AutoBackupTests testRunChangesNothingButItsOwnKeys"
  "AutoBackupTests testStoreWithoutSettingsRowStaysWithout"
  "AutoBackupTests testNeverOverwritesExistingFolders"
  "AutoBackupTests testOnlyVerifiedBackupsAreReportedGood"
  "AutoBackupTests testEveryAutomaticBackupRestores"
  "AutoBackupTests testAutomaticJSONEqualsManualJSON"
  "MigrationGuardrailTests testAutomaticBackupOfEveryFixtureRestores"
  "AutoBackupTests testLockedDeviceInterrupts"
  "AutoBackupTests testUnreadableReceiptIsListedOnTheSecondRun"
  "AutoBackupTests testRestoreCancelsARunningBackup"
  "AutoBackupTests testBackupNeverStartsWhileTheGateIsHeld"
  "PinnedLocationsTests testAutoBackupLocationsArePinned"
  "AutoBackupTests testNewerStatusIsNotRewritten"
  "AutoBackupTests testRestoreAndEraseKeepAutoBackupSettings"
  "AutoBackupTests testNoRunWithoutAnOpenedStore"
  "AutoBackupTests testRunLeavesTheSandboxUnchanged"
  "AutoBackupTests testSaveDuringSnapshotIsRetried"
  "AutoBackupTests testEveryReferenceResolvesOrWasAlreadyDangling"
  "AutoBackupTests testNewerOwnFolderStartsANewLineage"
  "AutoBackupTests testOwnFoldersWithoutStatusStartANewLineage"
  "AutoBackupTests testNewerBackupNoticeIsShown"
  "AutoBackupTests testKilledAfterRenameIsFullyReverified"
  "AutoBackupScaleTests testTwoThousandReceiptsBackUpAndRestoreWithinMemory"
  "AutoBackupTests testManifestHashIsOfTheSourceBytes"
  "AutoBackupTests testSpaceFloor"
  "AutoBackupTests testNoUploadClaimWithoutReport"
  "BackupServiceTests testIncompleteAutomaticFolderIsRefused"
  "BackupServiceTests testManifestFolderWithoutBackupJSONIsRefusedAsIncomplete"
  "BackupServiceTests testManualBackupWithoutInfoStillRestores"
  "BackupServiceTests testStreamingRestoreStagesFileToFileAndRefusesAChangedFolder"
  "AutoBackupTests testOnlyOwnFinishedTempFoldersAreRemoved"
  "AutoBackupTests testFolderMovedOrDeletedIsUnreachableAndNothingIsWrittenElsewhere"
  "AutoBackupTests testUpToDateWritesNothingAndChangesWriteAnew"
  "AutoBackupTests testTransactionsCSVLeavesOutSampleRows"
  "AutoBackupTests testRenamedOwnFolderIsNotOwn"
  # AB1 review fixes (G-B1, G-B2, S-B1, G-N1, G-N4, G-N5, S-N2, S-N3, S-N12).
  "AutoBackupTests testKeychainInstallIdsAreAddOnly"
  "AutoBackupTests testRunOffTheMainThreadAndExpirationInterrupts"
  "AutoBackupTests testFolderHoldsExactlyTheRunFilesAndTheCSVsAreTheExports"
  # XLSX1 one Excel workbook: building it writes nothing; Restore never reads it (with / without / garbled).
  "WorkbookExportTests testWorkbookExportWritesNothing"
  "WorkbookExportTests testScreenExportsThroughWorkbookExport"
  "AutoBackupTests testRestoreIgnoresTheWorkbook"
  "AutoBackupTests testPermissionAndWriteFailuresAreNeverDamage"
  "AutoBackupTests testVerifyStopsBetweenFilesWhenTheRunMustStop"
  "AutoBackupTests testChooseDuringARunIsKept"
  "AutoBackupModelTests testLeavingTheAppDuringARunKeepsItInABackgroundTaskAndExpirationCancelsIt"
  "AutoBackupModelTests testFolderChosenWhileACancelledRunFinishes"
  "AutoBackupModelTests testResultLineSaysSampleDataIsNotBackedUp"
  # Automatic backup AB2 (AUTO_BACKUP.md §8 AB-GR-6, -7, -13, -14; AB-22, AB-24…27, AB-37).
  "AutoBackupRetentionAppTests testOnlyOwnFoldersAreEverDeleted"
  "AutoBackupRetentionAppTests testOwnershipRecheckedInsideCoordination"
  "AutoBackupRetentionAppTests testPruneOnlyAfterAVerifiedBackup"
  "AutoBackupRetentionAppTests testDailyDeleteCap"
  "AutoBackupRetentionAppTests testOtherInstallsFoldersAreKeptAndListed"
  "AutoBackupRetentionAppTests testNewerSchemaBackupIsListedNotCounted"
  "AutoBackupRetentionAppTests testBackupsListShowsEveryKindAndWritesNothing"
  "AutoBackupRetentionAppTests testBeforeRestoreBackupPrecedesTheReplace"
  "AutoBackupRetentionAppTests testBeforeRestoreBackupIsWrittenWhenUnchanged"
  "AutoBackupRetentionAppTests testAfterARestoreTheNextDailyIsNormal"
  "AutoBackupRetentionAppTests testShrinkPinIsWrittenAndKept"
  "AutoBackupRetentionAppTests testFoldersFromBeforeTheFolderWasChosenAreNeverDeleted"
  "AutoBackupRetentionAppTests testStatusWithoutChosenAtPrunesNothingThenOnlyNewer"
  "AutoBackupRetentionAppTests testShrinkPinSurvivesAForwardClockJump"
  "AutoBackupRetentionAppTests testFinderMetadataDoesNotBlockPruningOrCleanup"
  "BackupServiceTests testPartialStagingFailureChangesNothing"
  "BackupServiceTests testBackupJSONHashMismatchIsRefusedAsDamaged"
  "BackupServiceTests testRestoreForgetsTheBankAlertLogOnlyWhenItReplaced"
  "BackupServiceTests testAutomaticNameWithoutManifestIsIncomplete"
  # Accounts & net worth A4 (ACC-GR-12 screenshots never stored or passed on; ACC-33 sources).
  "BalanceScreenshotTests testScreenshotReadWritesNothing"
  "BalanceScreenshotTests testScreenshotReadKeepsNoImage"
  "BalanceScreenshotTests testScreenshotSourceOnlyWhenSavedAsRead"
  # WIDGET1 widgets (read-only): the snapshot writer changes nothing in the store, writes only its own
  # file, holds no amounts with App Lock on; its App Group and file name are pinned (GR-9).
  "WidgetSnapshotServiceTests testWritingTheSnapshotChangesNothingInTheStore"
  "WidgetSnapshotServiceTests testOnlyItsOwnFileIsWritten"
  "WidgetSnapshotServiceTests testAppLockOnWritesNoAmounts"
  "WidgetSnapshotServiceTests testSampleDataIsLabelledAndClearOrEraseRewrites"
  # ASK1 Ask Finance Tracker (read-only intents): answers are the FinanceCore sentences and the screens'
  # numbers, nothing is written, App Lock says no numbers or names, a held gate / newer store reads nothing.
  "AskIntentsTests testEachAnswerIsTheFinanceCoreSentence"
  "AskIntentsTests testNumbersAreTheScreensNumbers"
  "AskIntentsTests testIntentsAndQueriesWriteNothing"
  "AskIntentsTests testAppLockAnswersHoldNoNumbersOrNames"
  "AskIntentsTests testHeldGateAndNewerStoreAnswerWithoutReading"
  # INSIGHT1 / REVIEW1 / YEAR1 (read-only): every screen and both year exports write nothing; the review's
  # seen flag (pinned) only for the month the Dashboard line offers.
  "InsightsAppTests testWhatChangedScreensWriteNothing"
  "InsightsAppTests testMonthInReviewWritesNothing"
  "InsightsAppTests testMonthReviewSeenFlagIsWrittenOnlyForTheOfferedMonth"
  "InsightsAppTests testYearScreenAndExportsWriteNothing"
  # HOUSE1 Me & partner (read-only): the view (50/50 off and on), Reports and the Household card write nothing.
  "HouseholdAppTests testHouseholdScreensWriteNothing"
  # MOVE1 Move from another app (read-only): the checklist (every source), Check my move, Import / Export and
  # the empty Dashboard's line write nothing; every import goes through the existing flows.
  "MoveAppTests testMoveScreensWriteNothing"
  "MoveAppTests testEmptyDashboardWithTheMoveLineWritesNothing"
  "PinnedLocationsTests testWidgetSnapshotLocationIsPinned"
  # NOTIFY1 reminders (local notifications): a rebuild writes nothing to the store, touches only its own
  # identifier prefix and its own UserDefaults keys, sends nothing for sample data, generic text with App Lock.
  "ReminderServiceTests testSchedulingWritesNothingToTheStore"
  "ReminderServiceTests testDeliveredRemindersAreRemovedWhenOffOrLocked"
  "ReminderServiceTests testOnlyItsOwnIdentifierPrefixIsTouched"
  "ReminderServiceTests testSampleDataSendsNothingAndAppLockHidesNamesAndAmounts"
  "ReminderServiceTests testOnlyItsOwnDefaultsKeysAreWritten"
  "PinnedLocationsTests testReminderLocationsArePinned"
  # DESKTOP1 Open on Desktop: no data without a session, Host, pairing, CSRF, one write through
  # TransactionEditing, reads write nothing, auto-stop, the certificate, a real TLS round trip.
  "DesktopGuardrailTests testRequestsWithoutSessionGetNoData"
  "DesktopGuardrailTests testWrongHostRefused"
  "DesktopGuardrailTests testPairingCodeSingleUseExpiryAndFiveAttemptStop"
  "DesktopGuardrailTests testPostWithoutCSRFRefused"
  "DesktopGuardrailTests testAddWritesExactlyOneRecordThroughTransactionEditing"
  "DesktopGuardrailTests testReadEndpointsWriteNothing"
  "DesktopGuardrailTests testAddRefusedWhileLockedOrBusyWritesNothing"
  "DesktopGuardrailTests testServerStopsOnBackgroundIdleAndLock"
  "DesktopGuardrailTests testCertificateParsesAndIsTrustedForItsAddress"
  "DesktopGuardrailTests testLoopbackServerOverTLS"
  # DESKTOP2 Send a file to the phone: the upload opens the preview and writes nothing until confirm
  # (then only through ImportService); non-allowlisted format / renamed backup / locked / busy / an
  # import already open / no session / empty body all refuse and write nothing.
  "DesktopGuardrailTests testUploadOpensThePreviewWritesNothingAndConfirmUsesTheImportPath"
  "DesktopGuardrailTests testUploadRefusesNonAllowlistedFormatAndRenamedBackup"
  "DesktopGuardrailTests testUploadRefusalsWriteNothing"
  "DesktopGuardrailTests testUploadNearbyInputs"
  # DESKTOP1.1 Reports in the browser: every report is the phone screen's FinanceCore result.
  "DesktopReportsAppTests testEveryReportIsThePhoneScreensFinanceCoreResult"
  "DesktopReportsAppTests testPageAndReportsUseTheSettingsCurrency"
)
XCTESTRUN=$(ls -t .build/dd/Build/Products/FinanceTracker_*.xctestrun | head -1)
xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -collect-test-diagnostics never \
  -only-testing:FinanceTrackerTests/MigrationGuardrailTests -only-testing:FinanceTrackerTests/SchemaTripwireTests \
  -only-testing:FinanceTrackerTests/PinnedLocationsTests -only-testing:FinanceTrackerTests/ReceiptFilesGuardrailTests \
  -only-testing:FinanceTrackerTests/PortfolioServiceTests -only-testing:FinanceTrackerTests/CSVImportCommitTests \
  -only-testing:FinanceTrackerTests/PositionsImportServiceTests -only-testing:FinanceTrackerTests/StoreGenerationTests \
  -only-testing:FinanceTrackerTests/ValuesImportServiceTests -only-testing:FinanceTrackerTests/PreferencesNotRewrittenTests \
  -only-testing:FinanceTrackerTests/ImportServiceTests -only-testing:FinanceTrackerTests/TransactionEditingTests \
  -only-testing:FinanceTrackerTests/BulkEditGuardrailTests -only-testing:FinanceTrackerTests/SortUncategorizedTests \
  -only-testing:FinanceTrackerTests/BulkEditGuardrailTests -only-testing:FinanceTrackerTests/MerchantCleanGuardrailTests \
  -only-testing:FinanceTrackerTests/ImportInboxTests -only-testing:FinanceTrackerTests/ImportI2ServiceTests -only-testing:FinanceTrackerTests/ImportI3ServiceTests \
  -only-testing:FinanceTrackerTests/ImportXLSXServiceTests -only-testing:FinanceTrackerTests/ImportBankFileServiceTests \
  -only-testing:FinanceTrackerTests/NetWorthTrendAppTests -only-testing:FinanceTrackerTests/BalanceUpdateServiceTests \
  -only-testing:FinanceTrackerTests/AccountsA3ServiceTests -only-testing:FinanceTrackerTests/AutoBackupTests \
  -only-testing:FinanceTrackerTests/AutoBackupScaleTests -only-testing:FinanceTrackerTests/BackupServiceTests \
  -only-testing:FinanceTrackerTests/AutoBackupModelTests -only-testing:FinanceTrackerTests/BalanceScreenshotTests \
  -only-testing:FinanceTrackerTests/AutoBackupRetentionAppTests -only-testing:FinanceTrackerTests/BankAlertServiceTests \
  -only-testing:FinanceTrackerTests/PerformanceAppTests -only-testing:FinanceTrackerTests/WidgetSnapshotServiceTests \
  -only-testing:FinanceTrackerTests/CashAheadAppTests -only-testing:FinanceTrackerTests/SubscriptionsAppTests \
  -only-testing:FinanceTrackerTests/InsightsAppTests -only-testing:FinanceTrackerTests/WorkbookExportTests \
  -only-testing:FinanceTrackerTests/DesktopGuardrailTests -only-testing:FinanceTrackerTests/DesktopReportsAppTests \
  -only-testing:FinanceTrackerTests/InsightsAppTests -only-testing:FinanceTrackerTests/HouseholdAppTests \
  -only-testing:FinanceTrackerTests/BudgetImportServiceTests \
  -only-testing:FinanceTrackerTests/BudgetSuggestionServiceTests \
  -only-testing:FinanceTrackerTests/MoveAppTests \
  -only-testing:FinanceTrackerTests/ReminderServiceTests \
  -only-testing:FinanceTrackerTests/AskIntentsTests \
  > .build/verify-guardrails.log 2>&1
STATUS=$?
grep -E "error:" .build/verify-guardrails.log | sed 's|^.*/src/||' | sort -u | head -10
MISSING=0
for t in "${GUARDRAIL_TESTS[@]}"; do
  grep -q "Test Case '-\[FinanceTrackerTests.${t}\]' passed" .build/verify-guardrails.log || { echo "NOT PASSED: $t"; MISSING=1; }
done
(cd Packages/FinanceCore && swift test ${FT_SWIFT_TEST_FLAGS:-} --filter WireFormatGoldenTests > ../../.build/verify-golden.log 2>&1)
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
  # MERCH1 (IMP-47): cleaning never changes duplicate keys, overlap or unpaired groups; same file twice adds nothing.
  "MerchantCleanImportTests testCleaningNeverChangesDuplicateKeysOrGroups" "MerchantCleanImportTests testReimportingTheSameFileAddsNothing"
  "MerchantCleanerTests testNeverEmptyAndIdempotent" "BulkEditTests testMerchantsChangeWritesOnlyTheNameOfTheChosenRows"
  "MerchantCleanerTests testStatementTextBecomesReadable"
  # Import I4 part 1 (IMP-44, IMP-GR-9): OFX / QFX / QIF readers, refusals, fuzz.
  "ImportBankFileTests testOFXFilesReadToStatements" "ImportBankFileTests testCardSignsAsGivenAndPaymentsMarked"
  "ImportBankFileTests testQIFSplitsAreOneRowEach" "ImportBankFileTests testQIFAllAccountsExportOneSourceKeyEach"
  "ImportBankFileTests testRefusals" "ImportBankFileTests testOtherCurrencyIsDetectedNotConverted"
  "ImportBankFileTests testFuzzNeverCrashesOrHangs" "ImportBankFileTests testSameFITIDDifferentDetailsKeepsBothFlagged"
  "ImportBankFileTests testQIFSplitsNotAddingUpToTheTotalAreFlagged"
  # Import I4 part 2a investment OFX positions (IMP-44): last 4 only, text kept, MKTVAL flagged, refusals, fuzz.
  "PositionsOFXTests testInvestmentFilesReadToPositions" "PositionsOFXTests testReaderKeepsTheFilesText"
  "PositionsOFXTests testMarketValueUsedAndMismatchFlagged" "PositionsOFXTests testMissingSecurityListEntryIsNamedByCUSIPAndFlagged"
  "PositionsOFXTests testAvailableCashIsOneCashLine" "PositionsOFXTests testPlanUsesOFXKeyAndKeepsTheText"
  "PositionsOFXTests testRefusals" "PositionsOFXTests testFuzzNeverCrashes"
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
  # Import I2 (IMP-5 `;`/tab + decimal comma, IMP-13 day-first, IMP-33 mapping + IMP-29 guesses, IMP-14, IMP-11,
  # IMP-34 / IMP-9 remembered choices + IMP-GR-7 JSON, IMP-46 wide sheets, IMP-GR-9 fuzz).
  "ImportDelimiterTests testSemicolonAndTabAreDetectedFromTheHeader"
  "ImportDatesTests testDayFirstIsDecidedOverTheWholeColumn" "ImportDatesTests testAmbiguousColumnAsksOnce"
  "ImportNumbersTests testDecimalCommaOnlyWithEvidence" "ImportNumbersTests testSemicolonFileWithDecimalCommaAndDayFirstReadsExactly"
  "ImportMappingTests testHeaderSynonymsPrefillAsGuesses" "ImportMappingTests testMappedLayoutReadsSignsAndColumns"
  "ImportMappingTests testGuessedMappingFlagsEveryRow" "ImportMappingTests testPendingRowsAreNotAdded"
  "ImportMappingTests testBalanceColumnGivesStartingBalanceAndCheck" "ImportMappingTests testCustomLayoutNeverCreatesCategoriesUnlessChosen"
  "ImportRememberTests testLayoutStoreKeepsFiftyNewestAndFindsBySignature" "ImportRememberTests testAccountMapPreselectsOnlyFromEvidence"
  "ImportRememberTests testLastFourFromFileName" "ImportRememberTests testUnreadableAndNewerValuesAreReportedNotRewritten"
  "WideSheetTests testBothOrientationsAreDetectedByShape" "WideSheetTests testEmptyCellsAreSkippedNeverZero"
  "WideSheetTests testTotalsAreListedAndOffByDefault" "WideSheetTests testWideSheetPlansLikeItsLongForm"
  "WideSheetTests testDatesInAnyFormatAndAsHeaderText" "ImportI2FuzzTests testI2ParsersNeverCrashOrHang"
  "WireFormatGoldenTests testImportLayoutsJSONIsStable" "WireFormatGoldenTests testImportAccountMapJSONIsStable"
  # I2 review: bank/loan-looking new value accounts start off, month-only dates ask, no 1.23456 from "1.234,56",
  # ambiguous marks ask in `;` files, `-`/`n/a` never 0, generic remembered layouts.
  "WideSheetTests testBankAndLoanLookingNewAccountsStartOff" "ImportDatesTests testMonthOnlyDatesAskForTheDay"
  "ImportParserTests testAmountsAreExact" "ImportNumbersTests testAmbiguousMarksAreNoEvidenceAndAskInSemicolonFiles"
  "ImportMappingTests testGenericHeadersAreDetected"
  # Accounts & net worth A1 (ACC-4, ACC-5, ACC-6 / ACC-GR-18: one derivation, the last point is the headline).
  "BalanceTrendTests testAccountCountsOnlyFromItsStart" "BalanceTrendTests testEarliestRowOrValueStartsTheAccount"
  "BalanceTrendTests testArchivedAccountCountsUntilTheMonthOfItsLastActivity"
  "BalanceTrendTests testArchivedAccountWithMoneyLeftStepsDownAfterItsLastMonth"
  "BalanceTrendTests testLastPointIsNowAndEqualsTheHeadline" "BalanceTrendTests testMonthEndsEqualBalancesAtTheMonthsLastInstant"
  "ValueHistoryTests testUpsertTouchesOnlyItsFamily"
  "BalanceUpdatesTests testUpdateAnchorsAndLaterTransactionsAdd" "BalanceUpdatesTests testCreditCardOweAndPayment"
  "BalanceUpdatesTests testTypeChangedAccountUsesOnlyItsFamily" "BalanceUpdatesTests testSameDayUpdateReplacesInPlace"
  "BalanceUpdatesTests testDeletingTheOnlyUpdateRestoresTheOldFormula" "BalanceUpdatesTests testTransferInsideBothUpdates"
  "BalanceUpdatesTests testOweSignIsExact" "BalanceUpdatesTests testFamilyIsTheSourcePrefix"
  "BalanceUpdatesTests testHistoryEntriesOfBalanceUpdates" "BalanceUpdatesTests testSheetFactsDifferenceAndReplace"
  "BalanceUpdatesTests testNetWorthSummaryCountsUpdatedCashAccounts" "BalanceUpdatesTests testChartsFollowBalanceUpdates"
  "ValuesCSVTests testExportsLeaveOutBalanceUpdates" "ValuesCSVTests testValuesPlanComparesOnlyValues"
  "PositionsImportPlanTests testSameDayBalanceUpdateIsNeverReplaced"
  "ImportPlanTests testOweTypedNegativeIsACredit" "ImportPlanTests testKeepTodaysBalanceNeverForAnchoredAccounts"
  "ImportMappingTests testBalanceCheckFollowsABalanceUpdate"
  "BackupCodecTests testNegativeBalanceUpdatesRoundTrip" "BackupGoldenTests testV4WithBalanceUpdatesRoundTrips"
  "WireFormatGoldenTests testBalanceUpdateSourceAndFamilyAreStable"
  "ValuesCSVTests testSameDayEqualBalanceUpdateIsNotAlreadyThere"
  # Accounts & net worth A3 (ACC-GR-9…11, -13; ACC-21/-25/-28/-37/-38; Undo keeps a created account with a bank name).
  "ImportUndoPlanTests testCreatedAccountWhoseInstitutionWasSetIsKept"
  "BackupGoldenTests testV5DecodesEveryAccountField" "BackupGoldenTests testV5WithoutInstitutionIsRefused"
  "BackupGoldenTests testOlderFilesLoadWithNoInstitution"
  "BackupCodecTests testV5InstitutionAndNewTypesRoundTrip" "BackupCodecTests testOlderVersionCannotHoldA3Data"
  "WireFormatGoldenTests testLoanAndPropertyRawValuesAreStable"
  "AccountsA3Tests testUnknownTypeIsKeptByTheDomainSetter" "AccountsA3Tests testOweAndEstimateRules"
  "AccountsA3Tests testLoanWordsNeverSayUpForLessDebt" "AccountsA3Tests testMortgageWorkedExample"
  "AccountsA3Tests testNetWorthSectionsAssetsAndDebts" "AccountsA3Tests testLoanGuessesFromWholeWordsOnly"
  "AccountsA3Tests testRowsOnALoanAreNeverPairedByDefault" "AccountsA3Tests testMortgagePaymentGroupGetsTheLine"
  "AccountsA3Tests testRowsOnAPropertyAreNeverPairedByDefault" "AccountsA3Tests testRowsOnAnImportCreatedLoanAreNeverPairedByDefault"
  "AccountsA3Tests testCreatedLoanBalanceTodayIsWhatYouOwe" "AccountsA3Tests testPositionsPresetOfTheInstitutionIsListedFirst"
  "AccountsA3Tests testUndoSnapshotKeepsTheRawType" "AccountsA3Tests testLoanLookingValueAccountsStartOff"
  "OpeningBalanceEntryTests testOweFieldIsPositiveAndStoredNegative"
  "OpeningBalanceEntryTests testExistingStoredValueIsShownAsOweAndKeptExactly"
  # Automatic backup AB1 (AB-GR-11 wire formats; the due rule, lineage, space floor, upload, references).
  "WireFormatGoldenTests testAutoBackupInfoV1" "WireFormatGoldenTests testAutoBackupClaimV1"
  "WireFormatGoldenTests testAutoBackupStatusV1"
  "AutoBackupCoreTests testDueRule" "AutoBackupCoreTests testUpToDateNeedsTheSameHashFolderAndAPassingLastFolder"
  "AutoBackupCoreTests testLineageSequenceAndConflicts" "AutoBackupCoreTests testSpaceFloorBoundary"
  "AutoBackupCoreTests testUploadStateNeedsEveryFileToReportUploaded" "AutoBackupCoreTests testDanglingAndBrokenReferences"
  "AutoBackupCoreTests testFolderNamesAndTempNames" "AutoBackupCoreTests testOutcomeCopySaysWhatIsSafeFirst"
  "AutoBackupCoreTests testNewerBackupNotice" "AutoBackupCoreTests testBackOffAfterAFailedRun"
  "AutoBackupCoreTests testRejectedRunsAreNeverALineageConflict" "AutoBackupCoreTests testListingOfAnyManifestVersion"
  "AutoBackupCoreTests testDashboardLineAndUploadWarning"
  # Automatic backup AB2 (AB-21, AB-37, AB-GR-7: retention tables, shrink guard by ids, list kinds).
  "AutoBackupRetentionTests testThirtySixtyAndFourHundredDaysKeepSevenDaysAndFourWeeks"
  "AutoBackupRetentionTests testGapsCountOnlyDaysThatHaveABackup" "AutoBackupRetentionTests testTwoPerDayKeepsTheNewestOfEachDay"
  "AutoBackupRetentionTests testDSTDaysAreLocalDays" "AutoBackupRetentionTests testClockLooksWrongSuspendsPruning"
  "AutoBackupRetentionTests testFloorOfSeven" "AutoBackupRetentionTests testDailyCapAcrossRuns"
  "AutoBackupRetentionTests testNothingWithoutANewVerifiedBackup" "AutoBackupRetentionTests testPinsAreKept"
  "AutoBackupRetentionTests testTheLastGoodIsAlwaysKept" "AutoBackupRetentionTests testListKinds"
  "AutoBackupRetentionTests testStatusRetentionRoundTrips" "ShrinkGuardTests testShrinkGuardPinsByMissingIds"
  # Accounts & net worth A4 (ACC-30/31, ACC-GR-12, ACC-33 sources; Q-9 no positions).
  "WireFormatGoldenTests testScreenshotSourcesAreStableAndReadAsTheirFamilyByGeneration7"
  "BalanceScreenReaderTests testEveryExcludedLabelIsNeverACandidate" "BalanceScreenReaderTests testReadingKeepsNoAccountNumber"
  "BalanceScreenReaderTests testChaseOverviewFillsTwoOfThreeRowsAndListsTheThird"
  "BalanceScreenReaderTests testOneAccountOnAListIsChipsNeverTheTotal"
  "BalanceScreenReaderTests testSameLastFourOnTwoAccountsIsNotFilled"
  # Import I3 (IMP-5 header search, IMP-12 per-preset signs, IMP-14, IMP-20 bank markers, IMP-23, IMP-13 serials).
  "ImportHeaderSearchTests testHeaderBelowBofAPreambleIsFound" "ImportHeaderSearchTests testRowZeroIsKeptWithoutEvidence"
  "ImportPresetTests testEveryPresetFixtureDetectsToItsFormat" "ImportPresetTests testSignAndTypePerPreset"
  "ImportPresetTests testUnverifiedSignIsAskedAndTheAnswerIsUsed" "ImportPresetTests testPendingAndExcludedRows"
  "ImportPresetTests testYNABRegister" "ImportPresetTests testBankDescriptionMarkers" "ImportPresetTests testOtherSideAlreadySaved"
  "ImportPresetTests testBankCategoriesAreSuggestionsOnly" "ImportPresetTests testExcelSerialDates"
  # Import I3 .xlsx (IMP-36: limits, zip bombs, malformed files, fuzz; IMP-13 serials).
  "ImportXLSXTests testWorkbookReadsLikeTheSameCSV" "ImportXLSXTests testSheetsHiddenEmptyAndSeveral"
  "ImportXLSXTests testMalformedAndBombsAreRefused" "ImportXLSXTests testTooManyRowsInASheet"
  "ImportXLSXTests testFuzzNeverCrashes" "ImportXLSXTests testNumbersAndDateFormats"
  # ALERT1: non-transaction alerts (codes, balances, declined, …) and amount-less text add nothing.
  "BankAlertParserTests testNonTransactionAlertsAddNothing" "BankAlertParserTests testAmountIsExactAndNeverGuessed"
  # Portfolio P3: gains only from the file's cost basis (N of M, exact 38 digits), conservative classes.
  "PerformanceTests testSummaryCountsNOfMAndNeverGuesses" "PerformanceTests testThirtyEightDigitBasisIsExact"
  "PerformanceTests testAssetClassMappingIsConservative" "PerformanceTests testValueChangeExplainsMissingEnds"
  # WIDGET1: the widget snapshot (locked → no amounts, sample label, month boundaries, newer file ignored).
  "WidgetSnapshotTests testLockedSnapshotHoldsNoAmounts" "WidgetSnapshotTests testUnlockedSnapshotHoldsNoMerchantsOrNotes"
  "WidgetSnapshotTests testSampleDataIsLabelled" "WidgetSnapshotTests testMonthBoundaries"
  "WidgetSnapshotTests testFileRoundTripsAndANewerVersionIsIgnored" "WidgetSnapshotTests testDeepLinks"
  # ASK1: the Ask answers' lock rule and their equality with the Dashboard's comparison.
  "AskAnswersTests testAppLockAnswersHoldNoNumbersOrNames" "AskAnswersTests testSpendingIsTheDashboardsMonthComparison"
  # INSIGHT1 / REVIEW1 / YEAR1: the numbers the summaries and the tax-time exports carry.
  "InsightsTests testMeaningfulNeedsFiftyAndTwentyFivePercent" "InsightsTests testShortHistoryGivesNothing"
  "InsightsTests testRefundsLowerTheirCategoryIncomeDoesNot" "InsightsTests testTransfersNeverCount"
  "InsightsTests testPersonFilterRespected" "InsightsTests testMonthBoundariesSameDaysAndClamping"
  "InsightsTests testMinimumScalesWithTheCurrencyUnit"
  "MonthReviewTests testIncomeSpendingSavedAndRateAreReportsNumbers" "MonthReviewTests testTopCategoriesRollUpAndCarryTodaysBudget"
  "MonthReviewTests testNetWorthChangeIsTheMonthEndPointsOfTheReportsSeries"
  "YearSummaryTests testMonthsAreCashFlowsMonthsAndStopAtTheCurrentMonth" "YearSummaryTests testCategoryTotalsCSV"
  "YearSummaryTests testTaggedCSVIsTheTransactionsFormatForTheYearOnly"
  "WireFormatGoldenTests testYearExportsHeaderAndRowAreStable"
  "DashboardLayoutTests testWhatChangedCardIsHiddenUntilTurnedOn"
  # DESKTOP1: the parser (fuzz), pairing / session, the router's policy, lifecycle, DER, JSON.
  "HTTPParserTests testRefusals" "HTTPParserTests testFuzzNeverCrashes" "HTTPParserTests testResponseSerializationCannotBeSplit"
  "DesktopAuthTests testCodeIsEightUniformDigitsAndSingleUse" "DesktopAuthTests testCodeExpiresAfterTwoMinutes"
  "DesktopAuthTests testFiveWrongAttemptsStop" "DesktopAuthTests testOneSessionAtATime"
  "DesktopRouterTests testRequestsWithoutSessionGetNoData" "DesktopRouterTests testWrongHostRefused"
  "DesktopRouterTests testPostWithoutCSRFRefused" "DesktopRouterTests testPairingSetsAStrictCookieAndCodeIsSingleUse"
  "DesktopRouterTests testEveryResponseCarriesSecurityHeaders" "DesktopRouterTests testRateLimit"
  "DesktopLifecycleTests testIdleStopAfterTenMinutesWithoutARequest" "DesktopLifecycleTests testEveryNonActivePhaseStops"
  "DesktopRouterTests testOnlySessionRequestsResetIdle" "DesktopRouterTests testNoSessionFloodDoesNotRateLimitTheSession"
  # DESKTOP2 "Send a file to the phone": the body-limit resolver, the fuzz with it, the upload route.
  "HTTPParserTests testUploadBodyLimitResolverRaisesOnlyTheUploadPathWhenAuthorized"
  "HTTPParserTests testFuzzWithUploadResolverNeverCrashes"
  "DesktopRouterTests testUploadRequiresSessionCSRFAndOctetStream"
  "DesktopRouterTests testUploadFormatAllowlistAndRefusalStatuses"
  "DERCertificateTests testCertificateStructure" "DesktopJSONTests testDashboardAccountsBudgetsAndRows"
  # DESKTOP1.1: report paths are session GETs only; each report is the phone's FinanceCore result.
  "DesktopReportsTests testReportPathsAreSessionGETsOnly"
  # HOUSE1: owner from the account, joint never split, transfers between you are not spending, refunds.
  "HouseholdReportTests testOwnerComesFromTheAccount" "HouseholdReportTests testJointIsItsOwnColumnAndHalfAddsUp"
  "HouseholdReportTests testTransfersBetweenPersonsAreMovesNotSpending" "HouseholdReportTests testRefundsLowerSpendingNotIncome"
  "DashboardLayoutTests testHouseholdCardIsHiddenUntilTurnedOn"
  # BUDIMP1 budgets: latest full month, sources' left-out rows with the reason, Keep yours by default, Undo rules, fuzz.
  "BudgetImportTests testYNABPlanPicksTheLatestFullMonthAndIgnoresActivityAndAvailable"
  "BudgetImportTests testYNABLeavesOutHiddenCreditCardInflowAndZeroRowsWithTheReason"
  "BudgetImportTests testMonarchBudgetExport" "BudgetImportTests testSheetWithCategoryAndAmountIsDetectedForMapping"
  "BudgetImportTests testTransactionsPositionsAndValuesFilesAreNotBudgets"
  "BudgetImportTests testPlanMatchesFoldedNamesCreatesNewAndKeepsYoursByDefault"
  "BudgetImportTests testSameAmountArchivedAmbiguousAndTwiceAreNotWritten"
  "BudgetImportTests testUndoTakesBackOnlyWhatIsUnchanged" "BudgetImportTests testMutatedBudgetFilesNeverCrash"
  # BUDSUG1 suggestions: median, calm rounding, short history, refunds, roll-up, sample scope, Keep yours by default.
  "BudgetSuggestionsTests testMedianTable" "BudgetSuggestionsTests testRoundingTiers" "BudgetSuggestionsTests testShortHistory"
  "BudgetSuggestionsTests testRefundsLowerSpendingTransfersAndIncomeDoNot" "BudgetSuggestionsTests testChildrenRollUpToTheirParent"
  "BudgetSuggestionsTests testSampleDataIsLeftOutWhenTheUserHasOwnTransactions"
  "BudgetSuggestionsTests testPersonFilterIsNeverAppliedEveryAccountCounts"
  "BudgetSuggestionsTests testPlanAddsNewKeepsYoursByDefaultAndReplacesOnlyWhenChosen"
  # XLSX1 workbook writer: every sheet reads back through our XLSXReader, never a formula, golden sheet XML.
  "XLSXWriterTests testEverySheetReadsBackToTheSameValues" "XLSXWriterTests testFormulaLikeTextIsNeverAFormula"
  "XLSXWriterTests testGoldenSheetXML" "XLSXWriterTests testNumbersAndDates"
  "XLSXWriterTests testLongTextIsCutAtExcelsLimitAndEscapesRoundTrip" "XLSXWriterTests testPackageIsAValidDeterministicZip"
  # SORT1: which rows are uncategorized (never transfers) and a group plan is exactly its ticked rows.
  "UncategorizedGroupsTests testUncategorizedRowsTable" "UncategorizedGroupsTests testPlanNeverIncludesATransferEvenIfItsIdIsInTheGroup"
  "UncategorizedGroupsTests testPlanIsExactlyTheTickedStillUncategorizedRowsAndOnlyTheCategory"
  # NOTIFY1: App Lock → no names or amounts in any reminder; sample rules never remind; 64-cap soonest first.
  "ReminderPlanTests testAppLockGenericText" "ReminderPlanTests testEndedPausedProcessedAutomaticAndSampleRules"
  "ReminderPlanTests testSixtyFourCapKeepsTheSoonest" "ReminderPlanTests testBudgetHeadsUpAt80And100OncePerMonth"
)
(cd Packages/FinanceCore && swift test ${FT_SWIFT_TEST_FLAGS:-} --filter 'BackupGoldenTests|BackupCodecTests|PortfolioBalancesTests|ValueHistoryTests|PositionsImportPlanTests|DecimalTextTests|PositionsCSVTests|WireFormatGoldenTests|ValuesCSVTests|DashboardLayoutTests|ImportReaderTests|ImportDetectorTests|ImportParserTests|TransferMatcherTests|ImportPlanTests|ImportUndoPlanTests|ImportFuzzAndPerformanceTests|CategoryMapperTests|ImportSeveralFilesTests|ImportBalancesTests|ImportNotesTests|ImportDelimiterTests|ImportDatesTests|ImportNumbersTests|ImportMappingTests|ImportRememberTests|WideSheetTests|ImportI2FuzzTests|ImportHeaderSearchTests|ImportPresetTests|ImportXLSXTests|BalanceTrendTests|BalanceUpdatesTests|AccountsA3Tests|OpeningBalanceEntryTests|AutoBackupCoreTests|BalanceScreenReaderTests|AutoBackupRetentionTests|ShrinkGuardTests|BankAlertParserTests|PerformanceTests|ImportBankFileTests|PositionsOFXTests|WidgetSnapshotTests|InsightsTests|MonthReviewTests|YearSummaryTests|HTTPParserTests|DesktopAuthTests|DesktopRouterTests|DesktopAddDecodeTests|DesktopLifecycleTests|DERCertificateTests|DesktopJSONTests|HouseholdReportTests|BudgetImportTests|XLSXWriterTests|DesktopReportsTests|UncategorizedGroupsTests|ReminderPlanTests|BudgetSuggestionsTests|AskAnswersTests|BulkEditTests|MerchantCleanImportTests|MerchantCleanerTests' \
   > ../../.build/verify-portfolio-core.log 2>&1) || GOLDEN=1
for t in "${CORE_GUARDRAILS[@]}"; do
  grep -q "Test Case '-\[FinanceCoreTests.${t}\]' passed" .build/verify-portfolio-core.log \
    || grep -q "Test Case '${t%% *}.${t##* }' passed" .build/verify-portfolio-core.log \
    || { echo "NOT PASSED (core): $t"; GOLDEN=1; }
done
# GR-7 bookkeeping must be seen running by name too (a rename would drop it silently).
(cd Packages/FinanceCore && swift test ${FT_SWIFT_TEST_FLAGS:-} --filter ReceiptFileOwnershipTests > ../../.build/verify-gr7-core.log 2>&1) || GOLDEN=1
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
              App/Sources/Features/ImportExport/IncomingImport.swift App/Sources/App/RootView.swift
              App/Tests/ImportI2ServiceTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/ImportI2Tests.swift
              App/Sources/Features/ImportExport/ImportMappingView.swift App/Sources/Features/ImportExport/ValuesImportView.swift
              App/Sources/App/LaunchOptions.swift App/Tests/NetWorthTrendAppTests.swift
              Packages/FinanceCore/Sources/FinanceCore/Reports Packages/FinanceCore/Tests/FinanceCoreTests/BalanceTrendTests.swift
              App/Tests/AccountsA3ServiceTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/AccountsA3Tests.swift
              Packages/FinanceCore/Sources/FinanceCore/Suggestions/Institutions.swift App/Sources/Features/Accounts/AccountEditorView.swift
              Packages/FinanceCore/Sources/FinanceCore/AutoBackup Packages/FinanceCore/Tests/FinanceCoreTests/AutoBackupCoreTests.swift
              App/Tests/AutoBackupTests.swift App/Tests/AutoBackupScaleTests.swift App/Tests/AutoBackupTestSupport.swift
              App/Tests/AutoBackupModelTests.swift App/Tests/AutoBackupRetentionAppTests.swift
              Packages/FinanceCore/Tests/FinanceCoreTests/AutoBackupRetentionTests.swift
              App/Sources/Features/Settings/AutoBackupListView.swift App/Sources/Features/Settings/BeforeChangeBackup.swift
              App/Sources/Features/Settings/SettingsView.swift
              App/Tests/BackupServiceTests.swift App/Sources/Features/Settings/AutoBackupModel.swift
              App/Sources/Features/Settings/AutoBackupSection.swift App/Sources/Features/ImportExport/ImportExportView.swift
              App/SharedWithWidget App/Tests/WidgetSnapshotServiceTests.swift
              Packages/FinanceCore/Tests/FinanceCoreTests/WidgetSnapshotTests.swift
              App/Sources/Desktop Packages/FinanceCore/Sources/FinanceCore/Desktop App/Tests/DesktopGuardrailTests.swift
              Packages/FinanceCore/Tests/FinanceCoreTests/DesktopCoreTests.swift
              App/Tests/BudgetImportServiceTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/BudgetImportTests.swift
              App/Sources/Features/Budgets/BudgetsView.swift App/Sources/Features/Budgets/BudgetImportPreviewView.swift
              App/Tests/BudgetSuggestionServiceTests.swift App/Sources/Features/Budgets/BudgetSuggestionsView.swift
              Packages/FinanceCore/Sources/FinanceCore/Budgets Packages/FinanceCore/Tests/FinanceCoreTests/BudgetSuggestionsTests.swift
              App/Tests/WorkbookExportTests.swift Packages/FinanceCore/Tests/FinanceCoreTests/XLSXWriterTests.swift)
  CHANGED=$( { git diff --name-only "$BASE" -- "${DATA_PATHS[@]}"; git ls-files --others --exclude-standard -- "${DATA_PATHS[@]}"; } | sort -u)
  [ -n "$CHANGED" ] && printf 'NOTE: data-safety files changed since the last Guardrails sign-off (%s) — need Guardrails PM review:\n%s\n' \
    "$(git describe --always "$BASE")" "$CHANGED"
fi
echo "ok"

step "App: unit tests ($SIM_NAME)"
xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -collect-test-diagnostics never -only-testing:FinanceTrackerTests \
  > .build/verify-app.log 2>&1
STATUS=$?
grep -E "error:|warning: .*(isolat|Sendable)|Executed [0-9]+ tests|Terminating app|^WARNING:" .build/verify-app.log | sed 's|^.*/src/||' | sort -u | tail -8
[ $STATUS -eq 0 ] || { echo "FAIL (see .build/verify-app.log)"; exit 1; }

step "Release build (test hooks must be compiled out)"
xcodebuild -scheme FinanceTracker -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/dd-release OTHER_SWIFT_FLAGS='$(inherited) '"${FT_EXTRA_SWIFT_FLAGS:-}" build > .build/verify-release.log 2>&1 \
  || { echo "FAIL (see .build/verify-release.log)"; exit 1; }
BIN=.build/dd-release/Build/Products/Release-iphonesimulator/FinanceTracker.app/FinanceTracker
[ -f "$BIN" ] || { echo "FAIL: release binary not found at $BIN"; exit 1; }
if strings "$BIN" | grep -q UITest; then echo "FAIL: test hooks found in the release binary"; exit 1; fi
# WIDGET1: the widget extension is built and embedded with the app, without test hooks either.
WBIN=.build/dd-release/Build/Products/Release-iphonesimulator/FinanceTracker.app/PlugIns/FinanceTrackerWidget.appex/FinanceTrackerWidget
[ -f "$WBIN" ] || { echo "FAIL: widget extension not embedded at $WBIN"; exit 1; }
if strings "$WBIN" | grep -q UITest; then echo "FAIL: test hooks found in the widget extension"; exit 1; fi
# DESKTOP1: the DEBUG-only loopback interface and test identity can't exist in a Release build.
if strings "$BIN" | grep -qE 'desktopLoopbackForTestsOnly|financetracker\.desktop\.tests'; then
  echo "FAIL: the Desktop test interface / identity is in the release binary"; exit 1
fi
echo "ok"

if [ "$MODE" != fast ]; then
  if [ "$MODE" = quick ]; then
    step "UI tests: SMOKE subset (scripts/ui-smoke.txt; every name must exist and pass) — NOT the full gate"
    scripts/ui-test.sh --reuse-build --smoke || { echo "FAIL (see .build/ui-test.log)"; exit 1; }
  else
    step "UI tests: all"
    scripts/ui-test.sh --reuse-build || { echo "FAIL (see .build/ui-test.log)"; exit 1; }
  fi
  # SwiftUI runtime issues ("Invalid frame dimension", …) are logged as test warnings. They have
  # crashed XCTest's log hook before (flaky "app crashed"), so any of them fails the gate. Serial runs
  # print them in the log; the result bundle has them in every run, also parallel (ui-test.sh).
  if grep -E "^<unknown>:0: warning: .*\] : " .build/ui-test.log | grep -v "XCTSkip" \
     || grep -v "XCTSkip" .build/ui-test-warnings.txt; then
    echo "FAIL: SwiftUI runtime warnings in UI tests (above)"; exit 1
  fi
fi
case "$MODE" in
  full) printf '\nALL GREEN (full gate, %s)\n' "$(elapsed)" ;;
  quick) printf '\nQUICK GATE GREEN (%s) — smoke UI only; run the full gate before review\n' "$(elapsed)" ;;
  fast) printf '\nFAST GATE GREEN (%s) — no UI tests; run the full gate before review\n' "$(elapsed)" ;;
esac
