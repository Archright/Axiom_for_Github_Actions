#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/ci_replay.sh
. "$SCRIPT_DIR/../scripts/lib/ci_replay.sh"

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

# --- replay-stamping spec detection (bundle catalog, no hardcoded spec ids) --
BUNDLE="$TMP/bundle"
mkdir -p "$BUNDLE/config/spec"
cp "$FIXTURES/replay_spec_stamped.json" "$BUNDLE/config/spec/stamped.json"
cp "$FIXTURES/replay_spec_plain.json" "$BUNDLE/config/spec/plain.json"

expect_eq "bundle catalog lists only replay-stamping specId" \
  "$(replay_spec_ids_with_template "$BUNDLE")" "SPEC-FIXTURE-REPLAY"
expect_eq "stamped proposal resolves to replay-stamping specId" \
  "$(replay_required_spec_ids "$FIXTURES/replay_proposals_stamped.json" "$BUNDLE")" \
  "SPEC-FIXTURE-REPLAY"
expect_pass "stamped proposal requires the replay harness" \
  replay_propositions_require_harness "$FIXTURES/replay_proposals_stamped.json" "$BUNDLE"

jq '.propositions[0].specId = "SPEC-FIXTURE-PLAIN"' \
  "$FIXTURES/replay_proposals_stamped.json" > "$TMP/plain_proposals.json"
expect_eq "non-replay spec requires no replay harness" \
  "$(replay_required_spec_ids "$TMP/plain_proposals.json" "$BUNDLE")" ""
expect_fail "plain spec does not require the replay harness" \
  replay_propositions_require_harness "$TMP/plain_proposals.json" "$BUNDLE"

jq '.propositions[0].specId = "SPEC-UNKNOWN"' \
  "$FIXTURES/replay_proposals_stamped.json" > "$TMP/unknown_spec_proposals.json"
expect_eq "unresolvable specId does not trigger replay prerequisites" \
  "$(replay_required_spec_ids "$TMP/unknown_spec_proposals.json" "$BUNDLE")" ""

# A missing bundle config/spec directory yields no ids (Core owns registry load).
expect_eq "bundle without spec catalog yields no replay spec ids" \
  "$(replay_required_spec_ids "$FIXTURES/replay_proposals_stamped.json" "$TMP/empty-bundle")" ""

# --- dependency roots assessment (override vs nimble store) -----------------
DEP_A="$TMP/dep-a"
DEP_B="$TMP/dep-b"
mkdir -p "$DEP_A" "$DEP_B"
ASSESS="$TMP/assess.json"

if replay_dependency_roots_assess "$DEP_A:$DEP_B" "$TMP/empty-home" > "$ASSESS"; then
  ok "valid AXIOM_REPLAY_DEP_PATHS override accepted"
else
  bad "valid AXIOM_REPLAY_DEP_PATHS override accepted"
fi
expect_eq "override assessment source" "$(jq -r '.source' "$ASSESS")" "override"
expect_eq "override assessment status" "$(jq -r '.status' "$ASSESS")" "ok"
expect_eq "override assessment entries" "$(jq -c '.entries' "$ASSESS")" "[\"$DEP_A\",\"$DEP_B\"]"

if replay_dependency_roots_assess " $DEP_A : : $DEP_B " "$TMP/empty-home" > "$ASSESS"; then
  ok "whitespace/empty override entries normalized like Core"
else
  bad "whitespace/empty override entries normalized like Core"
fi
expect_eq "normalized override entries" "$(jq -c '.entries' "$ASSESS")" "[\"$DEP_A\",\"$DEP_B\"]"

if replay_dependency_roots_assess "$DEP_A:$TMP/does-not-exist" "$TMP/empty-home" > "$ASSESS"; then
  bad "override with missing directory fails closed"
else
  ok "override with missing directory fails closed"
fi
expect_eq "invalid override status" "$(jq -r '.status' "$ASSESS")" "invalid"
expect_eq "invalid override detail names env var and entry" \
  "$(jq -r '.detail' "$ASSESS")" "AXIOM_REPLAY_DEP_PATHS entry is not a directory: $TMP/does-not-exist"

# Missing-store path: replay-stamping proposals + empty HOME and no override.
EMPTY_HOME="$TMP/empty-home"
mkdir -p "$EMPTY_HOME"
if replay_dependency_roots_assess "" "$EMPTY_HOME" > "$ASSESS"; then
  bad "missing AXIOM_REPLAY_DEP_PATHS and empty Nimble store fails closed"
else
  ok "missing AXIOM_REPLAY_DEP_PATHS and empty Nimble store fails closed"
fi
expect_eq "missing-store assessment status" "$(jq -r '.status' "$ASSESS")" "missing"
expect_eq "missing-store detail names AXIOM_REPLAY_DEP_PATHS" \
  "$(jq -r '.detail | test("AXIOM_REPLAY_DEP_PATHS")' "$ASSESS")" "true"

# Empty override (or only separators) falls back to store discovery like Core.
HOME_STORE="$TMP/home-store"
mkdir -p "$HOME_STORE/.nimble/pkgs2/stew-0.5.0-abc123"
if replay_dependency_roots_assess ":" "$HOME_STORE" > "$ASSESS"; then
  ok "empty override falls back to populated Nimble store"
else
  bad "empty override falls back to populated Nimble store"
fi
expect_eq "nimble-store assessment source" "$(jq -r '.source' "$ASSESS")" "nimble-store"
expect_eq "nimble-store assessment status" "$(jq -r '.status' "$ASSESS")" "ok"
expect_eq "nimble-store root reported" \
  "$(jq -r '.entries[0]' "$ASSESS")" "$HOME_STORE/.nimble/pkgs2"

# A store root with no package directories is not populated (still fail-closed).
EMPTY_STORE_HOME="$TMP/home-empty-store"
mkdir -p "$EMPTY_STORE_HOME/.nimble/pkgs2"
if replay_dependency_roots_assess "" "$EMPTY_STORE_HOME" >/dev/null; then
  bad "empty Nimble store directory is not treated as populated"
else
  ok "empty Nimble store directory is not treated as populated"
fi

# pkgcache and pkgs fallback roots are recognized when pkgs2 is absent.
for store in pkgcache pkgs; do
  fallback_home="$TMP/home-$store"
  mkdir -p "$fallback_home/.nimble/$store/some-package"
  if replay_dependency_roots_assess "" "$fallback_home" > "$ASSESS"; then
    expect_eq "Nimble $store root recognized" "$(jq -r '.entries[0]' "$ASSESS")" "$fallback_home/.nimble/$store"
  else
    bad "Nimble $store root recognized"
  fi
done

# --- strict proposition-verdict assertion (DISPROVED vs degraded UNKNOWN) ---
expect_pass "DISPROVED proposition fixture accepted for expected DISPROVED" \
  replay_assert_expected_verdict "$FIXTURES/ci_result_proposition_disproved.json" DISPROVED "fixture"
expect_fail "degraded UNKNOWN proposition fixture rejected for expected DISPROVED" \
  replay_assert_expected_verdict "$FIXTURES/ci_result_proposition_unknown.json" DISPROVED "fixture" 2>/dev/null
ERR="$TMP/assert.err"
if replay_assert_expected_verdict "$FIXTURES/ci_result_proposition_unknown.json" DISPROVED "fixture" 2> "$ERR"; then
  bad "UNKNOWN assertion emits error message"
else
  ok "UNKNOWN assertion emits error message"
fi
expect_eq "UNKNOWN assertion message names expected DISPROVED and AXIOM_REPLAY_DEP_PATHS" \
  "$(grep -c 'expected proposition verdict DISPROVED' "$ERR")/$(grep -c 'AXIOM_REPLAY_DEP_PATHS' "$ERR")" "1/1"
expect_fail "missing CI result file rejected" \
  replay_assert_expected_verdict "$TMP/nope.json" DISPROVED "fixture" 2>/dev/null

if [ "$failures" -ne 0 ]; then
  echo "ci_replay tests: $failures failure(s)" >&2
  exit 1
fi
echo "ci_replay tests: all passed"
