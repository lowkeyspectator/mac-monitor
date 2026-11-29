#!/bin/zsh
# Builds a test binary and runs Mac Monitor's built-in checks.
#
#   Scripts/test.sh              unit checks, UI tests and stress tests
#   Scripts/test.sh unit         parsers, rules, scanner, path guard, cleaner…   (seconds)
#   Scripts/test.sh ui [name]    hosts the real views and presses their controls (about 3 minutes)
#   Scripts/test.sh stress [name]  heavy load: big trees, thousands of processes, rapid presses
#
# Everything runs against a throw-away home folder. Commands that would change the Mac
# (quit, shut down simulators, a tool's cleanup command, login items) are recorded, not run.
# The binary gets a unique name so its preferences never mix with the real app's.
set -e
cd "$(dirname "$0")/.."
OUT=${TMPDIR:-/tmp}/mm-test-$$; mkdir -p "$OUT"
BIN="mmtest-$$"
echo "Compiling…"
swiftc -parse-as-library -swift-version 5 \
  -framework IOKit -framework SwiftUI -framework AppKit -framework ServiceManagement \
  Sources/*.swift -o "$OUT/$BIN"
RC=0
run() { echo "== $1 $2 =="; "$OUT/$BIN" "--$1" ${2:+$2} || RC=1 }
case "${1:-all}" in
  unit)   run selftest "$2" ;;
  ui)     run uitest "$2" ;;
  stress) run stress "$2" ;;
  all)    run selftest; run uitest; run stress ;;
  *)      echo "usage: $0 [unit|ui|stress] [name]"; RC=2 ;;
esac
defaults delete "$BIN" >/dev/null 2>&1 || true
rm -rf "$OUT"
exit $RC
