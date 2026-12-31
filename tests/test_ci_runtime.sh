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
expect_eq "nim replay lane derived from contract (minimal lane, no hardcoded name)" \
  "$(runtime_contract_lane_for_component "$CONTRACT" nim)" "counterexample-replay"
expect_eq "charon lane derived from contract" \
  "$(runtime_contract_lane_for_component "$FIXTURES/runtime_contract_rust_lane.json" charon)" "rust-lane"
expect_eq "lean lane derived from contract (minimal lane avoids replay scope)" \
  "$(runtime_contract_lane_for_component "$CONTRACT" lean)" "lean-kernel-verify"
expect_fail "component without requiredFor has no selectable lane" \
  runtime_contract_lane_for_component "$CONTRACT" jq
expect_fail "absent component has no selectable lane" \
  runtime_contract_lane_for_component "$CONTRACT" nope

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
if [ -n "${FAKE_CURL_DIR:-}" ]; then
  cp "$FAKE_CURL_DIR/$(basename "${url%%\?*}")" "$out"
else
  cp "$FAKE_CURL_SOURCE" "$out"
fi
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

# --- rust-lane contract + provisioning (charon / rustup / lean) --------------
RUST_CONTRACT="$FIXTURES/runtime_contract_rust_lane.json"
expect_pass "rust-lane runtime contract accepted (exact-line / rustup-toolchain)" \
  runtime_contract_validate "$RUST_CONTRACT"
expect_eq "rustup archive URL preserved" \
  "$(runtime_contract_asset_url https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-unknown-linux-gnu/rustup-init rustup-init)" \
  "https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-unknown-linux-gnu/rustup-init"
expect_eq "charon tag URL resolves to supply-pin download asset" \
  "$(runtime_contract_asset_url https://github.com/Archright/Axiom/releases/tag/supply-pins-charon-0.1.281-79801650 charon-0.1.281-79801650-linux-x86_64.tar.gz)" \
  "https://github.com/Archright/Axiom/releases/download/supply-pins-charon-0.1.281-79801650/charon-0.1.281-79801650-linux-x86_64.tar.gz"

RUST_CURL_DIR="$TMP/rustcurl"
mkdir -p "$RUST_CURL_DIR"
# charon supply-pin tarball: real tar.gz with fake charon + charon-driver.
CHARON_SRC_DIR="$TMP/charon-src"
mkdir -p "$CHARON_SRC_DIR"
cat > "$CHARON_SRC_DIR/charon" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "version" ]; then
  echo "0.1.281 (798016509139eb51f0d764645f76d068d34ba5f6)"
  exit 0
fi
exit 1
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$CHARON_SRC_DIR/charon-driver"
chmod +x "$CHARON_SRC_DIR/charon" "$CHARON_SRC_DIR/charon-driver"
tar -czf "$RUST_CURL_DIR/charon-0.1.281-79801650-linux-x86_64.tar.gz" -C "$CHARON_SRC_DIR" charon charon-driver

# rustup-init: fake installer that creates an isolated rustup shim.
cat > "$RUST_CURL_DIR/rustup-init" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$CARGO_HOME/bin"
cat > "$CARGO_HOME/bin/rustup" <<'INNER'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  toolchain)
    if [ "${2:-}" = "list" ]; then
      echo "nightly-2026-09-17-x86_64-unknown-linux-gnu (default)"
      exit 0
    fi
    exit 1
    ;;
  component)
    if [ "${2:-}" = "list" ]; then
      echo "rustc-dev-x86_64-unknown-linux-gnu"
      echo "llvm-tools-x86_64-unknown-linux-gnu"
      echo "rust-src"
      exit 0
    fi
    exit 0
    ;;
  run)
    if [ "${3:-}" = "rustc" ] && [ "${4:-}" = "--version" ]; then
      echo "rustc 1.95.0-nightly (fake 2026-09-17)"
      exit 0
    fi
    exit 1
    ;;
  *) exit 0 ;;
esac
INNER
chmod +x "$CARGO_HOME/bin/rustup"
EOF
chmod +x "$RUST_CURL_DIR/rustup-init"

# elan installer: fake tarball whose elan-init materializes lake/lean.
ELAN_SRC_DIR="$TMP/elan-src"
mkdir -p "$ELAN_SRC_DIR"
cat > "$ELAN_SRC_DIR/elan-init" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$ELAN_HOME/bin"
cat > "$ELAN_HOME/bin/lake" <<'INNER'
#!/usr/bin/env bash
echo "Lake version 4.33.0 (Lean version 4.33.0)"
INNER
cat > "$ELAN_HOME/bin/lean" <<'INNER'
#!/usr/bin/env bash
echo "Lean (version 4.33.0, x86_64-unknown-linux-gnu)"
INNER
chmod +x "$ELAN_HOME/bin/lake" "$ELAN_HOME/bin/lean"
EOF
chmod +x "$ELAN_SRC_DIR/elan-init"
tar -czf "$RUST_CURL_DIR/elan-x86_64-unknown-linux-gnu.tar.gz" -C "$ELAN_SRC_DIR" elan-init

cp "$Z3_SRC" "$RUST_CURL_DIR/z3-4.13.3-x64-glibc-2.35.zip"
CHARON_SHA="$(sha256sum "$RUST_CURL_DIR/charon-0.1.281-79801650-linux-x86_64.tar.gz" | awk '{print $1}')"
RUSTUP_SHA="$(sha256sum "$RUST_CURL_DIR/rustup-init" | awk '{print $1}')"
ELAN_SHA="$(sha256sum "$RUST_CURL_DIR/elan-x86_64-unknown-linux-gnu.tar.gz" | awk '{print $1}')"
jq --arg d "$Z3_SHA" --arg c "$CHARON_SHA" --arg r "$RUSTUP_SHA" --arg e "$ELAN_SHA" '
  (.components[] | select(.name=="z3") | .sha256[0].digest) = $d |
  (.components[] | select(.name=="charon") | .sha256[0].digest) = $c |
  (.components[] | select(.name=="rustup") | .sha256[0].digest) = $r |
  (.components[] | select(.name=="lean") | .sha256[0].digest) = $e
' "$RUST_CONTRACT" > "$TMP/rust_contract_pinned.json"
DIAG_RUST="$TMP/diag_rust"
RUNTIME_RUST="$TMP/runtime_rust"
mkdir -p "$DIAG_RUST" "$RUNTIME_RUST"
RUST_LOG="$TMP/rust_curl.log"
if PATH="$FAKE_BIN:$PATH" FAKE_CURL_LOG="$RUST_LOG" FAKE_CURL_DIR="$RUST_CURL_DIR" FAKE_LDPCRE_PRESENT=1 \
     runtime_bootstrap "$RUNTIME_RUST" "$TMP/rust_contract_pinned.json" linux-x86_64 "$DIAG_RUST" rust-lane >/dev/null 2>&1; then
  ok "rust-lane bootstrap provisions charon/rustup/lean with pinned digests"
else
  bad "rust-lane bootstrap provisions charon/rustup/lean with pinned digests"
fi
expect_eq "rust-lane bootstrap summary status ok" "$(jq -r '.status' "$DIAG_RUST/runtime-bootstrap.json")" "ok"
expect_eq "rust-lane bootstrap lane recorded" "$(jq -r '.lane' "$DIAG_RUST/runtime-bootstrap.json")" "rust-lane"
expect_eq "charon provisioned" "$(jq -r '.components[] | select(.name=="charon") | .action' "$DIAG_RUST/runtime-bootstrap.json")" "provisioned"
expect_eq "rustup provisioned" "$(jq -r '.components[] | select(.name=="rustup") | .action' "$DIAG_RUST/runtime-bootstrap.json")" "provisioned"
expect_eq "lean provisioned for rust-lane" "$(jq -r '.components[] | select(.name=="lean") | .action' "$DIAG_RUST/runtime-bootstrap.json")" "provisioned"
expect_eq "nim still skipped for rust-lane" "$(jq -r '.components[] | select(.name=="nim") | .action' "$DIAG_RUST/runtime-bootstrap.json")" "skipped"
expect_eq "charon download URL derived from manifest" \
  "$(grep 'charon' "$RUST_LOG" | head -1)" \
  "https://github.com/Archright/Axiom/releases/download/supply-pins-charon-0.1.281-79801650/charon-0.1.281-79801650-linux-x86_64.tar.gz"
expect_eq "rustup download URL derived from manifest" \
  "$(grep 'rustup-init' "$RUST_LOG" | head -1)" \
  "https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-unknown-linux-gnu/rustup-init"
expect_eq "elan installer URL derived from manifest annotation" \
  "$(grep 'elan' "$RUST_LOG" | head -1)" \
  "https://github.com/leanprover/elan/releases/download/v4.5.0/elan-x86_64-unknown-linux-gnu.tar.gz"
expect_pass "AXIOM_CHARON_BIN exported" grep -q 'AXIOM_CHARON_BIN=' "$RUNTIME_RUST/runtime-env.sh"
expect_pass "RUSTUP_HOME exported" grep -q 'RUSTUP_HOME=' "$RUNTIME_RUST/runtime-env.sh"
expect_pass "CARGO_HOME exported" grep -q 'CARGO_HOME=' "$RUNTIME_RUST/runtime-env.sh"
expect_pass "ELAN_HOME exported" grep -q 'ELAN_HOME=' "$RUNTIME_RUST/runtime-env.sh"
if ( set -euo pipefail; . "$RUNTIME_RUST/runtime-env.sh"; [ -x "${AXIOM_CHARON_BIN:-}" ]; [ -x "${CARGO_HOME:-}/bin/rustup" ]; [ -x "${ELAN_HOME:-}/bin/lake" ] ); then
  ok "runtime-env.sh is sourceable and exported paths exist"
else
  bad "runtime-env.sh is sourceable and exported paths exist"
fi

# No-lane invocation on the same contract keeps the historical REQUIRED-only shape.
DIAG_NOLANE="$TMP/diag_nolane"
RUNTIME_NOLANE="$TMP/runtime_nolane"
mkdir -p "$DIAG_NOLANE" "$RUNTIME_NOLANE"
if PATH="$FAKE_BIN:$PATH" FAKE_CURL_LOG="$TMP/nolane_curl.log" FAKE_CURL_SOURCE="$Z3_SRC" FAKE_LDPCRE_PRESENT=1 \
     runtime_bootstrap "$RUNTIME_NOLANE" "$TMP/rust_contract_pinned.json" linux-x86_64 "$DIAG_NOLANE" >/dev/null 2>&1; then
  ok "no-lane bootstrap on rust-lane contract still succeeds (REQUIRED only)"
else
  bad "no-lane bootstrap on rust-lane contract still succeeds (REQUIRED only)"
fi
expect_eq "no-lane charon skipped" "$(jq -r '.components[] | select(.name=="charon") | .action' "$DIAG_NOLANE/runtime-bootstrap.json")" "skipped"
expect_eq "no-lane rustup skipped" "$(jq -r '.components[] | select(.name=="rustup") | .action' "$DIAG_NOLANE/runtime-bootstrap.json")" "skipped"
expect_eq "no-lane lean skipped" "$(jq -r '.components[] | select(.name=="lean") | .action' "$DIAG_NOLANE/runtime-bootstrap.json")" "skipped"

# --- replay lane: nim provisioning (contract-pinned, digest-verified) -------
# Fake Nim archive: a real .tar.xz containing bin/nim that reports 2.2.10.
NIM_CURL_DIR="$TMP/nimcurl"
mkdir -p "$NIM_CURL_DIR" "$TMP/nim-src/nim-2.2.10/bin"
cat > "$TMP/nim-src/nim-2.2.10/bin/nim" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  echo "Nim Compiler Version 2.2.10 [Linux: amd64]"
  exit 0
fi
exit 1
EOF
chmod +x "$TMP/nim-src/nim-2.2.10/bin/nim"
tar -cJf "$NIM_CURL_DIR/nim-2.2.10-linux_x64.tar.xz" -C "$TMP/nim-src" nim-2.2.10
cp "$Z3_SRC" "$NIM_CURL_DIR/z3-4.13.3-x64-glibc-2.35.zip"
cp "$RUST_CURL_DIR"/charon-0.1.281-79801650-linux-x86_64.tar.gz "$NIM_CURL_DIR"/
cp "$RUST_CURL_DIR"/rustup-init "$NIM_CURL_DIR"/
cp "$RUST_CURL_DIR"/elan-x86_64-unknown-linux-gnu.tar.gz "$NIM_CURL_DIR"/
NIM_SHA="$(sha256sum "$NIM_CURL_DIR/nim-2.2.10-linux_x64.tar.xz" | awk '{print $1}')"
jq --arg d "$Z3_SHA" --arg n "$NIM_SHA" '
  (.components[] | select(.name=="z3") | .sha256[0].digest) = $d |
  (.components[] | select(.name=="nim") | .sha256[0].digest) = $n
' "$TMP/rust_contract_pinned.json" > "$TMP/nim_contract_pinned.json"

DIAG_NIM="$TMP/diag_nim"
RUNTIME_NIM="$TMP/runtime_nim"
mkdir -p "$DIAG_NIM" "$RUNTIME_NIM"
NIM_LOG="$TMP/nim_curl.log"
if PATH="$FAKE_BIN:$PATH" FAKE_CURL_LOG="$NIM_LOG" FAKE_CURL_DIR="$NIM_CURL_DIR" FAKE_LDPCRE_PRESENT=1 \
     runtime_bootstrap "$RUNTIME_NIM" "$TMP/nim_contract_pinned.json" linux-x86_64 "$DIAG_NIM" counterexample-replay >/dev/null 2>&1; then
  ok "replay-lane bootstrap provisions nim with pinned digest"
else
  bad "replay-lane bootstrap provisions nim with pinned digest"
fi
expect_eq "replay-lane bootstrap summary status ok" "$(jq -r '.status' "$DIAG_NIM/runtime-bootstrap.json")" "ok"
expect_eq "replay-lane bootstrap lane recorded" "$(jq -r '.lane' "$DIAG_NIM/runtime-bootstrap.json")" "counterexample-replay"
expect_eq "replay-lane bootstrap lanes array recorded" "$(jq -c '.lanes' "$DIAG_NIM/runtime-bootstrap.json")" '["counterexample-replay"]'
expect_eq "nim provisioned for replay lane" "$(jq -r '.components[] | select(.name=="nim") | .action' "$DIAG_NIM/runtime-bootstrap.json")" "provisioned"
expect_eq "nim download URL derived from manifest" \
  "$(grep 'nim-2.2.10' "$NIM_LOG" | head -1)" \
  "https://github.com/nim-lang/nightlies/releases/download/2026-04-24-version-2-2-bfeb3146d1638b39f69007a4ae5a23e23ae4e5ef/nim-2.2.10-linux_x64.tar.xz"
expect_eq "charon skipped for replay-only lane" "$(jq -r '.components[] | select(.name=="charon") | .action' "$DIAG_NIM/runtime-bootstrap.json")" "skipped"
expect_eq "rustup skipped for replay-only lane" "$(jq -r '.components[] | select(.name=="rustup") | .action' "$DIAG_NIM/runtime-bootstrap.json")" "skipped"
expect_eq "lean skipped for replay-only lane" "$(jq -r '.components[] | select(.name=="lean") | .action' "$DIAG_NIM/runtime-bootstrap.json")" "skipped"
expect_pass "runtime-env.sh exports nim bin on PATH" grep -q 'nim-extract' "$RUNTIME_NIM/runtime-env.sh"
if ( set -euo pipefail; . "$RUNTIME_NIM/runtime-env.sh"; grep -q '2.2.10' <<< "$(nim --version)" ); then
  ok "runtime-env.sh is sourceable and provisioned nim reports 2.2.10"
else
  bad "runtime-env.sh is sourceable and provisioned nim reports 2.2.10"
fi

# Multi-lane invocation (rust-lane + replay lane) selects both component sets.
DIAG_MULTI="$TMP/diag_multi"
RUNTIME_MULTI="$TMP/runtime_multi"
mkdir -p "$DIAG_MULTI" "$RUNTIME_MULTI"
if PATH="$FAKE_BIN:$PATH" FAKE_CURL_LOG="$TMP/multi_curl.log" FAKE_CURL_DIR="$NIM_CURL_DIR" FAKE_LDPCRE_PRESENT=1 \
     runtime_bootstrap "$RUNTIME_MULTI" "$TMP/nim_contract_pinned.json" linux-x86_64 "$DIAG_MULTI" "rust-lane,counterexample-replay" >/dev/null 2>&1; then
  ok "multi-lane bootstrap (rust-lane,counterexample-replay) succeeds"
else
  bad "multi-lane bootstrap (rust-lane,counterexample-replay) succeeds"
fi
expect_eq "multi-lane summary lanes recorded" "$(jq -c '.lanes' "$DIAG_MULTI/runtime-bootstrap.json")" '["rust-lane","counterexample-replay"]'
for c in nim charon rustup lean; do
  expect_eq "multi-lane provisioned $c" \
    "$(jq -r --arg c "$c" '.components[] | select(.name==$c) | .action' "$DIAG_MULTI/runtime-bootstrap.json")" "provisioned"
done

# nim digest mismatch fails closed even when the archive is a valid tarball.
jq '(.components[] | select(.name=="nim") | .sha256[0].digest) = "0000000000000000000000000000000000000000000000000000000000000000"' \
  "$TMP/nim_contract_pinned.json" > "$TMP/nim_contract_badsha.json"
DIAG_NIMBAD="$TMP/diag_nimbad"
RUNTIME_NIMBAD="$TMP/runtime_nimbad"
mkdir -p "$DIAG_NIMBAD" "$RUNTIME_NIMBAD"
if PATH="$FAKE_BIN:$PATH" FAKE_CURL_LOG="$TMP/nimbad_curl.log" FAKE_CURL_DIR="$NIM_CURL_DIR" FAKE_LDPCRE_PRESENT=1 \
     runtime_bootstrap "$RUNTIME_NIMBAD" "$TMP/nim_contract_badsha.json" linux-x86_64 "$DIAG_NIMBAD" counterexample-replay >/dev/null 2>&1; then
  bad "nim sha256 mismatch fails closed"
else
  ok "nim sha256 mismatch fails closed"
fi
expect_eq "nim sha256 mismatch blocks nim" "$(jq -r '.components[] | select(.name=="nim") | .action' "$DIAG_NIMBAD/runtime-bootstrap.json")" "blocked"
expect_fail "nim sha256 mismatch never exports nim PATH" grep -q 'nim-extract' "$RUNTIME_NIMBAD/runtime-env.sh"

# charon identity mismatch fails closed even when the archive digest matches.
BAD_CHARON_SRC_DIR="$TMP/charon-bad-src"
mkdir -p "$BAD_CHARON_SRC_DIR"
cat > "$BAD_CHARON_SRC_DIR/charon" <<'EOF'
#!/usr/bin/env bash
echo "0.1.281 (cde1085a00000000000000000000000000000000)"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$BAD_CHARON_SRC_DIR/charon-driver"
chmod +x "$BAD_CHARON_SRC_DIR/charon" "$BAD_CHARON_SRC_DIR/charon-driver"
BAD_CURL_DIR="$TMP/rustcurl-bad"
mkdir -p "$BAD_CURL_DIR"
cp "$RUST_CURL_DIR"/* "$BAD_CURL_DIR"/
tar -czf "$BAD_CURL_DIR/charon-0.1.281-79801650-linux-x86_64.tar.gz" -C "$BAD_CHARON_SRC_DIR" charon charon-driver
BAD_CHARON_SHA="$(sha256sum "$BAD_CURL_DIR/charon-0.1.281-79801650-linux-x86_64.tar.gz" | awk '{print $1}')"
jq --arg d "$BAD_CHARON_SHA" '(.components[] | select(.name=="charon") | .sha256[0].digest) = $d' "$TMP/rust_contract_pinned.json" > "$TMP/rust_contract_badcharon.json"
DIAG_BADCHARON="$TMP/diag_badcharon"
RUNTIME_BADCHARON="$TMP/runtime_badcharon"
mkdir -p "$DIAG_BADCHARON" "$RUNTIME_BADCHARON"
if PATH="$FAKE_BIN:$PATH" FAKE_CURL_LOG="$TMP/badcharon_curl.log" FAKE_CURL_DIR="$BAD_CURL_DIR" FAKE_LDPCRE_PRESENT=1 \
     runtime_bootstrap "$RUNTIME_BADCHARON" "$TMP/rust_contract_badcharon.json" linux-x86_64 "$DIAG_BADCHARON" rust-lane >/dev/null 2>&1; then
  bad "charon identity mismatch fails closed"
else
  ok "charon identity mismatch fails closed"
fi
expect_eq "charon identity mismatch blocks charon" "$(jq -r '.components[] | select(.name=="charon") | .action' "$DIAG_BADCHARON/runtime-bootstrap.json")" "blocked"
expect_fail "charon identity mismatch never exports AXIOM_CHARON_BIN" grep -q 'AXIOM_CHARON_BIN=' "$RUNTIME_BADCHARON/runtime-env.sh"

if [ "$failures" -ne 0 ]; then
  echo "ci_runtime tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_runtime tests: all passed"
