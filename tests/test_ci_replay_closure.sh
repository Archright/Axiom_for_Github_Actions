#!/usr/bin/env bash
# Unit tests for the subject-lock replay dependency closure resolver
# (scripts/lib/ci_replay_closure.sh) and its assessment in ci_replay.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_replay.sh
. "$SCRIPT_DIR/../scripts/lib/ci_replay.sh"
# shellcheck source=../scripts/lib/ci_replay_closure.sh
. "$SCRIPT_DIR/../scripts/lib/ci_replay_closure.sh"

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
expect_contains() {
  local label="$1" haystack="$2" needle="$3"
  case "$haystack" in
    *"$needle"*) ok "$label" ;;
    *) bad "$label (missing '$needle' in: $haystack)" ;;
  esac
}

make_pkg_repo() {
  local dir="$1" name="$2" content="$3"
  mkdir -p "$dir"
  git -C "$dir" init -q --object-format=sha1
  git -C "$dir" config user.name "closure-test"
  git -C "$dir" config user.email "closure-test@example.invalid"
  printf '%s\n' "$content" > "$dir/$name.nim"
  git -C "$dir" add "$name.nim"
  git -C "$dir" commit -qm "pkg $name"
  git -C "$dir" rev-parse HEAD
}

LOCK="$FIXTURES/replay_nim_lock_libp2p_583f2c2e.json"

# --- Nim lock parsing (real nim-libp2p@583f2c2e lockfile fixture) -----------
# 22 packages in the lock; `nim` is the compiler toolchain (provisioned by the
# runtime contract) and is validated but not staged as a module root.
RESOLVED="$TMP/resolved.tsv"
replay_closure_nim_lock_resolve "$LOCK" > "$RESOLVED"
expect_eq "lock resolves 21 stageable packages (nim toolchain excluded)" \
  "$(wc -l < "$RESOLVED" | tr -d ' ')" "21"
expect_eq "lock preserves lock order (first staged package)" \
  "$(head -1 "$RESOLVED" | cut -f1)" "unittest2"
expect_eq "lock preserves lock order (last staged package)" \
  "$(tail -1 "$RESOLVED" | cut -f1)" "lsquic"
expect_eq "lock has no duplicate package names" \
  "$(cut -f1 "$RESOLVED" | sort | uniq -d | wc -l | tr -d ' ')" "0"
expect_eq "every resolved revision is a full 40-hex commit" \
  "$(awk -F'\t' '$2 !~ /^[0-9a-f]{40}$/ { n++ } END { print n+0 }' "$RESOLVED")" "0"
expect_eq "every resolved entry is a git package" \
  "$(awk -F'\t' '$4 != "git" { n++ } END { print n+0 }' "$RESOLVED")" "0"
expect_eq "lock pins serialization at the subject lock revision (not PR #30's b5473564)" \
  "$(awk -F'\t' '$1 == "serialization" { print $2 }' "$RESOLVED")" "f80cfd8657f272a2abd063d070b77f2a74f704cd"
expect_eq "lock pins chronos at the subject lock revision (not PR #30's 4df99a51)" \
  "$(awk -F'\t' '$1 == "chronos" { print $2 }' "$RESOLVED")" "45f43a9ad8bd8bcf5903b42f365c1c879bd54240"
expect_eq "lock pins chronicles at the subject lock revision (not PR #30's 45c823b8)" \
  "$(awk -F'\t' '$1 == "chronicles" { print $2 }' "$RESOLVED")" "e7f87336d2fa47b7752b42f0be4cabd5663a5e5c"
expect_eq "lock pins secp256k1 at the subject lock revision (not PR #30's 4e1ccd55)" \
  "$(awk -F'\t' '$1 == "secp256k1" { print $2 }' "$RESOLVED")" "d8f1288b7c72f00be5fc2c5ea72bf5cae1eafb15"
expect_eq "lock pins boringssl at the subject lock revision (not PR #30's beaa95d7)" \
  "$(awk -F'\t' '$1 == "boringssl" { print $2 }' "$RESOLVED")" "f01306e54d9cc6d5c61c937a58bc804a762e1571"
expect_eq "lock pins json_serialization at the subject lock revision (not PR #30's 92a8a055)" \
  "$(awk -F'\t' '$1 == "json_serialization" { print $2 }' "$RESOLVED")" "a6dcf03e04e179127a5fcb7e495d19a821d56c17"
if grep -q 'b5473564e80a4908cf6c5a038e4c4a6ca7de2223' "$RESOLVED"; then
  bad "lock does not contain the drifted PR #30 pin for serialization"
else
  ok "lock does not contain the drifted PR #30 pin for serialization"
fi

# --- lock path selection order ----------------------------------------------
LOCK_SUBJECT="$TMP/lock-subject"
mkdir -p "$LOCK_SUBJECT/nix"
cp "$LOCK" "$LOCK_SUBJECT/nix/libp2p.lock"
expect_eq "nix/libp2p.lock preferred when present" \
  "$(replay_closure_nim_lock_path "$LOCK_SUBJECT")" "nix/libp2p.lock"
cp "$LOCK" "$LOCK_SUBJECT/nimble.lock"
expect_eq "nix/libp2p.lock still preferred over root nimble.lock" \
  "$(replay_closure_nim_lock_path "$LOCK_SUBJECT")" "nix/libp2p.lock"
rm -f "$LOCK_SUBJECT/nix/libp2p.lock"
expect_eq "root nimble.lock used when nix/libp2p.lock is absent" \
  "$(replay_closure_nim_lock_path "$LOCK_SUBJECT")" "nimble.lock"
rm -f "$LOCK_SUBJECT/nimble.lock"
expect_fail "no lock file returns nonzero" replay_closure_nim_lock_path "$LOCK_SUBJECT"

# --- malformed / unpinned lock entries fail closed --------------------------
# Short (non-40-hex) revision.
jq '.packages.stew.vcsRevision = "b6616873"' "$LOCK" > "$TMP/short-rev.lock"
ERR="$TMP/short-rev.err"
if replay_closure_nim_lock_resolve "$TMP/short-rev.lock" > "$TMP/short-rev.out" 2> "$ERR"; then
  bad "non-40-hex vcsRevision fails the whole lock"
else
  ok "non-40-hex vcsRevision fails the whole lock"
fi
expect_eq "non-40-hex failure emits no partial package list" "$(wc -c < "$TMP/short-rev.out" | tr -d ' ')" "0"
expect_contains "non-40-hex diagnostic names the package and the value" \
  "$(cat "$ERR")" "package stew: vcsRevision is not a full 40-hex commit: b6616873"

# 64-hex (SHA-256) revision is not a stageable SHA-1 commit either.
jq '.packages.stew.vcsRevision = "b66168735d6f3841c5239c3169d3fe5fe98b1257deadbeef"' "$LOCK" \
  > "$TMP/long-rev.lock"
expect_fail "64-hex vcsRevision rejected" replay_closure_nim_lock_resolve "$TMP/long-rev.lock"

# Non-git download method.
jq '.packages.stew.downloadMethod = "hg"' "$LOCK" > "$TMP/hg.lock"
ERR="$TMP/hg.err"
if replay_closure_nim_lock_resolve "$TMP/hg.lock" >/dev/null 2> "$ERR"; then
  bad "unsupported downloadMethod fails the lock"
else
  ok "unsupported downloadMethod fails the lock"
fi
expect_contains "unsupported downloadMethod diagnostic" "$(cat "$ERR")" "package stew: unsupported downloadMethod hg"

# Missing url.
jq '.packages.stew.url = ""' "$LOCK" > "$TMP/no-url.lock"
expect_fail "empty url rejected" replay_closure_nim_lock_resolve "$TMP/no-url.lock"

# Wrong schema version / empty packages / non-JSON.
jq '.version = 1' "$LOCK" > "$TMP/v1.lock"
expect_fail "lock schema version != 2 rejected" replay_closure_nim_lock_resolve "$TMP/v1.lock"
jq '.packages = {}' "$LOCK" > "$TMP/empty.lock"
expect_fail "lock with no packages rejected" replay_closure_nim_lock_resolve "$TMP/empty.lock"
printf 'not json\n' > "$TMP/garbage.lock"
expect_fail "non-JSON lock rejected" replay_closure_nim_lock_resolve "$TMP/garbage.lock"
expect_fail "missing lock file rejected" replay_closure_nim_lock_resolve "$TMP/nope.lock"

# --- .nimble requires fallback (no lock) ------------------------------------
cat > "$TMP/subject.nimble" <<'EOF'
version = "2.5.0"
requires "nim >= 2.2.6",
  "nimcrypto >= 0.6.0", "bearssl >= 0.2.7",
  "https://github.com/vacp2p/nim-boringssl >= 0.0.17", "chronicles >= 0.12.3"
EOF
REQ="$(replay_closure_nimble_requires "$TMP/subject.nimble")"
expect_eq "nimble requires fallback extracts package names without the nim toolchain" \
  "$REQ" "$(printf 'nimcrypto\tbearssl\tnim-boringssl\tchronicles')"

# --- Cargo.lock parsing -----------------------------------------------------
CARGO_LOCK="$FIXTURES/replay_cargo_lock_sample.lock"
CARGO="$TMP/cargo.tsv"
replay_closure_cargo_lock_resolve "$CARGO_LOCK" > "$CARGO"
expect_eq "Cargo.lock skips the root package and lists both dependencies" "$(wc -l < "$CARGO" | tr -d ' ')" "2"
expect_eq "Cargo.lock registry crate classified with registry source" \
  "$(awk -F'\t' '$1 == "serde" { print $3 "|" $4 }' "$CARGO")" \
  "registry|registry+https://github.com/rust-lang/crates.io-index"
expect_eq "Cargo.lock git dependency keeps its recorded source" \
  "$(awk -F'\t' '$1 == "local_git_dep" { print $3 "|" $4 }' "$CARGO")" \
  "git|git+https://github.com/example/local_git_dep?branch=main#0123456789abcdef0123456789abcdef01234567"
expect_eq "Cargo git source yields the pinned 40-hex rev" \
  "$(replay_closure_cargo_git_rev "$(awk -F'\t' '$1 == "local_git_dep" { print $4 }' "$CARGO")")" \
  "0123456789abcdef0123456789abcdef01234567"
expect_fail "Cargo git source with short rev rejected" \
  replay_closure_cargo_git_rev "git+https://github.com/example/dep#abc1234"
expect_fail "Cargo git source without rev rejected" \
  replay_closure_cargo_git_rev "git+https://github.com/example/dep?branch=main"
printf 'version = 4\n\n[[package]]\nname = "only_root"\nversion = "0.1.0"\n' > "$TMP/Cargo-empty.lock"
expect_fail "Cargo.lock with only the root package rejected" replay_closure_cargo_lock_resolve "$TMP/Cargo-empty.lock"

# --- staging: no lock, requires-only, and Cargo fail closed -----------------
NO_LOCK="$TMP/no-lock-subject"
mkdir -p "$NO_LOCK"
git -C "$NO_LOCK" init -q --object-format=sha1
git -C "$NO_LOCK" config user.name "closure-test"
git -C "$NO_LOCK" config user.email "closure-test@example.invalid"
printf 'proc f*(): int = 1\n' > "$NO_LOCK/mod.nim"
git -C "$NO_LOCK" add mod.nim
git -C "$NO_LOCK" commit -qm "subject without lock"

SUMMARY="$TMP/no-lock-summary.json"
if replay_closure_stage "$NO_LOCK" "$TMP/no-lock-deps" "$SUMMARY" >/dev/null; then
  bad "subject without a lock does not stage"
else
  ok "subject without a lock does not stage"
fi
expect_eq "no-lock summary source is none" "$(jq -r '.source' "$SUMMARY")" "none"
expect_eq "no-lock summary status is missing" "$(jq -r '.status' "$SUMMARY")" "missing"
expect_eq "no-lock summary derivedFrom is null" "$(jq -c '.derivedFrom' "$SUMMARY")" "null"

# A subject with no lock and an empty Nimble store still fails closed with the
# named AXIOM_REPLAY_DEP_PATHS diagnostic (never falls back to "latest").
ASSESS="$TMP/no-lock-assess.json"
EMPTY_HOME="$TMP/empty-home"
mkdir -p "$EMPTY_HOME"
if replay_dependency_roots_assess "" "$EMPTY_HOME" "$SUMMARY" "" > "$ASSESS"; then
  bad "no lock + empty store fails closed"
else
  ok "no lock + empty store fails closed"
fi
expect_eq "no-lock assessment status missing" "$(jq -r '.status' "$ASSESS")" "missing"
expect_eq "no-lock assessment detail names AXIOM_REPLAY_DEP_PATHS" \
  "$(jq -r '.detail | test("AXIOM_REPLAY_DEP_PATHS")' "$ASSESS")" "true"
expect_eq "no-lock assessment detail reports the derivation diagnostic" \
  "$(jq -r '.detail | test("subject lock derivation: none/missing")' "$ASSESS")" "true"

# Requires-only subject: unpinned fallback is reported, never staged.
NIMBLE_ONLY="$TMP/nimble-only-subject"
mkdir -p "$NIMBLE_ONLY"
git -C "$NIMBLE_ONLY" init -q --object-format=sha1
git -C "$NIMBLE_ONLY" config user.name "closure-test"
git -C "$NIMBLE_ONLY" config user.email "closure-test@example.invalid"
cp "$TMP/subject.nimble" "$NIMBLE_ONLY/subject.nimble"
git -C "$NIMBLE_ONLY" add subject.nimble
git -C "$NIMBLE_ONLY" commit -qm "requires-only subject"
SUMMARY="$TMP/nimble-only-summary.json"
if replay_closure_stage "$NIMBLE_ONLY" "$TMP/nimble-only-deps" "$SUMMARY" >/dev/null; then
  bad "requires-only subject (no pinned revisions) does not stage"
else
  ok "requires-only subject (no pinned revisions) does not stage"
fi
expect_eq "requires-only summary source" "$(jq -r '.source' "$SUMMARY")" "subject-nimble-requires"
expect_eq "requires-only summary status" "$(jq -r '.status' "$SUMMARY")" "unpinned"
expect_eq "requires-only summary names the fallback origin" \
  "$(jq -r '.derivedFrom.path' "$SUMMARY")" "subject.nimble"
expect_contains "requires-only detail says no lock and no pinned revisions" \
  "$(jq -r '.detail' "$SUMMARY")" "carry no pinned revisions"

# Cargo subject: git dependency staged at the recorded rev; registry crate
# vendored via `cargo vendor --locked` (fake cargo for determinism).
CARGO_GIT_SRC="$TMP/cargo-git-src"
CARGO_GIT_REV="$(make_pkg_repo "$CARGO_GIT_SRC" "cargo_git_dep" "proc g*(): int = 1")"
CARGO_SUBJECT="$TMP/cargo-subject"
mkdir -p "$CARGO_SUBJECT"
git -C "$CARGO_SUBJECT" init -q --object-format=sha1
git -C "$CARGO_SUBJECT" config user.name "closure-test"
git -C "$CARGO_SUBJECT" config user.email "closure-test@example.invalid"
cat > "$CARGO_SUBJECT/Cargo.lock" <<EOF
version = 4

[[package]]
name = "subject_crate"
version = "0.1.0"
dependencies = [
 "cargo_git_dep",
 "serde",
]

[[package]]
name = "cargo_git_dep"
version = "0.2.0"
source = "git+file://$CARGO_GIT_SRC?rev=$CARGO_GIT_REV#$CARGO_GIT_REV"

[[package]]
name = "serde"
version = "1.0.210"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "abc123"
EOF
printf '[package]\nname = "subject_crate"\nversion = "0.1.0"\n' > "$CARGO_SUBJECT/Cargo.toml"
git -C "$CARGO_SUBJECT" add Cargo.lock Cargo.toml
git -C "$CARGO_SUBJECT" commit -qm "cargo subject"
FAKE_CARGO_DIR="$TMP/fake-cargo-bin"
FAKE_CARGO_LOG="$TMP/fake-cargo.log"
export FAKE_CARGO_LOG
mkdir -p "$FAKE_CARGO_DIR"
cat > "$FAKE_CARGO_DIR/cargo" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_CARGO_LOG"
# cargo vendor --locked --manifest-path <toml> <outdir>
out="${*: -1}"
mkdir -p "$out/serde-1.0.210" "$out/cargo_git_dep-0.2.0"
: > "$out/serde-1.0.210/.cargo-checksum.json"
: > "$out/cargo_git_dep-0.2.0/.cargo-checksum.json"
echo '[source.crates-io]'
EOF
chmod +x "$FAKE_CARGO_DIR/cargo"
SUMMARY="$TMP/cargo-summary.json"
CARGO_PATHS="$TMP/cargo-paths.txt"
if PATH="$FAKE_CARGO_DIR:$PATH" replay_closure_stage "$CARGO_SUBJECT" "$TMP/cargo-deps" "$SUMMARY" > "$CARGO_PATHS"; then
  ok "Cargo closure staged (git dep at recorded rev, registry via cargo vendor)"
else
  bad "Cargo closure staged (git dep at recorded rev, registry via cargo vendor)"
fi
expect_eq "cargo summary source" "$(jq -r '.source' "$SUMMARY")" "subject-lock"
expect_eq "cargo summary status staged" "$(jq -r '.status' "$SUMMARY")" "staged"
expect_eq "cargo summary records the 2 dependency packages" \
  "$(jq -r '.packages | length' "$SUMMARY")" "2"
expect_eq "cargo summary derivedFrom path" "$(jq -r '.derivedFrom.path' "$SUMMARY")" "Cargo.lock"
expect_eq "cargo summary derivedFrom commit is the subject HEAD" \
  "$(jq -r '.derivedFrom.commit' "$SUMMARY")" "$(git -C "$CARGO_SUBJECT" rev-parse HEAD)"
expect_eq "Cargo git dependency staged at the recorded 40-hex revision" \
  "$(git -C "$TMP/cargo-deps/cargo_git_dep-0.2.0" rev-parse HEAD)" "$CARGO_GIT_REV"
expect_eq "Cargo git package kind and revision recorded" \
  "$(jq -c '.packages[] | select(.name == "cargo_git_dep") | {kind, revision}' "$SUMMARY")" \
  "{\"kind\":\"git\",\"revision\":\"$CARGO_GIT_REV\"}"
expect_eq "Cargo registry crate recorded with the vendor root" \
  "$(jq -r '.packages[] | select(.name == "serde") | .kind + "|" + .path' "$SUMMARY")" \
  "registry|$TMP/cargo-deps/cargo-vendor"
expect_eq "cargo vendor invoked with --locked and the subject Cargo.toml" \
  "$(cat "$FAKE_CARGO_LOG")" \
  "vendor --locked --manifest-path $CARGO_SUBJECT/Cargo.toml $TMP/cargo-deps/cargo-vendor"
expect_eq "Cargo roots exported in lock order deduplicated (git dep, then shared vendor root once)" \
  "$(cat "$CARGO_PATHS")" "$TMP/cargo-deps/cargo_git_dep-0.2.0:$TMP/cargo-deps/cargo-vendor"
expect_pass "Cargo staged closure passes the revision assertion" \
  replay_closure_verify_staged "$SUMMARY" "$(cat "$CARGO_PATHS")"

# A Cargo git dependency with a non-40-hex rev fails the closure (never a
# branch or "latest").
CARGO_BAD_SUBJECT="$TMP/cargo-bad-subject"
mkdir -p "$CARGO_BAD_SUBJECT"
git -C "$CARGO_BAD_SUBJECT" init -q --object-format=sha1
git -C "$CARGO_BAD_SUBJECT" config user.name "closure-test"
git -C "$CARGO_BAD_SUBJECT" config user.email "closure-test@example.invalid"
sed "s#$CARGO_GIT_REV#abc1234#g" "$CARGO_SUBJECT/Cargo.lock" > "$CARGO_BAD_SUBJECT/Cargo.lock"
git -C "$CARGO_BAD_SUBJECT" add Cargo.lock
git -C "$CARGO_BAD_SUBJECT" commit -qm "cargo subject with short git rev"
SUMMARY="$TMP/cargo-bad-summary.json"
if PATH="$FAKE_CARGO_DIR:$PATH" replay_closure_stage "$CARGO_BAD_SUBJECT" "$TMP/cargo-bad-deps" "$SUMMARY" >/dev/null; then
  bad "Cargo non-40-hex git rev does not stage"
else
  ok "Cargo non-40-hex git rev does not stage"
fi
expect_eq "Cargo non-40-hex git rev summary status invalid" "$(jq -r '.status' "$SUMMARY")" "invalid"
expect_contains "Cargo non-40-hex git rev diagnostic names the package" \
  "$(jq -r '.detail' "$SUMMARY")" "Cargo git dependency cargo_git_dep does not pin a full 40-hex revision"

# A Cargo registry closure without Cargo.toml fails closed with a diagnostic.
CARGO_NOTOML="$TMP/cargo-notoml-subject"
mkdir -p "$CARGO_NOTOML"
git -C "$CARGO_NOTOML" init -q --object-format=sha1
git -C "$CARGO_NOTOML" config user.name "closure-test"
git -C "$CARGO_NOTOML" config user.email "closure-test@example.invalid"
cat > "$CARGO_NOTOML/Cargo.lock" <<'EOF'
version = 4

[[package]]
name = "subject_crate"
version = "0.1.0"

[[package]]
name = "serde"
version = "1.0.210"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "abc123"
EOF
git -C "$CARGO_NOTOML" add Cargo.lock
git -C "$CARGO_NOTOML" commit -qm "cargo subject without manifest"
SUMMARY="$TMP/cargo-notoml-summary.json"
if PATH="$FAKE_CARGO_DIR:$PATH" replay_closure_stage "$CARGO_NOTOML" "$TMP/cargo-notoml-deps" "$SUMMARY" >/dev/null; then
  bad "Cargo registry closure without Cargo.toml fails closed"
else
  ok "Cargo registry closure without Cargo.toml fails closed"
fi
expect_eq "Cargo without Cargo.toml summary status failed" "$(jq -r '.status' "$SUMMARY")" "failed"
expect_contains "Cargo without Cargo.toml detail names Cargo.toml" \
  "$(jq -r '.detail' "$SUMMARY")" "Cargo.toml is missing"

# Malformed lock in a real subject: invalid (hard error status).
BAD_SUBJECT="$TMP/bad-lock-subject"
mkdir -p "$BAD_SUBJECT/nix"
git -C "$BAD_SUBJECT" init -q --object-format=sha1
git -C "$BAD_SUBJECT" config user.name "closure-test"
git -C "$BAD_SUBJECT" config user.email "closure-test@example.invalid"
cp "$TMP/short-rev.lock" "$BAD_SUBJECT/nix/libp2p.lock"
git -C "$BAD_SUBJECT" add nix/libp2p.lock
git -C "$BAD_SUBJECT" commit -qm "malformed lock"
SUMMARY="$TMP/bad-summary.json"
if replay_closure_stage "$BAD_SUBJECT" "$TMP/bad-deps" "$SUMMARY" >/dev/null; then
  bad "malformed lock does not stage"
else
  ok "malformed lock does not stage"
fi
expect_eq "malformed lock summary status invalid" "$(jq -r '.status' "$SUMMARY")" "invalid"
expect_eq "malformed lock summary derivedFrom records path and commit" \
  "$(jq -r '.derivedFrom.path + "@" + .derivedFrom.commit' "$SUMMARY")" \
  "nix/libp2p.lock@$(git -C "$BAD_SUBJECT" rev-parse HEAD)"
expect_contains "malformed lock summary detail names the offending entry" \
  "$(jq -r '.detail' "$SUMMARY")" "package stew: vcsRevision is not a full 40-hex commit"

# --- staging: real local git packages at pinned 40-hex revisions ------------
PKG_A_SRC="$TMP/src-a"
PKG_B_SRC="$TMP/src-b"
REV_A="$(make_pkg_repo "$PKG_A_SRC" "alpha" "proc alpha*(): int = 1")"
REV_B="$(make_pkg_repo "$PKG_B_SRC" "beta" "proc beta*(): int = 2")"
# A second commit in alpha that the lock does NOT pin.
printf 'proc alpha2*(): int = 3\n' > "$PKG_A_SRC/alpha.nim"
git -C "$PKG_A_SRC" add alpha.nim
git -C "$PKG_A_SRC" commit -qm "unpinned newer commit"
REV_A_NEW="$(git -C "$PKG_A_SRC" rev-parse HEAD)"
[ "$REV_A_NEW" != "$REV_A" ]

STAGE_SUBJECT="$TMP/stage-subject"
mkdir -p "$STAGE_SUBJECT/nix"
git -C "$STAGE_SUBJECT" init -q --object-format=sha1
git -C "$STAGE_SUBJECT" config user.name "closure-test"
git -C "$STAGE_SUBJECT" config user.email "closure-test@example.invalid"
jq -n --arg a "$REV_A" --arg b "$REV_B" --arg ua "file://$PKG_A_SRC" --arg ub "file://$PKG_B_SRC" '{
  version: 2,
  packages: {
    alpha: {version: "1.0.0", vcsRevision: $a, url: $ua, downloadMethod: "git", dependencies: []},
    beta: {version: "2.0.0", vcsRevision: $b, url: $ub, downloadMethod: "git", dependencies: ["alpha"]}
  },
  tasks: {}
}' > "$STAGE_SUBJECT/nix/libp2p.lock"
git -C "$STAGE_SUBJECT" add nix/libp2p.lock
git -C "$STAGE_SUBJECT" commit -qm "pinned subject lock"
SUBJECT_REV="$(git -C "$STAGE_SUBJECT" rev-parse HEAD)"

STAGE_DEPS="$TMP/stage-deps"
STAGE_SUMMARY="$TMP/stage-summary.json"
STAGED="$(replay_closure_stage "$STAGE_SUBJECT" "$STAGE_DEPS" "$STAGE_SUMMARY")"
expect_eq "staged roots are exported in lock order" \
  "$STAGED" "$STAGE_DEPS/alpha:$STAGE_DEPS/beta"
expect_eq "staged alpha is at the pinned rev (not the newer commit)" \
  "$(git -C "$STAGE_DEPS/alpha" rev-parse HEAD)" "$REV_A"
expect_eq "staged beta is at the pinned rev" \
  "$(git -C "$STAGE_DEPS/beta" rev-parse HEAD)" "$REV_B"
expect_eq "staging summary source is subject-lock" "$(jq -r '.source' "$STAGE_SUMMARY")" "subject-lock"
expect_eq "staging summary status is staged" "$(jq -r '.status' "$STAGE_SUMMARY")" "staged"
expect_eq "staging summary derivedFrom path" "$(jq -r '.derivedFrom.path' "$STAGE_SUMMARY")" "nix/libp2p.lock"
expect_eq "staging summary derivedFrom commit is the subject HEAD" \
  "$(jq -r '.derivedFrom.commit' "$STAGE_SUMMARY")" "$SUBJECT_REV"
expect_eq "staging summary derivedFrom sha256 matches the lock bytes" \
  "$(jq -r '.derivedFrom.sha256' "$STAGE_SUMMARY")" \
  "$(sha256sum "$STAGE_SUBJECT/nix/libp2p.lock" | awk '{print $1}')"
expect_eq "staging summary records both packages at their revisions" \
  "$(jq -c '[.packages[] | {name, revision}]' "$STAGE_SUMMARY")" \
  "[{\"name\":\"alpha\",\"revision\":\"$REV_A\"},{\"name\":\"beta\",\"revision\":\"$REV_B\"}]"

# Staged-HEAD assertion: passes at the pin, fails after drift.
expect_pass "staged closure matches the declared revisions" \
  replay_closure_verify_staged "$STAGE_SUMMARY" "$STAGED"
printf 'drift\n' > "$STAGE_DEPS/alpha/extra.nim"
git -C "$STAGE_DEPS/alpha" add extra.nim
git -C "$STAGE_DEPS/alpha" -c user.name="closure-test" \
  -c user.email="closure-test@example.invalid" commit -qm "drift"
DRIFT_ERR="$TMP/drift.err"
if replay_closure_verify_staged "$STAGE_SUMMARY" "$STAGED" 2> "$DRIFT_ERR"; then
  bad "drifted staged HEAD fails the closure assertion"
else
  ok "drifted staged HEAD fails the closure assertion"
fi
expect_contains "drift diagnostic names the root and the declared revision" \
  "$(cat "$DRIFT_ERR")" "declared revision '$REV_A'"
git -C "$STAGE_DEPS/alpha" reset -q --hard "$REV_A"
expect_pass "restored staged HEAD passes the closure assertion again" \
  replay_closure_verify_staged "$STAGE_SUMMARY" "$STAGED"

# --- assessment: closure source vs override-wins-wholesale ------------------
ASSESS="$TMP/stage-assess.json"
if replay_dependency_roots_assess "" "$EMPTY_HOME" "$STAGE_SUMMARY" "$STAGED" > "$ASSESS"; then
  ok "subject-lock closure accepted when no override is set"
else
  bad "subject-lock closure accepted when no override is set"
fi
expect_eq "closure assessment source subject-lock" "$(jq -r '.source' "$ASSESS")" "subject-lock"
expect_eq "closure assessment status ok" "$(jq -r '.status' "$ASSESS")" "ok"
expect_eq "closure assessment entries in lock order" \
  "$(jq -c '.entries' "$ASSESS")" "[\"$STAGE_DEPS/alpha\",\"$STAGE_DEPS/beta\"]"
expect_eq "closure assessment derivedFrom path" \
  "$(jq -r '.derivedFrom.path' "$ASSESS")" "nix/libp2p.lock"
expect_eq "closure assessment derivedFrom commit" \
  "$(jq -r '.derivedFrom.commit' "$ASSESS")" "$SUBJECT_REV"
expect_eq "closure assessment records the 2 packages" "$(jq -r '.packages | length' "$ASSESS")" "2"

# An explicit override wins wholesale over the derived closure (as Core does).
OVERRIDE_DIR="$TMP/override-root"
mkdir -p "$OVERRIDE_DIR"
if replay_dependency_roots_assess "$OVERRIDE_DIR" "$EMPTY_HOME" "$STAGE_SUMMARY" "$STAGED" > "$ASSESS"; then
  ok "explicit override accepted alongside a derived closure"
else
  bad "explicit override accepted alongside a derived closure"
fi
expect_eq "override wins wholesale: source override" "$(jq -r '.source' "$ASSESS")" "override"
expect_eq "override wins wholesale: entries are only the override" \
  "$(jq -c '.entries' "$ASSESS")" "[\"$OVERRIDE_DIR\"]"
expect_eq "override assessment carries no derived closure fields" \
  "$(jq -c 'has("derivedFrom") or has("packages")' "$ASSESS")" "false"

# An explicit override with a missing directory still fails closed (override
# is not silently replaced by the derived closure).
if replay_dependency_roots_assess "$TMP/does-not-exist" "$EMPTY_HOME" "$STAGE_SUMMARY" "$STAGED" > "$ASSESS"; then
  bad "invalid explicit override fails closed even when a closure is available"
else
  ok "invalid explicit override fails closed even when a closure is available"
fi
expect_eq "invalid override status" "$(jq -r '.status' "$ASSESS")" "invalid"

if [ "$failures" -ne 0 ]; then
  echo "ci_replay_closure tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_replay_closure tests: all passed"
