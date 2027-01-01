#!/usr/bin/env bash
# Verification authority projection and binding for Axiom CI results
# (Archright/Axiom_for_Github_Actions#29).
#
# Core's `axiom.ci-result.v1` `runOutcome.verdict` is always the sole machine
# verdict. This library makes the AUTHORITY behind that verdict explicit and
# fail-closed, so a passing run cannot silently present an unattempted (or
# malformed) proposition as if it drove verification.
#
# Rust lane (Core v0.10.1+): `ax prove --project <Cargo crate>` verifies the
# `rust_targets` declared by the scope lock (`scope-lock-path` or the bundle
# lock). The propositions document is still bound to the subject
# (execution-bound) and its single target is projected onto `--target`, but
# claim-form propositions (`axiom-ir-v1`, `axiom-claim-ir-v1`,
# `axiom-claim-ir-v2`) are capability-only intake facts: they install no
# overlay, run no claim-form verification lane, and cannot yield
# PROVED/DISPROVED (Core `docs/spec/byo_agent_proposition_contract.md` §14).
# A schema-valid claim-form proposition therefore reports
# `INCAPABLE{CLAIM_LANE_NOT_EQUIPPED}` with `attempted=false`, `verdict=null`
# by design. Under scope-lock authority every proposition must stay an
# advisory INCAPABLE fact -- never `MALFORMED_CLAIM_IR`, never `CAPABLE`, and
# never carrying a verification verdict.
#
# Every other run: the propositions document drives Core's run outcome
# (`kind=propositions`, `proposalsRole=authority`). A `PASS` under that
# authority must have every proposition CAPABLE, attempted, verdict
# NOT_DISPROVED, and bound to a display unit; a non-PASS run may honestly
# carry INCAPABLE propositions because it claims no pass.

# verdict_authority_for_lane <runtime-lane>
# rust-lane verifies the scope lock; every other lane is proposition-driven.
verdict_authority_for_lane() {
  case "${1:-}" in
    rust-lane) printf 'scope-lock\n' ;;
    *) printf 'propositions\n' ;;
  esac
}

# proposals_role_for_authority <authority>
# Prints the role of the propositions document for a verdict authority.
proposals_role_for_authority() {
  case "${1:-}" in
    scope-lock|undeclared) printf 'advisory\n' ;;
    propositions) printf 'authority\n' ;;
    *) return 1 ;;
  esac
}

# verdict_authority_record <authority> <proposals-role> <scope-lock-source> \
#   <scope-lock-sha256> [ci-result.json]
# Prints the `axiom.github.verdict-authority.v1` record. Proposition
# capability facts are projected verbatim from Core's validated
# `display.propositions[]` rollup (never recomputed). Without a canonical CI
# result the entries list is marked unavailable.
verdict_authority_record() {
  local authority="${1:-}"
  local role="${2:-}"
  local lock_source="${3:-}"
  local lock_sha="${4:-}"
  local ci_result="${5:-}"
  [ -n "$authority" ] || return 1
  [ -n "$role" ] || return 1
  local entries='[]'
  local available='false'
  if [ -n "$ci_result" ] && [ -f "$ci_result" ]; then
    entries="$(jq -c '
      [(.display // .reportJson.display // {}).propositions // [] | .[] |
        {
          id: (.id // ""),
          capabilityStatus: (.capability.status // ""),
          capabilityReason: (.capability.reason // ""),
          attempted: ((.verification.attempted // false) == true),
          verdict: (.verification.verdict // null)
        }
      ]' "$ci_result" 2>/dev/null)" || return 1
    [ -n "$entries" ] || return 1
    available='true'
  fi
  jq -n \
    --arg kind "$authority" \
    --arg role "$role" \
    --arg lock_source "$lock_source" \
    --arg lock_sha "$lock_sha" \
    --argjson available "$available" \
    --argjson entries "$entries" '{
      schemaVersion: "axiom.github.verdict-authority.v1",
      valid: true,
      kind: $kind,
      proposalsRole: $role,
      scopeLock: {source: $lock_source, sha256: $lock_sha},
      propositions: {
        source: "axiom.ci-result.v1 display.propositions[]",
        available: $available,
        entries: $entries
      }
    }'
}

# verdict_authority_error_detail <authority>
# Prints the named fail-closed rejection detail for an authority binding
# failure (shared by run-axiom.sh and the gate helper below).
verdict_authority_error_detail() {
  case "${1:-}" in
    scope-lock)
      printf '%s\n' "verdict authority binding failed: the Rust-lane result under scope-lock authority does not bind the scope lock's rust_targets to the verified units and the advisory (INCAPABLE, not attempted, non-malformed) propositions; refusing to report a PASS attributed to an unattempted or malformed proposition (see ci-result.rejected.json display and verdict-authority.json)"
      ;;
    undeclared)
      printf '%s\n' "verdict authority binding failed: verdict authority is undeclared (rust-lane without a workspace scope-lock-path); refusing to attribute a canonical verdict to an undeclared authority (see ci-result.rejected.json and verdict-authority.json)"
      ;;
    *)
      printf '%s\n' "verdict authority binding failed: the proposition-driven result does not show every proposition CAPABLE, attempted and NOT_DISPROVED bound to a verified unit for PASS; refusing to report PASS over an unattempted or INCAPABLE proposition (see ci-result.rejected.json display and verdict-authority.json)"
      ;;
  esac
}

# verdict_authority_mark_rejected <verdict-authority.json> <detail>
# Marks a standalone verdict-authority record as rejected (valid=false plus
# rejectedReason) so a consumer reading only verdict-authority.json cannot
# mistake a refused binding for a valid record.
verdict_authority_mark_rejected() {
  local record="${1:-}"
  local detail="${2:-}"
  [ -f "$record" ] || return 1
  jq --arg detail "$detail" '
    .valid = false |
    .rejectedReason = $detail
  ' "$record" > "$record.tmp" && mv "$record.tmp" "$record"
}

# verdict_authority_validate <authority> <ci-result> <diagnostic> <proposals> \
#   [scope-lock]
# Returns 0 only when the canonical CI result and the diagnostic artifact
# agree with the declared verification authority (see the header comment).
#   scope-lock:
#     - diagnostic.runtimeLane == "rust-lane";
#     - diagnostic.verdictAuthority: schemaVersion
#       axiom.github.verdict-authority.v1, kind == "scope-lock",
#       proposalsRole == "advisory", scopeLock matches the seeded lock bytes,
#       and propositions.entries equals the CI result display rollup verbatim;
#     - scopeLock.source == "workspace" and its sha256 (diagnostic top-level
#       and verdictAuthority) equals the seeded scope-lock bytes;
#     - diagnostic.proposals.sha256 and the result proposals-meta
#       documentSha256 equal the proposals bytes; proposals installed no
#       overlay (overlaySpecRelPaths == []);
#     - the scope lock declares a non-empty rust_targets manifest; every
#       display.units[].targetSymbol and every proposition target is declared;
#     - every display.propositions[] entry is advisory: INCAPABLE with a
#       non-empty reason that is not MALFORMED_CLAIM_IR, attempted == false,
#       verdict == null; proposition ids match the proposals document;
#     - subjectStatus.matchesCurrent == true; under verdict PASS every unit
#       is `verified` and runOutcome.basis == "PROVEN".
#   propositions:
#     - diagnostic.verdictAuthority: kind == "propositions",
#       proposalsRole == "authority", propositions.entries equals the CI
#       result display rollup verbatim;
#     - proposals digest binds result and diagnostic; proposition ids match
#       the proposals document;
#     - under verdict PASS: display.units non-empty, every proposition
#       CAPABLE with attempted == true and verdict == "NOT_DISPROVED", and
#       every proposition target appears in display.units.
verdict_authority_validate() {
  local authority="${1:-}"
  local ci_result="${2:-}"
  local diag="${3:-}"
  local proposals="${4:-}"
  local scope_lock="${5:-}"
  [ -f "$ci_result" ] || return 1
  [ -f "$diag" ] || return 1
  [ -f "$proposals" ] || return 1
  local proposals_sha
  proposals_sha="$(sha256sum "$proposals" | awk '{print $1}')" || return 1
  case "$authority" in
    scope-lock)
      [ -f "$scope_lock" ] || return 1
      local lock_sha
      lock_sha="$(sha256sum "$scope_lock" | awk '{print $1}')" || return 1
      jq -e \
        --arg lock_sha "$lock_sha" \
        --arg proposals_sha "$proposals_sha" \
        --slurpfile diag "$diag" \
        --slurpfile lock "$scope_lock" \
        --slurpfile proposals "$proposals" '
          . as $ci |
          ($diag[0]) as $d |
          ($lock[0]) as $l |
          ($proposals[0]) as $p |
          ($d.verdictAuthority) as $va |
          (($l.rust_targets // []) | map(.symbol)) as $lock_symbols |
          (($p.propositions // []) | map(.target)) as $prop_targets |
          type == "object" and
          $d.runtimeLane == "rust-lane" and
          $va.schemaVersion == "axiom.github.verdict-authority.v1" and
          $va.valid == true and
          ($va.rejectedReason // null) == null and
          $va.kind == "scope-lock" and
          $va.proposalsRole == "advisory" and
          $va.scopeLock.source == "workspace" and
          $va.scopeLock.sha256 == $lock_sha and
          $va.propositions.available == true and
          $va.propositions.entries ==
            [($ci.display.propositions // [])[] |
              {
                id: (.id // ""),
                capabilityStatus: (.capability.status // ""),
                capabilityReason: (.capability.reason // ""),
                attempted: ((.verification.attempted // false) == true),
                verdict: (.verification.verdict // null)
              }
            ] and
          $d.scopeLock.source == "workspace" and
          $d.scopeLock.sha256 == $lock_sha and
          $d.proposals.sha256 == $proposals_sha and
          $ci.subject.proposals.schemaVersion == "axiom.proposals-meta.v1" and
          $ci.subject.proposals.documentSha256 == $proposals_sha and
          (($ci.subject.proposals.overlaySpecRelPaths // null) == []) and
          $ci.subjectStatus.matchesCurrent == true and
          ($lock_symbols | length) > 0 and
          ($prop_targets | length) > 0 and
          all($prop_targets[]; . as $t | ($lock_symbols | index($t)) != null) and
          $ci.display.schemaVersion == "rust-lane-display-v1" and
          ($ci.display.units | type == "array" and length > 0) and
          all($ci.display.units[];
            (.targetSymbol as $u | ($lock_symbols | index($u)) != null) and
            (.status == "verified" or .status == "failed" or
             .status == "unknown" or .status == "error")) and
          ($ci.display.propositions | type == "array" and length > 0) and
          all($ci.display.propositions[];
            .capability.status == "INCAPABLE" and
            (.capability.reason | type == "string" and length > 0 and
              . != "MALFORMED_CLAIM_IR") and
            .verification.attempted == false and
            .verification.verdict == null) and
          (($ci.display.propositions | map(.id) | sort) ==
            (($ci.subject.proposals.propositions // []) | map(.id) | sort)) and
          ($ci.display.propositions | length) ==
            ($ci.subject.proposals.propositionCount) and
          ($ci.display.propositions | length) ==
            (($ci.subject.proposals.propositions // []) | length) and
          (if $ci.runOutcome.verdict == "PASS" then
             $ci.runOutcome.basis == "PROVEN" and
             all($ci.display.units[]; .status == "verified")
           else true end)
        ' "$ci_result" >/dev/null 2>&1
      ;;
    propositions)
      jq -e \
        --arg proposals_sha "$proposals_sha" \
        --slurpfile diag "$diag" \
        --slurpfile proposals "$proposals" '
          . as $ci |
          ($diag[0]) as $d |
          ($proposals[0]) as $p |
          ($d.verdictAuthority) as $va |
          type == "object" and
          $va.schemaVersion == "axiom.github.verdict-authority.v1" and
          $va.valid == true and
          ($va.rejectedReason // null) == null and
          $va.kind == "propositions" and
          $va.proposalsRole == "authority" and
          (($d.runtimeLane // null) != "rust-lane") and
          $va.propositions.available == true and
          $va.propositions.entries ==
            [($ci.display.propositions // [])[] |
              {
                id: (.id // ""),
                capabilityStatus: (.capability.status // ""),
                capabilityReason: (.capability.reason // ""),
                attempted: ((.verification.attempted // false) == true),
                verdict: (.verification.verdict // null)
              }
            ] and
          $d.proposals.sha256 == $proposals_sha and
          $ci.subject.proposals.schemaVersion == "axiom.proposals-meta.v1" and
          $ci.subject.proposals.documentSha256 == $proposals_sha and
          ($ci.display.propositions | type == "array" and length > 0) and
          (($ci.display.propositions | map(.id) | sort) ==
            (($ci.subject.proposals.propositions // []) | map(.id) | sort)) and
          (($ci.display.propositions | map(.id) | sort) ==
            (($p.propositions // []) | map(.id) | sort)) and
          ($ci.display.propositions | length) ==
            ($ci.subject.proposals.propositionCount) and
          (if $ci.runOutcome.verdict == "PASS" then
             ($ci.display.units | type == "array" and length > 0) and
             all($ci.display.propositions[];
               .capability.status == "CAPABLE" and
               .verification.attempted == true and
               .verification.verdict == "NOT_DISPROVED") and
             all(($p.propositions // [])[];
               .target as $t |
               ($ci.display.units | map(.targetSymbol) | index($t)) != null)
           else true end)
        ' "$ci_result" >/dev/null 2>&1
      ;;
    *)
      return 1
      ;;
  esac
}

# verdict_authority_summary_rows <diagnostic.json>
# Prints GITHUB_STEP_SUMMARY markdown rows stating which authority drove the
# verdict and the capability facts of every proposition (display-only; never
# a verdict input).
verdict_authority_summary_rows() {
  local diag="${1:-}"
  [ -f "$diag" ] || return 1
  jq -r '
    (.verdictAuthority // {}) as $va |
    "| verdict authority | `" + ($va.kind // "undeclared") +
      "` (proposals are `" + ($va.proposalsRole // "advisory") + "`" +
      (if ($va.kind // "") == "scope-lock"
       then "; scope lock `" + ($va.scopeLock.source // "") + "` `" +
         ($va.scopeLock.sha256 // "") + "`"
       else "" end) + ") |",
    ("| proposal capability | " +
      (if ($va.propositions.available == true) then
         ([$va.propositions.entries[] |
            (.id | gsub("\\|"; "\\|") | gsub("\n"; " ")) + "=" +
            (.capabilityStatus | gsub("\\|"; "\\|") | gsub("\n"; " ")) +
            (if .capabilityReason != ""
             then "{" + (.capabilityReason | gsub("\\|"; "\\|") | gsub("\n"; " ")) + "}"
             else "" end) +
            " attempted=" + (.attempted | tostring) +
            " verdict=" + (if .verdict == null then "null"
                           else (.verdict | gsub("\\|"; "\\|") | gsub("\n"; " ")) end)] |
          join(", ")) +
         (if $va.proposalsRole == "advisory"
          then " (advisory; not a verdict input)"
          else " (proposition-driven authority)" end)
       else "unavailable (no canonical axiom.ci-result.v1)" end) + " |")
  ' "$diag" 2>/dev/null
}
