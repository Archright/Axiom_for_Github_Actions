#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_runtime.sh
. "$SCRIPT_DIR/../scripts/lib/ci_runtime.sh"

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

CONTRACT="$FIXTURES/runtime_contract_v091.json"

# --- contract validation (fail-closed) ---------------------------------------
expect_pass "official-shape v0.9.1 runtime contract accepted" runtime_contract_validate "$CONTRACT"
expect_fail "missing contract rejected" runtime_contract_validate "$TMP/nope.json"
jq '.schemaVersion = "axiom.runtime-contract.v2"' "$CONTRACT" > "$TMP/bad_schema.json"
expect_fail "unknown runtime contract schema rejected" runtime_contract_validate "$TMP/bad_schema.json"
jq '.components = []' "$CONTRACT" > "$TMP/no_components.json"
expect_fail "empty components rejected" runtime_contract_validate "$TMP/no_components.json"
jq '.components[0].requirement = "MAYBE"' "$CONTRACT" > "$TMP/bad_req.json"
expect_fail "unknown requirement vocabulary rejected" runtime_contract_validate "$TMP/bad_req.json"
jq '.components[0].versionMatch = "magic"' "$CONTRACT" > "$TMP/bad_match.json"
expect_fail "unknown versionMatch vocabulary rejected" runtime_contract_validate "$TMP/bad_match.json"
jq '.components[0].sha256[0].digest = "short"' "$CONTRACT" > "$TMP/bad_digest.json"
expect_fail "malformed sha256 digest rejected" runtime_contract_validate "$TMP/bad_digest.json"
jq 'del(.supportedPlatforms)' "$CONTRACT" > "$TMP/no_platforms.json"
expect_fail "missing supportedPlatforms rejected" runtime_contract_validate "$TMP/no_platforms.json"
jq '.axiomVersion = "latest"' "$CONTRACT" > "$TMP/bad_version.json"
expect_fail "non semver contract axiomVersion rejected" runtime_contract_validate "$TMP/bad_version.json"

# --- platform gate -----------------------------------------------------------
expect_pass "linux-x86_64 declared supported" runtime_contract_platform_supported "$CONTRACT" linux-x86_64
expect_fail "linux-aarch64 not declared" runtime_contract_platform_supported "$CONTRACT" linux-aarch64
expect_fail "missing platform rejected" runtime_contract_platform_supported "$CONTRACT" ""

# --- component lookup --------------------------------------------------------
expect_eq "z3 component read from manifest" "$(runtime_contract_component "$CONTRACT" z3 | jq -r '.expectedVersion')" "4.13.3"
expect_eq "libpcre3 digest read from manifest" \
  "$(runtime_contract_component "$CONTRACT" libpcre3 | jq -r '.sha256[0].digest')" \
  "62b2ea8d178a59495df00b777660377e0fb8d716be3fc552439796f77f515d43"
expect_fail "absent component exits nonzero" runtime_contract_component "$CONTRACT" nope

# --- manifest-driven asset URL derivation (no hardcoded versions) ------------
expect_eq "z3 tag URL resolves to release download asset" \
  "$(runtime_contract_asset_url https://github.com/Z3Prover/z3/releases/tag/z3-4.13.3 z3-4.13.3-x64-glibc-2.35.zip)" \
  "https://github.com/Z3Prover/z3/releases/download/z3-4.13.3/z3-4.13.3-x64-glibc-2.35.zip"
expect_eq "libpcre3 direct asset URL preserved" \
  "$(runtime_contract_asset_url https://github.com/Archright/Axiom/releases/download/supply-pins-libpcre3-8.39-15build1/libpcre3_8.39-15build1_amd64.deb libpcre3_8.39-15build1_amd64.deb)" \
  "https://github.com/Archright/Axiom/releases/download/supply-pins-libpcre3-8.39-15build1/libpcre3_8.39-15build1_amd64.deb"
expect_eq "nim tag URL resolves asset" \
  "$(runtime_contract_asset_url https://github.com/nim-lang/nightlies/releases/tag/2026-04-24-version-2-2-bfeb3146d1638b39f69007a4ae5a23e23ae4e5ef nim-2.2.10-linux_x64.tar.xz)" \
  "https://github.com/nim-lang/nightlies/releases/download/2026-04-24-version-2-2-bfeb3146d1638b39f69007a4ae5a23e23ae4e5ef/nim-2.2.10-linux_x64.tar.xz"
expect_fail "non-release URL rejected (no guessed asset path)" \
  runtime_contract_asset_url "https://example.com/thing" "thing.tar.gz"
expect_fail "empty asset rejected" runtime_contract_asset_url "https://github.com/a/b/releases/tag/v1" ""

expect_eq "parenthetical asset annotation stripped (nim)" \
  "$(runtime_contract_asset_name 'nim-2.2.10-linux_x64.tar.xz (pinned GitHub release archive)')" \
  "nim-2.2.10-linux_x64.tar.xz"
expect_eq "parenthetical asset annotation stripped (lean)" \
  "$(runtime_contract_asset_name 'elan-x86_64-unknown-linux-gnu.tar.gz (v4.5.0 installer)')" \
  "elan-x86_64-unknown-linux-gnu.tar.gz"
expect_fail "path-bearing asset name rejected" runtime_contract_asset_name "../evil.tar.gz"
expect_fail "slash asset name rejected" runtime_contract_asset_name "a/b.tar.gz"

# --- runtime_bootstrap: invalid contract fails closed ------------------------
DIAG_BAD="$TMP/diag_bad"
RUNTIME_BAD="$TMP/runtime_bad"
mkdir -p "$DIAG_BAD" "$RUNTIME_BAD"
expect_fail "invalid runtime contract fails closed" \
  runtime_bootstrap "$RUNTIME_BAD" "$TMP/bad_schema.json" linux-x86_64 "$DIAG_BAD"
expect_eq "invalid contract summary status refused" \
  "$(jq -r '.status' "$DIAG_BAD/runtime-bootstrap.json")" "refused"

# --- runtime_bootstrap: unsupported platform fails closed --------------------
DIAG_PLAT="$TMP/diag_plat"
RUNTIME_PLAT="$TMP/runtime_plat"
mkdir -p "$DIAG_PLAT" "$RUNTIME_PLAT"
expect_fail "unsupported platform fails closed" \
  runtime_bootstrap "$RUNTIME_PLAT" "$CONTRACT" linux-aarch64 "$DIAG_PLAT"
expect_eq "unsupported platform summary status refused" \
  "$(jq -r '.status' "$DIAG_PLAT/runtime-bootstrap.json")" "refused"

# --- runtime_bootstrap: fake curl/unzip/ldconfig/dpkg-deb for provisioning ----
# The fake tools prove manifest-driven download URL, digest verification,
# extraction to temp, AXIOM_Z3_PATH export, and fail-closed digest mismatch.
FAKE_BIN="$TMP/fakebin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift; out="$1" ;;
    --connect-timeout|--max-time) shift ;;
    --retry|--retry-delay) shift ;;
    http*) url="$1" ;;
  esac
  shift
done
printf '%s\n' "$url" >> "$FAKE_CURL_LOG"
cp "$FAKE_CURL_SOURCE" "$out"
EOF
cat > "$FAKE_BIN/unzip" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
dest=""
zipfile=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -d) shift; dest="$1" ;;
    -q|-o) ;;
    *) zipfile="$1" ;;
  esac
  shift
done
mkdir -p "$dest/z3-4.13.3-x64-glibc-2.35/bin"
cp "$FAKE_Z3_BIN" "$dest/z3-4.13.3-x64-glibc-2.35/bin/z3"
EOF
cat > "$FAKE_BIN/ldconfig" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "-p" ]; then
  if [ -n "${FAKE_LDPCRE_PRESENT:-}" ]; then
    echo "	libpcre.so.3 (libc6,x86-64) => /lib/x86_64-linux-gnu/libpcre.so.3"
  fi
  exit 0
fi
exit 0
EOF
chmod +x "$FAKE_BIN/curl" "$FAKE_BIN/unzip" "$FAKE_BIN/ldconfig"
FAKE_Z3_BIN="$TMP/fake-z3"
printf '#!/bin/sh\necho "Z3 version 4.13.3 - 64 bit"\n' > "$FAKE_Z3_BIN"
# A crafted zip-like source whose sha256 we pin in a temp contract so the
# download provenance/digest logic is exercised without the real 49MB asset.
Z3_SRC="$TMP/z3-4.13.3-x64-glibc-2.35.zip"
printf 'fake z3 archive bytes\n' > "$Z3_SRC"
Z3_SHA="$(sha256sum "$Z3_SRC" | awk '{print $1}')"
jq --arg d "$Z3_SHA" '(.components[] | select(.name=="z3") | .sha256[0].digest) = $d' "$CONTRACT" > "$TMP/contract_z3.json"
# Skip libpcre3 download/materialization by making ldconfig report it present.
DIAG_OK="$TMP/diag_ok"
RUNTIME_OK="$TMP/runtime_ok"
mkdir -p "$DIAG_OK" "$RUNTIME_OK"
export FAKE_CURL_LOG="$TMP/curl.log"
export FAKE_CURL_SOURCE="$Z3_SRC"
export FAKE_Z3_BIN
export FAKE_LDPCRE_PRESENT=1
if PATH="$FAKE_BIN:$PATH" runtime_bootstrap "$RUNTIME_OK" "$TMP/contract_z3.json" linux-x86_64 "$DIAG_OK" >/dev/null 2>&1; then
  ok "manifest-driven z3 bootstrap succeeds with pinned digest"
else
  bad "manifest-driven z3 bootstrap succeeds with pinned digest"
fi
expect_eq "bootstrap summary status ok" "$(jq -r '.status' "$DIAG_OK/runtime-bootstrap.json")" "ok"
expect_eq "z3 marked provisioned" \
  "$(jq -r '.components[] | select(.name=="z3") | .action' "$DIAG_OK/runtime-bootstrap.json")" "provisioned"
expect_eq "download URL derived from manifest (not hardcoded)" \
  "$(head -1 "$FAKE_CURL_LOG")" \
  "https://github.com/Z3Prover/z3/releases/download/z3-4.13.3/z3-4.13.3-x64-glibc-2.35.zip"
expect_pass "AXIOM_Z3_PATH exported in runtime-env.sh" grep -q 'AXIOM_Z3_PATH=' "$RUNTIME_OK/runtime-env.sh"
expect_pass "z3 binary dir prepended to PATH in runtime-env.sh" grep -q 'export PATH=' "$RUNTIME_OK/runtime-env.sh"
expect_eq "conditional nim recorded as skipped (not provisioned)" \
  "$(jq -r '.components[] | select(.name=="nim") | .action' "$DIAG_OK/runtime-bootstrap.json")" "skipped"
expect_eq "not-required jq never included" \
  "$(jq -r '[.components[] | select(.name=="jq")] | length' "$DIAG_OK/runtime-bootstrap.json")" "0"
# Subject-independent: runtime dir is under RUNNER_TEMP-like temp, not a subject.
expect_pass "runtime-env.sh stays under runtime dir" test -f "$RUNTIME_OK/runtime-env.sh"

# --- digest mismatch fails closed (wrong pinned sha) -------------------------
jq '(.components[] | select(.name=="z3") | .sha256[0].digest) = "0000000000000000000000000000000000000000000000000000000000000000"' "$CONTRACT" > "$TMP/contract_badsha.json"
DIAG_SHA="$TMP/diag_sha"
RUNTIME_SHA="$TMP/runtime_sha"
mkdir -p "$DIAG_SHA" "$RUNTIME_SHA"
if PATH="$FAKE_BIN:$PATH" runtime_bootstrap "$RUNTIME_SHA" "$TMP/contract_badsha.json" linux-x86_64 "$DIAG_SHA" >/dev/null 2>&1; then
  bad "corrupted download (sha mismatch) fails closed"
else
  ok "corrupted download (sha mismatch) fails closed"
fi
expect_eq "sha mismatch summary status blocked" "$(jq -r '.status' "$DIAG_SHA/runtime-bootstrap.json")" "blocked"
expect_eq "sha mismatch z3 action blocked" \
  "$(jq -r '.components[] | select(.name=="z3") | .action' "$DIAG_SHA/runtime-bootstrap.json")" "blocked"
expect_fail "sha mismatch never exports AXIOM_Z3_PATH" grep -q 'AXIOM_Z3_PATH=' "$RUNTIME_SHA/runtime-env.sh"

# --- missing pinned sha fails closed -----------------------------------------
jq '(.components[] | select(.name=="z3") | .sha256) = []' "$CONTRACT" > "$TMP/contract_nosha.json"
DIAG_NOSHA="$TMP/diag_nosha"
RUNTIME_NOSHA="$TMP/runtime_nosha"
mkdir -p "$DIAG_NOSHA" "$RUNTIME_NOSHA"
if PATH="$FAKE_BIN:$PATH" runtime_bootstrap "$RUNTIME_NOSHA" "$TMP/contract_nosha.json" linux-x86_64 "$DIAG_NOSHA" >/dev/null 2>&1; then
  bad "missing pinned sha fails closed"
else
  ok "missing pinned sha fails closed"
fi
expect_eq "missing pinned sha blocks z3" \
  "$(jq -r '.components[] | select(.name=="z3") | .action' "$DIAG_NOSHA/runtime-bootstrap.json")" "blocked"

if [ "$failures" -ne 0 ]; then
  echo "ci_runtime tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_runtime tests: all passed"
