#!/usr/bin/env bash
# Replay prerequisite helpers for lane-form propositions whose catalog spec
# stamps a replay harness (a `config/spec/**/*.json` document with a `replay`
# object in the verified Axiom release bundle).
#
# The adapter does not hardcode spec ids: it resolves each proposition's
# `specId` against the bundle's committed spec catalog. When a replay-stamping
# spec is selected, the run needs the Core runtime contract's replay toolchain
# (Nim 2.2.10, provisioned by ci_runtime.sh through the contract lane that
# selects `nim`) and the subject's replay dependency roots:
#   - `AXIOM_REPLAY_DEP_PATHS` (':' -separated existing package roots) is the
#     documented override, consumed verbatim by Core; or
#   - a populated Nimble store under `$HOME/.nimble/{pkgs2,pkgcache,pkgs}`.
# Missing/invalid roots fail closed before `ax prove` so a replay that cannot
# execute never silently degrades a DISPROVED proposition to UNKNOWN.
#
# The closure itself is derived from the SUBJECT's own lock
# (`scripts/lib/ci_replay_closure.sh`): a Nimble lockfile pins every package
# revision, the resolver stages each one at its 40-hex commit, and the staged
# roots are verified against the declared revisions before prove. An explicit
# AXIOM_REPLAY_DEP_PATHS override still wins wholesale, as Core specifies.

# replay_spec_ids_with_template <bundle-root>
# Prints the specId of every verified-bundle spec document that declares a
# replay harness (`replay` object). Deterministic (sorted by spec path).
replay_spec_ids_with_template() {
  local bundle_root="${1:-}" spec_dir spec_file spec_id
  [ -n "$bundle_root" ] || return 0
  spec_dir="$bundle_root/config/spec"
  [ -d "$spec_dir" ] || return 0
  while IFS= read -r spec_file; do
    [ -n "$spec_file" ] || continue
    spec_id="$(jq -r '.specId // empty' "$spec_file" 2>/dev/null || true)"
    [ -n "$spec_id" ] || continue
    if jq -e '(.replay | type == "object")' "$spec_file" >/dev/null 2>&1; then
      printf '%s\n' "$spec_id"
    fi
  done < <(find "$spec_dir" -type f -name '*.json' -print | LC_ALL=C sort)
}

# replay_required_spec_ids <proposals-json> <bundle-root>
# Prints the unique specIds in the proposals document (in proposition order)
# whose catalog spec stamps a replay harness. Always returns 0; malformed
# proposals documents yield no ids and are left for Core to reject.
replay_required_spec_ids() {
  local proposals="${1:-}" bundle_root="${2:-}"
  [ -f "$proposals" ] || return 0
  local replay_specs prop_specs spec seen=""
  replay_specs="$(replay_spec_ids_with_template "$bundle_root" | LC_ALL=C sort -u)"
  [ -n "$replay_specs" ] || return 0
  prop_specs="$(jq -r '(.propositions // [])[]? | select(type == "object") | (.specId // "") | select(type == "string" and length > 0)' "$proposals" 2>/dev/null || true)"
  [ -n "$prop_specs" ] || return 0
  while IFS= read -r spec; do
    [ -n "$spec" ] || continue
    if printf '%s\n' "$replay_specs" | grep -Fxq -- "$spec"; then
      case "$seen" in
        *"|$spec|"*) ;;
        *)
          printf '%s\n' "$spec"
          seen="$seen|$spec|"
          ;;
      esac
    fi
  done <<< "$prop_specs"
  return 0
}

# replay_propositions_require_harness <proposals-json> <bundle-root>
# Returns 0 when any proposition selects a replay-stamping catalog spec.
replay_propositions_require_harness() {
  local ids
  ids="$(replay_required_spec_ids "${1:-}" "${2:-}")"
  [ -n "$ids" ]
}

# replay_dep_paths_trim <raw>
# Trims leading/trailing whitespace (mirrors Core's .strip() on the env value).
replay_dep_paths_trim() {
  local raw="${1:-}"
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  printf '%s' "$raw"
}

# replay_dep_paths_normalized <raw>
# Normalizes a ':' -separated AXIOM_REPLAY_DEP_PATHS value the way Core does:
# trim the value and each entry, skip empty entries, preserve order.
replay_dep_paths_normalized() {
  local raw entries=() out=() entry joined="" item
  raw="$(replay_dep_paths_trim "${1:-}")"
  [ -n "$raw" ] || return 0
  IFS=':' read -r -a entries <<< "$raw"
  for entry in "${entries[@]}"; do
    entry="$(replay_dep_paths_trim "$entry")"
    [ -n "$entry" ] || continue
    out+=("$entry")
  done
  for item in "${out[@]}"; do
    joined="${joined:+$joined:}$item"
  done
  printf '%s' "$joined"
}

# replay_dep_paths_invalid_entry <normalized-paths>
# Prints the first entry that is not an existing directory; returns 0 when an
# invalid entry was found and 1 when every entry is a directory (or empty).
replay_dep_paths_invalid_entry() {
  local normalized="${1:-}" entries=() entry
  [ -n "$normalized" ] || return 1
  IFS=':' read -r -a entries <<< "$normalized"
  for entry in "${entries[@]}"; do
    [ -n "$entry" ] || continue
    if [ ! -d "$entry" ]; then
      printf '%s\n' "$entry"
      return 0
    fi
  done
  return 1
}

# replay_nimble_store_root <home-dir>
# Prints the first populated Nimble store root in Core's search order
# (pkgs2, pkgcache, pkgs); returns nonzero when none has package directories.
replay_nimble_store_root() {
  local home="${1:-}" store root
  [ -n "$home" ] || return 1
  for store in pkgs2 pkgcache pkgs; do
    root="$home/.nimble/$store"
    if [ -d "$root" ] && [ -n "$(find "$root" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)" ]; then
      printf '%s\n' "$root"
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------------------
# Subject-lock derived closure (scripts/lib/ci_replay_closure.sh)
# ---------------------------------------------------------------------------
# The resolver itself lives in ci_replay_closure.sh; run-axiom.sh and
# tests/test_ci_replay_closure.sh source both files. ci_replay.sh only carries
# the assessment/reporting helpers below.

# replay_closure_verify_staged <closure-summary-json> <derived-paths>
# Re-asserts that every staged root still resolves to the revision the subject
# lock declared. Prints the first mismatch and returns nonzero on drift, so a
# replay can never build against a different closure than the lock pinned.
replay_closure_verify_staged() {
  local summary="${1:-}" paths="${2:-}" normalized path matches name kind declared actual
  [ -f "$summary" ] || { echo "replay closure summary not found: $summary" >&2; return 1; }
  normalized="$(replay_dep_paths_normalized "$paths")"
  [ -n "$normalized" ] || { echo "replay closure staged no roots" >&2; return 1; }
  local IFS=':'
  for path in $normalized; do
    [ -n "$path" ] || continue
    if [ ! -d "$path" ]; then
      echo "staged root $path is missing or not a directory" >&2
      return 1
    fi
    matches="$(jq -r --arg path "$path" '.packages[]? | select(.path == $path)
      | [.name, (.kind // "git"), (.revision // "")] | @tsv' "$summary" 2>/dev/null || true)"
    [ -n "$matches" ] || { echo "staged root $path is not declared in the closure summary" >&2; return 1; }
    while IFS=$'\t' read -r name kind declared; do
      [ -n "$name" ] || continue
      case "$kind" in
        git)
          actual="$(git -C "$path" rev-parse --verify HEAD 2>/dev/null || true)"
          if [ "$actual" != "$declared" ]; then
            echo "staged root $name at $path HEAD '$actual' != declared revision '$declared'" >&2
            return 1
          fi
          ;;
        *)
          [ -d "$path" ] || { echo "staged root $name at $path is not a directory" >&2; return 1; }
          ;;
      esac
    done <<< "$matches"
  done
  return 0
}

# replay_dependency_roots_assess <raw-override> <home-dir> [closure-summary] [derived-paths]
# Prints a JSON assessment of the subject replay dependency roots:
#   {envVar, source, status, detail, entries[, derivedFrom, packages]}
# Resolution order (mirrors Core's override-wins-wholesale rule):
#   1. a non-empty AXIOM_REPLAY_DEP_PATHS override (all entries must exist);
#   2. roots derived from the subject's own lock and staged by
#      replay_closure_stage (closure summary status "staged" + derived paths);
#   3. a populated Nimble store under $HOME/.nimble/{pkgs2,pkgcache,pkgs}.
# Returns 0 when the roots are available and 1 when they are missing or
# invalid (fail-closed before prove); the missing diagnostic always names
# AXIOM_REPLAY_DEP_PATHS.
replay_dependency_roots_assess() {
  local raw="${1:-}" home="${2:-}" closure_summary="${3:-}" derived="${4:-}"
  local normalized invalid store closure_detail="" closure_source="none" closure_status=""
  normalized="$(replay_dep_paths_normalized "$raw")"
  if [ -n "$normalized" ]; then
    invalid="$(replay_dep_paths_invalid_entry "$normalized" || true)"
    if [ -n "$invalid" ]; then
      jq -n --arg env "AXIOM_REPLAY_DEP_PATHS" --arg invalid "$invalid" --arg paths "$normalized" '{
        envVar: $env,
        source: "override",
        status: "invalid",
        detail: ("AXIOM_REPLAY_DEP_PATHS entry is not a directory: " + $invalid),
        entries: ($paths | split(":"))
      }'
      return 1
    fi
    jq -n --arg env "AXIOM_REPLAY_DEP_PATHS" --arg paths "$normalized" '{
      envVar: $env,
      source: "override",
      status: "ok",
      detail: "AXIOM_REPLAY_DEP_PATHS override entries are existing directories",
      entries: ($paths | split(":"))
    }'
    return 0
  fi
  if [ -n "$closure_summary" ] && [ -f "$closure_summary" ]; then
    closure_source="$(jq -r '.source // "none"' "$closure_summary" 2>/dev/null || echo "none")"
    closure_status="$(jq -r '.status // ""' "$closure_summary" 2>/dev/null || true)"
    closure_detail="$(jq -r '.detail // ""' "$closure_summary" 2>/dev/null || true)"
    local derived_normalized derived_invalid
    derived_normalized="$(replay_dep_paths_normalized "$derived")"
    if [ "$closure_status" = "staged" ] && [ -n "$derived_normalized" ]; then
      derived_invalid="$(replay_dep_paths_invalid_entry "$derived_normalized" || true)"
      if [ -z "$derived_invalid" ]; then
        jq -n \
          --arg env "AXIOM_REPLAY_DEP_PATHS" \
          --arg paths "$derived_normalized" \
          --arg detail "$closure_detail" \
          --argjson summary "$(cat "$closure_summary")" '{
            envVar: $env,
            source: "subject-lock",
            status: "ok",
            detail: $detail,
            entries: ($paths | split(":")),
            derivedFrom: ($summary.derivedFrom // null),
            packages: ($summary.packages // [])
          }'
        return 0
      fi
    fi
  fi
  if store="$(replay_nimble_store_root "$home")"; then
    jq -n --arg env "AXIOM_REPLAY_DEP_PATHS" --arg store "$store" '{
      envVar: $env,
      source: "nimble-store",
      status: "ok",
      detail: ("populated Nimble store found: " + $store),
      entries: [$store]
    }'
    return 0
  fi
  local derivation_detail=""
  if [ -n "$closure_detail" ]; then
    derivation_detail="; subject lock derivation: ${closure_source}/${closure_status:-unknown} (${closure_detail})"
  fi
  jq -n --arg env "AXIOM_REPLAY_DEP_PATHS" --arg home "$home" --arg extra "$derivation_detail" '{
    envVar: $env,
    source: "missing",
    status: "missing",
    detail: ("no AXIOM_REPLAY_DEP_PATHS override, no subject lock closure staged, and no populated Nimble store under " + ($home // "") + "/.nimble/{pkgs2,pkgcache,pkgs}" + $extra),
    entries: []
  }'
  return 1
}

# replay_assert_expected_verdict <ci-result-json> <expected-verdict> [context]
# Asserts every display.propositions[].verification.verdict and every
# display.units[].propositionVerdict equals <expected-verdict>. Prints a clear
# GitHub error annotation on mismatch (for example a degraded UNKNOWN) and
# returns nonzero.
replay_assert_expected_verdict() {
  local file="${1:-}" expected="${2:-}" context="${3:-replay proposition}"
  [ -f "$file" ] || {
    echo "::error::$context: CI result document not found: $file" >&2
    return 1
  }
  if jq -e --arg expected "$expected" '
    (.display.propositions | type == "array" and length > 0) and
    (.display.units | type == "array" and length > 0) and
    all(.display.propositions[]; .verification.verdict == $expected) and
    all(.display.units[]; .propositionVerdict == $expected)
  ' "$file" >/dev/null 2>&1; then
    return 0
  fi
  local prop_verdicts unit_verdicts
  prop_verdicts="$(jq -r '[(.display.propositions // [])[] | .verification.verdict // "<missing>"] | join(",")' "$file" 2>/dev/null || true)"
  unit_verdicts="$(jq -r '[(.display.units // [])[] | .propositionVerdict // "<missing>"] | join(",")' "$file" 2>/dev/null || true)"
  echo "::error::$context: expected proposition verdict $expected, got display.propositions[].verification.verdict=[$prop_verdicts] display.units[].propositionVerdict=[$unit_verdicts]; a degraded UNKNOWN means the replay prerequisites were not satisfied (check runtime-bootstrap.json/runtime-preflight.json nim status and AXIOM_REPLAY_DEP_PATHS)" >&2
  return 1
}
