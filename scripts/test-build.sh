#!/bin/bash
# Builds the app and both test bundles ONCE for testing; verify.sh and ui-test.sh then run every test
# step with `test-without-building` on this build (no recompiling between steps).
#
#   scripts/test-build.sh          # xcodegen + build-for-testing (log: .build/test-build.log)
#   scripts/test-build.sh --check  # is the existing build usable? (no source file changed since it)
#
# The build lives in .build/dd (the same DerivedData as before). After a successful build a stamp
# file is written with a CONTENT hash of the tree it was built from; `--check` fails when the build
# or the stamp is missing, or when the hash of the tree now differs (an edited, added or DELETED
# source, test, fixture or project file — never file times, which a copy or checkout can keep).
# Code coverage is off (nothing reads it; instrumenting made builds and test runs slower).
# Env: SIM_NAME (default "iPhone 16"; only names the build's platform — the simulator isn't booted).
set -uo pipefail
cd "$(dirname "$0")/.."
SIM_NAME="${SIM_NAME:-iPhone 16}"
DD=.build/dd
STAMP=$DD/ft-test-build.stamp
mkdir -p .build

# The files a test build is made of. A change to any of them makes a reused build stale.
SOURCES=(App Packages/FinanceCore/Sources Packages/FinanceCore/Package.swift project.yml)

xctestrun() { ls -t "$DD"/Build/Products/FinanceTracker_*.xctestrun 2>/dev/null | head -1; }

# Content hash of the build's inputs: the index entries (path + blob hash) of every tracked file, the
# uncommitted diff against HEAD (edits AND deletions) and every untracked file with its own hash.
# Outside git: every file's path and hash.
content_hash() {
  if git rev-parse --git-dir >/dev/null 2>&1; then
    {
      git ls-files -s -- "${SOURCES[@]}"
      git diff HEAD --binary -- "${SOURCES[@]}"
      git ls-files --others --exclude-standard -z -- "${SOURCES[@]}" | xargs -0 -I{} sh -c 'printf "%s " "{}"; shasum -a 256 < "{}"'
    } | shasum -a 256 | cut -d' ' -f1
  else
    find "${SOURCES[@]}" -type f ! -name .DS_Store -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1
  fi
}

if [ "${1:-}" = "--check" ]; then
  RUN=$(xctestrun)
  if [ -z "$RUN" ] || [ ! -f "$STAMP" ]; then
    echo "FAIL: no test build in $DD (run without --reuse-build first)"; exit 1
  fi
  if [ "$(head -1 "$STAMP")" != "$(content_hash)" ]; then
    printf 'FAIL: the tree changed since the test build (%s) — run without --reuse-build\n' "$(sed -n 2p "$STAMP")"
    git status --short -- "${SOURCES[@]}" 2>/dev/null | head -5
    exit 1
  fi
  echo "reusing the test build of $(sed -n 2p "$STAMP")"
  exit 0
fi

xcodegen generate >/dev/null || { echo "FAIL: xcodegen generate"; exit 1; }
# The stamp's hash is taken BEFORE the build: a file edited while it compiles makes the build stale.
NEXT=$(mktemp)
content_hash > "$NEXT"
echo "$(date '+%Y-%m-%d %H:%M:%S'), $(git rev-parse --short HEAD 2>/dev/null)$( [ -n "$(git status --porcelain 2>/dev/null | head -1)" ] && echo ' + uncommitted changes')" >> "$NEXT"
# FT_EXTRA_SWIFT_FLAGS: optional extra swiftc flags (default none). Used only to pass -disable-sandbox
# inside a restricted CI/agent sandbox where the macro plugin server can't start; inert otherwise.
xcodebuild -scheme FinanceTracker -destination "platform=iOS Simulator,name=$SIM_NAME" \
  -derivedDataPath "$DD" -enableCodeCoverage NO OTHER_SWIFT_FLAGS='$(inherited) '"${FT_EXTRA_SWIFT_FLAGS:-}" \
  build-for-testing > .build/test-build.log 2>&1
STATUS=$?
grep -E "error:|\*\* TEST BUILD" .build/test-build.log | sed 's|^.*/src/||' | sort -u | head -10
if [ $STATUS -ne 0 ] || [ -z "$(xctestrun)" ]; then
  echo "FAIL: build-for-testing (see .build/test-build.log)"; exit 1
fi
mv "$NEXT" "$STAMP"
exit 0
