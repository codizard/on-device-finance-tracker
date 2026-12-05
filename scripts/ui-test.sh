#!/bin/bash
# Runs UI tests in the simulator and exports their screenshots as named PNGs.
#
#   scripts/ui-test.sh                                  # all UI tests
#   scripts/ui-test.sh WalkthroughTests                 # one class
#   scripts/ui-test.sh WalkthroughTests/testOnboarding  # one test (several ids may be given)
#   scripts/ui-test.sh --smoke                          # the smoke subset (scripts/ui-smoke.txt)
#   scripts/ui-test.sh --reuse-build EntryFormTests     # no compile: rerun on the existing test build
#
# Builds once (`scripts/test-build.sh`, build-for-testing) unless --reuse-build, then runs the tests
# with `test-without-building`. --reuse-build refuses a build older than any source file.
# Output: .build/ui-snaps/latest/<Test>/<snap>.png (previous run kept as .build/ui-snaps/previous),
# log at .build/ui-test.log, result bundle at .build/ui-test.xcresult, one line per test
# ("Class/test passed|failed seconds") at .build/ui-test-results.txt. With --smoke every listed test
# must exist and be seen passing. Exit code non-zero if any test failed.
# Env: SIM_NAME (default "iPhone 16"); UI_WORKERS (parallel simulator clones, default 1 = serial);
#      UI_ANIMATIONS=1 (run the app WITH animations; default off, `-UITestNoAnimations`).
set -uo pipefail
cd "$(dirname "$0")/.."

SIM_NAME="${SIM_NAME:-iPhone 16}"
UI_WORKERS="${UI_WORKERS:-1}"
REUSE=0
SMOKE=0
IDS=()
for arg in "$@"; do
  case "$arg" in
    --reuse-build) REUSE=1 ;;
    --smoke) SMOKE=1 ;;
    -*) echo "unknown option $arg"; exit 2 ;;
    *) IDS+=("$arg") ;;
  esac
done

SMOKE_FILE=scripts/ui-smoke.txt
if [ $SMOKE -eq 1 ]; then
  [ ${#IDS[@]} -eq 0 ] || { echo "--smoke runs the smoke list only (no test ids)"; exit 2; }
  # Every smoke name must exist in App/UITests (a renamed or deleted test fails, like the guardrails).
  MISSING=0
  while read -r t; do
    cls=${t%%/*} name=${t##*/}
    if [ ! -f "App/UITests/$cls.swift" ] || ! grep -qE "func $name\(\)" "App/UITests/$cls.swift"; then
      echo "SMOKE TEST NOT FOUND: $t"; MISSING=1
    fi
    IDS+=("$t")
  done < <(grep -vE '^[[:space:]]*(#|$)' "$SMOKE_FILE" | sed -E 's/[[:space:]]+#.*$//; s/[[:space:]]+$//')
  [ $MISSING -eq 0 ] || { echo "FAIL: $SMOKE_FILE names tests that don't exist"; exit 1; }
  [ ${#IDS[@]} -gt 0 ] || { echo "FAIL: $SMOKE_FILE is empty"; exit 1; }
fi

ONLY=()
if [ ${#IDS[@]} -gt 0 ]; then
  for t in "${IDS[@]}"; do ONLY+=(-only-testing:"FinanceTrackerUITests/$t"); done
else
  ONLY=(-only-testing:FinanceTrackerUITests)
fi

if [ $REUSE -eq 1 ]; then
  scripts/test-build.sh --check || exit 1
else
  scripts/test-build.sh || exit 1
fi
XCTESTRUN=$(ls -t .build/dd/Build/Products/FinanceTracker_*.xctestrun | head -1)

PARALLEL=()
if [ "$UI_WORKERS" -gt 1 ]; then
  PARALLEL=(-parallel-testing-enabled YES -parallel-testing-worker-count "$UI_WORKERS")
else
  PARALLEL=(-parallel-testing-enabled NO)
fi
# xcodebuild hands TEST_RUNNER_<NAME> to the test runner as <NAME> (FinanceUITestCase.animationsByDefault).
[ "${UI_ANIMATIONS:-0}" = "1" ] && export TEST_RUNNER_UITEST_ANIMATIONS=1

RESULT=.build/ui-test.xcresult
rm -rf "$RESULT"
START=$(date +%s)
xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -resultBundlePath "$RESULT" -collect-test-diagnostics never "${PARALLEL[@]}" "${ONLY[@]}" > .build/ui-test.log 2>&1
STATUS=$?

grep -iE "error:|Test Case .*(passed|failed)|\*\* TEST" .build/ui-test.log | sed 's|^.*/src/||'

# Per-test results from the result bundle (the same in serial and parallel runs; a parallel run's
# log has no per-test output): .build/ui-test-results.txt, and every runtime warning (SwiftUI
# "Invalid frame dimension", …) to .build/ui-test-warnings.txt — verify.sh fails on any.
RESULTS=.build/ui-test-results.txt
WARNINGS=.build/ui-test-warnings.txt
: > "$RESULTS"; : > "$WARNINGS"
if xcrun xcresulttool get test-results tests --path "$RESULT" --compact > .build/ui-test-results.json 2>/dev/null; then
  python3 - .build/ui-test-results.json "$RESULTS" "$WARNINGS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
results, warnings = [], []
def walk(node, test=None):
    kind = node.get("nodeType")
    if kind == "Test Case":
        ident = node.get("nodeIdentifier", node.get("name", "?")).replace("()", "")
        results.append(f'{ident} {node.get("result", "unknown").lower()} {node.get("durationInSeconds", 0):.1f}')
        test = ident
    elif kind == "Runtime Warning":
        warnings.append(f'{test}: {node.get("name", "")}')
    for child in node.get("children", []):
        walk(child, test)
for n in data.get("testNodes", []):
    walk(n)
open(sys.argv[2], "w").write("".join(r + "\n" for r in results))
open(sys.argv[3], "w").write("".join(w + "\n" for w in warnings))
PY
fi
PASSED=$(grep -c ' passed ' "$RESULTS")
FAILED=$(grep -cvE ' (passed|skipped) ' "$RESULTS")
echo "UI tests: $PASSED passed, $FAILED failed or not run, workers $UI_WORKERS, $(( ($(date +%s) - START) / 60 )) min $(( ($(date +%s) - START) % 60 )) s"
[ -s "$WARNINGS" ] && { echo "Runtime warnings:"; cat "$WARNINGS"; }
if [ $SMOKE -eq 1 ]; then
  for t in "${IDS[@]}"; do
    grep -qxE "${t} passed [0-9.]+" "$RESULTS" || { echo "SMOKE TEST NOT PASSED: $t"; STATUS=1; }
  done
fi
[ $STATUS -eq 0 ] && [ "$PASSED" -eq 0 ] && { echo "FAIL: no UI test was seen passing"; STATUS=1; }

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
