#!/bin/bash
# Runs UI tests in the simulator and exports their screenshots as named PNGs.
#
#   scripts/ui-test.sh                                  # all UI tests
#   scripts/ui-test.sh WalkthroughTests                 # one class
#   scripts/ui-test.sh WalkthroughTests/testOnboarding  # one test
#
# Output: .build/ui-snaps/latest/<Test>/<snap>.png (previous run kept as .build/ui-snaps/previous),
# log at .build/ui-test.log, result bundle at .build/ui-test.xcresult. Exit code = xcodebuild's.
# Env: SIM_NAME (default "iPhone 16").
set -uo pipefail
cd "$(dirname "$0")/.."

SIM_NAME="${SIM_NAME:-iPhone 16}"
ONLY=()
if [ $# -gt 0 ]; then ONLY=(-only-testing:"FinanceTrackerUITests/$1"); else ONLY=(-only-testing:FinanceTrackerUITests); fi

[ -d FinanceTracker.xcodeproj ] || xcodegen generate >/dev/null
RESULT=.build/ui-test.xcresult
rm -rf "$RESULT"
xcodebuild -scheme FinanceTracker -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -derivedDataPath .build/dd -resultBundlePath "$RESULT" -collect-test-diagnostics never "${ONLY[@]}" test > .build/ui-test.log 2>&1
STATUS=$?

grep -E "error:|Test Case .*(passed|failed)|\*\* TEST" .build/ui-test.log | sed 's|^.*/src/||'

SNAPS=.build/ui-snaps
rm -rf "$SNAPS/previous"; [ -d "$SNAPS/latest" ] && mv "$SNAPS/latest" "$SNAPS/previous"
RAW=$(mktemp -d)
if xcrun xcresulttool export attachments --path "$RESULT" --output-path "$RAW" >/dev/null 2>&1; then
  python3 - "$RAW" "$SNAPS/latest" <<'PY'
import json, os, re, shutil, sys
raw, out = sys.argv[1], sys.argv[2]
manifest = json.load(open(os.path.join(raw, "manifest.json")))
count = 0
for test in manifest:
    name = re.sub(r"[^A-Za-z0-9_.-]", "", test.get("testIdentifier", "test").split("/")[-1])
    for a in test.get("attachments", []):
        label = a.get("suggestedHumanReadableName") or a["exportedFileName"]
        label = re.sub(r"_\d+_[0-9A-F-]{36}", "", label)       # drop Xcode's index + UUID suffix
        dest = os.path.join(out, name)
        os.makedirs(dest, exist_ok=True)
        shutil.copy(os.path.join(raw, a["exportedFileName"]), os.path.join(dest, label))
        count += 1
print(f"{count} screenshots -> {out}")
PY
fi
rm -rf "$RAW"
exit $STATUS
