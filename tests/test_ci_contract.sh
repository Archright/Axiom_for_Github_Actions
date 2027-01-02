#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_contract.sh
. "$SCRIPT_DIR/../scripts/lib/ci_contract.sh"

FIXTURES="$SCRIPT_DIR/fixtures"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1" >&2; failures=$((failures + 1)); }

expect_pass() {
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

expect_fail() {
  local label="$1"; shift
  if "$@"; then bad "$label"; else ok "$label"; fi
}

expect_fail_reason() {
  local label="$1"
  local want_reason="$2"
  shift 2
  local err
  if err="$("$@" 2>&1 >/dev/null)"; then
    bad "$label (expected failure, document was accepted)"
  elif [[ "$err" == *"$want_reason"* ]]; then
    ok "$label"
  else
    bad "$label (expected reason $want_reason, got: ${err:-<empty>})"
  fi
}

VER=0.8.0
BIN=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REPO=acme/subject
COMMIT=1111111111111111111111111111111111111111
PASS_JSON="$FIXTURES/ci_result_pass.json"
INC_JSON="$FIXTURES/ci_result_inconclusive.json"
PRE_JSON="$FIXTURES/runtime_preflight_ready.json"
V0102_VER=0.10.2
V0102_BIN=e34743ccea9fd45d07181c0bd7541472cec15a78d352247d970b4a562e0610f5
V0102_REPO=iftech/nim-libp2p
V0102_COMMIT=583f2c2e0bb005a82af40eed73d1dbb6ea798227
DISPROVED_JSON="$FIXTURES/ci_result_v0.10.2_disproved.json"
V0104_VER=0.10.4
V0104_BIN=19772f7d5429c47d60cf22dee06aaaf1bf40a205a29572f5fea563ba7736c9fd
V0104_REPO=iftech/nim-libp2p
V0104_COMMIT=583f2c2e0bb005a82af40eed73d1dbb6ea798227
DISPROVED_V0104_JSON="$FIXTURES/ci_result_v0.10.4_disproved.json"
SMOKE_V0104_JSON="$FIXTURES/ci_result_v0.10.4_smoke_inconclusive.json"

expect_pass "valid execution-bound PASS document" \
  ci_result_validate "$PASS_JSON" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound
expect_pass "valid execution-bound ancestor INCONCLUSIVE document" \
  ci_result_validate "$INC_JSON" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound
[ "$(ci_result_verdict "$PASS_JSON")" = "PASS" ] && ok "verdict prints PASS verbatim" || bad "verdict prints PASS verbatim"
[ "$(ci_result_verdict "$INC_JSON")" = "INCONCLUSIVE" ] && ok "verdict prints INCONCLUSIVE verbatim" || bad "verdict prints INCONCLUSIVE verbatim"

expect_fail "rejects wrong expected binary sha" \
  ci_result_validate "$PASS_JSON" "$VER" "$(printf 'b%.0s' {1..64})" "$REPO" "$COMMIT" execution-bound
expect_fail "rejects wrong expected repository" \
  ci_result_validate "$PASS_JSON" "$VER" "$BIN" "other/subject" "$COMMIT" execution-bound
expect_fail "rejects wrong expected commit" \
  ci_result_validate "$PASS_JSON" "$VER" "$BIN" "$REPO" "4444444444444444444444444444444444444444" execution-bound
expect_fail "rejects mode mismatch (static expected)" \
  ci_result_validate "$PASS_JSON" "$VER" "$BIN" "$REPO" "$COMMIT" static

# Unknown schemaVersion
jq '.schemaVersion = "axiom.ci-result.v2"' "$PASS_JSON" > "$TMP/bad_schema.json"
expect_fail "rejects unknown ci-result schemaVersion" \
  ci_result_validate "$TMP/bad_schema.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Unknown state schemaVersion
jq '.state.schemaVersion = "axiom.report.v2"' "$PASS_JSON" > "$TMP/bad_state_schema.json"
expect_fail "rejects unknown state schemaVersion" \
  ci_result_validate "$TMP/bad_state_schema.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Missing current subject binding
jq '.subjectStatus.matchesCurrent = false' "$PASS_JSON" > "$TMP/stale.json"
expect_fail "rejects subjectStatus.matchesCurrent=false (fail-closed)" \
  ci_result_validate "$TMP/stale.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Unbound execution-bound record
jq '.subject.subjectBinding.claimsBoundToMeasurement = false' "$PASS_JSON" > "$TMP/unbound.json"
expect_fail "rejects unbound execution-bound subjectBinding" \
  ci_result_validate "$TMP/unbound.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Contradictory gateVerdict
jq '.runOutcome.gateVerdict = "FAIL"' "$PASS_JSON" > "$TMP/contradictory_gate.json"
expect_fail "rejects verdict/gateVerdict contradiction" \
  ci_result_validate "$TMP/contradictory_gate.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Contradictory exit code
jq '.exit.exitCode = 1' "$PASS_JSON" > "$TMP/contradictory_exit.json"
expect_fail "rejects verdict/exit contradiction" \
  ci_result_validate "$TMP/contradictory_exit.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Unknown verdict vocabulary
jq '.runOutcome.verdict = "UNKNOWN"' "$INC_JSON" > "$TMP/unknown_verdict.json"
expect_fail "rejects unknown verdict vocabulary" \
  ci_result_validate "$TMP/unknown_verdict.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Missing/non-object document
expect_fail "rejects missing file" \
  ci_result_validate "$TMP/does-not-exist.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound
printf '[]\n' > "$TMP/not_object.json"
expect_fail "rejects non-object JSON document" \
  ci_result_validate "$TMP/not_object.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Execution-bound measurement and read-path identity must match the checkout
jq '.subject.subjectBinding.measured.commit = "3333333333333333333333333333333333333333"' \
  "$PASS_JSON" > "$TMP/measured_mismatch.json"
expect_fail "rejects execution-bound measured commit mismatch" \
  ci_result_validate "$TMP/measured_mismatch.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

jq '.subject.subjectBinding.measured.repository = "other/subject"' \
  "$PASS_JSON" > "$TMP/measured_repo_mismatch.json"
expect_fail "rejects execution-bound measured repository mismatch" \
  ci_result_validate "$TMP/measured_repo_mismatch.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

jq '.subject.subjectBinding.claimRelation = "unrelated"' \
  "$PASS_JSON" > "$TMP/bad_claim_relation.json"
expect_fail "rejects unknown claimRelation" \
  ci_result_validate "$TMP/bad_claim_relation.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

jq '.subjectStatus.current.commit = "3333333333333333333333333333333333333333"' \
  "$PASS_JSON" > "$TMP/current_mismatch.json"
expect_fail "rejects subjectStatus.current commit mismatch" \
  ci_result_validate "$TMP/current_mismatch.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

jq '.subject.tree = null' "$PASS_JSON" > "$TMP/missing_tree.json"
expect_fail "rejects missing measured subject tree" \
  ci_result_validate "$TMP/missing_tree.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

jq '.state.canonicalRunDigest = "not-a-digest"' "$PASS_JSON" > "$TMP/bad_digest.json"
expect_fail "rejects malformed canonicalRunDigest" \
  ci_result_validate "$TMP/bad_digest.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

jq '.runOutcome.basis = "TELEMETRY"' "$PASS_JSON" > "$TMP/bad_basis.json"
expect_fail "rejects unknown runOutcome.basis" \
  ci_result_validate "$TMP/bad_basis.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Golden v0.10.2 fixture captured verbatim from the real-subject composite
# action repro (not hand-written):
#   INPUT_AXIOM_RELEASE_TAG=v0.10.2 INPUT_PROPOSALS_PATH=.axiom-ci/proposals.json \
#     INPUT_SUBJECT_PATH=subject INPUT_SUBJECT_REPOSITORY=iftech/nim-libp2p \
#     bash scripts/run-axiom.sh
#   cp "$RUNNER_TEMP/axiom-diagnostic/ci-result.json" \
#     tests/fixtures/ci_result_v0.10.2_disproved.json
# The retained document is Core's `ax report --ci-result --state-file <state>
# --subject-root <subject>` output for Axiom v0.10.2 (bundle sha256 8295bb60...,
# binary sha256 e34743cc...) on iftech/nim-libp2p@583f2c2e and carries
# runOutcome {verdict: FAIL, basis: DISPROVED}. It is the source for the
# negative coupling fixtures derived below with jq.
expect_pass "accepts captured v0.10.2 FAIL/DISPROVED document" \
  ci_result_validate "$DISPROVED_JSON" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound
[ "$(ci_result_verdict "$DISPROVED_JSON")" = "FAIL" ] \
  && ok "verdict prints FAIL verbatim for captured DISPROVED document" \
  || bad "verdict prints FAIL verbatim for captured DISPROVED document"

# Coupling table: PASS -> PROVEN/REUSED/NO_OBLIGATION,
# FAIL -> DISPROVED/SPEC_INJECTION/NONE, BLOCKED/INCONCLUSIVE -> NONE.
# Mismatches fail closed with a named reason.
jq '.runOutcome.verdict = "PASS"
    | .runOutcome.gateVerdict = "PASS"
    | .runOutcome.verificationComplete = true
    | .exit.axis = "CONTINUE"
    | .exit.exitCode = 0' "$DISPROVED_JSON" > "$TMP/v0102_pass_disproved.json"
expect_fail_reason "rejects PASS/DISPROVED with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0102_pass_disproved.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.basis = "PROVEN"' "$DISPROVED_JSON" > "$TMP/v0102_fail_proven.json"
expect_fail_reason "rejects FAIL/PROVEN with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0102_fail_proven.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.verdict = "INCONCLUSIVE"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "UNRESOLVED"
    | .exit.exitCode = 1' "$DISPROVED_JSON" > "$TMP/v0102_inconclusive_disproved.json"
expect_fail_reason "rejects INCONCLUSIVE/DISPROVED with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0102_inconclusive_disproved.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.basis = "NONE"' "$DISPROVED_JSON" > "$TMP/v0102_fail_none.json"
expect_pass "accepts FAIL/NONE (FAIL without established disproof evidence)" \
  ci_result_validate "$TMP/v0102_fail_none.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.verdict = "PASS"
    | .runOutcome.basis = "NONE"
    | .runOutcome.gateVerdict = "PASS"
    | .runOutcome.verificationComplete = true
    | .exit.axis = "CONTINUE"
    | .exit.exitCode = 0' "$DISPROVED_JSON" > "$TMP/v0102_pass_none.json"
expect_fail_reason "rejects PASS/NONE with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0102_pass_none.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.verdict = "BLOCKED"
    | .runOutcome.basis = "NONE"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "BLOCK"
    | .exit.exitCode = 1' "$DISPROVED_JSON" > "$TMP/v0102_blocked_none.json"
expect_pass "accepts BLOCKED/NONE" \
  ci_result_validate "$TMP/v0102_blocked_none.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.basis = "PARTIAL"' "$DISPROVED_JSON" > "$TMP/v0102_unknown_basis.json"
expect_fail_reason "rejects unknown future basis value with named reason" \
  "RUN_OUTCOME_BASIS_UNKNOWN" \
  ci_result_validate "$TMP/v0102_unknown_basis.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

# Core v0.10.3 (#1781) adds SPEC_INJECTION to the closed RunVerdictBasis enum:
# a fail-closed FAIL whose differential CONTROL carrier was SAT (the indictment
# is the spec injection, not the subject). It is FAIL-only, like DISPROVED.
jq '.runOutcome.basis = "SPEC_INJECTION" | .runOutcome.differential = "control-sat"' \
  "$DISPROVED_JSON" > "$TMP/v0103_fail_spec_injection.json"
expect_pass "accepts FAIL/SPEC_INJECTION (v0.10.3 differential control-SAT FAIL basis)" \
  ci_result_validate "$TMP/v0103_fail_spec_injection.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.verdict = "PASS"
    | .runOutcome.basis = "SPEC_INJECTION"
    | .runOutcome.gateVerdict = "PASS"
    | .runOutcome.verificationComplete = true
    | .exit.axis = "CONTINUE"
    | .exit.exitCode = 0' "$DISPROVED_JSON" > "$TMP/v0103_pass_spec_injection.json"
expect_fail_reason "rejects PASS/SPEC_INJECTION with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0103_pass_spec_injection.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.verdict = "INCONCLUSIVE"
    | .runOutcome.basis = "SPEC_INJECTION"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "UNRESOLVED"
    | .exit.exitCode = 1' "$DISPROVED_JSON" > "$TMP/v0103_inconclusive_spec_injection.json"
expect_fail_reason "rejects INCONCLUSIVE/SPEC_INJECTION with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0103_inconclusive_spec_injection.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

jq '.runOutcome.verdict = "BLOCKED"
    | .runOutcome.basis = "SPEC_INJECTION"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "BLOCK"
    | .exit.exitCode = 1' "$DISPROVED_JSON" > "$TMP/v0103_blocked_spec_injection.json"
expect_fail_reason "rejects BLOCKED/SPEC_INJECTION with named coupling reason" \
  "RUN_OUTCOME_VERDICT_BASIS_MISMATCH" \
  ci_result_validate "$TMP/v0103_blocked_spec_injection.json" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

# Core v0.10.4 (#1778) makes runOutcome.evidenceClass a required field with a
# closed vocabulary coherent with verdict/basis: FAIL/DISPROVED names an
# establishing class (replay-confirmed/solver-model/mixed), PASS/PROVEN names a
# proof class (fresh-verification/solver-proof/mixed), and every other
# verdict/basis carries none. Pre-v0.10.4 documents that omit the field stay
# valid for their own release version (the captured v0.10.2 fixture above is
# still accepted); a v0.10.4+ document that omits it fails closed with a named
# reason, as does an unknown class or an incoherent class.
# ci_result_v0.10.4_disproved.json mirrors the captured v0.10.2 golden
# document with the v0.10.4 manifest producer identity (axiomVersion 0.10.4,
# binarySha256 19772f7d...) and the v0.10.4 evidenceClass replay-confirmed.
# ci_result_v0.10.4_smoke_inconclusive.json was captured verbatim from the
# official v0.10.4 release on a SHA-1 smoke fixture (INCONCLUSIVE/NONE/none).
expect_pass "accepts v0.10.4 FAIL/DISPROVED fixture (evidenceClass replay-confirmed)" \
  ci_result_validate "$DISPROVED_V0104_JSON" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound
[ "$(ci_result_verdict "$DISPROVED_V0104_JSON")" = "FAIL" ] \
  && ok "verdict prints FAIL verbatim for v0.10.4 DISPROVED fixture" \
  || bad "verdict prints FAIL verbatim for v0.10.4 DISPROVED fixture"

SMOKE_COMMIT="$(jq -r '.subject.commit' "$SMOKE_V0104_JSON")"
SMOKE_REPO="$(jq -r '.subject.repository' "$SMOKE_V0104_JSON")"
expect_pass "accepts captured official v0.10.4 smoke INCONCLUSIVE/NONE/none fixture" \
  ci_result_validate "$SMOKE_V0104_JSON" "$V0104_VER" "$V0104_BIN" "$SMOKE_REPO" "$SMOKE_COMMIT" execution-bound
[ "$(ci_result_verdict "$SMOKE_V0104_JSON")" = "INCONCLUSIVE" ] \
  && ok "verdict prints INCONCLUSIVE verbatim for captured v0.10.4 smoke fixture" \
  || bad "verdict prints INCONCLUSIVE verbatim for captured v0.10.4 smoke fixture"

jq 'del(.runOutcome.evidenceClass)' "$DISPROVED_V0104_JSON" > "$TMP/v0104_disproved_missing_class.json"
expect_fail_reason "rejects v0.10.4 FAIL/DISPROVED without runOutcome.evidenceClass" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISSING" \
  ci_result_validate "$TMP/v0104_disproved_missing_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq 'del(.runOutcome.evidenceClass)' "$SMOKE_V0104_JSON" > "$TMP/v0104_smoke_missing_class.json"
expect_fail_reason "rejects captured v0.10.4 smoke document when evidenceClass is removed" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISSING" \
  ci_result_validate "$TMP/v0104_smoke_missing_class.json" "$V0104_VER" "$V0104_BIN" "$SMOKE_REPO" "$SMOKE_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "solver-model"' "$DISPROVED_V0104_JSON" > "$TMP/v0104_disproved_solver_model.json"
expect_pass "accepts v0.10.4 FAIL/DISPROVED with evidenceClass solver-model (claim path)" \
  ci_result_validate "$TMP/v0104_disproved_solver_model.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "mixed"' "$DISPROVED_V0104_JSON" > "$TMP/v0104_disproved_mixed.json"
expect_pass "accepts v0.10.4 FAIL/DISPROVED with evidenceClass mixed" \
  ci_result_validate "$TMP/v0104_disproved_mixed.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "none"' "$DISPROVED_V0104_JSON" > "$TMP/v0104_disproved_none_class.json"
expect_fail_reason "rejects v0.10.4 DISPROVED with non-establishing evidenceClass none" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISMATCH" \
  ci_result_validate "$TMP/v0104_disproved_none_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "solver-proof"' "$DISPROVED_V0104_JSON" > "$TMP/v0104_disproved_wrong_class.json"
expect_fail_reason "rejects v0.10.4 DISPROVED with PASS-only evidenceClass solver-proof" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISMATCH" \
  ci_result_validate "$TMP/v0104_disproved_wrong_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "telemetry"' "$DISPROVED_V0104_JSON" > "$TMP/v0104_unknown_class.json"
expect_fail_reason "rejects v0.10.4 unknown evidenceClass value with named reason" \
  "RUN_OUTCOME_EVIDENCE_CLASS_UNKNOWN" \
  ci_result_validate "$TMP/v0104_unknown_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.verdict = "PASS"
    | .runOutcome.basis = "PROVEN"
    | .runOutcome.evidenceClass = "fresh-verification"
    | .runOutcome.gateVerdict = "PASS"
    | .runOutcome.verificationComplete = true
    | .exit.axis = "CONTINUE"
    | .exit.exitCode = 0' "$DISPROVED_V0104_JSON" > "$TMP/v0104_pass_proven_fresh.json"
expect_pass "accepts v0.10.4 PASS/PROVEN with evidenceClass fresh-verification" \
  ci_result_validate "$TMP/v0104_pass_proven_fresh.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "solver-proof"' "$TMP/v0104_pass_proven_fresh.json" > "$TMP/v0104_pass_proven_solver.json"
expect_pass "accepts v0.10.4 PASS/PROVEN with evidenceClass solver-proof (claim path)" \
  ci_result_validate "$TMP/v0104_pass_proven_solver.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "none"' "$TMP/v0104_pass_proven_fresh.json" > "$TMP/v0104_pass_proven_none.json"
expect_fail_reason "rejects v0.10.4 PROVEN with evidenceClass none" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISMATCH" \
  ci_result_validate "$TMP/v0104_pass_proven_none.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "replay-confirmed"' "$TMP/v0104_pass_proven_fresh.json" > "$TMP/v0104_pass_proven_wrong_class.json"
expect_fail_reason "rejects v0.10.4 PROVEN with FAIL-only evidenceClass replay-confirmed" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISMATCH" \
  ci_result_validate "$TMP/v0104_pass_proven_wrong_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.basis = "REUSED" | .runOutcome.evidenceClass = "none"' "$TMP/v0104_pass_proven_fresh.json" \
  > "$TMP/v0104_pass_reused_none.json"
expect_pass "accepts v0.10.4 PASS/REUSED with evidenceClass none" \
  ci_result_validate "$TMP/v0104_pass_reused_none.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.basis = "SPEC_INJECTION" | .runOutcome.evidenceClass = "none" | .runOutcome.differential = "control-sat"' \
  "$DISPROVED_V0104_JSON" > "$TMP/v0104_fail_spec_injection_none.json"
expect_pass "accepts v0.10.4 FAIL/SPEC_INJECTION with evidenceClass none" \
  ci_result_validate "$TMP/v0104_fail_spec_injection_none.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.basis = "NONE" | .runOutcome.evidenceClass = "none"' \
  "$DISPROVED_V0104_JSON" > "$TMP/v0104_fail_none_class.json"
expect_pass "accepts v0.10.4 FAIL/NONE with evidenceClass none" \
  ci_result_validate "$TMP/v0104_fail_none_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.verdict = "INCONCLUSIVE"
    | .runOutcome.basis = "NONE"
    | .runOutcome.evidenceClass = "none"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "UNRESOLVED"
    | .exit.exitCode = 1' "$DISPROVED_V0104_JSON" > "$TMP/v0104_inconclusive_none.json"
expect_pass "accepts v0.10.4 INCONCLUSIVE/NONE with evidenceClass none (PASSED_UNSEALED fail-closed)" \
  ci_result_validate "$TMP/v0104_inconclusive_none.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.evidenceClass = "replay-confirmed"' "$TMP/v0104_inconclusive_none.json" > "$TMP/v0104_inconclusive_wrong_class.json"
expect_fail_reason "rejects v0.10.4 INCONCLUSIVE with establishing evidenceClass" \
  "RUN_OUTCOME_EVIDENCE_CLASS_MISMATCH" \
  ci_result_validate "$TMP/v0104_inconclusive_wrong_class.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

jq '.runOutcome.verdict = "BLOCKED"
    | .runOutcome.basis = "NONE"
    | .runOutcome.evidenceClass = "none"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "BLOCK"
    | .exit.exitCode = 1' "$DISPROVED_V0104_JSON" > "$TMP/v0104_blocked_none.json"
expect_pass "accepts v0.10.4 BLOCKED/NONE with evidenceClass none" \
  ci_result_validate "$TMP/v0104_blocked_none.json" "$V0104_VER" "$V0104_BIN" "$V0104_REPO" "$V0104_COMMIT" execution-bound

expect_pass "keeps accepting a pre-v0.10.4 document that omits evidenceClass (v0.10.2 fixture)" \
  ci_result_validate "$DISPROVED_JSON" "$V0102_VER" "$V0102_BIN" "$V0102_REPO" "$V0102_COMMIT" execution-bound

# Static binding document accepted only in static mode
jq '
  .subject.repository = null |
  .subject.bindingMode = "static" |
  .subject.declared.commit = "1111111111111111111111111111111111111111" |
  .subject.subjectBinding.mode = "static" |
  .subject.subjectBinding.enforcement = "declared-claim" |
  .subject.subjectBinding.claimsBoundToMeasurement = false |
  .subject.subjectBinding.claimRelation = "exact" |
  .subject.subjectBinding.measured.repository = null |
  .runOutcome.verdict = "FAIL" |
  .runOutcome.basis = "NONE" |
  .runOutcome.gateVerdict = "FAIL" |
  .runOutcome.verificationComplete = false |
  .exit.axis = "BLOCK" |
  .exit.exitCode = 1
' "$PASS_JSON" > "$TMP/static_fail.json"
expect_pass "accepts consistent static-mode FAIL document" \
  ci_result_validate "$TMP/static_fail.json" "$VER" "$BIN" "$REPO" "$COMMIT" static
expect_fail "rejects static document when execution-bound expected" \
  ci_result_validate "$TMP/static_fail.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

# Preflight document validation
expect_pass "valid READY runtime-preflight document" \
  runtime_preflight_validate "$PRE_JSON" "$VER" linux-x86_64
expect_fail "rejects runtime-preflight version mismatch" \
  runtime_preflight_validate "$PRE_JSON" "0.9.0" linux-x86_64
expect_fail "rejects runtime-preflight platform mismatch" \
  runtime_preflight_validate "$PRE_JSON" "$VER" linux-aarch64

jq '.status = "NOT_READY" | .ok = false | .blockers = [{"component":"z3","reason":"missing"}]' "$PRE_JSON" > "$TMP/pre_not_ready.json"
expect_fail "rejects NOT_READY runtime-preflight document" \
  runtime_preflight_validate "$TMP/pre_not_ready.json" "$VER" linux-x86_64

jq '.schemaVersion = "axiom.runtime-preflight.v2"' "$PRE_JSON" > "$TMP/pre_bad_schema.json"
expect_fail "rejects unknown runtime-preflight schemaVersion" \
  runtime_preflight_validate "$TMP/pre_bad_schema.json" "$VER" linux-x86_64

jq '.blockers = [{"component":"git","reason":"missing"}]' "$PRE_JSON" > "$TMP/pre_blockers.json"
expect_fail "rejects READY document carrying blockers" \
  runtime_preflight_validate "$TMP/pre_blockers.json" "$VER" linux-x86_64

jq '.lanes = ["claim-v2-replay"]' "$PRE_JSON" > "$TMP/pre_unexpected_lane.json"
expect_fail "rejects READY document claiming unrequested lanes" \
  runtime_preflight_validate "$TMP/pre_unexpected_lane.json" "$VER" linux-x86_64

jq '.producer.name = "other"' "$PRE_JSON" > "$TMP/pre_bad_producer.json"
expect_fail "rejects runtime-preflight with non-ax producer" \
  runtime_preflight_validate "$TMP/pre_bad_producer.json" "$VER" linux-x86_64

jq '.components = []' "$PRE_JSON" > "$TMP/pre_empty_components.json"
expect_fail "rejects READY document with no component results" \
  runtime_preflight_validate "$TMP/pre_empty_components.json" "$VER" linux-x86_64

# Lane-aware preflight validation (rust-lane): the document must echo the
# requested lane and every selected component (charon/rustup/lean) must be
# checked and OK.
jq '.lanes = ["rust-lane"] | .components += [
      {name: "charon", requirement: "CONDITIONAL", requiredFor: ["rust-lane"], condition: "",
       expectedVersion: "0.1.281 (798016509139eb51f0d764645f76d068d34ba5f6)", versionMatch: "exact-line",
       probe: "charon version", officialSource: "https://github.com/Archright/Axiom/releases/tag/supply-pins-charon-0.1.281-79801650",
       sourceAssetSha256: [], failureReason: "charon missing", checked: true, present: true,
       observed: "0.1.281 (798016509139eb51f0d764645f76d068d34ba5f6)", ok: true, status: "OK"},
      {name: "rustup", requirement: "CONDITIONAL", requiredFor: ["rust-lane"], condition: "",
       expectedVersion: "nightly-2026-09-17", versionMatch: "rustup-toolchain",
       probe: "rustup toolchain list", officialSource: "https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-unknown-linux-gnu/rustup-init",
       sourceAssetSha256: [], failureReason: "rustup missing", checked: true, present: true,
       observed: "nightly-2026-09-17", ok: true, status: "OK"},
      {name: "lean", requirement: "CONDITIONAL", requiredFor: ["lean-kernel-verify", "claim-v2-replay", "rust-lane"], condition: "",
       expectedVersion: "4.33.0", versionMatch: "output-contains",
       probe: "lake --version or lean --version", officialSource: "https://github.com/leanprover/lean4/releases/tag/v4.33.0",
       sourceAssetSha256: [], failureReason: "lean missing", checked: true, present: true,
       observed: "Lake version 4.33.0", ok: true, status: "OK"}
    ]' "$PRE_JSON" > "$TMP/pre_rust_lane.json"
expect_pass "valid READY rust-lane runtime-preflight document" \
  runtime_preflight_validate "$TMP/pre_rust_lane.json" "$VER" linux-x86_64 rust-lane
expect_fail "rust-lane document rejected when no lane was requested" \
  runtime_preflight_validate "$TMP/pre_rust_lane.json" "$VER" linux-x86_64
expect_fail "no-lane document rejected when rust-lane was requested" \
  runtime_preflight_validate "$PRE_JSON" "$VER" linux-x86_64 rust-lane
jq '.lanes = ["rust-lane", "claim-v2-replay"]' "$TMP/pre_rust_lane.json" > "$TMP/pre_rust_extra_lane.json"
expect_fail "rejects rust-lane document echoing an unrequested extra lane" \
  runtime_preflight_validate "$TMP/pre_rust_extra_lane.json" "$VER" linux-x86_64 rust-lane
jq '(.components[] | select(.name == "charon") | .ok) = false | (.components[] | select(.name == "charon") | .status) = "BLOCKED"' \
  "$TMP/pre_rust_lane.json" > "$TMP/pre_rust_charon_blocked.json"
expect_fail "rejects rust-lane READY document with blocked charon" \
  runtime_preflight_validate "$TMP/pre_rust_charon_blocked.json" "$VER" linux-x86_64 rust-lane
jq '.components |= map(select(.name != "charon"))' "$TMP/pre_rust_lane.json" > "$TMP/pre_rust_no_charon.json"
expect_fail "rejects rust-lane READY document without a charon record" \
  runtime_preflight_validate "$TMP/pre_rust_no_charon.json" "$VER" linux-x86_64 rust-lane
jq '(.components[] | select(.name == "rustup") | .checked) = false' "$TMP/pre_rust_lane.json" > "$TMP/pre_rust_rustup_unchecked.json"
expect_fail "rejects rust-lane READY document with unchecked rustup" \
  runtime_preflight_validate "$TMP/pre_rust_rustup_unchecked.json" "$VER" linux-x86_64 rust-lane

# Replay lane-aware preflight validation: counterexample-replay selects nim.
jq '.lanes = ["counterexample-replay"] | .components += [
      {name: "nim", requirement: "CONDITIONAL", requiredFor: ["counterexample-replay", "claim-v2-replay"], condition: "",
       expectedVersion: "2.2.10", versionMatch: "output-contains",
       probe: "nim --version", officialSource: "https://github.com/nim-lang/nightlies/releases/tag/2026-04-24-version-2-2-bfeb3146d1638b39f69007a4ae5a23e23ae4e5ef",
       sourceAssetSha256: [], failureReason: "nim missing", checked: true, present: true,
       observed: "Nim Compiler Version 2.2.10 [Linux: amd64]", ok: true, status: "OK"},
      {name: "lean", requirement: "CONDITIONAL", requiredFor: ["lean-kernel-verify", "claim-v2-replay"], condition: "",
       expectedVersion: "4.33.0", versionMatch: "output-contains",
       probe: "lake --version", officialSource: "https://github.com/leanprover/lean4/releases/tag/v4.33.0",
       sourceAssetSha256: [], failureReason: "lean missing", checked: false, present: false,
       observed: "", ok: true, status: "NOT_SELECTED"}
    ]' "$PRE_JSON" > "$TMP/pre_replay_lane.json"
expect_pass "valid READY counterexample-replay preflight document accepted" \
  runtime_preflight_validate "$TMP/pre_replay_lane.json" "$VER" linux-x86_64 counterexample-replay
expect_fail "replay-lane document rejected when no lane was requested" \
  runtime_preflight_validate "$TMP/pre_replay_lane.json" "$VER" linux-x86_64
expect_fail "no-lane document rejected when replay lane was requested" \
  runtime_preflight_validate "$PRE_JSON" "$VER" linux-x86_64 counterexample-replay
jq '(.components[] | select(.name == "nim") | .status) = "NOT_SELECTED" | (.components[] | select(.name == "nim") | .checked) = false' \
  "$TMP/pre_replay_lane.json" > "$TMP/pre_replay_nim_not_selected.json"
expect_fail "rejects READY replay-lane document with nim NOT_SELECTED" \
  runtime_preflight_validate "$TMP/pre_replay_nim_not_selected.json" "$VER" linux-x86_64 counterexample-replay
jq '(.components[] | select(.name == "nim") | .ok) = false | (.components[] | select(.name == "nim") | .status) = "BLOCKED"' \
  "$TMP/pre_replay_lane.json" > "$TMP/pre_replay_nim_blocked.json"
expect_fail "rejects READY replay-lane document with blocked nim" \
  runtime_preflight_validate "$TMP/pre_replay_nim_blocked.json" "$VER" linux-x86_64 counterexample-replay

# Multi-lane validation (rust-lane + replay lane): echoes both lanes and
# requires both component sets checked and OK.
jq '.lanes = ["rust-lane", "counterexample-replay"] |
    .components += [
      {name: "nim", requirement: "CONDITIONAL", requiredFor: ["counterexample-replay", "claim-v2-replay"], condition: "",
       expectedVersion: "2.2.10", versionMatch: "output-contains",
       probe: "nim --version", officialSource: "https://github.com/nim-lang/nightlies/releases/tag/2026-04-24-version-2-2-bfeb3146d1638b39f69007a4ae5a23e23ae4e5ef",
       sourceAssetSha256: [], failureReason: "nim missing", checked: true, present: true,
       observed: "Nim Compiler Version 2.2.10 [Linux: amd64]", ok: true, status: "OK"}
    ]' "$TMP/pre_rust_lane.json" > "$TMP/pre_rust_replay_lanes.json"
expect_pass "valid READY multi-lane (rust-lane,counterexample-replay) document accepted" \
  runtime_preflight_validate "$TMP/pre_rust_replay_lanes.json" "$VER" linux-x86_64 "rust-lane,counterexample-replay"
expect_fail "multi-lane document rejected when only rust-lane was requested" \
  runtime_preflight_validate "$TMP/pre_rust_replay_lanes.json" "$VER" linux-x86_64 rust-lane
jq '.lanes = ["counterexample-replay", "rust-lane"]' "$TMP/pre_rust_replay_lanes.json" > "$TMP/pre_rust_replay_lanes_reordered.json"
expect_fail "multi-lane order must match the requested lane list" \
  runtime_preflight_validate "$TMP/pre_rust_replay_lanes_reordered.json" "$VER" linux-x86_64 "rust-lane,counterexample-replay"

# Drift guard: Core's closed RunVerdictBasis and EvidenceClass enums (vendored
# manifests at Core v0.10.4 source commit) must match the accepted vocabularies
# encoded in scripts/lib/ci_contract.sh. If Core adds an enum value, update both
# the manifest and CI_RESULT_BASIS_BY_VERDICT / CI_RESULT_EVIDENCE_CLASSES /
# CI_RESULT_EVIDENCE_CLASS_BY_BASIS together; no network is used.
CORE_BASIS_MANIFEST="$FIXTURES/core_run_verdict_basis_v0.10.4.json"
if jq -e '.values as $v | ($v | type == "array") and ($v | length > 0) and (($v | unique | length) == ($v | length))' "$CORE_BASIS_MANIFEST" >/dev/null; then
  ok "drift guard: Core basis vocabulary manifest is well-formed"
else
  bad "drift guard: Core basis vocabulary manifest is malformed"
fi
expected_basis_set="$(jq -r '.values | sort | join(",")' "$CORE_BASIS_MANIFEST")"
if [ -z "${CI_RESULT_BASIS_BY_VERDICT:-}" ]; then
  bad "drift guard: CI_RESULT_BASIS_BY_VERDICT missing from scripts/lib/ci_contract.sh"
else
  actual_basis_set="$(printf '%s' "$CI_RESULT_BASIS_BY_VERDICT" | jq -r '[.[][]] | unique | sort | join(",")')"
  if [ "$expected_basis_set" = "$actual_basis_set" ]; then
    ok "drift guard: validator basis vocabulary matches Core RunVerdictBasis enum ($actual_basis_set)"
  else
    bad "drift guard: validator basis vocabulary drifted from Core RunVerdictBasis enum (core=$expected_basis_set validator=$actual_basis_set)"
  fi
fi

CORE_EVIDENCE_CLASS_MANIFEST="$FIXTURES/core_evidence_class_v0.10.4.json"
if jq -e '.values as $v | ($v | type == "array") and ($v | length > 0) and (($v | unique | length) == ($v | length))' "$CORE_EVIDENCE_CLASS_MANIFEST" >/dev/null; then
  ok "drift guard: Core evidence-class vocabulary manifest is well-formed"
else
  bad "drift guard: Core evidence-class vocabulary manifest is malformed"
fi
if [ -z "${CI_RESULT_EVIDENCE_CLASSES:-}" ]; then
  bad "drift guard: CI_RESULT_EVIDENCE_CLASSES missing from scripts/lib/ci_contract.sh"
else
  expected_class_set="$(jq -r '.values | sort | join(",")' "$CORE_EVIDENCE_CLASS_MANIFEST")"
  actual_class_set="$(printf '%s' "$CI_RESULT_EVIDENCE_CLASSES" | jq -r 'unique | sort | join(",")')"
  if [ "$expected_class_set" = "$actual_class_set" ]; then
    ok "drift guard: validator evidence-class vocabulary matches Core EvidenceClass enum ($actual_class_set)"
  else
    bad "drift guard: validator evidence-class vocabulary drifted from Core EvidenceClass enum (core=$expected_class_set validator=$actual_class_set)"
  fi
fi
if jq -e '
  . as $m |
  ([ $m.classes | to_entries[] | .value[] ] | unique | sort) as $map_union |
  ($m.classes | keys | sort) as $map_basis |
  (($map_basis == ($m.verdict_basis | sort)) and
   ($map_union == (($m.values - [$m.non_establishing_class]) | sort)) and
   ($m.non_establishing_class | type == "string") and
   (($m.values | index($m.non_establishing_class)) != null) and
   (all($m.classes | to_entries[] | .value[]; . != $m.non_establishing_class)))
' "$CORE_EVIDENCE_CLASS_MANIFEST" >/dev/null 2>&1; then

  ok "drift guard: Core evidence-class manifest coupling is well-formed"
else
  bad "drift guard: Core evidence-class manifest coupling is malformed"
fi
if [ -n "${CI_RESULT_EVIDENCE_CLASS_BY_BASIS:-}" ]; then
  expected_coupling_set="$(jq -r '.classes | to_entries | sort_by(.key) | map("\(.key)=\(.value | sort | join("+"))") | join(";")' "$CORE_EVIDENCE_CLASS_MANIFEST")"
  actual_coupling_set="$(printf '%s' "$CI_RESULT_EVIDENCE_CLASS_BY_BASIS" | jq -r 'to_entries | sort_by(.key) | map("\(.key)=\(.value | sort | join("+"))") | join(";")')"
  if [ "$expected_coupling_set" = "$actual_coupling_set" ]; then
    ok "drift guard: validator evidence-class coupling matches Core EvidenceClass manifest ($actual_coupling_set)"
  else
    bad "drift guard: validator evidence-class coupling drifted from Core EvidenceClass manifest (core=$expected_coupling_set validator=$actual_coupling_set)"
  fi
else
  bad "drift guard: CI_RESULT_EVIDENCE_CLASS_BY_BASIS missing from scripts/lib/ci_contract.sh"
fi

if [ "$failures" -ne 0 ]; then
  echo "ci_contract tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_contract tests: all passed"
