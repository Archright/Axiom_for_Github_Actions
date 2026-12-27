#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_diagnostics.sh
. "$SCRIPT_DIR/../scripts/lib/ci_diagnostics.sh"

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

VALID="$FIXTURES/ci_result_diagnostics.json"
INVALID="$FIXTURES/ci_result_diagnostics_invalid.json"

# --- escaping (actions/toolkit command.ts rules) ----------------------------
expect_eq "escapeData: percent/CR/LF only" \
  "$(gha_escape_data $'a%b\rc\nd:e,f')" \
  'a%25b%0Dc%0Ad:e,f'
expect_eq "escapeProperty: percent/CR/LF/colon/comma" \
  "$(gha_escape_property $'a%b\rc\nd:e,f')" \
  'a%25b%0Dc%0Ad%3Ae%2Cf'
expect_eq "escapeProperty: colon in title escaped" \
  "$(gha_escape_property 'unit.disproved: x,y')" \
  'unit.disproved%3A x%2Cy'
expect_eq "annotation level error->error" "$(ci_annotation_level error)" "error"
expect_eq "annotation level warning->warning" "$(ci_annotation_level warning)" "warning"
expect_eq "annotation level info->notice" "$(ci_annotation_level info)" "notice"
expect_fail "unknown severity rejected" ci_annotation_level notice

# --- path safety (defense in depth) -----------------------------------------
expect_pass "safe relative path" ci_diagnostic_path_safe "libp2p/protocols/kademlia/protobuf.nim"
expect_fail "absolute path rejected" ci_diagnostic_path_safe "/etc/passwd"
expect_fail "backslash path rejected" ci_diagnostic_path_safe 'a\b.nim'
expect_fail "dotdot segment rejected" ci_diagnostic_path_safe "../escape.nim"
expect_fail "embedded dotdot rejected" ci_diagnostic_path_safe "a/../b.nim"
expect_fail "dot segment rejected" ci_diagnostic_path_safe "./a.nim"
expect_fail "empty segment rejected" ci_diagnostic_path_safe "a//b.nim"
expect_fail "newline path rejected" ci_diagnostic_path_safe $'a\nb.nim'
expect_fail "empty path rejected" ci_diagnostic_path_safe ""

# --- validation -------------------------------------------------------------
expect_pass "valid diagnostics fixture accepted" ci_diagnostics_validate "$VALID"
expect_fail "block-less fixture rejected by block validator (absent)" \
  ci_diagnostics_validate "$FIXTURES/ci_result_pass.json"
expect_fail "malformed diagnostics fixture rejected" ci_diagnostics_validate "$INVALID"
expect_fail "missing file rejected" ci_diagnostics_validate "$TMP/nope.json"

jq '.diagnostics.schemaVersion = "axiom.ci-diagnostics.v2"' "$VALID" > "$TMP/bad_schema.json"
expect_fail "unknown diagnostics schemaVersion rejected" ci_diagnostics_validate "$TMP/bad_schema.json"

jq '.diagnostics.items[0].severity = "error"' "$VALID" > "$TMP/bad_pairing.json"
expect_fail "code/severity contradiction rejected" ci_diagnostics_validate "$TMP/bad_pairing.json"

jq '.diagnostics.items[0].severity = "notice"' "$VALID" > "$TMP/bad_sev.json"
expect_fail "non-Core severity vocabulary rejected" ci_diagnostics_validate "$TMP/bad_sev.json"

jq '.diagnostics.items[0].location.file = "../escape.nim"' "$VALID" > "$TMP/bad_path.json"
expect_fail "unsafe location path rejected" ci_diagnostics_validate "$TMP/bad_path.json"

jq '.diagnostics.items[0].location.line = 0' "$VALID" > "$TMP/bad_line.json"
expect_fail "line < 1 rejected" ci_diagnostics_validate "$TMP/bad_line.json"

jq '.diagnostics.items[0].location.endLine = 10' "$VALID" > "$TMP/bad_endline.json"
expect_fail "endLine < line rejected" ci_diagnostics_validate "$TMP/bad_endline.json"

jq '.diagnostics.items[0].location.blobSha256 = "xyz"' "$VALID" > "$TMP/bad_blob.json"
expect_fail "non-64-hex blobSha256 rejected" ci_diagnostics_validate "$TMP/bad_blob.json"

jq '.diagnostics.items += [.diagnostics.items[0]]' "$VALID" > "$TMP/dup.json"
expect_fail "duplicate unit rejected" ci_diagnostics_validate "$TMP/dup.json"

jq '.diagnostics.truncated = true' "$VALID" > "$TMP/bad_trunc.json"
expect_fail "truncated/count contradiction rejected" ci_diagnostics_validate "$TMP/bad_trunc.json"

jq '.diagnostics.totalCount = 101' "$VALID" > "$TMP/bad_count.json"
expect_fail "items length vs totalCount mismatch rejected" ci_diagnostics_validate "$TMP/bad_count.json"

# --- emission (rendered annotation commands) --------------------------------
jq -n '{
  diagnostics: {
    schemaVersion: "axiom.ci-diagnostics.v1",
    totalCount: 3,
    truncated: false,
    items: [
      {unit: "a.nim::one", code: "unit.disproved", severity: "error",
       message: "Axiom unit a.nim::one: disproof established: 100%, new\nline",
       location: {file: "dir/a.nim", line: 12, endLine: 20, symbol: "one",
                  blobSha256: ("a" * 64)}},
      {unit: "b.nim::two", code: "unit.unresolved", severity: "warning",
       message: "Axiom unit b.nim::two: unresolved",
       location: null},
      {unit: "c.nim::three", code: "unit.verified", severity: "info",
       message: "Axiom unit c.nim::three: verified",
       location: {file: "dir/c.nim", line: 3, endLine: 3, symbol: "three",
                  blobSha256: ("b" * 64)}}
    ]
  }
}' > "$TMP/emit.json"
ci_diagnostics_emit "$TMP/emit.json" "$TMP/emit-summary.json" > "$TMP/emit.out"
expect_eq "emission returns success" "$?" "0"
expect_eq "error annotation has escaped properties and message" \
  "$(sed -n '1p' "$TMP/emit.out")" \
  '::error file=dir/a.nim,line=12,endLine=20,title=Axiom unit.disproved::Axiom unit a.nim::one: disproof established: 100%25, new%0Aline'
expect_eq "warning annotation without location has no file property" \
  "$(sed -n '2p' "$TMP/emit.out")" \
  '::warning title=Axiom unit.unresolved::Axiom unit b.nim::two: unresolved'
expect_eq "info maps to notice (not promoted)" \
  "$(sed -n '3p' "$TMP/emit.out")" \
  '::notice file=dir/c.nim,line=3,endLine=3,title=Axiom unit.verified::Axiom unit c.nim::three: verified'
expect_eq "summary counts three emitted" "$(jq -r '.annotationCount' "$TMP/emit-summary.json")" "3"
expect_eq "summary counts zero omitted" "$(jq -r '.omittedCount' "$TMP/emit-summary.json")" "0"
expect_eq "summary records itemsCount 3" "$(jq -r '.itemsCount' "$TMP/emit-summary.json")" "3"
expect_eq "summary by severity" \
  "$(jq -c '.emittedBySeverity' "$TMP/emit-summary.json")" \
  '{"error":1,"warning":1,"notice":1}'

# Cap: 12 warning items => 10 emitted, 2 omitted (runner per-type limit 10).
jq -n '{diagnostics: {schemaVersion: "axiom.ci-diagnostics.v1", totalCount: 12,
  truncated: false, items: [range(0;12) | {
    unit: ("u" + tostring + ".nim::s"), code: "unit.unresolved",
    severity: "warning", message: ("msg " + tostring), location: null}]}}' > "$TMP/cap.json"
ci_diagnostics_emit "$TMP/cap.json" "$TMP/cap-summary.json" > "$TMP/cap.out"
expect_eq "cap emits 10 warning annotations" "$(wc -l < "$TMP/cap.out" | tr -d ' ')" "10"
expect_eq "cap omits 2 warnings" "$(jq -r '.omittedBySeverity.warning' "$TMP/cap-summary.json")" "2"
expect_eq "cap total counts 12" "$(jq -r '.totalCount' "$TMP/cap-summary.json")" "12"

# Ordering: Core emits items sorted by `unit`; out-of-order items are rejected
# by the validator (the adapter never re-sorts Core data).
jq -n '{diagnostics: {schemaVersion: "axiom.ci-diagnostics.v1", totalCount: 2,
  truncated: false, items: [
    {unit: "b.nim::s", code: "unit.verified", severity: "info",
     message: "second", location: null},
    {unit: "a.nim::s", code: "unit.verified", severity: "info",
     message: "first", location: null}]}}' > "$TMP/unsorted.json"
expect_fail "unsorted items rejected" ci_diagnostics_validate "$TMP/unsorted.json"

# Emission with all three severities: at most 10 per severity type, and the
# 11th+ of a type are counted as omitted by severity (independent caps).
jq -n '{diagnostics: {schemaVersion: "axiom.ci-diagnostics.v1", totalCount: 23,
  truncated: false, items: (
    [range(0;11) | {unit: ("a" + tostring + ".nim::e"), code: "unit.disproved",
      severity: "error", message: ("e" + tostring), location: null}] +
    [range(0;11) | {unit: ("b" + tostring + ".nim::w"), code: "unit.unresolved",
      severity: "warning", message: ("w" + tostring), location: null}] +
    [{unit: "c.nim::i", code: "unit.verified", severity: "info",
      message: "i0", location: null}]
  )}}' > "$TMP/mixed.json"
ci_diagnostics_emit "$TMP/mixed.json" "$TMP/mixed-summary.json" > "$TMP/mixed.out"
expect_eq "mixed emits 10 errors + 10 warnings + 1 notice" \
  "$(grep -c '^::error ' "$TMP/mixed.out"):$(grep -c '^::warning ' "$TMP/mixed.out"):$(grep -c '^::notice ' "$TMP/mixed.out")" \
  "10:10:1"
expect_eq "mixed omitted by severity" \
  "$(jq -c '.omittedBySeverity' "$TMP/mixed-summary.json")" \
  '{"error":1,"warning":1,"notice":0}'
expect_eq "mixed emitted by severity" \
  "$(jq -c '.emittedBySeverity' "$TMP/mixed-summary.json")" \
  '{"error":10,"warning":10,"notice":1}'
expect_eq "mixed totalCount preserved" "$(jq -r '.totalCount' "$TMP/mixed-summary.json")" "23"

# Absent summary for legacy release / no diagnostics block.
ci_diagnostics_absent_summary "$TMP/absent.json"
expect_eq "absent summary present=false" "$(jq -r '.present' "$TMP/absent.json")" "false"
expect_eq "absent summary valid=true" "$(jq -r '.valid' "$TMP/absent.json")" "true"

if [ "$failures" -ne 0 ]; then
  echo "ci_diagnostics tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_diagnostics tests: all passed"
