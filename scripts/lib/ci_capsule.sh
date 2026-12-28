#!/usr/bin/env bash
# Validation helpers for Axiom Core's evidence-capsule CLI surfaces shipped in
# official v0.8.0 (P4 A2):
#   - `ax cert capsule-export --state-file <state> --out <dir> [--proposals <path>] --json`
#     -> axiom.cert-capsule-export.v1 (exit 0 emitted, 1 refusal, 2 usage)
#   - `ax cert capsule-verify --capsule <dir> --json`
#     -> axiom.cert-capsule-verify.v1 (exit 0 PASS, 1 FAIL, 2 usage)
#
# Non-authority: the adapter only validates and projects Core's documents. The
# capsule-verify verdict verifies a capsule directory and its consumer
# recomputation; it is NOT a subject verdict. Neither an export verdict nor a
# verify verdict can change the Action's `verdict` or `exit-code`, which remain
# Core's `runOutcome.verdict` and the raw `ax prove` exit code. A capsule
# assessment status is never promoted: an offline claim stays UNKNOWN while the
# provenance anchor is UNKNOWN.
#
# Opt-in: the follow-up is OFF by default. The caller enables it with the
# `capsule-followup` Action input (default `false`); when disabled the summary
# records `supported` only and no capsule command is ever invoked.

# capsule_version_supported <manifest-version>
# Returns 0 when the release manifest version is a bare X.Y.Z with X.Y.Z >=
# 0.8.0, the first official release exposing the capsule CLI surfaces. Any
# other value (missing, malformed, older, or suffixed) is unsupported and the
# adapter does not attempt capsule consumption.
capsule_version_supported() {
  local version="${1:-}"
  [[ "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 1
  local major=$((10#${BASH_REMATCH[1]}))
  local minor=$((10#${BASH_REMATCH[2]}))
  local patch=$((10#${BASH_REMATCH[3]}))
  if [ "$major" -gt 0 ]; then return 0; fi
  if [ "$minor" -gt 8 ]; then return 0; fi
  if [ "$minor" -eq 8 ] && [ "$patch" -ge 0 ]; then return 0; fi
  return 1
}

# capsule_export_validate <file>
# Returns 0 only when <file> is a contract-conforming
# axiom.cert-capsule-export.v1 document: closed schema id, PASS|FAIL verdict,
# string detail and non-empty out, empty detail on PASS and non-empty detail
# on FAIL (Core's exit 0/1 coupling).
capsule_export_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    type == "object" and
    .schema == "axiom.cert-capsule-export.v1" and
    (.verdict == "PASS" or .verdict == "FAIL") and
    (.detail | type == "string") and
    (.out | type == "string" and length > 0) and
    (if .verdict == "PASS" then .detail == "" else (.detail | length > 0) end)
  ' "$file" >/dev/null 2>&1
}

# capsule_export_value <file> <verdict|detail|out>
# Prints one field of a validated export document verbatim.
capsule_export_value() {
  local file="${1:-}" field="${2:-}"
  case "$field" in
    verdict|detail|out) jq -er --arg f "$field" '.[$f]' "$file" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

# capsule_verify_validate <file>
# Returns 0 only when <file> is a contract-conforming
# axiom.cert-capsule-verify.v1 document (closed schema id, D7 required fields,
# closed vocabularies, claim assessment shape, and Core's consumer-side
# fail-closed couplings: PASS iff COMPLETE, PASS requires capsuleIntegrity PASS
# and empty detail, FAIL requires non-empty detail, no claimStatus PASS while
# provenance stays UNKNOWN, COMPLETE carries exactly one assessment whose
# status/provenance are reflected verbatim).
capsule_verify_validate() {
  local file="${1:-}"
  [ -f "$file" ] || return 1
  jq -e '
    def isStatus: . == "PASS" or . == "FAIL" or . == "UNKNOWN";
    def isVerdict: . == "PASS" or . == "FAIL";
    def isDigest: type == "string" and test("^sha256:[0-9a-f]{64}$");
    def axisOk:
      type == "object" and
      has("status") and has("evidence") and
      (.status | isStatus) and
      (.evidence | type == "array" and all(.[]; type == "string"));
    def axesOk:
      type == "object" and
      ((has("proofValidity") | not) or (.proofValidity | axisOk)) and
      ((has("reproducibility") | not) or (.reproducibility | axisOk)) and
      ((has("provenanceAuthenticity") | not) or (.provenanceAuthenticity | axisOk));
    def claimOk:
      type == "object" and
      (.kind == "direct_proof" or .kind == "adopted_model" or .kind == "replay_observation") and
      (.proposition | type == "object" and (.digest | isDigest)) and
      ((has("modelBinding") | not) or (.modelBinding == null or (.modelBinding | type == "object"))) and
      (.axes | axesOk) and
      (.status | isStatus);
    type == "object" and
    .schema == "axiom.cert-capsule-verify.v1" and
    (.verdict | isVerdict) and
    (.capsuleIntegrity | isVerdict) and
    (.detail | type == "string") and
    (.claimAssessments | type == "array" and all(.[]; claimOk)) and
    (.claimStatus | isStatus) and
    (.assessmentCompleteness == "COMPLETE" or .assessmentCompleteness == "INCOMPLETE") and
    (.provenanceAnchorStatus | isStatus) and
    ((.verdict == "PASS") == (.assessmentCompleteness == "COMPLETE")) and
    (if .verdict == "PASS" then (.capsuleIntegrity == "PASS") and .detail == ""
     else (.detail | length > 0) end) and
    (if .claimStatus == "PASS" then .provenanceAnchorStatus == "PASS" else true end) and
    (all(.claimAssessments[];
      if .status == "PASS"
      then ((.axes.provenanceAuthenticity.status // "UNKNOWN") == "PASS")
      else true end)) and
    (if .assessmentCompleteness == "COMPLETE" then
       (.claimAssessments | length) == 1 and
       .claimStatus == .claimAssessments[0].status and
       .provenanceAnchorStatus == (.claimAssessments[0].axes.provenanceAuthenticity.status // "UNKNOWN")
     else true end)
  ' "$file" >/dev/null 2>&1
}

# capsule_verify_value <file> <field>
# Prints one D7 field of a validated verify document verbatim (verdict, detail,
# capsuleIntegrity, claimStatus, assessmentCompleteness, provenanceAnchorStatus,
# or claimAssessments as compact JSON).
capsule_verify_value() {
  local file="${1:-}" field="${2:-}"
  case "$field" in
    verdict|detail|capsuleIntegrity|claimStatus|assessmentCompleteness|provenanceAnchorStatus)
      jq -er --arg f "$field" '.[$f]' "$file" 2>/dev/null ;;
    claimAssessments)
      jq -ec '.claimAssessments' "$file" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

# capsule_consume <bundle-root> <ax-bin> <state-root> <state-file> <diag-dir>
#                 <manifest-version> <prove-exit> <state-present> [opt-in]
#
# Attempt Core's separate evidence-capsule follow-up commands only when the
# caller opted in (`capsule-followup` input, default off: opt-in is `true` or
# `1`; anything else leaves the follow-up unattempted), the release supports
# them (manifest version >= 0.8.0), `ax prove` completed in-contract (exit
# 0/1) and a proof state was persisted:
#   1. `ax cert capsule-export --state-file <state> --out <diag>/capsule --json`
#      (the export re-executes the recorded replay harness; it is NOT part of
#      the prove run and its exit never touches the prove exit/runOutcome);
#   2. only when export returned PASS: `ax cert capsule-verify --capsule <dir>
#      --json` (fresh-process structural verification + consumer recomputation).
#
# Non-authority: this function never touches the caller's VERDICT or
# AX_EXIT, never fails the step, and never promotes a claim status. Results
# are validated fail-closed against the D7/export contract documents and
# summarized in <diag>/capsule-summary.json. A capsule directory is retained
# only when export and verify both PASS; any other outcome removes it.
#
# Sets globals (read by the caller): CAPSULE_STATUS (unsupported |
#   not-attempted | produced | not-produced), CAPSULE_PATH, CAPSULE_VERDICT
#   (verify verdict), CAPSULE_CAPSULE_INTEGRITY, CAPSULE_CLAIM_STATUS,
#   CAPSULE_ASSESSMENT_COMPLETENESS, CAPSULE_CLAIM_ASSESSMENTS,
#   CAPSULE_PROVENANCE_STATUS, and writes the summary JSON. Every populated
#   field is taken verbatim from Core's validated document; all of them are
#   cleared whenever capsule-status is not `produced`.
capsule_consume() {
  local bundle_root="${1:-}"
  local ax_bin="${2:-}"
  local state_root="${3:-}"
  local state_file="${4:-}"
  local diag_dir="${5:-}"
  local manifest_version="${6:-}"
  local prove_exit="${7:-}"
  local state_present="${8:-}"
  local opt_in="${9:-false}"
  local summary="$diag_dir/capsule-summary.json"

  CAPSULE_STATUS="not-attempted"
  CAPSULE_PATH=""
  CAPSULE_VERDICT=""
  CAPSULE_CAPSULE_INTEGRITY=""
  CAPSULE_CLAIM_STATUS=""
  CAPSULE_ASSESSMENT_COMPLETENESS=""
  CAPSULE_CLAIM_ASSESSMENTS=""
  CAPSULE_PROVENANCE_STATUS=""

  local supported_json="false"
  if capsule_version_supported "$manifest_version"; then
    supported_json="true"
  fi

  local opt_in_json="false"
  if [ "$opt_in" = "true" ] || [ "$opt_in" = "1" ]; then
    opt_in_json="true"
  fi

  local attempted_json="false"
  if [ "$opt_in_json" = "true" ] && [ "$supported_json" = "true" ] \
    && { [ "$prove_exit" = "0" ] || [ "$prove_exit" = "1" ]; } \
    && [ "$state_present" = "true" ] && [ -f "$state_file" ]; then
    attempted_json="true"
  fi

  if [ "$supported_json" = "true" ] && [ "$attempted_json" = "false" ]; then
    CAPSULE_STATUS="not-attempted"
  elif [ "$supported_json" = "false" ]; then
    CAPSULE_STATUS="unsupported"
  fi

  local out_dir="$diag_dir/capsule"
  local export_json="$diag_dir/capsule-export.json"
  local export_err="$diag_dir/capsule-export.err"
  local verify_json="$diag_dir/capsule-verify.json"
  local verify_err="$diag_dir/capsule-verify.err"

  local export_present_json="false"
  local export_valid_json="false"
  local export_exit_json="null"
  local export_verdict_json="null"
  local export_detail_json="null"

  local verify_present_json="false"
  local verify_valid_json="false"
  local verify_exit_json="null"
  local verify_verdict_json="null"
  local verify_detail_json="null"
  local verify_integrity_json="null"
  local verify_claim_status_json="null"
  local verify_completeness_json="null"
  local verify_provenance_json="null"

  if [ "$attempted_json" = "true" ]; then
    rm -rf "$out_dir" "$export_json" "$export_err" "$verify_json" "$verify_err"
    local export_exit=0
    set +e
    (
      cd "$bundle_root" || exit 1
      AXIOM_ROOT="$bundle_root" AXIOM_STATE_DIR="$state_root" \
        "$ax_bin" cert capsule-export --state-file "$state_file" \
        --out "$out_dir" --json
    ) > "$export_json" 2> "$export_err"
    export_exit=$?
    set -e
    export_exit_json="$export_exit"
    if [ -s "$export_json" ]; then
      export_present_json="true"
      if capsule_export_validate "$export_json"; then
        export_valid_json="true"
        export_verdict_json="$(jq -c '.verdict' "$export_json")"
        export_detail_json="$(jq -c '.detail' "$export_json")"
      fi
    fi

    local export_verdict=""
    if [ "$export_valid_json" = "true" ]; then
      export_verdict="$(jq -r '.verdict' "$export_json")"
    fi
    if [ "$export_verdict" = "PASS" ] && [ "$export_exit" = "0" ] && [ -d "$out_dir" ]; then
      local verify_exit=0
      set +e
      (
        cd "$bundle_root" || exit 1
        AXIOM_ROOT="$bundle_root" \
          "$ax_bin" cert capsule-verify --capsule "$out_dir" --json
      ) > "$verify_json" 2> "$verify_err"
      verify_exit=$?
      set -e
      verify_exit_json="$verify_exit"
      if [ -s "$verify_json" ]; then
        verify_present_json="true"
        if capsule_verify_validate "$verify_json"; then
          verify_valid_json="true"
          verify_verdict_json="$(jq -c '.verdict' "$verify_json")"
          verify_detail_json="$(jq -c '.detail' "$verify_json")"
          verify_integrity_json="$(jq -c '.capsuleIntegrity' "$verify_json")"
          verify_claim_status_json="$(jq -c '.claimStatus' "$verify_json")"
          verify_completeness_json="$(jq -c '.assessmentCompleteness' "$verify_json")"
          verify_provenance_json="$(jq -c '.provenanceAnchorStatus' "$verify_json")"
          CAPSULE_VERDICT="$(jq -r '.verdict' "$verify_json")"
          CAPSULE_CAPSULE_INTEGRITY="$(jq -r '.capsuleIntegrity' "$verify_json")"
          CAPSULE_CLAIM_STATUS="$(jq -r '.claimStatus' "$verify_json")"
          CAPSULE_ASSESSMENT_COMPLETENESS="$(jq -r '.assessmentCompleteness' "$verify_json")"
          CAPSULE_CLAIM_ASSESSMENTS="$(jq -c '.claimAssessments' "$verify_json")"
          CAPSULE_PROVENANCE_STATUS="$(jq -r '.provenanceAnchorStatus' "$verify_json")"
          # shellcheck disable=SC2034  # globals consumed by run-axiom.sh
          : "$CAPSULE_VERDICT" "$CAPSULE_CAPSULE_INTEGRITY" "$CAPSULE_CLAIM_STATUS" \
            "$CAPSULE_ASSESSMENT_COMPLETENESS" "$CAPSULE_CLAIM_ASSESSMENTS" \
            "$CAPSULE_PROVENANCE_STATUS"
        fi
      fi
      if [ "$verify_valid_json" = "true" ] && [ "$CAPSULE_VERDICT" = "PASS" ] && [ "$verify_exit" = "0" ]; then
        CAPSULE_STATUS="produced"
        CAPSULE_PATH="capsule"
      else
        CAPSULE_STATUS="not-produced"
        CAPSULE_PATH=""
        CAPSULE_VERDICT=""
        CAPSULE_CAPSULE_INTEGRITY=""
        CAPSULE_CLAIM_STATUS=""
        CAPSULE_ASSESSMENT_COMPLETENESS=""
        CAPSULE_CLAIM_ASSESSMENTS=""
        CAPSULE_PROVENANCE_STATUS=""
        # shellcheck disable=SC2034  # globals consumed by run-axiom.sh
        : "$CAPSULE_VERDICT" "$CAPSULE_CAPSULE_INTEGRITY" "$CAPSULE_CLAIM_STATUS" \
          "$CAPSULE_ASSESSMENT_COMPLETENESS" "$CAPSULE_CLAIM_ASSESSMENTS" \
          "$CAPSULE_PROVENANCE_STATUS"
        rm -rf "$out_dir"
      fi
    else
      CAPSULE_STATUS="not-produced"
      CAPSULE_PATH=""
      CAPSULE_VERDICT=""
      CAPSULE_CAPSULE_INTEGRITY=""
      CAPSULE_CLAIM_STATUS=""
      CAPSULE_ASSESSMENT_COMPLETENESS=""
      CAPSULE_CLAIM_ASSESSMENTS=""
      CAPSULE_PROVENANCE_STATUS=""
      # shellcheck disable=SC2034  # globals consumed by run-axiom.sh
      : "$CAPSULE_VERDICT" "$CAPSULE_CAPSULE_INTEGRITY" "$CAPSULE_CLAIM_STATUS" \
        "$CAPSULE_ASSESSMENT_COMPLETENESS" "$CAPSULE_CLAIM_ASSESSMENTS" \
        "$CAPSULE_PROVENANCE_STATUS"
      rm -rf "$out_dir"
    fi
  fi

  local verify_claim_assessments_json="null"
  if [ "$verify_valid_json" = "true" ] && [ -f "$verify_json" ]; then
    verify_claim_assessments_json="$(jq -c '.claimAssessments' "$verify_json" 2>/dev/null || echo null)"
  fi

  jq -n \
    --argjson opt_in "$opt_in_json" \
    --argjson supported "$supported_json" \
    --argjson attempted "$attempted_json" \
    --arg status "$CAPSULE_STATUS" \
    --arg capsule_path "$CAPSULE_PATH" \
    --argjson export_present "$export_present_json" \
    --argjson export_valid "$export_valid_json" \
    --argjson export_exit "$export_exit_json" \
    --argjson export_verdict "$export_verdict_json" \
    --argjson export_detail "$export_detail_json" \
    --argjson verify_present "$verify_present_json" \
    --argjson verify_valid "$verify_valid_json" \
    --argjson verify_exit "$verify_exit_json" \
    --argjson verify_verdict "$verify_verdict_json" \
    --argjson verify_detail "$verify_detail_json" \
    --argjson verify_integrity "$verify_integrity_json" \
    --argjson verify_claim_status "$verify_claim_status_json" \
    --argjson verify_completeness "$verify_completeness_json" \
    --argjson verify_claim_assessments "$verify_claim_assessments_json" \
    --argjson verify_provenance "$verify_provenance_json" \
    '{
      optIn: $opt_in,
      supported: $supported,
      attempted: $attempted,
      status: $status,
      capsulePath: $capsule_path,
      export: {
        present: $export_present,
        valid: $export_valid,
        exitCode: $export_exit,
        verdict: $export_verdict,
        detail: $export_detail
      },
      verify: {
        present: $verify_present,
        valid: $verify_valid,
        exitCode: $verify_exit,
        verdict: $verify_verdict,
        detail: $verify_detail,
        capsuleIntegrity: $verify_integrity,
        claimStatus: $verify_claim_status,
        assessmentCompleteness: $verify_completeness,
        claimAssessments: $verify_claim_assessments,
        provenanceAnchorStatus: $verify_provenance
      }
    }' > "$summary"
  return 0
}
