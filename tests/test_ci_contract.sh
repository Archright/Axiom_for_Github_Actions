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

VER=0.8.0
BIN=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REPO=acme/subject
COMMIT=1111111111111111111111111111111111111111
PASS_JSON="$FIXTURES/ci_result_pass.json"
INC_JSON="$FIXTURES/ci_result_inconclusive.json"
PRE_JSON="$FIXTURES/runtime_preflight_ready.json"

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

# v0.10.2+ (#1754/#1759): a proof-level FAIL whose failing unit has
# replay-confirmed disproof evidence carries basis=DISPROVED. It is part of
# Core's closed basis vocabulary (axiom.ci-result.v1 schema) and must be
# accepted; the same document with basis=NONE remains accepted.
jq '.runOutcome.verdict = "FAIL"
    | .runOutcome.basis = "DISPROVED"
    | .runOutcome.gateVerdict = "FAIL"
    | .runOutcome.verificationComplete = false
    | .exit.axis = "BLOCK"
    | .exit.exitCode = 1' "$PASS_JSON" > "$TMP/disproved_basis.json"
expect_pass "accepts DISPROVED runOutcome.basis for a proof-level FAIL" \
  ci_result_validate "$TMP/disproved_basis.json" "$VER" "$BIN" "$REPO" "$COMMIT" execution-bound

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

if [ "$failures" -ne 0 ]; then
  echo "ci_contract tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_contract tests: all passed"
