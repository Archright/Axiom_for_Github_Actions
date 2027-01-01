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

# Drift guard: Core's closed RunVerdictBasis enum (vendored manifest at
# Core v0.10.3 source commit 03f0c117) must match the accepted basis vocabulary
# encoded in scripts/lib/ci_contract.sh. If Core adds an enum value, update both
# the manifest and CI_RESULT_BASIS_BY_VERDICT together; no network is used.
CORE_BASIS_MANIFEST="$FIXTURES/core_run_verdict_basis_v0.10.3.json"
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

if [ "$failures" -ne 0 ]; then
  echo "ci_contract tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_contract tests: all passed"
