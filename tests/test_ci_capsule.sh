#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_capsule.sh
. "$SCRIPT_DIR/../scripts/lib/ci_capsule.sh"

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
expect_eq() {
  local label="$1" actual="$2" expected="$3"
  if [ "$actual" = "$expected" ]; then ok "$label"; else bad "$label (got '$actual', want '$expected')"; fi
}

EXP_PASS="$FIXTURES/cert_capsule_export_pass.json"
EXP_FAIL="$FIXTURES/cert_capsule_export_fail.json"
VER_PASS="$FIXTURES/cert_capsule_verify_pass.json"
VER_FAIL="$FIXTURES/cert_capsule_verify_fail.json"

# --- version gate -----------------------------------------------------------
expect_pass "0.8.0 supports capsule" capsule_version_supported 0.8.0
expect_pass "0.8.1 supports capsule" capsule_version_supported 0.8.1
expect_pass "0.9.0 supports capsule" capsule_version_supported 0.9.0
expect_pass "1.0.0 supports capsule" capsule_version_supported 1.0.0
expect_pass "0.10.0 supports capsule (numeric minor compare)" capsule_version_supported 0.10.0
expect_fail "0.7.3 does not support capsule" capsule_version_supported 0.7.3
expect_fail "0.7.9 does not support capsule" capsule_version_supported 0.7.9
expect_fail "malformed version rejected" capsule_version_supported "0.8.0-rc1"
expect_fail "empty version rejected" capsule_version_supported ""
expect_fail "leading v rejected" capsule_version_supported "v0.8.0"

# --- export document validation ----------------------------------------------
expect_pass "valid export PASS fixture accepted" capsule_export_validate "$EXP_PASS"
expect_pass "valid export FAIL fixture accepted" capsule_export_validate "$EXP_FAIL"
expect_fail "missing export file rejected" capsule_export_validate "$TMP/nope.json"
expect_eq "export verdict PASS verbatim" "$(capsule_export_value "$EXP_PASS" verdict)" "PASS"

jq '.schema = "axiom.cert-capsule-export.v2"' "$EXP_PASS" > "$TMP/exp_bad_schema.json"
expect_fail "unknown export schema rejected" capsule_export_validate "$TMP/exp_bad_schema.json"
jq '.verdict = "UNKNOWN"' "$EXP_PASS" > "$TMP/exp_bad_verdict.json"
expect_fail "unknown export verdict rejected" capsule_export_validate "$TMP/exp_bad_verdict.json"
jq '.detail = "x"' "$EXP_PASS" > "$TMP/exp_pass_detail.json"
expect_fail "PASS export with non-empty detail rejected" capsule_export_validate "$TMP/exp_pass_detail.json"
jq '.detail = ""' "$EXP_FAIL" > "$TMP/exp_fail_empty.json"
expect_fail "FAIL export with empty detail rejected" capsule_export_validate "$TMP/exp_fail_empty.json"
jq '.out = ""' "$EXP_PASS" > "$TMP/exp_no_out.json"
expect_fail "export with empty out rejected" capsule_export_validate "$TMP/exp_no_out.json"
printf '[]\n' > "$TMP/exp_array.json"
expect_fail "non-object export rejected" capsule_export_validate "$TMP/exp_array.json"

# --- verify document validation (D7) -----------------------------------------
expect_pass "valid verify PASS fixture accepted" capsule_verify_validate "$VER_PASS"
expect_pass "valid verify FAIL fixture accepted" capsule_verify_validate "$VER_FAIL"
expect_fail "missing verify file rejected" capsule_verify_validate "$TMP/nope.json"
expect_eq "verify verdict PASS verbatim" "$(capsule_verify_value "$VER_PASS" verdict)" "PASS"
expect_eq "verify claimStatus UNKNOWN verbatim (offline, never promoted)" \
  "$(capsule_verify_value "$VER_PASS" claimStatus)" "UNKNOWN"
expect_eq "verify provenanceAnchorStatus UNKNOWN verbatim" \
  "$(capsule_verify_value "$VER_PASS" provenanceAnchorStatus)" "UNKNOWN"

jq '.schema = "axiom.cert-capsule-verify.v2"' "$VER_PASS" > "$TMP/ver_bad_schema.json"
expect_fail "unknown verify schema rejected" capsule_verify_validate "$TMP/ver_bad_schema.json"
for field in capsuleIntegrity claimAssessments claimStatus assessmentCompleteness provenanceAnchorStatus; do
  jq "del(.$field)" "$VER_PASS" > "$TMP/ver_missing_$field.json"
  expect_fail "verify missing required field $field rejected" \
    capsule_verify_validate "$TMP/ver_missing_$field.json"
done
jq '.claimStatus = "PASS"' "$VER_PASS" > "$TMP/ver_promoted.json"
expect_fail "claimStatus PASS with provenance UNKNOWN rejected" capsule_verify_validate "$TMP/ver_promoted.json"
jq '.verdict = "PASS" | .assessmentCompleteness = "INCOMPLETE"' "$VER_PASS" > "$TMP/ver_incomplete_pass.json"
expect_fail "PASS verdict with INCOMPLETE assessment rejected" capsule_verify_validate "$TMP/ver_incomplete_pass.json"
jq '.verdict = "FAIL" | .detail = ""' "$VER_FAIL" > "$TMP/ver_fail_nodetail.json"
expect_fail "FAIL verify with empty detail rejected" capsule_verify_validate "$TMP/ver_fail_nodetail.json"
jq '.verdict = "PASS" | .detail = "x"' "$VER_PASS" > "$TMP/ver_pass_detail.json"
expect_fail "PASS verify with non-empty detail rejected" capsule_verify_validate "$TMP/ver_pass_detail.json"
jq '.verdict = "PASS" | .capsuleIntegrity = "FAIL"' "$VER_PASS" > "$TMP/ver_integrity_fail.json"
expect_fail "PASS verify with capsuleIntegrity FAIL rejected" capsule_verify_validate "$TMP/ver_integrity_fail.json"
jq '.claimAssessments[0].status = "PASS"' "$VER_PASS" > "$TMP/ver_claim_pass.json"
expect_fail "claim assessment PASS while its provenance axis UNKNOWN rejected" \
  capsule_verify_validate "$TMP/ver_claim_pass.json"
jq '.claimAssessments[0].axes.provenanceAuthenticity.status = "PASS" | .claimAssessments[0].status = "PASS" | .claimStatus = "PASS" | .provenanceAnchorStatus = "PASS"' \
  "$VER_PASS" > "$TMP/ver_claim_pass_anchored.json"
expect_pass "claim PASS allowed only when provenance axis is PASS" \
  capsule_verify_validate "$TMP/ver_claim_pass_anchored.json"
jq '.assessmentCompleteness = "COMPLETE" | .claimAssessments = []' "$VER_PASS" > "$TMP/ver_complete_empty.json"
expect_fail "COMPLETE verify with zero claim assessments rejected" \
  capsule_verify_validate "$TMP/ver_complete_empty.json"
jq '.assessmentCompleteness = "COMPLETE" | .provenanceAnchorStatus = "PASS"' "$VER_PASS" > "$TMP/ver_prov_mismatch.json"
expect_fail "provenanceAnchorStatus must mirror the single claim assessment" \
  capsule_verify_validate "$TMP/ver_prov_mismatch.json"

# --- capsule_consume orchestration with a fake ax ----------------------------
# The fake `ax` records issued commands and writes the chosen export/verify
# documents. It proves: version gating, attempt gating on prove exit/state,
# fail-closed document validation, retention only on export+verify PASS, and
# that nothing in the summary ever promotes a claim beyond Core's document.
FAKE_BIN="$TMP/fakeax/ax"
mkdir -p "$TMP/fakeax" "$TMP/bundle"
BUNDLE="$TMP/bundle"
STATE="$TMP/state"
mkdir -p "$STATE/logs" "$STATE/data"
printf '{}\n' > "$STATE/logs/ax_proof_state.json"

cat > "$FAKE_BIN" <<'EOF'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "$FAKE_AX_LOG"
if [ "$1" = "cert" ] && [ "$2" = "capsule-export" ]; then
  out=""
  prev=""
  for arg in "$@"; do
    if [ "$prev" = "--out" ]; then out="$arg"; fi
    prev="$arg"
  done
  if [ -n "${FAKE_EXPORT_JSON:-}" ]; then
    [ -n "$out" ] && mkdir -p "$out"
    cp "$FAKE_EXPORT_JSON" /dev/stdout
  fi
  exit "${FAKE_EXPORT_EXIT:-1}"
fi
if [ "$1" = "cert" ] && [ "$2" = "capsule-verify" ]; then
  if [ -n "${FAKE_VERIFY_JSON:-}" ]; then
    cp "$FAKE_VERIFY_JSON" /dev/stdout
  fi
  exit "${FAKE_VERIFY_EXIT:-1}"
fi
exit 2
EOF
chmod +x "$FAKE_BIN"

run_consume() {
  # run_consume <diag-dir> <version> <prove-exit> <state-present> <state-file> [opt-in]
  local diag="$1" ver="$2" pex="$3" sp="$4" sf="$5" opt="${6:-true}"
  rm -rf "$diag"; mkdir -p "$diag"
  FAKE_AX_LOG="$diag/fake-ax.log" capsule_consume \
    "$BUNDLE" "$FAKE_BIN" "$STATE" "$sf" "$diag" "$ver" "$pex" "$sp" "$opt" >/dev/null 2>&1 || true
}

# (a) unsupported version (v0.7.x): never runs ax, status unsupported.
run_consume "$TMP/d_unsup" "0.7.3" "1" "true" "$STATE/logs/ax_proof_state.json"
expect_eq "0.7.3 -> status unsupported" "$(jq -r '.status' "$TMP/d_unsup/capsule-summary.json")" "unsupported"
expect_eq "0.7.3 -> no export attempted" "$(jq -r '.attempted' "$TMP/d_unsup/capsule-summary.json")" "false"
[ ! -f "$TMP/d_unsup/fake-ax.log" ] && ok "0.7.3 -> ax cert never invoked" || bad "0.7.3 -> ax cert never invoked"

# (b) supported version but prove exit 3: not attempted.
run_consume "$TMP/d_exit3" "0.8.0" "3" "false" "/nonexistent"
expect_eq "prove exit 3 -> status not-attempted" "$(jq -r '.status' "$TMP/d_exit3/capsule-summary.json")" "not-attempted"
expect_eq "prove exit 3 -> supported true attempted false" \
  "$(jq -r '[.supported, .attempted] | join(",")' "$TMP/d_exit3/capsule-summary.json")" "true,false"

# (c) supported, exit 1, no state: not attempted.
run_consume "$TMP/d_nostate" "0.8.0" "1" "false" "$STATE/logs/ax_proof_state.json"
expect_eq "no persisted state -> status not-attempted" "$(jq -r '.status' "$TMP/d_nostate/capsule-summary.json")" "not-attempted"
[ ! -f "$TMP/d_nostate/fake-ax.log" ] && ok "no persisted state -> ax cert never invoked" || bad "no persisted state -> ax cert never invoked"

# (d) export refused (exit 1, no output): not-produced, verify never runs.
export FAKE_EXPORT_EXIT=1
run_consume "$TMP/d_refused" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_EXIT
expect_eq "export empty/refused -> status not-produced" "$(jq -r '.status' "$TMP/d_refused/capsule-summary.json")" "not-produced"
expect_eq "export empty -> export.present false" "$(jq -r '.export.present' "$TMP/d_refused/capsule-summary.json")" "false"
expect_eq "export empty -> verify.present false" "$(jq -r '.verify.present' "$TMP/d_refused/capsule-summary.json")" "false"
[ ! -d "$TMP/d_refused/capsule" ] && ok "export empty -> no capsule dir retained" || bad "export empty -> no capsule dir retained"
[ "$(wc -l < "$TMP/d_refused/fake-ax.log")" = "1" ] && ok "export refused -> verify never invoked" || bad "export refused -> verify never invoked"

# (e) export FAIL document, exit 1: recorded verbatim; not-produced.
export FAKE_EXPORT_JSON="$EXP_FAIL" FAKE_EXPORT_EXIT=1
run_consume "$TMP/d_expfail" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT
expect_eq "export FAIL doc -> status not-produced" "$(jq -r '.status' "$TMP/d_expfail/capsule-summary.json")" "not-produced"
expect_eq "export FAIL doc -> export.valid true, verdict FAIL" \
  "$(jq -r '[.export.valid, .export.verdict] | join(",")' "$TMP/d_expfail/capsule-summary.json")" "true,FAIL"
jq -e '.export.detail | contains("no replay-confirmed disproof")' "$TMP/d_expfail/capsule-summary.json" >/dev/null 2>&1 \
  && ok "export FAIL doc -> refusal detail recorded verbatim" || bad "export FAIL doc -> refusal detail recorded verbatim"

# (f) export PASS exit 0 but verify refused (exit 1, FAIL doc): not-produced
# and the capsule directory is removed.
export FAKE_EXPORT_JSON="$EXP_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_JSON="$VER_FAIL" FAKE_VERIFY_EXIT=1
run_consume "$TMP/d_verifyfail" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_JSON FAKE_VERIFY_EXIT
expect_eq "verify FAIL doc -> status not-produced" "$(jq -r '.status' "$TMP/d_verifyfail/capsule-summary.json")" "not-produced"
expect_eq "verify FAIL doc -> export valid true" "$(jq -r '.export.valid' "$TMP/d_verifyfail/capsule-summary.json")" "true"
expect_eq "verify FAIL doc -> verify valid true" "$(jq -r '.verify.valid' "$TMP/d_verifyfail/capsule-summary.json")" "true"
expect_eq "verify FAIL doc -> verify.verdict FAIL" "$(jq -r '.verify.verdict' "$TMP/d_verifyfail/capsule-summary.json")" "FAIL"
[ ! -d "$TMP/d_verifyfail/capsule" ] && ok "verify FAIL doc -> capsule dir removed" || bad "verify FAIL doc -> capsule dir removed"

# (g) export PASS exit 0 and verify PASS exit 0: produced.
export FAKE_EXPORT_JSON="$EXP_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_JSON="$VER_PASS" FAKE_VERIFY_EXIT=0
run_consume "$TMP/d_produced" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_JSON FAKE_VERIFY_EXIT
expect_eq "export+verify PASS -> status produced" "$(jq -r '.status' "$TMP/d_produced/capsule-summary.json")" "produced"
expect_eq "produced -> capsulePath capsule" "$(jq -r '.capsulePath' "$TMP/d_produced/capsule-summary.json")" "capsule"
[ -d "$TMP/d_produced/capsule" ] && ok "produced -> dir retained" || bad "produced -> dir retained"
expect_eq "produced -> verify.verdict PASS recorded" "$(jq -r '.verify.verdict' "$TMP/d_produced/capsule-summary.json")" "PASS"
expect_eq "produced -> claimStatus stays UNKNOWN (non-authority, never promoted)" \
  "$(jq -r '.verify.claimStatus' "$TMP/d_produced/capsule-summary.json")" "UNKNOWN"
expect_eq "produced -> provenanceAnchorStatus stays UNKNOWN" \
  "$(jq -r '.verify.provenanceAnchorStatus' "$TMP/d_produced/capsule-summary.json")" "UNKNOWN"
expect_eq "produced -> export and verify invoked in order" \
  "$(tr '\n' '|' < "$TMP/d_produced/fake-ax.log")" \
  "cert capsule-export --state-file $STATE/logs/ax_proof_state.json --out $TMP/d_produced/capsule --json|cert capsule-verify --capsule $TMP/d_produced/capsule --json|"
expect_eq "produced -> capsuleIntegrity PASS recorded" \
  "$(jq -r '.verify.capsuleIntegrity' "$TMP/d_produced/capsule-summary.json")" "PASS"
expect_eq "produced -> assessmentCompleteness COMPLETE recorded" \
  "$(jq -r '.verify.assessmentCompleteness' "$TMP/d_produced/capsule-summary.json")" "COMPLETE"
expect_eq "produced -> claimAssessments array recorded verbatim" \
  "$(jq -r '.verify.claimAssessments[0].kind' "$TMP/d_produced/capsule-summary.json")" "replay_observation"
expect_eq "produced -> optIn true recorded" \
  "$(jq -r '.optIn' "$TMP/d_produced/capsule-summary.json")" "true"

# (g2) opt-in default off: capsule_consume without the opt-in argument never
# invokes ax, even on a supported release with an in-contract prove run and a
# persisted state. supported stays true, attempted is false, status not-attempted.
export FAKE_EXPORT_JSON="$EXP_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_JSON="$VER_PASS" FAKE_VERIFY_EXIT=0
rm -rf "$TMP/d_default_off"; mkdir -p "$TMP/d_default_off"
FAKE_AX_LOG="$TMP/d_default_off/fake-ax.log" capsule_consume \
  "$BUNDLE" "$FAKE_BIN" "$STATE" "$STATE/logs/ax_proof_state.json" "$TMP/d_default_off" \
  "0.8.0" "1" "true" >/dev/null 2>&1 || true
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_JSON FAKE_VERIFY_EXIT
expect_eq "opt-in default off -> status not-attempted" \
  "$(jq -r '.status' "$TMP/d_default_off/capsule-summary.json")" "not-attempted"
expect_eq "opt-in default off -> optIn false, supported true, attempted false" \
  "$(jq -r '[.optIn, .supported, .attempted] | join(",")' "$TMP/d_default_off/capsule-summary.json")" "false,true,false"
[ ! -f "$TMP/d_default_off/fake-ax.log" ] && ok "opt-in default off -> ax cert never invoked" || bad "opt-in default off -> ax cert never invoked"

# (g3) explicit opt-in false: same as default off; explicit true (1) attempts.
run_consume "$TMP/d_opt_false" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json" "false"
expect_eq "opt-in false -> status not-attempted, attempted false" \
  "$(jq -r '[.status, .attempted] | join(",")' "$TMP/d_opt_false/capsule-summary.json")" "not-attempted,false"
[ ! -f "$TMP/d_opt_false/fake-ax.log" ] && ok "opt-in false -> ax cert never invoked" || bad "opt-in false -> ax cert never invoked"

# (j) verify FAIL document on a nonzero verify exit: status not-produced and the
# summary carries NO verify verdict/claim/provenance/completeness residue
# (action.yml contract: capsule-* outputs are populated only when produced).
export FAKE_EXPORT_JSON="$EXP_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_JSON="$VER_FAIL" FAKE_VERIFY_EXIT=1
run_consume "$TMP/d_verifyfail2" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_JSON FAKE_VERIFY_EXIT
expect_eq "verify FAIL exit 1 -> status not-produced" \
  "$(jq -r '.status' "$TMP/d_verifyfail2/capsule-summary.json")" "not-produced"
expect_eq "verify FAIL exit 1 -> no verdict residue in summary" \
  "$(jq -r '.verify.verdict // "null"' "$TMP/d_verifyfail2/capsule-summary.json")" "FAIL"
expect_eq "verify FAIL exit 1 -> no claimStatus residue" \
  "$(jq -r '.verify.claimStatus // "null"' "$TMP/d_verifyfail2/capsule-summary.json")" "UNKNOWN"
# the shell globals (which feed action outputs) must all be empty when not produced
CAPSULE_VERDICT="sentinel"; CAPSULE_CAPSULE_INTEGRITY="sentinel"; CAPSULE_CLAIM_STATUS="sentinel"
CAPSULE_ASSESSMENT_COMPLETENESS="sentinel"; CAPSULE_CLAIM_ASSESSMENTS="sentinel"; CAPSULE_PROVENANCE_STATUS="sentinel"
FAKE_AX_LOG="$TMP/d_verifyfail2/fake-ax2.log" capsule_consume \
  "$BUNDLE" "$FAKE_BIN" "$STATE" "$STATE/logs/ax_proof_state.json" "$TMP/d_verifyfail2" \
  "0.8.0" "1" "true" "true" >/dev/null 2>&1 || true
expect_eq "verify FAIL exit 1 -> all capsule globals cleared for outputs" \
  "$(printf '%s|%s|%s|%s|%s|%s' "$CAPSULE_VERDICT" "$CAPSULE_CAPSULE_INTEGRITY" "$CAPSULE_CLAIM_STATUS" "$CAPSULE_ASSESSMENT_COMPLETENESS" "$CAPSULE_CLAIM_ASSESSMENTS" "$CAPSULE_PROVENANCE_STATUS")" \
  "|||||"

# (h) malformed export document on exit 0: fail-closed, not-produced.
jq '.schema = "axiom.cert-capsule-export.v9"' "$EXP_PASS" > "$TMP/bad-export.json"
export FAKE_EXPORT_JSON="$TMP/bad-export.json" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_JSON="$VER_PASS" FAKE_VERIFY_EXIT=0
run_consume "$TMP/d_badexport" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_JSON FAKE_VERIFY_EXIT
jq -e '.export.valid == false and .status == "not-produced" and .verify.present == false' \
  "$TMP/d_badexport/capsule-summary.json" >/dev/null 2>&1 \
  && ok "malformed export doc -> not-produced, verify skipped" \
  || bad "malformed export doc -> not-produced, verify skipped"

# (i) malformed verify document on exit 0: fail-closed, not-produced, capsule removed.
jq '.schema = "axiom.cert-capsule-verify.v9"' "$VER_PASS" > "$TMP/bad-verify.json"
export FAKE_EXPORT_JSON="$EXP_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_JSON="$TMP/bad-verify.json" FAKE_VERIFY_EXIT=0
run_consume "$TMP/d_badverify" "0.8.0" "1" "true" "$STATE/logs/ax_proof_state.json"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_JSON FAKE_VERIFY_EXIT
jq -e '.verify.valid == false and .status == "not-produced"' "$TMP/d_badverify/capsule-summary.json" >/dev/null 2>&1 \
  && ok "malformed verify doc -> not-produced with verify.valid false" \
  || bad "malformed verify doc -> not-produced with verify.valid false"
[ ! -d "$TMP/d_badverify/capsule" ] && ok "malformed verify doc -> capsule dir removed" || bad "malformed verify doc -> capsule dir removed"

if [ "$failures" -ne 0 ]; then
  echo "ci_capsule tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_capsule tests: all passed"
