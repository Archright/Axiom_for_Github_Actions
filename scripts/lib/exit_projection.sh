#!/usr/bin/env bash
# Mechanical projection of Axiom's documented 5-state CLI exit contract.
#
# This file is intentionally pure (no I/O, no side effects) so it can be unit
# tested without a GitHub runner or network access.
#
# Source of truth: Archright/Axiom src/cli/cli_outcome.nim (exitCode):
#   SUCCESS              -> 0
#   VERIFICATION_FAILURE -> 1
#   INTERNAL_ERROR       -> 2
#   INVALID_INPUT        -> 3
#   NOT_CURRENT          -> 4
#
# The adapter never maps exit 1 into a more specific verdict: Core's own
# runOutcome.verdict (FAIL/BLOCKED/INCONCLUSIVE) is authoritative and is
# consumed from the proof state, never re-derived by combining verdict with
# the derived gateVerdict field.

# project_exit_code <exit-code>
# Prints one of: PASS | VERIFICATION_FAILURE | INTERNAL_ERROR | INVALID_INPUT |
#                NOT_CURRENT | UNKNOWN
project_exit_code() {
  case "${1:-}" in
    0) printf '%s\n' "PASS" ;;
    1) printf '%s\n' "VERIFICATION_FAILURE" ;;
    2) printf '%s\n' "INTERNAL_ERROR" ;;
    3) printf '%s\n' "INVALID_INPUT" ;;
    4) printf '%s\n' "NOT_CURRENT" ;;
    *) printf '%s\n' "UNKNOWN" ;;
  esac
}

# is_accounting_broken <exit-code> <state-present:true|false>
# Returns 0 (true) when an in-contract completion (exit 0/1) did not persist a
# proof state. That condition is a broken run, never a verdict.
is_accounting_broken() {
  local exit_code="${1:-}"
  local state_present="${2:-}"
  case "$exit_code" in
    0|1) [ "$state_present" = "true" ] && return 1 || return 0 ;;
    *) return 1 ;;
  esac
}
