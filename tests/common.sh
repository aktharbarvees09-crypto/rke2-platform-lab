#!/usr/bin/env bash
# common.sh - test helpers, sourced by the tests/*_test.sh scripts.
# shellcheck disable=SC2034
# shellcheck source=scripts/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib.sh"
failures=0
step() { echo; echo "### $*"; }
ok() { echo "  ok: $*"; }
bad() { echo "  NOT OK: $*"; failures=$((failures + 1)); }
equals() { if [ "$2" = "$3" ]; then ok "$1 = $3"; else bad "$1 is '$3', expected '$2'"; fi; }
check() { local d=$1; shift; if "$@" > /dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
finish() {
  echo
  if [ "$failures" -eq 0 ]; then echo "ALL $1 TESTS PASSED"; else echo "$failures $1 TEST(S) FAILED"; exit 1; fi
}
