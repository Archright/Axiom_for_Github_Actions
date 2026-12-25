#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/exit_projection.sh
. "$SCRIPT_DIR/../scripts/lib/exit_projection.sh"

failures=0
assert_eq() {
  local expected="$1" actual="$2" label="$3"
  if [ "$expected" = "$actual" ]; then
    printf 'ok   %s\n' "$label"
  else
    printf 'FAIL %s: expected=%s actual=%s\n' "$label" "$expected" "$actual" >&2
    failures=$((failures + 1))
  fi
}

assert_eq "PASS" "$(project_exit_code 0)" "exit 0 -> PASS"
assert_eq "VERIFICATION_FAILURE" "$(project_exit_code 1)" "exit 1 -> VERIFICATION_FAILURE"
assert_eq "INTERNAL_ERROR" "$(project_exit_code 2)" "exit 2 -> INTERNAL_ERROR"
assert_eq "INVALID_INPUT" "$(project_exit_code 3)" "exit 3 -> INVALID_INPUT"
assert_eq "NOT_CURRENT" "$(project_exit_code 4)" "exit 4 -> NOT_CURRENT"
assert_eq "UNKNOWN" "$(project_exit_code 137)" "signal/other -> UNKNOWN"
assert_eq "UNKNOWN" "$(project_exit_code "")" "empty -> UNKNOWN"

# is_accounting_broken returns 0 = broken.
check_broken() {
  local expected_rc="$1" ec="$2" sp="$3" label="$4"
  local rc=0
  is_accounting_broken "$ec" "$sp" || rc=$?
  assert_eq "$expected_rc" "$rc" "$label"
}
# exit 0/1 with state -> not broken (rc 1); without state -> broken (rc 0)
check_broken 1 0 true "exit 0 + state -> healthy"
check_broken 0 0 false "exit 0 + no state -> broken"
check_broken 1 1 true "exit 1 + state -> healthy"
check_broken 0 1 false "exit 1 + no state -> broken"
# refusal exits do not require state
check_broken 1 2 false "exit 2 + no state -> not an accounting error"
check_broken 1 3 false "exit 3 + no state -> not an accounting error"
check_broken 1 4 false "exit 4 + no state -> not an accounting error"

if [ "$failures" -ne 0 ]; then
  echo "exit_projection tests: $failures failure(s)" >&2
  exit 1
fi
echo "exit_projection tests: all passed"
