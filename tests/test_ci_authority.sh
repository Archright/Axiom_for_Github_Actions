#!/usr/bin/env bash
# Unit tests for the verification-authority projection and binding
# (scripts/lib/ci_authority.sh; Archright/Axiom_for_Github_Actions#29).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_authority.sh
. "$SCRIPT_DIR/../scripts/lib/ci_authority.sh"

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

sha_of() { sha256sum "$1" | awk '{print $1}'; }

CI_RUST="$FIXTURES/ci_result_rust_lane_scope_lock.json"
CI_REAL="$FIXTURES/ci_result_real_subject.json"
CI_SMOKE="$FIXTURES/ci_result_smoke_claim.json"
PROPOSALS_RUST="$FIXTURES/proposals_rust_lane.json"
PROPOSALS_REAL="$FIXTURES/proposals_real_subject.json"
PROPOSALS_SMOKE="$FIXTURES/proposals_smoke_claim.json"
LOCK="$FIXTURES/scope_lock_rust_lane.json"
DIAG_RUST_BASE="$FIXTURES/diagnostic_rust_lane_base.json"
DIAG_REAL_BASE="$FIXTURES/diagnostic_real_subject_base.json"
DIAG_SMOKE_BASE="$FIXTURES/diagnostic_smoke_base.json"
LOCK_SHA="$(sha_of "$LOCK")"

# --- pure mappings -----------------------------------------------------------
[ "$(verdict_authority_for_lane rust-lane)" = "scope-lock" ] && ok "rust-lane selects scope-lock authority" || bad "rust-lane selects scope-lock authority"
[ "$(verdict_authority_for_lane "")" = "propositions" ] && ok "no lane selects propositions authority" || bad "no lane selects propositions authority"
[ "$(verdict_authority_for_lane other)" = "propositions" ] && ok "non-rust lane selects propositions authority" || bad "non-rust lane selects propositions authority"
[ "$(proposals_role_for_authority scope-lock)" = "advisory" ] && ok "scope-lock makes propositions advisory" || bad "scope-lock makes propositions advisory"
[ "$(proposals_role_for_authority undeclared)" = "advisory" ] && ok "undeclared authority makes propositions advisory" || bad "undeclared authority makes propositions advisory"
[ "$(proposals_role_for_authority propositions)" = "authority" ] && ok "propositions authority makes proposals authoritative" || bad "propositions authority makes proposals authoritative"
expect_fail "unknown authority has no proposals role" proposals_role_for_authority bogus

# --- verdict-authority record projection -------------------------------------
verdict_authority_record scope-lock advisory workspace "$LOCK_SHA" "$CI_RUST" > "$TMP/va_rust.json" \
  && ok "record projects from the canonical CI result" || bad "record projects from the canonical CI result"
jq -e --arg lock_sha "$LOCK_SHA" '
  .schemaVersion == "axiom.github.verdict-authority.v1" and
  .valid == true and
  (.rejectedReason // null) == null and
  .kind == "scope-lock" and
  .proposalsRole == "advisory" and
  .scopeLock.source == "workspace" and
  .scopeLock.sha256 == $lock_sha and
  .propositions.available == true and
  .propositions.entries == [{
    id: "rust-lane-1",
    capabilityStatus: "INCAPABLE",
    capabilityReason: "CLAIM_LANE_NOT_EQUIPPED",
    attempted: false,
    verdict: null
  }]
' "$TMP/va_rust.json" >/dev/null && ok "record carries the advisory incapable proposition verbatim (post-PR#32 fixture)" \
  || bad "record carries the advisory incapable proposition verbatim (post-PR#32 fixture)"

verdict_authority_record propositions authority bundle "0" > "$TMP/va_noresult.json" \
  && jq -e '.kind == "propositions" and .proposalsRole == "authority"
             and .propositions.available == false and .propositions.entries == []' "$TMP/va_noresult.json" >/dev/null \
  && ok "record without a canonical CI result marks propositions unavailable" \
  || bad "record without a canonical CI result marks propositions unavailable"

# --- helpers -----------------------------------------------------------------
# make_diag <out> <authority> <role> <base-diag> <ci-result> <lock-sha>
# Recomputes verdictAuthority from the (possibly mutated) CI result so each
# validation test isolates exactly one binding rule.
make_diag() {
  local out="$1" authority="$2" role="$3" base="$4" ci="$5" lock_sha="$6"
  local va="$TMP/va.tmp.json"
  verdict_authority_record "$authority" "$role" \
    "$(jq -r '.scopeLock.source' "$base")" "$lock_sha" "$ci" > "$va"
  jq --arg lock_sha "$lock_sha" --slurpfile va "$va" '
    .scopeLock.sha256 = $lock_sha |
    .verdictAuthority = $va[0]
  ' "$base" > "$out"
}

# make_scope_diag <out> <base> <ci> <lock-file>
# Recomputes both the scope-lock sha and the verdict-authority record against
# the given lock bytes.
make_scope_diag() {
  local out="$1" base="$2" ci="$3" lock="$4"
  local lsha
  lsha="$(sha_of "$lock")"
  local va="$TMP/va.tmp.json"
  verdict_authority_record scope-lock advisory workspace "$lsha" "$ci" > "$va"
  jq --arg lock_sha "$lsha" --slurpfile va "$va" '
    .scopeLock.source = "workspace" |
    .scopeLock.sha256 = $lock_sha |
    .verdictAuthority = $va[0]
  ' "$base" > "$out"
}

# Canonical scope-lock fixture: the diagnostic binds the fixture lock bytes.
make_scope_diag "$TMP/diag_rust.json" "$DIAG_RUST_BASE" "$CI_RUST" "$LOCK"

# --- scope-lock authority: positive ------------------------------------------
expect_pass "canonical rust-lane PASS under scope-lock authority validates" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_rust.json" "$PROPOSALS_RUST" "$LOCK"

# --- scope-lock authority: issue #29 regression (MALFORMED_CLAIM_IR) --------
# The pre-fix artifact had capability.reason = MALFORMED_CLAIM_IR while the
# machines verdict stayed PASS/PROVEN. Even with the record projected from that
# exact display rollup, the binding must fail closed.
jq '.display.propositions[0].capability = {status: "INCAPABLE", reason: "MALFORMED_CLAIM_IR"}' \
  "$CI_RUST" > "$TMP/ci_malformed.json"
make_scope_diag "$TMP/diag_malformed.json" "$DIAG_RUST_BASE" "$TMP/ci_malformed.json" "$LOCK"
expect_fail "rejects MALFORMED_CLAIM_IR proposition under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_malformed.json" "$TMP/diag_malformed.json" "$PROPOSALS_RUST" "$LOCK"

# --- scope-lock authority: propositions must stay advisory ------------------
jq '.display.propositions[0].capability = {status: "CAPABLE"}' "$CI_RUST" > "$TMP/ci_capable.json"
make_scope_diag "$TMP/diag_capable.json" "$DIAG_RUST_BASE" "$TMP/ci_capable.json" "$LOCK"
expect_fail "rejects CAPABLE proposition under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_capable.json" "$TMP/diag_capable.json" "$PROPOSALS_RUST" "$LOCK"

jq '.display.propositions[0].verification.attempted = true' "$CI_RUST" > "$TMP/ci_attempted.json"
make_scope_diag "$TMP/diag_attempted.json" "$DIAG_RUST_BASE" "$TMP/ci_attempted.json" "$LOCK"
expect_fail "rejects attempted proposition under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_attempted.json" "$TMP/diag_attempted.json" "$PROPOSALS_RUST" "$LOCK"

jq '.display.propositions[0].verification = {attempted: true, verdict: "DISPROVED"}' \
  "$CI_RUST" > "$TMP/ci_disproved.json"
make_scope_diag "$TMP/diag_disproved.json" "$DIAG_RUST_BASE" "$TMP/ci_disproved.json" "$LOCK"
expect_fail "rejects proposition verdict under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_disproved.json" "$TMP/diag_disproved.json" "$PROPOSALS_RUST" "$LOCK"

jq '.display.propositions[0].capability.reason = ""' "$CI_RUST" > "$TMP/ci_noreason.json"
make_scope_diag "$TMP/diag_noreason.json" "$DIAG_RUST_BASE" "$TMP/ci_noreason.json" "$LOCK"
expect_fail "rejects INCAPABLE proposition without a reason under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_noreason.json" "$TMP/diag_noreason.json" "$PROPOSALS_RUST" "$LOCK"

jq '.display.propositions[0].capability.reason = "SOMETHING_ELSE"' "$CI_RUST" > "$TMP/ci_otherreason.json"
make_scope_diag "$TMP/diag_otherreason.json" "$DIAG_RUST_BASE" "$TMP/ci_otherreason.json" "$LOCK"
expect_pass "accepts any non-malformed INCAPABLE advisory reason under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_otherreason.json" "$TMP/diag_otherreason.json" "$PROPOSALS_RUST" "$LOCK"

# --- scope-lock authority: lock / proposals binding --------------------------
jq '.subject.proposals.overlaySpecRelPaths = ["nim_libp2p_ticket_wait_truncation.json"]' \
  "$CI_RUST" > "$TMP/ci_overlay.json"
make_scope_diag "$TMP/diag_overlay.json" "$DIAG_RUST_BASE" "$TMP/ci_overlay.json" "$LOCK"
expect_fail "rejects installed overlay under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_overlay.json" "$TMP/diag_overlay.json" "$PROPOSALS_RUST" "$LOCK"

jq '.subjectStatus.matchesCurrent = false' "$CI_RUST" > "$TMP/ci_stale.json"
make_scope_diag "$TMP/diag_stale.json" "$DIAG_RUST_BASE" "$TMP/ci_stale.json" "$LOCK"
expect_fail "rejects stale subject under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_stale.json" "$TMP/diag_stale.json" "$PROPOSALS_RUST" "$LOCK"

jq '.display.units[0].status = "failed"' "$CI_RUST" > "$TMP/ci_unit_failed.json"
make_scope_diag "$TMP/diag_unit_failed.json" "$DIAG_RUST_BASE" "$TMP/ci_unit_failed.json" "$LOCK"
expect_fail "rejects PASS with a non-verified unit under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_unit_failed.json" "$TMP/diag_unit_failed.json" "$PROPOSALS_RUST" "$LOCK"

jq '.runOutcome.basis = "NONE"' "$CI_RUST" > "$TMP/ci_badbasis.json"
make_scope_diag "$TMP/diag_badbasis.json" "$DIAG_RUST_BASE" "$TMP/ci_badbasis.json" "$LOCK"
expect_fail "rejects PASS without PROVEN basis under scope-lock authority" \
  verdict_authority_validate scope-lock "$TMP/ci_badbasis.json" "$TMP/diag_badbasis.json" "$PROPOSALS_RUST" "$LOCK"

jq '.display.units[0].targetSymbol = "other::symbol"' "$CI_RUST" > "$TMP/ci_unit_undeclared.json"
make_scope_diag "$TMP/diag_unit_undeclared.json" "$DIAG_RUST_BASE" "$TMP/ci_unit_undeclared.json" "$LOCK"
expect_fail "rejects display unit not declared by the scope lock" \
  verdict_authority_validate scope-lock "$TMP/ci_unit_undeclared.json" "$TMP/diag_unit_undeclared.json" "$PROPOSALS_RUST" "$LOCK"

# A proposition target not declared by the scope lock is refused even when its
# display unit is declared (the proposals document itself carries the target).
jq '.propositions[0].target = "other::symbol"' "$PROPOSALS_RUST" > "$TMP/proposals_undeclared.json"
PROPOSALS_UNDECLARED_SHA="$(sha_of "$TMP/proposals_undeclared.json")"
jq --arg psha "$PROPOSALS_UNDECLARED_SHA" '
  .subject.proposals.documentSha256 = $psha |
  .subject.proposals.target = "other::symbol" |
  .subject.proposals.propositions[0].target = "other::symbol"
' "$CI_RUST" > "$TMP/ci_prop_undeclared.json"
jq --arg psha "$PROPOSALS_UNDECLARED_SHA" '.proposals.sha256 = $psha' "$DIAG_RUST_BASE" \
  > "$TMP/diag_prop_undeclared_base.json"
make_scope_diag "$TMP/diag_prop_undeclared.json" "$TMP/diag_prop_undeclared_base.json" \
  "$TMP/ci_prop_undeclared.json" "$LOCK"
expect_fail "rejects proposition target not declared by the scope lock" \
  verdict_authority_validate scope-lock "$TMP/ci_prop_undeclared.json" \
  "$TMP/diag_prop_undeclared.json" "$TMP/proposals_undeclared.json" "$LOCK"

jq '.rust_targets = []' "$LOCK" > "$TMP/lock_empty.json"
make_scope_diag "$TMP/diag_lock_empty.json" "$DIAG_RUST_BASE" "$CI_RUST" "$TMP/lock_empty.json"
expect_fail "rejects empty rust_targets manifest" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_lock_empty.json" "$PROPOSALS_RUST" "$TMP/lock_empty.json"

# A lock with different bytes than the one the diagnostic recorded is refused
# because the seeded bytes no longer bind the recorded scope lock digest.
jq '.rust_targets[0].conditions = ["0 <= a"]' "$LOCK" > "$TMP/lock_changed.json"
expect_fail "rejects scope-lock bytes that do not match the bound sha256" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_rust.json" "$PROPOSALS_RUST" "$TMP/lock_changed.json"

# Different proposals bytes than the digest recorded by the result/diagnostic.
jq '.propositions[0].explanation += " (mutated)"' \
  "$PROPOSALS_RUST" > "$TMP/proposals_changed.json"
expect_fail "rejects proposals bytes that do not match the bound sha256" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_rust.json" "$TMP/proposals_changed.json" "$LOCK"

# Display proposition id not matching the proposals document.
jq '.display.propositions[0].id = "other-1"' "$CI_RUST" > "$TMP/ci_id.json"
make_scope_diag "$TMP/diag_id.json" "$DIAG_RUST_BASE" "$TMP/ci_id.json" "$LOCK"
expect_fail "rejects display proposition ids that do not match the proposals document" \
  verdict_authority_validate scope-lock "$TMP/ci_id.json" "$TMP/diag_id.json" "$PROPOSALS_RUST" "$LOCK"

# Record entries are projected verbatim from the CI display rollup; a
# diagnostic that rewrites them is refused.
cp "$TMP/diag_rust.json" "$TMP/diag_record_tampered.json"
jq '.verdictAuthority.propositions.entries[0].capabilityStatus = "CAPABLE"' \
  "$TMP/diag_record_tampered.json" > "$TMP/diag_record_tampered.tmp" \
  && mv "$TMP/diag_record_tampered.tmp" "$TMP/diag_record_tampered.json"
expect_fail "rejects diagnostic record that disagrees with the CI display rollup" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_record_tampered.json" "$PROPOSALS_RUST" "$LOCK"

# Kind/role/lane mismatches.
jq '.runtimeLane = null' "$TMP/diag_rust.json" > "$TMP/diag_no_lane.json"
expect_fail "rejects scope-lock authority without runtimeLane=rust-lane" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_no_lane.json" "$PROPOSALS_RUST" "$LOCK"

jq '.verdictAuthority.kind = "propositions" | .verdictAuthority.proposalsRole = "authority"' \
  "$TMP/diag_rust.json" > "$TMP/diag_wrong_kind.json"
expect_fail "rejects propositions authority record under scope-lock validation" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_wrong_kind.json" "$PROPOSALS_RUST" "$LOCK"

# --- propositions authority: positive ----------------------------------------
make_diag "$TMP/diag_real.json" propositions authority "$DIAG_REAL_BASE" "$CI_REAL" \
  "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_pass "captured proposition-driven FAIL/DISPROVED run validates" \
  verdict_authority_validate propositions "$CI_REAL" "$TMP/diag_real.json" "$PROPOSALS_REAL"

make_diag "$TMP/diag_smoke.json" propositions authority "$DIAG_SMOKE_BASE" "$CI_SMOKE" \
  "$(jq -r '.scopeLock.sha256' "$DIAG_SMOKE_BASE")"
expect_pass "captured proposition-driven INCONCLUSIVE/INCAPABLE run validates (no PASS claimed)" \
  verdict_authority_validate propositions "$CI_SMOKE" "$TMP/diag_smoke.json" "$PROPOSALS_SMOKE"

# Synthetic PASS where the proposition is CAPABLE, attempted, NOT_DISPROVED and
# bound to a display unit target.
jq '
  .runOutcome.verdict = "PASS" |
  .runOutcome.basis = "PROVEN" |
  .runOutcome.gateVerdict = "PASS" |
  .exit.exitCode = 0 |
  .exit.axis = "CONTINUE" |
  .display.propositions[0].verification.verdict = "NOT_DISPROVED" |
  .display.units[0].propositionVerdict = "NOT_DISPROVED"
' "$CI_REAL" > "$TMP/ci_real_pass.json"
make_diag "$TMP/diag_real_pass.json" propositions authority "$DIAG_REAL_BASE" \
  "$TMP/ci_real_pass.json" "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_pass "accepts proposition-driven PASS with attempted NOT_DISPROVED unit-bound proposition" \
  verdict_authority_validate propositions "$TMP/ci_real_pass.json" "$TMP/diag_real_pass.json" "$PROPOSALS_REAL"

# --- propositions authority: PASS must not hide INCAPABLE/unattempted --------
# Same shape as issue #29: PASS/PROVEN while the only proposition is INCAPABLE
# and never attempted. This is the class of artifact that must never pass.
jq '
  .runOutcome.verdict = "PASS" |
  .runOutcome.basis = "PROVEN" |
  .runOutcome.gateVerdict = "PASS" |
  .exit.exitCode = 0 |
  .exit.axis = "CONTINUE" |
  .display.propositions[0].capability = {status: "INCAPABLE", reason: "CLAIM_LANE_NOT_EQUIPPED"} |
  .display.propositions[0].verification = {attempted: false, verdict: null}
' "$CI_REAL" > "$TMP/ci_real_fake_pass.json"
make_diag "$TMP/diag_real_fake_pass.json" propositions authority "$DIAG_REAL_BASE" \
  "$TMP/ci_real_fake_pass.json" "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_fail "rejects proposition-driven PASS over an INCAPABLE, unattempted proposition" \
  verdict_authority_validate propositions "$TMP/ci_real_fake_pass.json" "$TMP/diag_real_fake_pass.json" "$PROPOSALS_REAL"

jq '.display.propositions[0].verification.verdict = "DISPROVED"' "$TMP/ci_real_pass.json" \
  > "$TMP/ci_real_disproved.json"
make_diag "$TMP/diag_real_disproved.json" propositions authority "$DIAG_REAL_BASE" \
  "$TMP/ci_real_disproved.json" "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_fail "rejects proposition-driven PASS with a DISPROVED proposition" \
  verdict_authority_validate propositions "$TMP/ci_real_disproved.json" "$TMP/diag_real_disproved.json" "$PROPOSALS_REAL"

jq '.display.propositions[0].verification.attempted = false' "$TMP/ci_real_pass.json" \
  > "$TMP/ci_real_not_attempted.json"
make_diag "$TMP/diag_real_not_attempted.json" propositions authority "$DIAG_REAL_BASE" \
  "$TMP/ci_real_not_attempted.json" "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_fail "rejects proposition-driven PASS with an unattempted proposition" \
  verdict_authority_validate propositions "$TMP/ci_real_not_attempted.json" "$TMP/diag_real_not_attempted.json" "$PROPOSALS_REAL"

jq '.display.units = []' "$TMP/ci_real_pass.json" > "$TMP/ci_real_no_units.json"
make_diag "$TMP/diag_real_no_units.json" propositions authority "$DIAG_REAL_BASE" \
  "$TMP/ci_real_no_units.json" "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_fail "rejects proposition-driven PASS without display units" \
  verdict_authority_validate propositions "$TMP/ci_real_no_units.json" "$TMP/diag_real_no_units.json" "$PROPOSALS_REAL"

jq '.display.units[0].targetSymbol = "other::symbol"' "$TMP/ci_real_pass.json" \
  > "$TMP/ci_real_unit_mismatch.json"
make_diag "$TMP/diag_real_unit_mismatch.json" propositions authority "$DIAG_REAL_BASE" \
  "$TMP/ci_real_unit_mismatch.json" "$(jq -r '.scopeLock.sha256' "$DIAG_REAL_BASE")"
expect_fail "rejects proposition-driven PASS whose unit does not bind the proposition target" \
  verdict_authority_validate propositions "$TMP/ci_real_unit_mismatch.json" "$TMP/diag_real_unit_mismatch.json" "$PROPOSALS_REAL"

cp "$TMP/diag_smoke.json" "$TMP/diag_smoke_tampered.json"
jq '.verdictAuthority.propositions.entries[0].capabilityStatus = "CAPABLE"' \
  "$TMP/diag_smoke_tampered.json" > "$TMP/diag_smoke_tampered.tmp" \
  && mv "$TMP/diag_smoke_tampered.tmp" "$TMP/diag_smoke_tampered.json"
expect_fail "rejects non-PASS diagnostic record disagreeing with the CI display rollup" \
  verdict_authority_validate propositions "$CI_SMOKE" "$TMP/diag_smoke_tampered.json" "$PROPOSALS_SMOKE"

jq '.propositions[0].explanation += " (mutated)"' "$PROPOSALS_REAL" > "$TMP/proposals_real_changed.json"
expect_fail "rejects proposition-driven result whose proposals digest does not bind" \
  verdict_authority_validate propositions "$CI_REAL" "$TMP/diag_real.json" "$TMP/proposals_real_changed.json"

# --- undeclared authority end-to-end gate (PR #33 review note 3) -------------
# rust-lane + no workspace scope lock -> kind=undeclared -> the validator has no
# binding mode and rejects the canonical result; the adapter then moves the
# canonical result to ci-result.rejected.json, marks the standalone and
# embedded authority records valid=false with the named detail, sets
# verdict=UNKNOWN + canonicalCiResultValid=false, clears ci-result-path and
# exits non-zero. Replay that rejection path against the fixtures here.
UNDECLARED_SHA="$(sha_of "$LOCK")"
verdict_authority_record undeclared advisory bundle "$UNDECLARED_SHA" "$CI_RUST" > "$TMP/va_undeclared.json"
jq --arg lock_sha "$UNDECLARED_SHA" --slurpfile va "$TMP/va_undeclared.json" '
  .scopeLock = {source: "bundle", sha256: $lock_sha} |
  .verdictAuthority = $va[0] |
  .result.verdict = "PASS" |
  .result.canonicalCiResultValid = true
' "$DIAG_RUST_BASE" > "$TMP/diag_undeclared_gate.json"
cp "$CI_RUST" "$TMP/ci_undeclared_gate.json"
expect_fail "undeclared gate: validator rejects the canonical result" \
  verdict_authority_validate undeclared "$TMP/ci_undeclared_gate.json" "$TMP/diag_undeclared_gate.json" "$PROPOSALS_RUST" "$LOCK"
UNDECLARED_DETAIL="$(verdict_authority_error_detail undeclared)"
mv "$TMP/ci_undeclared_gate.json" "$TMP/ci-result.rejected.json"
verdict_authority_mark_rejected "$TMP/va_undeclared.json" "$UNDECLARED_DETAIL" \
  && jq --arg detail "$UNDECLARED_DETAIL" '
    .verdictAuthority.valid = false |
    .verdictAuthority.rejectedReason = $detail |
    .result.verdict = "UNKNOWN" |
    .result.canonicalCiResultValid = false |
    .result.verdictAuthorityBinding = {valid: false, detail: $detail}
  ' "$TMP/diag_undeclared_gate.json" > "$TMP/diag_undeclared_gate.tmp" \
  && mv "$TMP/diag_undeclared_gate.tmp" "$TMP/diag_undeclared_gate.json" \
  && jq -e --arg detail "$UNDECLARED_DETAIL" '
    .verdictAuthority.kind == "undeclared" and
    .verdictAuthority.proposalsRole == "advisory" and
    .verdictAuthority.valid == false and
    .verdictAuthority.rejectedReason == $detail and
    .result.verdict == "UNKNOWN" and
    .result.canonicalCiResultValid == false and
    .result.verdictAuthorityBinding.valid == false and
    .result.verdictAuthorityBinding.detail == $detail
  ' "$TMP/diag_undeclared_gate.json" >/dev/null \
  && jq -e --arg detail "$UNDECLARED_DETAIL" '
    .valid == false and .kind == "undeclared" and .rejectedReason == $detail
  ' "$TMP/va_undeclared.json" >/dev/null \
  && test -f "$TMP/ci-result.rejected.json" \
  && test ! -f "$TMP/ci_undeclared_gate.json" \
  && ok "undeclared gate: rejected result, records marked valid=false, verdict=UNKNOWN" \
  || bad "undeclared gate: rejected result, records marked valid=false, verdict=UNKNOWN"
expect_fail "undeclared gate: the marked record cannot re-validate" \
  verdict_authority_validate undeclared "$TMP/ci-result.rejected.json" "$TMP/diag_undeclared_gate.json" "$PROPOSALS_RUST" "$LOCK"

jq '.runtimeLane = "rust-lane"' "$TMP/diag_real.json" > "$TMP/diag_real_rust_lane.json"
expect_fail "rejects propositions authority declared for runtimeLane=rust-lane" \
  verdict_authority_validate propositions "$CI_REAL" "$TMP/diag_real_rust_lane.json" "$PROPOSALS_REAL"

jq '.verdictAuthority.proposalsRole = "advisory"' "$TMP/diag_real.json" > "$TMP/diag_real_advisory.json"
expect_fail "rejects propositions authority with advisory proposals role" \
  verdict_authority_validate propositions "$CI_REAL" "$TMP/diag_real_advisory.json" "$PROPOSALS_REAL"

expect_fail "rejects unknown authority name" \
  verdict_authority_validate bogus "$CI_RUST" "$TMP/diag_rust.json" "$PROPOSALS_RUST" "$LOCK"

# Undeclared authority (rust-lane without a workspace scope lock) has no
# binding mode, so any canonical result under it fails closed.
make_diag "$TMP/diag_undeclared.json" undeclared advisory "$DIAG_RUST_BASE" "$CI_RUST" "$LOCK_SHA"
expect_fail "rejects canonical result under undeclared authority" \
  verdict_authority_validate undeclared "$CI_RUST" "$TMP/diag_undeclared.json" "$PROPOSALS_RUST" "$LOCK"
expect_fail "rejects missing diagnostic file" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/does-not-exist.json" "$PROPOSALS_RUST" "$LOCK"
expect_fail "rejects missing scope-lock file" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_rust.json" "$PROPOSALS_RUST" "$TMP/no-lock.json"

# --- rejected-record consistency (PR #33 review note 2) ----------------------
# The rejected path marks the standalone verdict-authority.json record
# (valid=false + rejectedReason) so it cannot look valid beside
# ci-result.rejected.json, and a marked record can never validate.
cp "$TMP/va_rust.json" "$TMP/va_rejected.json"
verdict_authority_mark_rejected "$TMP/va_rejected.json" "verdict authority binding failed: test detail" \
  && jq -e '.schemaVersion == "axiom.github.verdict-authority.v1"
             and .valid == false
             and .rejectedReason == "verdict authority binding failed: test detail"
             and .kind == "scope-lock"
             and .propositions.entries[0].capabilityReason == "CLAIM_LANE_NOT_EQUIPPED"' \
       "$TMP/va_rejected.json" >/dev/null \
  && ok "mark_rejected sets valid=false + rejectedReason on the standalone record" \
  || bad "mark_rejected sets valid=false + rejectedReason on the standalone record"
expect_fail "mark_rejected fails on a missing record" \
  verdict_authority_mark_rejected "$TMP/no-such-record.json" "detail"
jq --slurpfile va "$TMP/va_rejected.json" '.verdictAuthority = $va[0]' "$TMP/diag_rust.json" \
  > "$TMP/diag_marked_rejected.json"
expect_fail "rejects a diagnostic whose verdictAuthority record is marked valid=false" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_marked_rejected.json" "$PROPOSALS_RUST" "$LOCK"
jq '.verdictAuthority.valid = false' "$TMP/diag_rust.json" > "$TMP/diag_valid_false.json"
expect_fail "rejects scope-lock diagnostic with verdictAuthority.valid=false" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_valid_false.json" "$PROPOSALS_RUST" "$LOCK"
jq '.verdictAuthority.rejectedReason = "stale"' "$TMP/diag_rust.json" > "$TMP/diag_reason_set.json"
expect_fail "rejects scope-lock diagnostic carrying a rejectedReason" \
  verdict_authority_validate scope-lock "$CI_RUST" "$TMP/diag_reason_set.json" "$PROPOSALS_RUST" "$LOCK"
jq '.verdictAuthority.valid = false' "$TMP/diag_real.json" > "$TMP/diag_real_valid_false.json"
expect_fail "rejects propositions diagnostic with verdictAuthority.valid=false" \
  verdict_authority_validate propositions "$CI_REAL" "$TMP/diag_real_valid_false.json" "$PROPOSALS_REAL"

# --- named rejection details -------------------------------------------------
for authority in scope-lock undeclared propositions; do
  detail="$(verdict_authority_error_detail "$authority")"
  case "$detail" in
    "verdict authority binding failed:"*) ok "named rejection detail for $authority authority" ;;
    *) bad "named rejection detail for $authority authority" ;;
  esac
done

# --- summary rows ------------------------------------------------------------
verdict_authority_summary_rows "$TMP/diag_rust.json" > "$TMP/rows_rust.txt" \
  && grep -Fq '| verdict authority | `scope-lock` (proposals are `advisory`; scope lock `workspace` `'"$LOCK_SHA"'`) |' "$TMP/rows_rust.txt" \
  && grep -Fq 'rust-lane-1=INCAPABLE{CLAIM_LANE_NOT_EQUIPPED} attempted=false verdict=null (advisory; not a verdict input)' "$TMP/rows_rust.txt" \
  && ok "summary rows state scope-lock authority and advisory capability" \
  || bad "summary rows state scope-lock authority and advisory capability"

verdict_authority_summary_rows "$TMP/diag_real.json" > "$TMP/rows_real.txt" \
  && grep -Fq '| verdict authority | `propositions` (proposals are `authority`) |' "$TMP/rows_real.txt" \
  && grep -Fq 'tw-1=CAPABLE attempted=true verdict=DISPROVED (proposition-driven authority)' "$TMP/rows_real.txt" \
  && ok "summary rows state propositions authority and proposition verdict" \
  || bad "summary rows state propositions authority and proposition verdict"

jq '.verdictAuthority = null' "$TMP/diag_rust.json" > "$TMP/diag_legacy.json"
verdict_authority_summary_rows "$TMP/diag_legacy.json" > "$TMP/rows_legacy.txt" \
  && grep -Fq '| verdict authority | `undeclared` (proposals are `advisory`) |' "$TMP/rows_legacy.txt" \
  && grep -Fq 'unavailable (no canonical axiom.ci-result.v1)' "$TMP/rows_legacy.txt" \
  && ok "summary rows mark undeclared authority and unavailable capability" \
  || bad "summary rows mark undeclared authority and unavailable capability"

expect_fail "summary rows fail on missing diagnostic file" verdict_authority_summary_rows "$TMP/no-diag.json"

if [ "$failures" -ne 0 ]; then
  echo "ci_authority tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_authority tests: all passed"
