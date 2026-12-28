#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_bundle.sh
. "$SCRIPT_DIR/../scripts/lib/ci_bundle.sh"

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

CE_PASS="$FIXTURES/cert_export_pass.json"
CE_FAIL="$FIXTURES/cert_export_fail.json"
CV_PASS="$FIXTURES/cert_verify_export_pass.json"
CV_FAIL="$FIXTURES/cert_verify_export_fail.json"
BV_PASS="$FIXTURES/bundle_verify_pass.json"
BV_FAIL="$FIXTURES/bundle_verify_fail.json"

# --- version gate -----------------------------------------------------------
expect_pass "0.9.0 ships the evidence verifier" bundle_version_supported 0.9.0
expect_pass "0.9.5 supported" bundle_version_supported 0.9.5
expect_pass "0.10.0 supported (numeric minor compare)" bundle_version_supported 0.10.0
expect_pass "1.0.0 supported" bundle_version_supported 1.0.0
expect_fail "0.8.1 does not ship the evidence verifier" bundle_version_supported 0.8.1
expect_fail "0.8.9 does not ship the evidence verifier" bundle_version_supported 0.8.9
expect_fail "malformed version rejected" bundle_version_supported "0.9.0-rc1"
expect_fail "empty version rejected" bundle_version_supported ""
expect_fail "leading v rejected" bundle_version_supported "v0.9.0"

# --- cert export document validation -----------------------------------------
expect_pass "valid cert-export PASS accepted" bundle_cert_export_validate "$CE_PASS"
expect_pass "valid cert-export FAIL accepted" bundle_cert_export_validate "$CE_FAIL"
expect_fail "missing cert-export rejected" bundle_cert_export_validate "$TMP/nope.json"
jq '.schema = "axiom.cert-export.v2"' "$CE_PASS" > "$TMP/ce_bad_schema.json"
expect_fail "unknown cert-export schema rejected" bundle_cert_export_validate "$TMP/ce_bad_schema.json"
jq '.verdict = "UNKNOWN"' "$CE_PASS" > "$TMP/ce_bad_verdict.json"
expect_fail "unknown cert-export verdict rejected" bundle_cert_export_validate "$TMP/ce_bad_verdict.json"
jq '.certificateSetDigest = "xyz"' "$CE_PASS" > "$TMP/ce_bad_digest.json"
expect_fail "malformed cert-export digest rejected" bundle_cert_export_validate "$TMP/ce_bad_digest.json"
jq '.certificateCount = -1' "$CE_PASS" > "$TMP/ce_bad_count.json"
expect_fail "negative certificateCount rejected" bundle_cert_export_validate "$TMP/ce_bad_count.json"
jq '.diagnostics = ["CERT_BODY_MISSING"]' "$CE_PASS" > "$TMP/ce_diag.json"
expect_pass "cert-export PASS with diagnostics accepted" bundle_cert_export_validate "$TMP/ce_diag.json"

# --- cert verify-export document validation ----------------------------------
expect_pass "valid cert-verify-export PASS accepted" bundle_cert_verify_export_validate "$CV_PASS"
expect_pass "valid cert-verify-export FAIL accepted" bundle_cert_verify_export_validate "$CV_FAIL"
jq '.schema = "axiom.cert-verify-export.v2"' "$CV_PASS" > "$TMP/cv_bad_schema.json"
expect_fail "unknown cert-verify-export schema rejected" bundle_cert_verify_export_validate "$TMP/cv_bad_schema.json"
jq '.closure = "unknown"' "$CV_PASS" > "$TMP/cv_bad_closure.json"
expect_fail "unknown closure value rejected" bundle_cert_verify_export_validate "$TMP/cv_bad_closure.json"
jq '.certificateBodiesPresent = "true"' "$CV_PASS" > "$TMP/cv_bad_bodies.json"
expect_fail "non-boolean certificateBodiesPresent rejected" bundle_cert_verify_export_validate "$TMP/cv_bad_bodies.json"

# --- evidence-bundle verify outcome validation -------------------------------
expect_pass "valid verify PASS outcome accepted" bundle_verify_outcome_validate "$BV_PASS"
expect_pass "valid verify FAIL outcome accepted" bundle_verify_outcome_validate "$BV_FAIL"
expect_fail "missing verify outcome rejected" bundle_verify_outcome_validate "$TMP/nope.json"
expect_eq "verify outcome exitCode verbatim" "$(bundle_verify_outcome_value "$BV_PASS" exitCode)" "0"
expect_eq "verify outcome evidenceDigest verbatim" "$(bundle_verify_outcome_value "$BV_PASS" evidenceDigest)" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
expect_eq "verify outcome requiredLegs verbatim" "$(bundle_verify_outcome_value "$BV_PASS" requiredLegs)" '["bundleContent","certEvidence","subjectBinding"]'

jq '.schema = "axiom.evidence-bundle.verify.v2"' "$BV_PASS" > "$TMP/bv_bad_schema.json"
expect_fail "unknown verify schema rejected" bundle_verify_outcome_validate "$TMP/bv_bad_schema.json"
jq '.exitCode = 0 | .legs[1].status = "FAIL"' "$BV_PASS" > "$TMP/bv_exit0_fail.json"
expect_fail "exit 0 with a failing required leg rejected" bundle_verify_outcome_validate "$TMP/bv_exit0_fail.json"
jq '.exitCode = 1 | .legs[1].status = "PASS"' "$BV_PASS" > "$TMP/bv_exit1_pass.json"
expect_fail "exit 1 with every required leg PASS rejected" bundle_verify_outcome_validate "$TMP/bv_exit1_pass.json"
jq '.exitCode = 0 | .legs[1].status = "NOT_CHECKED"' "$BV_PASS" > "$TMP/bv_not_checked.json"
expect_fail "required NOT_CHECKED is never exit 0" bundle_verify_outcome_validate "$TMP/bv_not_checked.json"
jq '.requiredLegs = ["kernel"]' "$BV_PASS" > "$TMP/bv_required_kernel.json"
expect_fail "exit 0 with required kernel NOT_CHECKED rejected" bundle_verify_outcome_validate "$TMP/bv_required_kernel.json"
jq '.requiredLegs = ["bogus"]' "$BV_PASS" > "$TMP/bv_bad_required.json"
expect_fail "unknown required leg name rejected" bundle_verify_outcome_validate "$TMP/bv_bad_required.json"
jq '.legs[0].name = "bogus"' "$BV_PASS" > "$TMP/bv_bad_leg.json"
expect_fail "unknown leg name rejected" bundle_verify_outcome_validate "$TMP/bv_bad_leg.json"
jq '.legs[0].status = "UNKNOWN"' "$BV_PASS" > "$TMP/bv_bad_status.json"
expect_fail "unknown leg status rejected" bundle_verify_outcome_validate "$TMP/bv_bad_status.json"
jq '.evidenceDigest = "short"' "$BV_PASS" > "$TMP/bv_bad_digest.json"
expect_fail "malformed evidenceDigest rejected" bundle_verify_outcome_validate "$TMP/bv_bad_digest.json"
jq '.certCount = -1' "$BV_PASS" > "$TMP/bv_bad_count.json"
expect_fail "negative certCount rejected" bundle_verify_outcome_validate "$TMP/bv_bad_count.json"
jq '.exitCode = 3 | .legs[3].status = "NOT_CHECKED"' "$BV_PASS" > "$TMP/bv_exit3.json"
expect_pass "exit 3 (KERNEL_SKIPPED) outcome accepted" bundle_verify_outcome_validate "$TMP/bv_exit3.json"
jq 'del(.legs[5])' "$BV_PASS" > "$TMP/bv_five_legs.json"
expect_fail "five legs rejected" bundle_verify_outcome_validate "$TMP/bv_five_legs.json"

# --- proof state helpers ------------------------------------------------------
STATE="$TMP/state.json"
cat > "$STATE" <<'JSON'
{
  "executionIdentity": {"verifierBuildId": "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"},
  "unitEvidenceRefs": {
    "src/a.nim::f": {
      "claimOutcome": "clProved",
      "canonicalEvidence": {
        "propositionHash": "1111111111111111111111111111111111111111111111111111111111111111",
        "canonicalProposition": "theorem a_f : True",
        "evidenceId": "2222222222222222222222222222222222222222222222222222222222222222"
      }
    },
    "src/b.nim::g": {
      "claimOutcome": "clProved",
      "canonicalEvidence": {
        "propositionHash": "3333333333333333333333333333333333333333333333333333333333333333",
        "canonicalProposition": "theorem b_g : True",
        "evidenceId": "4444444444444444444444444444444444444444444444444444444444444444"
      }
    },
    "src/c.nim::pending": {
      "claimId": "5555555555555555555555555555555555555555555555555555555555555555",
      "claimOutcome": "clPending"
    },
    "src/d.nim::no-prop": {
      "canonicalEvidence": {
        "propositionHash": "6666666666666666666666666666666666666666666666666666666666666666",
        "evidenceId": "7777777777777777777777777777777777777777777777777777777777777777"
      }
    }
  }
}
JSON

expect_pass "proof state with sealed canonicalEvidence rows accepted" bundle_proof_state_propositions "$STATE" "$TMP/props.json"
expect_eq "propositions map carries both sealed rows" "$(jq -r '.propositions | length' "$TMP/props.json")" "2"
expect_eq "proposition text mapped by hash" "$(jq -r '.propositions[] | select(.propositionHash=="1111111111111111111111111111111111111111111111111111111111111111") | .proposition' "$TMP/props.json")" "theorem a_f : True"
expect_eq "targets are the sealed canonicalEvidence keys only (sorted)" \
  "$(bundle_proof_state_targets "$STATE" | tr '\n' ',')" "src/a.nim::f,src/b.nim::g,src/d.nim::no-prop,"
expect_eq "targets exclude a PENDING row without canonicalEvidence" \
  "$(bundle_proof_state_targets "$STATE" | grep -c 'pending' || true)" "0"

printf '{"unitEvidenceRefs":{}}\n' > "$TMP/empty-state.json"
expect_fail "empty proof state has no proposition map" bundle_proof_state_propositions "$TMP/empty-state.json" "$TMP/props-empty.json"
expect_eq "empty proof state has no targets" "$(bundle_proof_state_targets "$TMP/empty-state.json" | wc -l | tr -d ' ')" "0"
expect_fail "missing proof state yields no proposition map" bundle_proof_state_propositions "$TMP/nope.json" "$TMP/props-none.json"

# --- verifier binary check -----------------------------------------------------
mkdir -p "$TMP/bundle"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bundle/evidence-verify"
chmod +x "$TMP/bundle/evidence-verify"
VSHA="$(sha256sum "$TMP/bundle/evidence-verify" | awk '{print $1}')"
expect_pass "verifier binary with matching sha256 accepted" bundle_verifier_check "$TMP/bundle" "$VSHA"
expect_fail "verifier binary with mismatched sha256 rejected" bundle_verifier_check "$TMP/bundle" "0000000000000000000000000000000000000000000000000000000000000000"
rm -f "$TMP/bundle/evidence-verify"
expect_fail "missing verifier binary rejected" bundle_verifier_check "$TMP/bundle" "$VSHA"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bundle/evidence-verify"
chmod -x "$TMP/bundle/evidence-verify"
expect_fail "non-executable verifier binary rejected" bundle_verifier_check "$TMP/bundle" "$VSHA"

# --- bundle_consume orchestration with a fake bundle/ax ----------------------
# The fake bundle records issued commands and writes the chosen documents. It
# proves: version gating, opt-in gating, attempt gating on prove exit/state,
# fail-closed validation, retention only on export+verify PASS, and that
# nothing in the summary ever promotes a leg status beyond Core's document.
FAKE_BUNDLE="$TMP/fakebundle"
mkdir -p "$FAKE_BUNDLE"
cat > "$FAKE_BUNDLE/ax" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'ax %s\n' "$*" >> "$FAKE_BUNDLE_LOG"
if [ "$1" = "cert" ] && [ "$2" = "export" ]; then
  out=""
  prev=""
  for arg in "$@"; do
    if [ "$prev" = "--out" ]; then out="$arg"; fi
    prev="$arg"
  done
  if [ -n "${FAKE_EXPORT_JSON:-}" ]; then
    [ -n "$out" ] && mkdir -p "$out/vault"
    cp "$FAKE_EXPORT_JSON" /dev/stdout
  fi
  exit "${FAKE_EXPORT_EXIT:-1}"
fi
if [ "$1" = "cert" ] && [ "$2" = "verify-export" ]; then
  if [ -n "${FAKE_VERIFY_EXPORT_JSON:-}" ]; then
    cp "$FAKE_VERIFY_EXPORT_JSON" /dev/stdout
  fi
  exit "${FAKE_VERIFY_EXPORT_EXIT:-1}"
fi
exit 2
EOF
chmod +x "$FAKE_BUNDLE/ax"
cat > "$FAKE_BUNDLE/evidence-verify" <<'EOF'
#!/usr/bin/env bash
set -u
printf 'evidence-verify %s\n' "$*" >> "$FAKE_BUNDLE_LOG"
if [ "$1" = "export" ]; then
  out=""
  prev=""
  for arg in "$@"; do
    if [ "$prev" = "--canonical-export" ]; then canon="$arg"; fi
    if [ "$arg" = "$prev" ]; then :; fi
    prev="$arg"
  done
  # positional: export <state> <repo> <commit> <base> <subject> <out>
  out="${7:-}"
  if [ -n "${FAKE_BUNDLE_EXPORT_EXIT:-}" ] && [ "${FAKE_BUNDLE_EXPORT_EXIT}" != "0" ]; then
    echo "export refused (fake)" >&2
    exit "${FAKE_BUNDLE_EXPORT_EXIT}"
  fi
  if [ -n "$out" ]; then
    mkdir -p "$out"
    printf '{}\n' > "$out/manifest.json"
    printf 'bundle export output (fake)\n'
  fi
  exit "${FAKE_BUNDLE_EXPORT_EXIT:-0}"
fi
if [ "$1" = "verify" ]; then
  if [ -n "${FAKE_BUNDLE_VERIFY_JSON:-}" ]; then
    cp "$FAKE_BUNDLE_VERIFY_JSON" /dev/stdout
  fi
  exit "${FAKE_BUNDLE_VERIFY_EXIT:-1}"
fi
exit 2
EOF
chmod +x "$FAKE_BUNDLE/evidence-verify"
BUNDLE="$FAKE_BUNDLE"
SUBJECT="$TMP/subject"
mkdir -p "$SUBJECT"
STATE_ROOT="$TMP/stateroot"
mkdir -p "$STATE_ROOT/logs"
STATE_FILE="$STATE_ROOT/logs/ax_proof_state.json"
cp "$STATE" "$STATE_FILE"
VSHA_VALUE="$(sha256sum "$FAKE_BUNDLE/evidence-verify" | awk '{print $1}')"

run_bconsume() {
  # run_bconsume <diag-dir> <version> <prove-exit> <state-present> <opt-in> [verifier-sha]
  local diag="$1" ver="$2" pex="$3" sp="$4" opt="$5"
  local vsha="${6-$VSHA_VALUE}"
  rm -rf "$diag"; mkdir -p "$diag"
  cp "$STATE_FILE" "$diag/ax_proof_state.json"
  FAKE_BUNDLE_LOG="$diag/fake-bundle.log" bundle_consume \
    "$BUNDLE" "$BUNDLE/ax" "$STATE_ROOT" "$STATE_FILE" "$diag" "$ver" "$pex" "$sp" "$opt" \
    "acme/subject" "1111111111111111111111111111111111111111" "$SUBJECT" \
    "$vsha" "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" >/dev/null 2>&1 || true
  cp "$diag/bundle-summary.json" "$diag/summary.out" 2>/dev/null || true
}

# (a) unsupported version: unsupported, no commands.
run_bconsume "$TMP/d_unsup" "0.8.1" "1" "true" "true"
expect_eq "0.8.1 -> status unsupported" "$(jq -r '.status' "$TMP/d_unsup/bundle-summary.json")" "unsupported"
expect_eq "0.8.1 -> never attempted" "$(jq -r '.attempted' "$TMP/d_unsup/bundle-summary.json")" "false"
[ ! -f "$TMP/d_unsup/fake-bundle.log" ] && ok "0.8.1 -> no bundle command invoked" || bad "0.8.1 -> no bundle command invoked"

# (b) supported version, opt-in default off: not-attempted, no commands.
run_bconsume "$TMP/d_off" "0.9.0" "1" "true" "false"
expect_eq "opt-in false -> status not-attempted" "$(jq -r '.status' "$TMP/d_off/bundle-summary.json")" "not-attempted"
expect_eq "opt-in false -> optIn false supported true attempted false" \
  "$(jq -r '[.optIn, .supported, .attempted] | join(",")' "$TMP/d_off/bundle-summary.json")" "false,true,false"
[ ! -f "$TMP/d_off/fake-bundle.log" ] && ok "opt-in false -> no bundle command invoked" || bad "opt-in false -> no bundle command invoked"

# (c) opt-in true, prove exit 3: not attempted.
run_bconsume "$TMP/d_exit3" "0.9.0" "3" "false" "true"
expect_eq "prove exit 3 -> status not-attempted" "$(jq -r '.status' "$TMP/d_exit3/bundle-summary.json")" "not-attempted"
expect_eq "prove exit 3 -> attempted false" "$(jq -r '.attempted' "$TMP/d_exit3/bundle-summary.json")" "false"

# (d) supported with a missing verifier digest: supported false.
run_bconsume "$TMP/d_nodigest" "0.9.0" "1" "true" "true" ""
expect_eq "no verifier sha256 -> supported false" "$(jq -r '.supported' "$TMP/d_nodigest/bundle-summary.json")" "false"
expect_eq "no verifier sha256 -> not attempted" "$(jq -r '.attempted' "$TMP/d_nodigest/bundle-summary.json")" "false"

# (e) canonical export refused: not-produced, verify never runs.
export FAKE_EXPORT_EXIT=1
run_bconsume "$TMP/d_cefail" "0.9.0" "1" "true" "true"
unset FAKE_EXPORT_EXIT
expect_eq "canonical export refused -> not-produced" "$(jq -r '.status' "$TMP/d_cefail/bundle-summary.json")" "not-produced"
expect_eq "canonical export refused -> verify not present" "$(jq -r '.verify.present' "$TMP/d_cefail/bundle-summary.json")" "false"
[ ! -d "$TMP/d_cefail/evidence-bundle" ] && ok "canonical export refused -> no bundle dir retained" || bad "canonical export refused -> no bundle dir retained"

# (f) canonical export PASS, verify-export FAIL: not-produced.
export FAKE_EXPORT_JSON="$CE_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_EXPORT_JSON="$CV_FAIL" FAKE_VERIFY_EXPORT_EXIT=1
run_bconsume "$TMP/d_cvfail" "0.9.0" "1" "true" "true"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_EXPORT_JSON FAKE_VERIFY_EXPORT_EXIT
expect_eq "verify-export FAIL -> not-produced" "$(jq -r '.status' "$TMP/d_cvfail/bundle-summary.json")" "not-produced"
expect_eq "verify-export FAIL -> canonicalExport.verdict PASS" "$(jq -r '.canonicalExport.verdict' "$TMP/d_cvfail/bundle-summary.json")" "PASS"
expect_eq "verify-export FAIL -> canonicalExportVerification.verdict FAIL" "$(jq -r '.canonicalExportVerification.verdict' "$TMP/d_cvfail/bundle-summary.json")" "FAIL"
[ ! -d "$TMP/d_cvfail/evidence-bundle" ] && ok "verify-export FAIL -> no bundle dir retained" || bad "verify-export FAIL -> no bundle dir retained"

# (g) canonical export PASS, verify-export PASS, bundle export refused: not-produced.
export FAKE_EXPORT_JSON="$CE_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_EXPORT_JSON="$CV_PASS" FAKE_VERIFY_EXPORT_EXIT=0
export FAKE_BUNDLE_EXPORT_EXIT=1
run_bconsume "$TMP/d_bexpfail" "0.9.0" "1" "true" "true"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_EXPORT_JSON FAKE_VERIFY_EXPORT_EXIT FAKE_BUNDLE_EXPORT_EXIT
expect_eq "bundle export refused -> not-produced" "$(jq -r '.status' "$TMP/d_bexpfail/bundle-summary.json")" "not-produced"
expect_eq "bundle export refused -> export.valid false" "$(jq -r '.export.valid' "$TMP/d_bexpfail/bundle-summary.json")" "false"
expect_eq "bundle export refused -> verify not present" "$(jq -r '.verify.present' "$TMP/d_bexpfail/bundle-summary.json")" "false"
[ ! -d "$TMP/d_bexpfail/evidence-bundle" ] && ok "bundle export refused -> no bundle dir retained" || bad "bundle export refused -> no bundle dir retained"

# (h) full PASS chain: produced, outputs verbatim, commands invoked in order.
export FAKE_EXPORT_JSON="$CE_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_EXPORT_JSON="$CV_PASS" FAKE_VERIFY_EXPORT_EXIT=0
export FAKE_BUNDLE_VERIFY_JSON="$BV_PASS" FAKE_BUNDLE_VERIFY_EXIT=0
run_bconsume "$TMP/d_produced" "0.9.0" "1" "true" "true"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_EXPORT_JSON FAKE_VERIFY_EXPORT_EXIT FAKE_BUNDLE_VERIFY_JSON FAKE_BUNDLE_VERIFY_EXIT
expect_eq "full PASS -> status produced" "$(jq -r '.status' "$TMP/d_produced/bundle-summary.json")" "produced"
expect_eq "produced -> bundlePath evidence-bundle" "$(jq -r '.bundlePath' "$TMP/d_produced/bundle-summary.json")" "evidence-bundle"
[ -d "$TMP/d_produced/evidence-bundle" ] && ok "produced -> bundle dir retained" || bad "produced -> bundle dir retained"
expect_eq "produced -> verify exitCode 0" "$(jq -r '.verify.exitCode' "$TMP/d_produced/bundle-summary.json")" "0"
expect_eq "produced -> evidenceDigest verbatim" "$(jq -r '.verify.evidenceDigest' "$TMP/d_produced/bundle-summary.json")" "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
expect_eq "produced -> provenanceDigest verbatim" "$(jq -r '.verify.provenanceDigest' "$TMP/d_produced/bundle-summary.json")" "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
expect_eq "produced -> bundleDigest verbatim" "$(jq -r '.verify.bundleDigest' "$TMP/d_produced/bundle-summary.json")" "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
expect_eq "produced -> certCount verbatim" "$(jq -r '.verify.certCount' "$TMP/d_produced/bundle-summary.json")" "1"
expect_eq "produced -> requiredLegs verbatim" "$(jq -c '.verify.requiredLegs' "$TMP/d_produced/bundle-summary.json")" '["bundleContent","certEvidence","subjectBinding"]'
expect_eq "produced -> shell globals populated" \
  "$(printf '%s|%s|%s|%s' "$BUNDLE_STATUS" "$BUNDLE_PATH" "$BUNDLE_EVIDENCE_DIGEST" "$BUNDLE_CERT_COUNT")" \
  "produced|evidence-bundle|aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|1"
expect_eq "produced -> no promotion of kernel leg (stays NOT_CHECKED)" \
  "$(jq -r '.verify.legs[] | select(.name=="kernel") | .status' "$TMP/d_produced/bundle-summary.json")" "NOT_CHECKED"
logf="$TMP/d_produced/fake-bundle.log"
expect_pass "produced -> command 1 is ax cert export" sh -c "head -1 '$logf' | grep -q '^ax cert export '"
expect_pass "produced -> command 2 is ax cert verify-export" sh -c "sed -n 2p '$logf' | grep -q '^ax cert verify-export '"
expect_pass "produced -> command 3 is evidence-verify export --canonical-export" sh -c "sed -n 3p '$logf' | grep -q '^evidence-verify export .*--canonical-export '"
expect_pass "produced -> command 4 is evidence-verify verify --profile core --json" sh -c "sed -n 4p '$logf' | grep -q '^evidence-verify verify .*--profile core --json$'"
expect_eq "produced -> exactly four commands invoked" "$(wc -l < "$logf" | tr -d ' ')" "4"

# (i) verify FAIL outcome: not-produced and every output cleared.
export FAKE_EXPORT_JSON="$CE_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_EXPORT_JSON="$CV_PASS" FAKE_VERIFY_EXPORT_EXIT=0
export FAKE_BUNDLE_VERIFY_JSON="$BV_FAIL" FAKE_BUNDLE_VERIFY_EXIT=1
run_bconsume "$TMP/d_vfail" "0.9.0" "1" "true" "true"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_EXPORT_JSON FAKE_VERIFY_EXPORT_EXIT FAKE_BUNDLE_VERIFY_JSON FAKE_BUNDLE_VERIFY_EXIT
expect_eq "verify FAIL -> status not-produced" "$(jq -r '.status' "$TMP/d_vfail/bundle-summary.json")" "not-produced"
expect_eq "verify FAIL -> bundlePath empty" "$(jq -r '.bundlePath' "$TMP/d_vfail/bundle-summary.json")" ""
expect_eq "verify FAIL -> shell globals cleared" \
  "$(printf '%s|%s|%s|%s|%s|%s|%s|%s' "$BUNDLE_STATUS" "$BUNDLE_PATH" "$BUNDLE_VERIFY_EXIT" "$BUNDLE_EVIDENCE_DIGEST" "$BUNDLE_PROVENANCE_DIGEST" "$BUNDLE_BUNDLE_DIGEST" "$BUNDLE_CERT_COUNT" "$BUNDLE_REQUIRED_LEGS")" \
  "not-produced|||||||"
[ ! -d "$TMP/d_vfail/evidence-bundle" ] && ok "verify FAIL -> bundle dir removed" || bad "verify FAIL -> bundle dir removed"
expect_eq "verify FAIL -> verify.outcome fields still recorded verbatim (non-produced)" \
  "$(jq -r '.verify.valid, .verify.exitCode' "$TMP/d_vfail/bundle-summary.json" | tr '\n' ',')" "true,1,"

# (j) malformed verify doc on exit 0: fail-closed, not-produced.
jq '.schema = "axiom.evidence-bundle.verify.v9"' "$BV_PASS" > "$TMP/bad-verify.json"
export FAKE_EXPORT_JSON="$CE_PASS" FAKE_EXPORT_EXIT=0
export FAKE_VERIFY_EXPORT_JSON="$CV_PASS" FAKE_VERIFY_EXPORT_EXIT=0
export FAKE_BUNDLE_VERIFY_JSON="$TMP/bad-verify.json" FAKE_BUNDLE_VERIFY_EXIT=0
run_bconsume "$TMP/d_badverify" "0.9.0" "1" "true" "true"
unset FAKE_EXPORT_JSON FAKE_EXPORT_EXIT FAKE_VERIFY_EXPORT_JSON FAKE_VERIFY_EXPORT_EXIT FAKE_BUNDLE_VERIFY_JSON FAKE_BUNDLE_VERIFY_EXIT
expect_eq "malformed verify doc -> not-produced, verify.valid false" \
  "$(jq -r '[.status, .verify.valid] | join(",")' "$TMP/d_badverify/bundle-summary.json")" "not-produced,false"
[ ! -d "$TMP/d_badverify/evidence-bundle" ] && ok "malformed verify doc -> bundle dir removed" || bad "malformed verify doc -> bundle dir removed"

if [ "$failures" -ne 0 ]; then
  echo "ci_bundle tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_bundle tests: all passed"
