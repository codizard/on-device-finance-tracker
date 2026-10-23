#!/usr/bin/env bash
# Linux verification: FinanceCore tests + syntax parse of every app Swift file.
# Usage: scripts/verify-linux.sh   (needs Swift toolchain; BIN_PATH from ~/tools/swift/BIN_PATH.txt)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${SWIFT_BIN:-$(cat "$HOME/tools/swift/BIN_PATH.txt" 2>/dev/null)}"
[ -n "$BIN" ] && export PATH="$BIN:$PATH"
mkdir -p "$ROOT/.build/tmp"; export TMPDIR="$ROOT/.build/tmp"   # session scratch may vanish
status=0

echo "== FinanceCore: swift test"
if (cd "$ROOT/Packages/FinanceCore" && swift test > "$TMPDIR/test.log" 2>&1); then
  grep -E "Executed [0-9]+ tests" "$TMPDIR/test.log" | tail -1
else
  echo "FAIL"; grep -E "error:|failed|XCTAssert" "$TMPDIR/test.log" | head -40; status=1
fi

echo "== App: swiftc -parse"
count=0
while IFS= read -r f; do
  count=$((count+1))
  swiftc -parse "$f" > /dev/null 2> "$TMPDIR/parse.err" || { echo "PARSE FAIL $f"; head -5 "$TMPDIR/parse.err"; status=1; }
done < <(find "$ROOT/App" -name '*.swift' | sort)
echo "parsed $count files"

[ $status -eq 0 ] && echo "VERIFY: GREEN" || echo "VERIFY: RED"
exit $status
